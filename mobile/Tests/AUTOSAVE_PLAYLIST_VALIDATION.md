# Track autosave and playlist repair

TrackAutosaveTests passed: cue creation/deletion, beatgrid and metadata persist across store reload without Save; invalid partial title/BPM input retains valid data while other fields save; unrelated concurrent media/artist fields survive; disk-write failure leaves saved data intact and supports retry.

PlaylistRepairTests passed: explicit record-ID repair retains original order and maximum repeated-track counts, all track records, a complete pre-repair backup, imported identity and saved USB playlist selections. Retrying is safe; mismatched names are rejected. USB matching recognizes a uniquely named playlist with overlapping track identity despite membership changes, while ambiguous/disjoint same-name lists stay separate.

All Tracks navigation fix: require a non-nil pending playlist ID before enabling reorder mode. The All Tracks row is now an explicit full-width plain button.

Autosave coalesces edits for 250 ms and flushes before close, on disappearance and when scene activity changes. A visible write error prevents the close button discarding unsaved changes. No USB write is triggered. Physical metadata typing, immediate close, backgrounding, cue clearing/reopen and All Tracks taps remain interaction checks.

The approved physical repair is limited to the selected Funk and Sound Check record pairs; originals are retained under the app's Transfer Backups. Audio files and USB contents are untouched.

Physical deployment verified: installed/launched on CJiPhone. The approved repair reduced 35 playlists to 33, with one Funk (11 entries) and one Sound Check (23 entries). All 1,546 track IDs are retained. Each original playlist's track occurrence counts are preserved in its combined result. A 2.8 MB pre-repair library backup was verified under Transfer Backups. Signed device/simulator builds and both regression executables passed.
