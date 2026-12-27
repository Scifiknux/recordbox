"""Compare LegacyExportTests PVB2 outputs with ffprobe packet positions."""
import argparse
import bisect
import json
from pathlib import Path
import struct
import subprocess


def check(audio, index):
    packets = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "a:0",
        "-show_entries", "packet=pts,duration,pos", "-of", "json", str(audio)
    ]))["packets"]
    starts = [int(packet["pts"]) for packet in packets]
    total = starts[-1] + int(packets[-1]["duration"])
    data = index.read_bytes()
    header = struct.unpack_from(">4sIIIQII", data)
    if len(data) != 8032 or header != (b"PVB2", 32, 8032, 0, total, 400, 20):
        raise ValueError(f"{audio.name}: invalid seek index header {header}")
    for i, entry in enumerate(struct.iter_unpack(">QQI", data[32:])):
        packet = packets[bisect.bisect_right(starts, i * (total // 400)) - 1]
        expected = (int(packet["pts"]), int(packet["pos"]) - int(packets[0]["pos"]),
                    int(packet["duration"]))
        if entry != expected:
            raise ValueError(f"{audio.name} entry {i}: {entry} != {expected}")
    print(f"PASS {audio.name}: all 400 entries match ffprobe")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    args = parser.parse_args()
    for bits in (16, 24):
        stem = f"writer-{bits}bit"
        check(Path(__file__).resolve().parents[1] / "Fixtures" / (stem + ".flac"),
              args.root / (stem + ".pvb2"))
