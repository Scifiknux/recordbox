#!/usr/bin/env python3
"""Read-only Recordbox desktop library snapshot and explicitly paired HTTPS server.

This reads the independent Recordbox library.db, never the proprietary rekordbox
database. No writes to the source database, music, or desktop library.
"""
import argparse
import base64
import hashlib
import hmac
import ipaddress
import json
import math
import os
from pathlib import Path
import secrets
import sqlite3
import ssl
import subprocess
import tempfile
import time
import uuid
import xml.etree.ElementTree as ET
from urllib.parse import urlsplit, unquote
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MAX_MANIFEST = 32 * 1024 * 1024
SCHEMA_VERSION = 3


def desktop_library():
    custom = os.environ.get("PREPDECK_DATA")
    if custom:
        return Path(custom).expanduser() / "library.db"
    if os.name == "nt":
        base = Path(os.environ.get("APPDATA", Path.home() / "AppData" / "Roaming"))
    elif os.uname().sysname == "Darwin":
        base = Path.home() / "Library" / "Application Support"
    else:
        base = Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local" / "share"))
    return base / "Recordbox" / "library.db"


def library_identity(db):
    """An ID per desktop database path, stored separately from source files."""
    config = Path.home() / ".recordbox-mobile-sync"
    config.mkdir(mode=0o700, parents=True, exist_ok=True)
    name = hashlib.sha256(str(db.resolve()).encode("utf-8")).hexdigest() + ".id"
    path = config / name
    if not path.exists():
        try:
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, "w") as output:
                output.write(str(uuid.uuid4()))
        except FileExistsError:
            pass
    return uuid.UUID(path.read_text().strip())


def stable_id(library_id, kind, value):
    return str(uuid.uuid5(library_id, kind + ":" + str(value)))


def as_text(value):
    return "" if value is None else str(value)


def as_number(value, default=0):
    try:
        result = float(value)
        return result if math.isfinite(result) else default
    except (ValueError, TypeError, OverflowError):
        return default


def remote_location(path):
    # Recordbox's own DB stores OS file paths, not arbitrary remote URLs.
    p = Path(path)
    if not p.is_absolute():
        raise ValueError("The desktop library contains a non-absolute audio path")
    return p.as_uri()


def key_label(key):
    k = int(as_number(key, -1))
    return f"{k % 12 + 1}{'A' if k < 12 else 'B'}" if 0 <= k < 24 else ""


