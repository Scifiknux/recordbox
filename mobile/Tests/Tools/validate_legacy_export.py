#!/usr/bin/env python3
"""Read isolated LegacyExportTests output using OneManBand's unmodified tools.

Usage: python3 validate_legacy_export.py FIXTURE_ROOT --classpath CLASSPATH
       [--java /path/to/java]
CLASSPATH must include OneManBand ExportIndex/ExportPlaylists and Crate Digger.
No USB writes, network access, audio decoding, or Recordbox parser involved.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess


def inspect(root, args):
    pdb = root / 'PIONEER/rekordbox/export.pdb'
    def run(tool):
        result = subprocess.run([args.java, '-cp', args.classpath,
                                 'org.onemanband.telemetry.' + tool, str(pdb)],
                                check=True, capture_output=True, text=True)
        return result.stdout
    tracks = [json.loads(line) for line in run('ExportIndex').splitlines()]
    tree = json.loads(run('ExportPlaylists'))['tree']
    assert len(tracks) == 20
    by_title = {t['title']: t for t in tracks}
    assert len(by_title) == len(tracks)
    for track in tracks:
        assert track['artist'] == 'Björk 音楽'
        assert track['duration_s'] == 16
        expected_bpm = 0 if track['title'] in ["O'Brien 東京 🎶", 'Updated 東京 🎶'] else 120
        assert track['bpm'] == expected_bpm
        for key in ['path', 'analyze_path']:
            relative = Path(track[key].lstrip('/'))
            assert not relative.is_absolute() and '..' not in relative.parts
            assert (root / relative).is_file(), (root, relative)
        for ext in ['EXT', '2EX']:
            assert (root / track['analyze_path'].lstrip('/')).with_suffix('.' + ext).is_file()
    assert [n['name'] for n in tree] == ['Sets', 'Other']
    assert tree[0]['kind'] == 'folder'
    assert [n['name'] for n in tree[0]['children']] == ['日本語', 'Empty']
    assert tree[0]['children'][1]['track_ids'] == []
    nested = tree[0]['children'][0]['children']
    assert len(nested) == 1
    first = by_title.get("O'Brien 東京 🎶") or by_title['Updated 東京 🎶']
    second = by_title['Track 1']
    final = root.name == 'USB'
    assert nested[0]['name'] == ('Renamed' if final else 'Shared')
    assert nested[0]['track_ids'] == ([first['legacy_id'], second['legacy_id']] if final else
                                      [second['legacy_id'], first['legacy_id'], second['legacy_id']])
    assert tree[1]['track_ids'] == [first['legacy_id']]
    return {t['path']: t['legacy_id'] for t in tracks}, tree, tracks


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path)
    parser.add_argument('--classpath', required=True)
    parser.add_argument('--java', default='java')
    args = parser.parse_args()
    snapshots = [inspect(args.root / name, args) for name in ['initial', 'metadata', 'USB']]
    assert snapshots[0][0] == snapshots[1][0] == snapshots[2][0], 'Legacy IDs changed'
    # The same physical audio/ANLZ asset paths serve both formats and all updates.
    initial = args.root / 'initial'
    usb = args.root / 'USB'
    for folder in ['Contents', 'PIONEER/USBANLZ']:
        for path in (initial / folder).rglob('*'):
            if path.is_file():
                relative = path.relative_to(initial)
                assert hashlib.sha256(path.read_bytes()).digest() == hashlib.sha256((usb / relative).read_bytes()).digest()
    print('PASS: OneManBand ExportIndex + ExportPlaylists / Crate Digger independently verified '
          '60 rows across initial, reordered metadata update and sparse playlist update; Unicode, '
          'nested/sibling order, empty/shared/repeated memberships, stable IDs, all references, '
          'and unchanged shared audio/ANLZ bytes')


if __name__ == '__main__':
    main()
