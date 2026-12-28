# Mobile legacy Device Library export

> In file paths, `*` matches the existing name prefix. Verify the full path before using a match.

Current implementation on `mobile/ios-foundation`: native Swift DeviceSQL serialization,
ported from desktop `app/src/export/pdb.rs` (`write_database`, string/row encoding) and
`app/src/export/usb.rs` (`try_build_export_pdb`, track and playlist tables).
No desktop, Java, Rust, or network dependency is added to the mobile runtime.

Every new full candidate contains `PIONEER/rekordbox/export.pdb` alongside the existing
encrypted `exportLibrary.db`. Both use the exact same audio, artwork and DAT/EXT/2EX
paths. The legacy writer does not decode, transcode, copy audio or create analysis.
Existing OneLibrary codec conversion policy remains in the common exporter.

Track IDs derive from model UUIDs; playlist IDs derive from playlist UUIDs; folder IDs
from full folder paths. Lookup IDs derive from names (albums include artist identity).
These are a distinct namespace from OneLibrary numeric IDs. Collisions abort staging
rather than renumbering identities. Reordering tracks or changing export selection does
not renumber retained legacy tracks. Deleting and recreating a model UUID is a new identity.

The mobile model represents hierarchy as names separated by ` / ` (also its USB import
convention). The writer reconstructs folder nodes with ordered children. It preserves
empty playlists, repeated memberships and tracks shared across playlists. The current
model cannot represent a truly empty folder independently of a playlist, or distinguish
a literal ` / ` inside a name from a hierarchy separator. Folder renames change path
identities. These are model limitations, not an inferred OneLibrary/PDB ID mapping.

Manifest version 6 requires both catalogues. It records actual per-track grid, waveform
and phrase coverage and includes missing counts in the preparation summary. A PDB does
not create a beat grid, waveform, chorus or phrase analysis. Existing generated waveforms
remain approximate and existing source/edited-grid analysis rules still apply.

## Publication and interruption

Both full and playlist-only candidates validate the catalogues against one another by
audio path, metadata and ordered memberships, and verify audio and DAT/EXT/2EX references
and DAT PPTH paths. Full candidates also validate every manifest checksum. Sparse updates
validate against retained assets and the source database fingerprint. Both catalogues
are updated for a playlist edit; no audio or ANLZ is rewritten by that operation.

Incremental and confirmed replacement publication now stage changed files and verified
rollback copies on the target before replacing anything. Only conflicting catalogue
control files can be overwritten on an unpaired replacement; colliding unrelated asset
paths stop publication. Replacement no longer clears the drive. Old unowned audio,
analysis and unrelated files remain. Owned obsolete files are pruned only after the new
catalogues validate. Old WAL/SHM files are backed up and retired before catalogue activation.
Caught failures before commit restore changed files, including cancellation after the
legacy catalogue swap. The prepared candidate and journal support retry. If disconnected,
rollback can only finish after reconnection; keep the journal and hidden transaction folder.
A replacement requires space for staging plus rollback files; it cannot free the old drive
first to make room.

FAT/Files providers do not offer an atomic swap of two catalogue files. A hard kill between
renames can expose different old/new catalogue revisions until the journal is resumed.
Both revisions remain parseable and old assets are retained until commit; this is recovery
on reconnect, not a claim of power-loss atomicity across two files. Physical power removal,
provider flush behaviour and real player compatibility remain hardware validation gates.
Older version-5 candidates/transactions remain readable for recovery; prepare a fresh
version-6 candidate to obtain both formats. Old erase-phase replacement journals are not
silently replayed through the destructive clearing code.

## Reproducible local checks

Run from the repository root. Use a fresh temporary directory, never `/Volumes`.

```sh
swiftc -module-cache-path /tmp/rb-mobile-test-cache \
  mobile/*Mobile/Sources/LibraryModel.swift \
  mobile/*Mobile/Sources/LibrarySync.swift \
  mobile/*Mobile/Sources/DeviceLibrary.swift \
  mobile/*Mobile/Sources/LegacyDeviceLibrary.swift \
  mobile/*Mobile/Sources/AudioAnalysis.swift \
  mobile/*Mobile/Sources/AudioImport.swift \
  mobile/*Mobile/Sources/WaveformData.swift \
  mobile/Tests/LegacyExportTests.swift -o /tmp/rb-legacy-export-tests
/tmp/rb-legacy-export-tests /tmp/rb-legacy-fixtures-NEW
```

Build OneManBand's telemetry jar with its pinned dependencies, or compile its unmodified
`Json.java`, `ExportIndex.java` and `ExportPlaylists.java` against Crate Digger 0.2.1,
Kaitai runtime 0.10 and SLF4J 1.7.36. Then run:

