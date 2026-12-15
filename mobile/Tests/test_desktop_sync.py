import hashlib
import json
import io
import pathlib
import sqlite3
import ssl
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
import uuid
from http.server import ThreadingHTTPServer

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "desktop"))
import recordbox_sync as sync


def fixture(path):
    with sqlite3.connect(path) as db:
        db.executescript("""
        PRAGMA user_version = 3;
        CREATE TABLE tracks(id INTEGER PRIMARY KEY, path TEXT UNIQUE, title TEXT, artist TEXT, album TEXT, genre TEXT, bpm REAL, key INTEGER, duration REAL, rating INTEGER, comment TEXT);
        CREATE TABLE playlists(id INTEGER PRIMARY KEY, parent INTEGER, name TEXT, kind INTEGER, seq INTEGER, smart TEXT);
        CREATE TABLE playlist_tracks(playlist_id INTEGER, track_id INTEGER, seq INTEGER);
        INSERT INTO tracks VALUES (3,'/Music/Example night.mp3','Night','Demo','','House',126.5,7,300,4,'Warmup');
        INSERT INTO tracks VALUES (4,'/Music/day.mp3','Day','Demo','','House',128,20,330,3,'');
        INSERT INTO playlists VALUES (1,0,'Gig',1,0,NULL), (2,1,'Opening',0,0,NULL), (3,0,'Smart',2,1,'{}');
        INSERT INTO playlist_tracks VALUES (2,4,0), (2,3,1), (2,4,2);
        """)


class DesktopSyncTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temp.name)
        self.db = self.root / "library.db"
        self.identity = uuid.uuid4()
        fixture(self.db)

    def tearDown(self):
        self.temp.cleanup()

    def test_snapshot_is_read_only_and_deterministic(self):
        before = self.db.read_bytes()
        data = sync.snapshot(self.db, self.identity)
        self.assertEqual(data, sync.snapshot(self.db, self.identity))
        self.assertEqual(before, self.db.read_bytes())
        snapshot = json.loads(data)
        self.assertEqual(snapshot["version"], 1)
        self.assertEqual(snapshot["libraryID"], str(self.identity))
        self.assertEqual(snapshot["tracks"][0]["key"], "8A")
        self.assertEqual(snapshot["tracks"][1]["key"], "9B")
        self.assertIn("Example%20night.mp3", snapshot["tracks"][0]["location"])
        self.assertEqual(snapshot["playlists"][0]["name"], "Gig / Opening")
        self.assertEqual(snapshot["playlists"][0]["trackIDs"], [snapshot["tracks"][1]["id"], snapshot["tracks"][0]["id"], snapshot["tracks"][1]["id"]])
        self.assertEqual(snapshot["skippedSmartPlaylists"], 1)

    def test_desktop_edits_keep_identity(self):
        first = json.loads(sync.snapshot(self.db, self.identity))
        with sqlite3.connect(self.db) as db:
            db.execute("UPDATE tracks SET rating=5 WHERE id=3")
            db.execute("UPDATE playlists SET name='Warmup' WHERE id=2")
        second = json.loads(sync.snapshot(self.db, self.identity))
        self.assertEqual(first["tracks"][0]["id"], second["tracks"][0]["id"])
        self.assertEqual(first["playlists"][0]["id"], second["playlists"][0]["id"])
        self.assertEqual(second["playlists"][0]["name"], "Gig / Warmup")

    def test_invalid_database(self):
        wrong = self.root / "wrong.db"
        with sqlite3.connect(wrong) as db:
            db.execute("CREATE TABLE other(key TEXT)")
        with self.assertRaises(ValueError):
            sync.snapshot(wrong, self.identity)
        with sqlite3.connect(self.db) as db:
            db.execute("PRAGMA user_version=100")
        with self.assertRaises(ValueError):
            sync.snapshot(self.db, self.identity)

    def test_xml_source_and_order(self):
        xml = self.root / "collection.xml"
        xml.write_text("""<DJ_PLAYLISTS><COLLECTION>
            <TRACK TrackID="8" Name="Night &amp; Day" Location="file://localhost/Music/night.mp3" Rating="204" AverageBpm="126"/>
            <TRACK TrackID="9" Name="Set End" Location="file:///Music/day.mp3"/>
            <TRACK TrackID="10" Name="Streaming" Location="https://example.invalid/track"/>
            </COLLECTION><PLAYLISTS><NODE Type="0" Name="ROOT"><NODE Type="0" Name="Gig">
            <NODE Type="1" Name="Warmup" KeyType="0"><TRACK Key="9"/><TRACK Key="8"/><TRACK Key="10"/></NODE>
            <NODE Type="1" Name="File Paths" KeyType="1"><TRACK Key="file:///Music/night.mp3"/></NODE>
            </NODE></NODE></PLAYLISTS></DJ_PLAYLISTS>""")
        before = xml.read_bytes()
        snap = json.loads(sync.snapshot_xml(xml, self.identity))
        self.assertEqual(before, xml.read_bytes())
        self.assertEqual(snap["skippedUnsupportedTracks"], 1)
        self.assertEqual(snap["tracks"][0]["rating"], 4)
        self.assertEqual(snap["playlists"][0]["name"], "Gig / Warmup")
        self.assertEqual(snap["playlists"][0]["trackIDs"], [snap["tracks"][1]["id"], snap["tracks"][0]["id"]])
        self.assertEqual(snap["playlists"][1]["trackIDs"], [snap["tracks"][0]["id"]])
        self.assertEqual(snap, json.loads(sync.snapshot_xml(xml, self.identity)))
        xml.write_text("<!DOCTYPE DJ_PLAYLISTS [<!ENTITY a 'unsafe'>]><DJ_PLAYLISTS/>")
        with self.assertRaises(ValueError):
            sync.snapshot_xml(xml, self.identity)

    def test_authorization_without_network(self):
        handler_type = sync.make_handler(self.db, self.identity, "private-token")
        def request(path, auth):
            handler = object.__new__(handler_type)
            handler.headers = {"Authorization": auth}
            handler.path = path
            handler.wfile = io.BytesIO()
            codes = []
            handler.send_error = lambda code, *args: codes.append(code)
            handler.send_response = lambda code: codes.append(code)
            handler.send_header = lambda *args: None
            handler.end_headers = lambda: None
            handler.do_GET()
            return codes, handler.wfile.getvalue()
        self.assertEqual(request("/v1/manifest", "Bearer wrong")[0], [401])
        self.assertEqual(request("/v1/manifest?other=1", "Bearer private-token")[0], [404])
        code, body = request("/v1/manifest", "Bearer private-token")
        self.assertEqual(code, [200])
        self.assertEqual(body, sync.snapshot(self.db, self.identity))

    def test_tls_pairing_and_authorization(self):
        cert, key, fingerprint = sync.create_certificate(self.root, "127.0.0.1")
        self.assertEqual(fingerprint, hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text())).hexdigest())
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        context.load_cert_chain(cert, key)
        token = "test_only_token"
        try:
            server = ThreadingHTTPServer(("127.0.0.1", 0), sync.make_handler(self.db, self.identity, token))
        except PermissionError as exc:
            self.skipTest(f"Loopback socket not allowed in current environment: {exc}")
        server.socket = context.wrap_socket(server.socket, server_side=True)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            client = ssl.create_default_context(cafile=str(cert))
            url = f"https://127.0.0.1:{server.server_address[1]}/v1/manifest"
            with self.assertRaises(urllib.error.HTTPError) as error:
                urllib.request.urlopen(url, context=client)
            self.assertEqual(error.exception.code, 401)
            with urllib.request.urlopen(urllib.request.Request(url, headers={"Authorization": "Bearer " + token}), context=client) as response:
                self.assertEqual(response.read(), sync.snapshot(self.db, self.identity))
            with self.assertRaises(urllib.error.URLError):
                urllib.request.urlopen(url, context=ssl.create_default_context())
            with self.assertRaises(urllib.error.HTTPError) as error:
                urllib.request.urlopen(urllib.request.Request(url + "?x=1", headers={"Authorization": "Bearer " + token}), context=client)
            self.assertEqual(error.exception.code, 404)
        finally:
            server.shutdown()
            server.server_close()
            thread.join()


if __name__ == "__main__":
    unittest.main()
