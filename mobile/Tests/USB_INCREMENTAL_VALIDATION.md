# Incremental USB publication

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
- `.recordbox-incremental.json` is persisted/synchronized before replacements and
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
CJiPhone; physical catalog-only publication is pending an unlocked device.