```sh
python3 mobile/Tests/Tools/validate_legacy_export.py /tmp/rb-legacy-fixtures-NEW \
  --classpath /path/to/dj-telemetry.jar
```

The independent script invokes both Java tools, checks 60 track rows across initial,
metadata/reordered and sparse playlist exports, Unicode, stable IDs, sibling/folder order,
shared/repeated/empty memberships, every audio/analysis reference and unchanged shared
asset bytes. It does not use PrepDecks's PDB parser.

Verified locally on 2026-12-19:

- New LegacyExportTests: 20 synthetic FLAC entries, multiple pages; Unicode metadata;
  nested/sibling order; empty/shared/repeated playlists; distinct/stable IDs under reordered
  metadata update; missing staged analysis rejection; cancellation after legacy swap and
  restoration of all old file hashes; successful retry; real process termination between
  catalogue swaps and journal recovery; sparse dual-catalogue updates;
  unchanged audio/ANLZ bytes and timestamps; unrelated-file preservation.
- OneManBand ExportIndex + ExportPlaylists using Crate Digger 0.2.1: independent checks passed.
- WriterTests, UnanalysedExportTests, GridExportValidationTests, CueExportTests,
  CodecExportTests, ManualAnalysisExportTests, ExportStorageTests and DeviceLibraryTests passed.
- USBIncrementalSyncTests and USBReplacementStoreTests passed in an isolated iOS simulator
  with injected temporary storage. No user app data was used.
- iOS simulator application build passed. Existing AudioImport deprecation warnings remain.

## Physical spare-USB / OneManBand gate (not completed)

No physical USB was written. The Mac had no external physical disks or mounted USB volumes
when inspected. NEVERMORE remains the protected performance control. OneManBand was
reachable and its read-only discovery reported a CDJ-3000X source at `/C/`; this does not
provide write access for publishing the generated candidate. Reading its existing catalogue
is not validation of the generated PDB.

When a spare is attached to the Mac, verify its volume identity and ensure it is not NEVERMORE
(UUID `CAF87156-8912-3A68-B52F-1A3CD10E100B`). Publish a small reviewed version-6 candidate
using the mobile exporter, eject cleanly, and move only that spare to the player.

1. In OneManBand, Browse CDJ USB and verify this candidate's distinctive titles, folder
   hierarchy and membership/order. Record database fingerprint, player/firmware and source.
2. With automatic downloading off and a new snapshot with zero cached audio, download one
   selected track by path. Confirm exactly one new audio file, matching full SHA-256 and
   associated selected analysis only; record file counts and failed transfers.
3. Download one selected playlist. Confirm only its unique tracks were added/reused,
   matching order/duplicates in the catalogue, and no unselected audio was fetched.
4. Test incremental metadata, reordered/removed memberships and unplug/reconnect on the
   spare. Retain journals until recovered; verify old or resumed catalogues and all references.

PDB generation does not fix OneManBand's separate live CDJ metadata-connection problem.

## FLAC seek and interrupted cleanup checks

The Swift fixture runner also writes two standalone PVB2 sections. It verifies
that the generated 16-bit EXT ends with the same section, rejects inconsistent
FLAC frame counts, and exercises a post-commit media edit and successful retry.
Run the following from the repository root with the fixture output path used above.
The independent check requires ffprobe only on the development Mac.

```sh
python3 mobile/Tests/Tools/check_flac_seek.py /tmp/rb-legacy-fixtures-NEW
```

The check compares every entry with packet timestamps, lengths and offsets
relative to the first packet. A PVB2 index contains a 32-byte header and 400
big-endian records of 20 bytes each, totalling 8,032 bytes. Each record stores
a 64-bit packet timestamp, a 64-bit relative byte offset and a 32-bit duration.
For slot `i`, select the last packet starting at or before
`i × floor(total samples / 400)`.
The Swift implementation queries Core Audio. It preserves existing PVB2 tags
and omits a new one if exact translation is unavailable. The seek probes do
not verify every frame's CRC or establish player load time.

## Catalog performance

Run `mobile/Tests/Tools/run_catalog_scale.sh` on macOS. It reports the median of
five optimized comparisons per size. Track paths are matched across different
UUIDs in reversed order. Each playlist contains 101 entries with a repeat,
and names recur. Fixture generation, parsing, file I/O and hashing are outside
the timer. Set `RB_CATALOG_25K_MS` to enforce a machine-specific ceiling in
milliseconds for the largest case. Do not extrapolate these times to USB sync.

For player validation, compare 16-bit and 24-bit FLAC files on a test drive,
jump between early and late hot cues, and check for dropouts and seek delays.
Compare short transients in the detailed waveform with the audio and verify
the suggested first beat on accented and syncopated tracks before accepting.
Record player model, firmware, format, and whether the player rewrote the EXT.
