# Paired USB synchronization — 2026-12-17

Current policy supersedes the earlier per-sync confirmation documents. Pair & Sync
is the one-time authorization for a named, identity-checked USB, automatic inbound
updates, and replacement of its contents according to the saved music/data choices.
An earlier successful export migrates as an already authorized pairing.

- Paired reconnect imports included hardware metadata, grids, waveforms and cues
  before outbound publication. Included cue differences overwrite local cues with
  no additional review; saved exclusions still apply.
- Unchanged syncs are silent. Publication establishes a fingerprint baseline of its
  own catalog and ANLZ so generated data is not misclassified as a hardware edit.
- Outbound fingerprints ignore playlist transfer bookkeeping, and accept legacy
  fingerprints for unchanged existing drives. Track IDs/order, playlist names,
  music/data choices and musical content remain significant.
- Selected-playlist changes publish a complete replacement without another drive
  confirmation. This removes unselected playlists and unneeded USB audio. Phone
  music and playlists remain intact. File-level differential writes are pending.
- Forget USB cancels workers, waits for I/O to stop, releases app access, clears
  pairing/bookmark/baselines/choices, and leaves explicit empty defaults to block
  resurrection through legacy settings. The same volume requires approval again.
  This works for the connected drive or last remembered disconnected drive.
- Forget remains accessible during USB work. Identity is checked again before
  replacement; cancellation/disconnect and changed identity block publication.
- Full USB backups are disabled. Staging and transaction records support resuming
  the new export; they cannot restore a wiped previous library. iOS app access
  release is not a filesystem unmount. Errors remain visible.

`PairedUSBSyncTests.swift` exercises authorization, mismatched identity rejection,
All → Selected replacement, silent no-op, automatic hardware/cue import on
reconnect, no duplicate audio/playlists and forgetting without deleting music.
`USBInboundSyncTests.swift` covers unanalysed → hardware analysis, metadata/key,
cue deletion, exclusions, missing destination audio, source preservation and stale
connection rejection. Tests use disposable temporary directories and generated
signals, never mounted user media.

Physical follow-up: check one-time pairing UI, Forget during an actual USB sync,
reconnect without prompts, and the new missing-grid XDJ-AZ analysis round trip.
Existing hardware waveform compatibility tests do not verify every newer firmware
or CDJ model. Do not claim universal device-side analysis generation/persistence.
