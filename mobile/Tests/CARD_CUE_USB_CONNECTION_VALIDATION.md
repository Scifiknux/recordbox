# Track cards, single Cue, and USB connections

2026-12-18 changes:

- One regular Cue in the editor, separate from hotcues A–H. Set replaces regular
  memory cues; clear removes regular cues and leaves hotcues intact. Existing
  memory-cue lists consolidate on editor open to Main Cue or earliest valid cue.
  USB parsing still retains complete source data until edited in the library.
- Empty Cue records the current position; saved Cue pauses/seeks; hold clears.
  Cue edits autosave, with no flag/trash row. Closing through a downward gesture
  flushes edits through the same save path as the close button.
- Whole collapsed preview accepts upward drags. Expanded header follows downward
  pulls, and native waveforms accept downward swipes. Direction/threshold tests
  reject horizontal scrubs and short vertical movements; normal momentum/zoom
  remains in the native waveform implementation. Export/Practice hides in lists.
- Unpaired USB connection no longer presents a mandatory Pair/Cancel dialog.
  Pairing is an explicit Sync Manager action with destructive-sync confirmation.
  Copy-only import uses existing audio-identity matching, skips existing tracks,
  imports no playlists, saves no sync profile, and never invokes outbound sync.
- Forget USB lists persisted paired records and prior authorized export records,
  accepts multiple selected volume IDs, confirms names before removal, and only
  disconnects when the active drive was selected. Unselected drive preferences,
  all library music, and USB contents are kept. Legacy nameless records use a short
  identifier; opening a drive caches its name for future disconnected display.
- iPhone Storage is hidden in normal Sync Manager; cleanup policy is unchanged.

StorageAndAudioIdentityTests covers Cue replacement/clear/hotcue preservation,
normalization, invalid times, upward/downward/flick/short/horizontal card gestures,
and unpaired copy import. Copy tests compare every USB file before/after, verify
no pairing or sync profile is created, and preserve pre-existing title/cue edits
on a repeated copy. PairedUSBSyncTests covers selecting two disconnected drives
with the same name while retaining the connected drive, ignoring unknown IDs,
then forgetting the active drive and resetting trust without deleting music.

Physical drag/long-press feel and confirmation presentation still require manual
verification. Data/gesture threshold tests do not claim automated touch coverage.

The transport's folder.badge.plus button sits immediately right of play/pause,
uses the existing playlist picker for existing/new destinations, and stays usable
for a library track whose audio is unavailable. Transport play/start buttons keep
their own audio availability guards. The picker prevents repeat membership.

Validation: StorageAndAudioIdentityTests and PairedUSBSyncTests passed, including
all new cue, direction, copy-only, and multi-drive forgetting assertions. Signed
device and simulator builds passed before the final playlist-button addition;
final builds/deployment are recorded below when completed.

Final signed iPhone and arm64/x86_64 simulator builds passed, including the
folder-plus playlist action. The final app installed on CJiPhone. Gesture feel,
long-press behavior and selection/confirmation presentation remain manual checks.

## Full-card drag correction

The collapsed preview previously received `availableHeight:142`, so its own drag
math could never grow it above the collapsed height. The preview now measures
the available list area and anchors at the bottom while growing with an upward
drag. Geometry regressions cover intermediate height, full-height clamping and
downward limits. The expanded player now fills its available space and owns a
simultaneous vertical drag across its full hit shape, including blank spacing
and the bottom controls. Horizontal movement does not translate or dismiss it.
Metadata forms retain ordinary vertical scrolling and use header dismissal.

The Sync Manager button is a separate 44-point circle to the right of the
back/mode item. iOS 26+ uses an explicit fixed toolbar separator and disables the
USB item's shared toolbar background so it cannot merge into the mode capsule.
Older iOS versions use a separate toolbar item with its own circular material.
Native tap/hold actions remain unchanged. Physical blank-space dragging, list
row taps behind the collapsed preview and toolbar appearance need manual review.

Full-card correction validation: storage/audio identity integration suite passed
with the new card-height assertions. Signed device and arm64/x86_64 simulator
builds passed. Installed on CJiPhone; launch was blocked because the phone had
locked, so updated physical gesture/toolbar verification remains outstanding.

## Sync terminology cleanup

Normal writer progress/error messages now refer to USB drives and USB sync,
removing disposable/test/experimental wording from routine preparation,
replacement and completion. Protocol marker names, manifest versions and
recognition states remain byte-compatible. Explicit development-only reset
restrictions retain their technical terminology. Signed iPhone build passed.
Installation was deferred because CJiPhone reported an active USB file write;
the running transfer was not interrupted.