def snapshot(db, library_id):
    """Read a consistent snapshot (read-only SQLite transaction, including WAL)."""
    if not db.is_file():
        raise ValueError(f"Recordbox library not found: {db}")
    uri = db.resolve().as_uri() + "?mode=ro"
    with closing(sqlite3.connect(uri, uri=True, timeout=5)) as connection:
        connection.row_factory = sqlite3.Row
        connection.execute("PRAGMA query_only=ON")
        connection.execute("BEGIN")
        try:
            version = connection.execute("PRAGMA user_version").fetchone()[0]
            if version > SCHEMA_VERSION:
                raise ValueError(f"Desktop schema {version} is newer than this companion supports")
            required = {"tracks", "playlists", "playlist_tracks"}
            tables = {r[0] for r in connection.execute("SELECT name FROM sqlite_master WHERE type='table'")}
            if not required <= tables:
                raise ValueError("This is not a supported Recordbox desktop library.db")
            tracks = []
            sql_ids = {}
            locations = set()
            for row in connection.execute(
                "SELECT id,path,title,artist,album,genre,bpm,key,duration,rating,comment FROM tracks ORDER BY id"
            ):
                location = remote_location(row["path"])
                if location in locations:
                    raise ValueError("Duplicate desktop audio locations")
                locations.add(location)
                remote_id = stable_id(library_id, "track", location)
                sql_ids[row["id"]] = remote_id
                bpm = as_number(row["bpm"])
                tracks.append({
                    "id": remote_id, "location": location,
                    "title": as_text(row["title"]).strip() or Path(row["path"]).stem or "Untitled",
                    "artist": as_text(row["artist"]), "album": as_text(row["album"]),
                    "genre": as_text(row["genre"]), "bpm": bpm if bpm > 0 else None,
                    "key": key_label(row["key"]), "duration": max(0, as_number(row["duration"])),
                    "rating": min(5, max(0, int(as_number(row["rating"])))),
                    "notes": as_text(row["comment"]),
                })
            nodes = {r["id"]: r for r in connection.execute(
                "SELECT id,parent,name,kind,seq FROM playlists ORDER BY parent,seq,id"
            )}
            memberships = {}
            for row in connection.execute("SELECT playlist_id,track_id FROM playlist_tracks ORDER BY playlist_id,seq,rowid"):
                if row["track_id"] in sql_ids:
                    memberships.setdefault(row["playlist_id"], []).append(sql_ids[row["track_id"]])

            def node_name(node):
                names, seen = [], set()
                cursor = node
                while cursor is not None:
                    if cursor["id"] in seen:
                        raise ValueError("The desktop library has a cyclic playlist hierarchy")
                    seen.add(cursor["id"])
                    names.append(as_text(cursor["name"]).strip() or "Untitled")
                    cursor = nodes.get(cursor["parent"]) if cursor["parent"] else None
                return " / ".join(reversed(names))

            playlists = [
                {"id": stable_id(library_id, "playlist", row["id"]), "name": node_name(row),
                 "trackIDs": memberships.get(row["id"], [])}
                for row in nodes.values() if row["kind"] == 0
            ]
            result = {
                "version": 1, "libraryID": str(library_id), "tracks": tracks,
                "playlists": playlists,
                "skippedSmartPlaylists": sum(row["kind"] == 2 for row in nodes.values()),
            }
            data = json.dumps(result, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8")
            if len(data) > MAX_MANIFEST:
                raise ValueError("Snapshot exceeds 32 MB")
            return data
        finally:
            connection.rollback()


def xml_location_key(location):
    parts = urlsplit(location)
    if parts.scheme.lower() != "file" or not parts.path or parts.username or parts.password or parts.query or parts.fragment:
        return None
    host = (parts.hostname or "").lower()
    return ("" if host in ("", "localhost") else "//" + host) + unquote(parts.path)


def snapshot_xml(source, library_id):
    """Optional input: an explicitly exported public DJ_PLAYLISTS XML file."""
    with source.open("rb") as stream:
        raw = stream.read(MAX_MANIFEST + 1)
    if len(raw) > MAX_MANIFEST:
        raise ValueError("XML exceeds 32 MB")
    try:
        xml = raw.decode("utf-8-sig")
    except UnicodeDecodeError as exc:
        raise ValueError("Collection XML must be UTF-8") from exc
    if "<!DOCTYPE" in xml.upper() or "<!ENTITY" in xml.upper():
        raise ValueError("DTD and entity declarations are not supported")
    try:
        root = ET.fromstring(xml)
    except ET.ParseError as exc:
        raise ValueError("Invalid collection XML") from exc
    if root.tag != "DJ_PLAYLISTS" or root.find("COLLECTION") is None:
        raise ValueError("This is not a DJ_PLAYLISTS collection XML")
    tracks, playlists = [], []
    id_map, location_map = {}, {}
    skipped_tracks = 0
    for node in root.findall("./COLLECTION/TRACK"):
        attrs = node.attrib
        original_id = attrs.get("TrackID", "")
        location = attrs.get("Location", "")
        location_key = xml_location_key(location)
        if not original_id or not location_key:
            skipped_tracks += 1
            continue
        if original_id in id_map:
            raise ValueError("Duplicate XML TrackID")
        if location_key in location_map:
            id_map[original_id] = location_map[location_key]
            continue
        remote_id = stable_id(library_id, "xml-track", location_key)
        id_map[original_id] = remote_id
        location_map[location_key] = remote_id
        bpm = as_number(attrs.get("AverageBpm"))
        tracks.append({
            "id": remote_id, "location": location,
            "title": attrs.get("Name", "").strip() or Path(location_key).stem or "Untitled",
            "artist": attrs.get("Artist", ""), "album": attrs.get("Album", ""),
            "genre": attrs.get("Genre", ""), "bpm": bpm if bpm > 0 else None,
            "key": attrs.get("Tonality", ""), "duration": max(0, as_number(attrs.get("TotalTime"))),
            "rating": min(5, max(0, int(as_number(attrs.get("Rating")) / 51))),
            "notes": attrs.get("Comments", ""),
        })
    skipped_playlists = 0

    def walk(parent, names, stable_path):
        nonlocal skipped_playlists
        counts = {}
        for node in parent.findall("NODE"):
            name = node.get("Name", "").strip() or "Untitled"
            kind = node.get("Type")
            index = counts.get((kind, name), 0)
            counts[(kind, name)] = index + 1
            display = names + ([] if name == "ROOT" and kind == "0" else [name])
            path = stable_path + [[kind, name, index]]
            if kind == "0":
                walk(node, display, path)
            elif kind == "1":
                key_type = node.get("KeyType", "0")
                if key_type not in ("0", "1"):
                    skipped_playlists += 1
                    continue
                members = []
                for member in node.findall("TRACK"):
                    key = member.get("Key", "")
                    remote_id = id_map.get(key) if key_type == "0" else location_map.get(xml_location_key(key))
                    if remote_id is not None:
                        members.append(remote_id)
                identity = json.dumps(path, ensure_ascii=False, separators=(",", ":"))
                playlists.append({"id": stable_id(library_id, "xml-playlist", identity),
                                  "name": " / ".join(display), "trackIDs": members})
            else:
                skipped_playlists += 1

    playlist_root = root.find("PLAYLISTS")
    if playlist_root is not None:
        walk(playlist_root, [], [])
    data = json.dumps({"version": 1, "libraryID": str(library_id), "tracks": tracks,
                       "playlists": playlists, "skippedSmartPlaylists": skipped_playlists,
                       "skippedUnsupportedTracks": skipped_tracks},
                      ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8")
    if len(data) > MAX_MANIFEST:
        raise ValueError("Snapshot exceeds 32 MB")
    return data


def source_snapshot(source, library_id, use_xml=False):
    return snapshot_xml(source, library_id) if use_xml else snapshot(source, library_id)


def make_handler(db, library_id, token, use_xml=False):
    expires = time.monotonic() + 8 * 60 * 60
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.0"

        def log_message(self, *args):
            # Never log request headers, query strings, pairing secrets or library data.
            pass

        def do_GET(self):
            supplied = self.headers.get("Authorization", "")
            if time.monotonic() >= expires or not hmac.compare_digest(supplied.encode("utf-8"), ("Bearer " + token).encode("utf-8")):
                self.send_error(401)
                return
            if self.path != "/v1/manifest":
                self.send_error(404)
                return
            try:
                data = source_snapshot(db, library_id, use_xml)
            except (ValueError, sqlite3.Error, OSError):
                self.send_error(503, "Could not snapshot desktop library")
                return
            self.send_response(200)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(data)

    return Handler


def create_certificate(directory, host):
    """Generate a short-lived, private certificate with a matching SAN."""
    try:
        ipaddress.ip_address(host)
        san = "IP:" + host
    except ValueError:
        if not host or not all(c.isascii() and (c.isalnum() or c in ".-") for c in host):
            raise ValueError("Host must be an IP address or DNS hostname")
        san = "DNS:" + host
    config = directory / "openssl.cnf"
    config.write_text("[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=ext\n"
                      "[dn]\nCN=Recordbox Mobile Sync\n"
                      "[ext]\nbasicConstraints=critical,CA:FALSE\n"
                      "keyUsage=critical,digitalSignature,keyEncipherment\n"
                      "extendedKeyUsage=serverAuth\nsubjectAltName=" + san + "\n")
    cert = directory / "certificate.pem"
    key = directory / "key.pem"
    subprocess.run(
        ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-sha256", "-nodes",
         "-days", "1", "-config", str(config), "-keyout", str(key), "-out", str(cert)],
        check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    key.chmod(0o600)
    fingerprint = hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text())).hexdigest()
    return cert, key, fingerprint


