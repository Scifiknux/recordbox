# Simplified Library → USB

The page now contains Music and Data, with All/Selected choices and selection badges. Selected Playlists switches mode and opens a full-screen check list; Selected Data does the same for optional data. System Back returns to Library → USB. Choices persist immediately; switching to All retains custom selections for later use. Playback-required metadata/BPM, grids and waveforms remain included and are clearly shown as required, while optional excluded fields are omitted from the replaced library.

Top-right Sync prepares/reuses a current export and routes to direct writing on an empty USB, resume for a matching owned transaction, or named-drive replacement confirmation. USB identity is pinned before preparation and rechecked at destination inspection and publication. Automatic proposals reuse this exact page/operation. Manual connection suppresses duplicate outbound proposals and binds the user's choices to the connected drive. Inbound changes are reviewed before outbound replacement.

The Experimental XDJ-AZ banner, build/write split, Storage and general recovery menus are removed from this page. Progress and actual errors appear only when needed. The existing native writer, validation and transaction journal remain; UI wording does not certify untested hardware or add legacy PDB support.

SimpleUSBSyncTests covers All/Selected music and data, retained choices, older JSON migration, generic inbound field-mask preservation, mandatory playback data, effective-data fingerprints/current-candidate reuse, wrong-drive rejection and empty/resume/replace routing without mutating the destination. Generated FLAC fixture and isolated temporary directories only.

Physical checks: tap Selected Playlists/Data, change several entries, Back and verify badges; switch All/Selected and reopen to verify persistence; Sync a disposable empty USB from the top-right; retry a marked interrupted copy; verify occupied-drive confirmation and progress; reconnect with saved choices and validate the automatic proposal. Check final playback on XDJ-AZ. No full USB backup is created.

Verification: signed device build passed. SimpleUSBSyncTests passed selection persistence, legacy decoding, generic inbound masks, playback-required export fields, effective All Data candidate reuse, wrong-drive rejection and non-mutating write/resume/replace classification. Only isolated temporary fixtures were used; no physical USB was modified by these tests. Simulator compilation and physical selection/back-button interaction remain separate checks.

Final verification: simulator build also passed, and the updated signed app was installed on CJiPhone. No separate Build, Write to USB, Experimental XDJ-AZ export or Storage section remains on the outbound page. Native touch/back-navigation and final XDJ-AZ playback remain hands-on checks.
