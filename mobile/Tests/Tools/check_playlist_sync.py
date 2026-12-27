"""Check a fresh last-usb-diff.json from a playlist-only incremental publication."""
import argparse
import json
from pathlib import Path

DB = "PIONEER/rekordbox/exportLibrary.db"
CATALOGS = {DB, "PIONEER/rekordbox/export.pdb"}
SIDECARS = {DB + suffix for suffix in ("-wal", "-shm")}


def check(report, max_bytes=None):
    if not isinstance(report, dict):
        raise ValueError("Expected a USB diff object")
    for key in ("written", "removed", "reused", "bytes"):
        if type(report.get(key)) is not int or report[key] < 0:
            raise ValueError(f"Invalid or missing {key}")
    for key, allowed in (("written", CATALOGS), ("removed", SIDECARS)):
        paths = report.get(key + "Paths")
        if not isinstance(paths, list) or not all(isinstance(p, str) for p in paths):
            raise ValueError(f"Invalid or missing {key}Paths")
        if len(paths) != report[key] or len(set(paths)) != len(paths):
            raise ValueError(f"Inconsistent {key} count or duplicate paths")
        unexpected = set(paths) - allowed
        if unexpected:
            raise ValueError(f"Unexpected files {key}: {sorted(unexpected)}")
    if not report["written"] or not report["bytes"]:
        raise ValueError("Expected a playlist change that published a catalog")
    if max_bytes is not None and report["bytes"] > max_bytes:
        raise ValueError(f"Catalog bytes {report['bytes']} exceed budget {max_bytes}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", type=Path)
    parser.add_argument("--max-bytes", type=int, help="Optional catalog payload limit")
    args = parser.parse_args()
    try:
        report = json.loads(args.report.read_text(encoding="utf-8"))
        check(report, args.max_bytes)
    except (OSError, ValueError) as error:
        parser.error(str(error))
    print(f"PASS: {report['written']} catalog(s), {report['bytes']} bytes, "
          f"{report['reused']} files reused, {report['removed']} sidecars removed")


if __name__ == "__main__":
    main()