def pair_code(url, token, fingerprint):
    payload = json.dumps({"url": url, "token": token, "fingerprint": fingerprint},
                         separators=(",", ":")).encode("utf-8")
    return "RB1." + base64.urlsafe_b64encode(payload).decode("ascii").rstrip("=")


def serve(db, library_id, bind, host, port, use_xml=False):
    # Avoid a public or all-interface bind: a private/specific interface or loopback only.
    address = ipaddress.ip_address(bind)
    allowed = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "127.0.0.0/8")]
    if address.version != 4 or not any(address in network for network in allowed):
        raise ValueError("Bind to a specific private IPv4 LAN address or 127.0.0.1")
    host = host or bind
    try:
        advertised = ipaddress.ip_address(host)
    except ValueError:
        if not host.endswith(".local") or not all(c.isascii() and (c.isalnum() or c in ".-") for c in host):
            raise ValueError("Advertised DNS hostname must end in .local")
    else:
        if advertised != address:
            raise ValueError("Advertised IP must match the bound interface")
    # Force a successful read before opening a listening port.
    source_snapshot(db, library_id, use_xml)
    token = secrets.token_urlsafe(32)
    with tempfile.TemporaryDirectory(prefix="recordbox-sync-") as temp:
        cert, key, fingerprint = create_certificate(Path(temp), host)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        context.load_cert_chain(cert, key)
        with ThreadingHTTPServer((bind, port), make_handler(db, library_id, token, use_xml)) as server:
            server.socket = context.wrap_socket(server.socket, server_side=True)
            port = server.server_address[1]
            print("Open Recordbox Mobile → Desktop Sync and paste this PRIVATE pairing code.", flush=True)
            print(pair_code(f"https://{host}:{port}", token, fingerprint), flush=True)
            print(f"Listening on https://{host}:{port}. Pairing expires in 8 hours; press Ctrl+C to revoke and stop.", flush=True)
            try:
                server.serve_forever(poll_interval=0.5)
            except KeyboardInterrupt:
                pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--db", type=Path, help="Recordbox's own library.db (default)")
    source.add_argument("--xml", type=Path, help="An exported DJ_PLAYLISTS XML collection, no desktop DB needed")
    parser.add_argument("--library-id", type=uuid.UUID, help="Explicit stable identity for an exported/copied database")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--export", type=Path, help="Write a JSON snapshot (new file only)")
    mode.add_argument("--serve", action="store_true", help="Start an explicitly paired, read-only HTTPS server")
    parser.add_argument("--bind", default="127.0.0.1", help="Specific private LAN IPv4 or loopback")
    parser.add_argument("--host", help="Optional advertised LAN DNS hostname")
    parser.add_argument("--port", type=int, default=8743)
    args = parser.parse_args()
    db = (args.xml or args.db or desktop_library()).expanduser()
    if not db.is_file():
        parser.error(f"Desktop source not found: {db}")
    try:
        identity = args.library_id or library_identity(db)
        if args.export:
            data = source_snapshot(db, identity, args.xml is not None)
            fd = os.open(args.export.expanduser(), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            with os.fdopen(fd, "wb") as output:
                output.write(data)
            print(f"Exported metadata snapshot: {args.export}")
        else:
            serve(db, identity, args.bind, args.host, args.port, args.xml is not None)
    except (OSError, ValueError, sqlite3.Error, subprocess.CalledProcessError) as exc:
        parser.exit(1, f"Recordbox sync: {exc}\n")


if __name__ == "__main__":
    main()
