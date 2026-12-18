# USB inbound confirmation regression

2026-12-17: signed iPhone and simulator builds passed. Installed on CJiPhone with CJ Pollock Personal Team. No USB hardware write was performed as part of this UI/sync change.

Simulator executable regressions passed:

- USBInboundSyncTests: check-only connect; one approval for cue replacement/deletion; original converted audio retained without duplication; roundtrip playlist origin matching; unchanged revision suppression; excluded key retained; stale connection rejected; manual disconnect suppresses immediate reconnect.
- ConversionSyncTests: verified conversion origin matching, legacy explicit hardware reconciliation, cue consent, source-byte preservation and rejection of altered conversion payload.
- TransferStoreTests: isolated copy/retry, persistent field selections, partial failure, selective cue replacement, audio-off and new-track import, untouched USB database.

Visual check: large home controls (USB Sync Manager, Library, Import Music), separate Practice placeholder. Library starts with All Tracks and then playlists. Removed prep snapshot and prep-copy actions from sync screens.

Physical validation outstanding:

1. Grant root access once, return from background and reconnect the same USB. Confirm its name and update prompt appear without reselecting it. iOS can invalidate provider bookmarks; initial/revoked grants still need Files.
2. Make an XDJ cue edit; confirm Check → Sync updates one existing phone song and imports no duplicate audio. Unchanged reconnect should have no prompt.
3. Choose exclusions; verify unchecked data remains local and reconnect uses the saved inclusion choices.
4. Disconnect during a large check/copy/export. Confirm work stops, app drive access clears and staged/transaction recovery survives. iOS exposes no public system eject API; wait for drive activity before unplugging.
5. Reinsert a manually disconnected drive, including through a hub. Verify recognition; unknown drives must still require explicit selection.

Checks read and hash audio and can take time for large volumes. Native USB recognition, physical hot unplug and cancellation during real Files-provider I/O require hardware testing. Unsupported formats/fields and ambiguous duplicate audio matches remain limitations. No outbound sync or replacement is automatic.
