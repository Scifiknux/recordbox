# Track autosave and playlist repair

> In file paths, `*` matches the existing name prefix. Verify the full path before using a match.

TrackAutosaveTests passed: cue creation/deletion, beatgrid and metadata persist across store reload without Save; invalid partial title/BPM input retains valid data while other fields save; unrelated concurrent media/artist fields survive; disk-write failure leaves saved data intact and supports retry.

PlaylistRepairTests passed: explicit record-ID repair retains original order and maximum repeated-track counts, all track records, a complete pre-repair backup, imported identity and saved USB playlist selections. Retrying is safe; mismatched names are rejected. USB matching recognizes a uniquely named playlist with overlapping track identity despite membership changes, while ambiguous/disjoint same-name lists stay separate.

All Tracks navigation fix: require a non-nil pending playlist ID before enabling reorder mode. The All Tracks row is now an explicit full-width plain button.

Autosave coalesces edits for 250 ms and flushes before close, on disappearance and when scene activity changes. A visible write error prevents the close button discarding unsaved changes. No USB write is triggered. Physical metadata typing, immediate close, backgrounding, cue clearing/reopen and All Tracks taps remain interaction checks.

The approved physical repair is limited to the selected Funk and Sound Check record pairs; originals are retained under the app's Transfer Backups. Audio files and USB contents are untouched.

Physical deployment verified: installed/launched on CJiPhone. The approved repair reduced 35 playlists to 33, with one Funk (11 entries) and one Sound Check (23 entries). All 1,546 track IDs are retained. Each original playlist's track occurrence counts are preserved in its combined result. A 2.8 MB pre-repair library backup was verified under Transfer Backups. Signed device/simulator builds and both regression executables passed.


## Consecutive playlist deletion crash (2026-12-18)

The physical `*Mobile-2026-12-18-115914.ips` report is a main-thread
SIGABRT from UIKit's `UICollectionView` invalid-number-of-items assertion during
SwiftUI List batch updates. It is not a memory-pressure termination or USB error.
Read-only inspection of the persisted library confirmed both deleted playlists
(Test and the writer test) were removed, with all 1,548 track IDs retained.

The browser separates All Tracks from dynamic playlists into explicit sections.
Its collection host is keyed by ordered playlist IDs, discarding pending swipe
row transactions when membership changes. Count, analysis and rename changes
retain the host. Deletion clears its alert target and leaves a deleted playlist
before publishing the changed collection. Native swipe and context-menu deletion
remain available. A membership change can reset the browser's scroll position.

StorageAndAudioIdentityTests covers consecutive deletion of two identically named
playlists, verifying persisted removal after each and preserving all shared audio
and track records. This data regression passes; it does not simulate UIKit swipe
animations. Physical repeated swipe/context-menu deletion still requires checking
on the installed build. The Xcode runtime interaction tool requested a
`device-interaction` skill that was unavailable in this environment, so no
automated touch-verification result is claimed.

Signed iPhone build passed and the update installed/launched on CJiPhone.
The app reported idle without an error after launch; full USB publication is
still a separate outstanding physical validation.
Simulator build also passed for arm64 and x86_64.
