# Incremental USB publication

> In file paths, `*` matches the existing name prefix. Verify the full path before using a match.

## Observed cause

The live run reported `deepUSBChecks: 0` while copying Contents audio. Its 1,548
phone tracks were byte-for-byte unchanged as model records; the playlist named
Test had been deleted/recreated (three members before, zero afterward). The quick
comparison succeeded, but the old writer handled that genuine playlist difference
by clearing/replacing the entire library. It was not an unchanged deep import.

## New paths

- Clean startup reuses its just-completed comparison for the automatic continuation.
  Explicit/manual Sync still performs a fresh USB check.
- Phone-side `last-export-tracks.json` binds projected track inputs to a published
  manifest/catalog. Unchanged selected tracks permit a catalog-only candidate for
  playlist creation, removal, rename, member ordering and member changes. Content
  IDs/master identity stay stable, and all audio/artwork/ANLZ entries are inherited.
- Equivalent visible playlists with new internal IDs/bookkeeping are marked current
  without publishing. General edits prepare a candidate but reconcile file hashes;
  prior verified file stamps avoid rehashing known unchanged large payloads.
- `.*-incremental.json` is persisted/synchronized before replacements and
  records changed paths, expected previous hashes and deferred removals. Files use
  same-directory temporary copies and atomic rename. The catalog commits last;
  obsolete app-owned paths and stale catalog WAL/SHM are pruned afterward. Unknown
  files outside the prior manifest remain. No whole-drive clearing or backup occurs
  for app-owned incremental updates.
- Resume requires the exact candidate. Already swapped files are kept. Unchanged
  retained assets are rehashed on an interrupted resume to detect external edits;
  unexpected changed data is retained and the update stops. Interrupted temporary
  names are deterministic and their partial files are cleaned up.
- Successful publication refreshes the cached USB catalog. Comparison receipts are
  updated only for journaled paths/removals, retaining reviewed entries for untouched
  assets. A phone-side `last-usb-diff.json` records payload file/byte counts and paths;
  its byte count excludes journal/manifest bookkeeping.

## Regression coverage

`USBIncrementalSyncTests.swift` exercises a recreated empty Test playlist, verifies
only the catalog is written, and compares every audio/analysis file's bytes/stamps.
It covers unchanged and semantically equivalent no-ops, a title-only file delta,
resume before a catalog swap, resume after a completed swap without rewriting it,
retention of an external cue-data edit during interruption, and selected-playlist
removal with preserved remaining media.

The existing paired USB, storage/audio identity and hardware/no-grid tests remain
relevant. The writer's old automatic tempo fallback is removed: absent confirmed
analysis remains absent on USB. Existing appropriately sized JPEG artwork is reused
without successive lossy re-encoding, and unchanged actual grids retain their tags.

## Limits

A changed audio/track selection can still require complete candidate preparation on
the phone; publication copies only changed files. Names are reconciled as paths,
not renamed by audio similarity. Unknown or stale verification proof causes hashes
instead of an unsafe reuse shortcut. External tools that preserve file stamps need
an explicit deep check. A resumed interrupted update may rehash all retained media;
that uncommon recovery cost avoids overwriting newer data. External edits during an
interrupted transaction can require manual recovery rather than automatic rebasing.

Only app-owned, paired catalogs use incremental publication. New/unrecognized
libraries retain the one-time confirmed replacement path. No full rollback copy is
kept. Files/provider power loss cannot be made globally atomic; journaled recovery
must finish before using an interrupted drive in hardware. Physical power-loss/CDJ
validation is distinct from the software interruption fixtures.

Software validation passed: signed iOS build, USBIncrementalSyncTests,
PairedUSBSyncTests, and StorageAndAudioIdentityTests. The update is installed on
CJiPhone; physical verification is recorded below.

## Physical device verification — 2026-12-19 UTC

On CJiPhone with paired drive 5859028099, the first upgraded run incorporated the
user's prior Test deletion and established its new checkpoint. It wrote three
metadata files (one DAT/EXT pair plus the catalog), totaling 862,881 payload bytes,
reused 10,262 entries, and copied zero Contents audio files. No drive clear occurred.
This dirty older drive needed one complete candidate comparison; later playlist
changes used the new sparse path.

A temporary empty playlist was then added for validation. The real-drive update
wrote exactly `PIONEER/rekordbox/exportLibrary.db` (761,856 bytes), reused 10,264
entries, and removed none. Before/after receipt entries for every non-catalog asset
were identical, including all 1,548 audio files and cue/grid/waveform files. Removing
the temporary playlist likewise wrote only the 761,856-byte catalog. The temporary
playlist was removed from both library and USB; original user changes were kept.

A final cold reopen connected at 03:49:26 UTC and finished idle at 03:49:38 with
`deepUSBChecks: 0` and no error. The outbound fingerprint, projected-track state,
and comparison receipt all retained their 03:48:12 modification times. A fresh
volume-info timestamp proves the drive actually reopened rather than remaining
disconnected. There was no new publication. Final phone counts were 1,548 tracks
and 34 playlists. No physical power-loss or new CDJ/XDJ load test was induced.

## Check a device run

Rename a selected playlist without changing the music selection and sync a
paired drive. From this directory, run the following against the phone's
freshly updated report, substituting its local path.

```sh
python3 Tools/check_playlist_sync.py /path/to/last-usb-diff.json
python3 -m unittest test_playlist_sync_budget
```

The budget allows one or both catalogs and removal of stale SQLite WAL/SHM
sidecars. Any reported media write or removal fails. For repeat runs on the
same fixture, add `--max-bytes N` using a measured catalog payload ceiling.
Check the report timestamp first. A no-op can leave an earlier report in place.
Counts describe the planned file delta, including work resumed after interruption.
They cannot measure physical I/O, staging cost, or player compatibility.

## Preview and player activity regression tests

On an Apple Silicon Mac with one booted iOS simulator, run from the repository root.

```bash
work=$(mktemp -d)
for test in USBIncrementalSyncTests USBInboundSyncTests USBPlayerActivityTests; do
  xcrun --sdk iphonesimulator swiftc -target arm64-apple-ios17.0-simulator \
    -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
    mobile/*Mobile/Sources/{LibraryModel,LibrarySync,DeviceLibrary,LegacyDeviceLibrary,AudioAnalysis,AudioImport,WaveformData,LibraryStore,FolderImport,CollectionXML}.swift \
    "mobile/Tests/$test.swift" -o "$work/$test" || break
  xcrun simctl spawn booted "$work/$test" "$PWD/mobile/Tests/Fixtures/writer-16bit.flac" || break
done
```

These use temporary folders and injected drive identities. The incremental
suite checks read-only previews and interrupted resume after external edits.
Player activity tests simulate ratings and histories in both formats, exercise
explicit conflict resolution, and check the FAT boundary with synthetic sizes.
Real provider filesystem reporting, free space and player behavior need a
disposable external drive. Verify that cancel leaves the USB untouched and
test with metadata import both enabled and disabled.
