# Saved outbound sync and USB capacity regression

Problem: replacement moved old files into a same-volume hidden archive, so it retained their space while attempting a full new export. A 2.76 GB candidate could not fit with only 2.2 GB free even after replacement confirmation. Reconnect only offered inbound sync, and Write could reuse a stale candidate.

Changes:

- Per-volume saved profile triggers outbound change checking after inbound review. Preparing is automatic; named-drive confirmation precedes USB writes.
- Source/profile fingerprint on staged manifest and local published baseline detect edits, reuse a current candidate and reject stale replacement.
- Verified phone recovery inventory/copies replace on-USB archive retention, reclaiming space only after backup validation. Stable volume identity survives provider-path changes. Incomplete copy and deletion can resume.
- Recovery UI restores to an empty matching USB with a resumable marker. No unconfirmed drive write is performed by the reconnect check.

Regressions:

- USBRecoveryMigrationTests: canceled copy retains originals; corrupt phone copy blocks deletion; resume completes, reclaims space and survives provider-path changes; partial deletion recovery; checksum restoration and wrong-drive/existing-content protection.
- USBOutboundSyncTests: saved-drive proposal, no automatic destructive write, current stage reuse, stale cue edit rejection/rebuild, successful-state suppression and new-change proposal.
- USBReplacementStoreTests: wrong identity leaves source intact; confirmed new catalog independently reads; old legacy catalog is retained on phone; no recovery archive remains on USB.
- USBInboundSyncTests: check/consent, cue deletion, conversion/audio/playlist deduplication and stale offer protection remain intact.

Physical validation still needed: repeat the near-full 5859028099 replacement, inspect free space/verified phone recovery and test the resulting export on XDJ-AZ; interrupt backup/publishing and restore using disposable media. Development verification does not write a physical USB. Phone space requirements, unknown hidden/system storage, Bluetooth/app suspension and large-drive performance remain limitations.

Verification: signed device and simulator builds passed; all four listed simulator regressions passed. The live saved profile was read without modification and references a playlist ID absent from the current library. Missing selections now surface a configuration error and a Review sync selection route, rather than selecting zero tracks or writing the previous candidate. No playlist choice was guessed or silently changed. The replacement workflow requires the user's named-drive action in the updated app; no physical USB contents were changed by development tools.

The user subsequently explicitly requested clearing disposable 5859028099 instead of selecting an export. A one-shot request is restricted to its verified volume UUID and name, archives/verifies existing DJ data on the phone, clears the USB's visible DJ contents and owned recovery archives, resets only that drive's stale selection, and emits a local completion receipt. The phone library stays intact. USBClearRequestTests passes wrong-drive rejection, verified recovery, empty destination, unchanged library and one-shot receipt assertions. System filesystem metadata is retained; this is not a filesystem format.

Physical clear is queued on the phone but not claimed complete: the app has not yet reopened the saved removable-drive grant, and no completion receipt exists. The user was asked to connect/select 5859028099 in Sync Manager. The queued request is restricted to its exact name and volume ID. Manual Open USB now checks the authorized clear request before catalog parsing, allowing an unusable catalog to be cleared safely; remembered reconnect compares stable volume identity rather than provider path.

On reconnect the backup-first physical clear reported insufficient phone space (2.08 GB required). The user explicitly repeated the request to erase the disposable USB. A separately authorized discardWithoutBackup request is restricted to the exact name 5859028099 plus verified volume UUID; it removes the drive's contents and old recovery archives without another phone backup. OS-managed indexing/temp folders are retained. The extended clear regression passes and verifies that a symlink's external target and phone library survive, and no new backup is made. Normal replacement continues to require verified recovery; the unbacked path is restricted maintenance for this explicitly disposable drive.

Physical clear completed and was verified by the phone receipt: 5859028099, cleared=true, discardedWithoutBackup=true, zero visible root items, 8,028,160,000 bytes available. The operation is idle and retains the phone library at 1,545 tracks and 33 playlists. No new library was exported. The explicit unbacked clear was used only after the backup-first attempt reported insufficient phone capacity and the user repeated the erase request.
