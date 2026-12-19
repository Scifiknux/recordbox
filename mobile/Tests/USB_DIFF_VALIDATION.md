# Compare-before-sync validation

The old startup route read/hash-matched all USB audio and then reopened the same
connection for another full scan before deciding whether to publish. It already
had an unchanged-write shortcut, but the expensive checking looked like repeated
sync. A persisted per-volume receipt now avoids deep matching when the USB has
not changed, and a fresh same-connection revision avoids the duplicate reopen.

`USBChangeSnapshot` records regular-file paths, sizes, modification dates and
small/control-file hashes. Catalog/PDB/WAL and ANLZ DAT/EXT bytes are hashed even
when their size/date do not change. Large audio/waveform payloads use their file
stamps during the quick check. Ephemeral SQLite SHM and hidden system files are
ignored. Symlinks, enumeration errors, unavailable metadata and excessive entry
counts fail the fast path; they never authorize skipping an uncertain deep check.
Interrupted writer markers cannot produce a clean snapshot and retain the
existing resume-before-inbound handling.

The receipt is local to the volume's USB Preferences folder and binds its snapshot
to the exact reviewed inbound-baseline bytes. It is written only after a clean
comparison, accepted inbound updates, or successful publication. Forgetting the
volume removes it. A missing/stale receipt causes one complete initial comparison.
Explicit Check for updates bypasses the receipt. Export selection/content
fingerprints and published-payload presence checks remain required before a no-op;
changing local library data or selections still triggers the existing export path.

Tests:

- PairedUSBSyncTests: no deep scan or catalog write for an unchanged sync; a new
  LibraryStore instance reloads the receipt and performs zero deep scans; explicit
  checking performs one; hardware cue/grid changes invalidate the receipt and
  import; existing selection removal, interrupted resume, pairing and forgetting
  regressions remain covered.
- USBChangeSnapshotTests: stable repeated capture, no audio payload hash, equal-
  size/date-preserved DAT edits detected by content, changed audio stamps, added
  files, aliases/remount path independence, SHM exclusion and transaction rejection.
  Fixture dates are fixed to representable whole seconds so restoration tests do
  not depend on APFS/NSDate sub-microsecond rounding.

Limitations: the quick path is a filesystem diff, not a full bit-rot/integrity scan.
An external tool that changes audio or large waveform bytes while preserving size
and modification time requires explicit deep checking. Unknown providers fall
back to full checking. A no-op never rebuilds or mutates the USB, but actual
the original full-replacement limit is superseded by catalog-only playlist
updates and file-level publication; see USB_INCREMENTAL_VALIDATION.md. USB reads are necessary to establish that
there are no differences. No network or desktop component is involved.

Analysis boundary: HardwareAlignmentTests verifies that manual/app-only BPM, key
and grid never enter the USB preparation model, while an independent confirmed
snapshot survives serialization and exports instead. PairedUSBSyncTests reads the
serialized OneLibrary catalog to verify unknown analysis is omitted and confirmed
BPM/key export without inventing a beat phase. USB-provided declarations update
the snapshot; an old receipt lacking the analysis-policy version requires a new
comparison. Opening the track editor no longer refits/persists a grid or rewrites
memory cues. Loading original cues establishes an editor baseline without a save.

Device builds pass. The earlier physical baseline scan completed, but local
preparation changes caused a new candidate build; that attempt was stopped before
USB publication. Physical unchanged reconnect and analysis round-trip validation
with this final policy remain outstanding. Automated fixture tests cover no-op
reconnects and hardware changes; these are not a claim of physical hardware
certification of every newly introduced no-grid combination.
