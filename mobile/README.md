# Recordbox Mobile — iPhone and iPad
An independent, standalone native SwiftUI app for DJ USB library preparation on iOS and iPadOS 17 or later. No affiliation with AlphaTheta or Pioneer DJ. It does not require the open-source Recordbox desktop project, official rekordbox software, a server, account or network connection to browse and prepare a USB library.

## Start
Open `RecordboxMobile/RecordboxMobile.xcodeproj` in Xcode, select the shared RecordboxMobile scheme and choose an iPhone/iPad simulator or your physical device. For a device, select your own development team in Signing & Capabilities. No accounts or cloud services are required.

The first launch starts empty. Import music into the main on-device library, then open **USB Sync Manager** to select a drive and playlists. No desktop is required.

## Practice

Select **Export → Practice** from the Library mode menu. In portrait, use the
bottom tabs to switch between Deck A, Mixer and Deck B. Each player shows
the master beatgrid above its waveform and a full-track scrub strip below.
When only one deck plays, its grid drives both displays. Rotate for side-by-side decks with a shared crossfader along the bottom. Wide iPads keep a browser beside the decks.

- **Find tracks.** Tap the artwork, search the library or browse a playlist,
  then tap a track to load it on that deck. Each deck remembers its own
  playlist, search text, sort order and top track. Export keeps a separate
  playlist, sort order and scroll position. Tap the back arrow to switch.
  Tap Order, Title, BPM or Key to sort, then tap again to reverse. Sorting
  leaves saved playlist order intact. Matches ranks tracks by key, BPM,
  saved pairings and available waveform energy.
- **Track colors.** Green key badges mark compatible tracks for the playing
  master's current Camelot key. Green track text marks tracks already heard
  in this set. Start a new set in Set rehearsal to clear those marks.
- **Mix.** Drag the crossfader toward A or B. Double-tap to center it.
  The lit Master sets the BPM. The only playing deck becomes master automatically.
  Tap Master to lock a deck, then tap its lock again to resume automatic switching.
  Tap Beat Sync on the other deck to follow the master. Loading another track
  keeps the playing tempo. Moving the follower’s tempo fader breaks sync.
  Tempo Reset restores the original
  speed. Master Tempo locks pitch. Master Tempo, Quantize and Beat Sync
  stay selected across track loads. Sync needs two usable grids.
- **Effects.** Portrait Mixer has Echo, compressor and filter controls for
  each deck. Drag the filter dial left or down for low-pass and right or up
  for high-pass. Tap the dial to return to neutral. In landscape, Echo sits on each player.
- **Echo out.** Enable Echo and pause playback. The last half beat repeats
  and fades while the playhead stays still. Echo also works immediately after
  pausing while the delay still holds audio. Tap Echo again to turn it off.
- **Quantize.** Toggle snapping independently on each deck for new hot cues,
  loop starts and transition marks.
- **Loop and transpose.** Tap Beat Loop to start or exit. Hold it to choose
  the number of beats. The side arrows exit the loop and jump four beats
  back or forward without snapping to the nearest beat. Key Shift moves by semitones. The center button shows
  the current Camelot key and resets the shift when tapped. A green key
  indicates a harmonic match with the other deck when it is master.
- **Seek.** Pinch to zoom, drag the detailed waveform, or tap the overview.
  Turn the wheel clockwise to speed up or counterclockwise to slow down.
  Tapping the rim has no effect. Tap the center to play or pause. Stop turning
  to return to the slider tempo. While paused, rotate the rim to move the
  playhead in either direction. Disable Quantize for precise off-grid hot cues.
- **Cue.** Touching CUE immediately starts a preview from the stored point.
  If you were paused elsewhere, a short tap sets a new cue there on release.
  After holding, release to return and pause or press Play before releasing to keep playing.
  Both players and the portrait mixer support this. Tap empty hot pads to set
  and lit pads to play. In portrait, tap Shift then Cue to remove the main
  cue without moving the playhead. The button changes to SET. Scrub while
  paused and tap SET to place a main cue at the exact displayed time, even
  with Quantize enabled. Shift and a hot pad clears only that slot. Save cue
  changes from Practice settings to use them in Export.
- **Export cue editing.** Pause and tap Cue to set or replace the cue at the
  playhead. During playback, Cue returns to the saved position. Hold the button
  to clear it. The elapsed time shows milliseconds.
- **Rehearse.** Mark OUT on A and IN on B. Open Transitions to choose a lead,
  repeat, enable optional automatic crossfade, save notes, or run a blind
  beatmatching drill. The marks meet on the shared playback clock. The drill
  reports mean absolute beat offset and tempo difference.
- **Perform.** Set rehearsal queues an existing playlist. Load the suggested
  next track onto an idle deck and save the performed order as a new playlist.
  Record captures stereo master audio into local floating-point CAF files.
  Use Share in Set rehearsal to keep a copy elsewhere.
- **Monitor.** The default output is stereo master. Practice settings also
  offer a DJ splitter or four-channel USB output. Enable the deck monitor switches
  for pre-fader cueing. Settings lists the fixed MIDI channel, note and CC
  mappings. Playback stops on backgrounding or audio interruption.

Deck edits are temporary. Only explicit cue or playlist saves change the
library. Transition notes and recordings live separately on the device.
Unsaved deck state and the current set order end when leaving Practice.
Large seeks can briefly wait for decoding. The pitch-preserving algorithm
uses overlapping grains and can color transients, especially at extreme rates.
See [practice tests and hardware checks](Tests/PRACTICE_VALIDATION.md).

### Reviewing USB sync and player activity

Open **USB Sync Manager → Library → USB → Preview** on a paired drive.
Recordbox checks incoming edits and prepares the export on the phone. Review
track and playlist changes, individual files to write or remove, and estimated
space including rollback copies. Cancel leaves the USB alone. Phone-side
imports and saved choices remain. Confirming repeats the comparison. Ordinary
paired reconnections still sync automatically.

**Review recovery** appears when the connected drive has an interrupted
transaction. Automatic publication pauses. Open the review and tap **Review
recovery** to check the original candidate, outstanding work and risks.
**Resume** continues publication. Changed files or missing mandatory
recovery data stop the operation. Unknown filesystem types and unavailable
capacity are shown explicitly. A recognized FAT drive rejects any staged
file of 4 GiB or larger, including audio after conversion.

**Choose ratings to keep** appears if a phone and player disagree with the
previous rating or if both catalogs disagree without a known baseline.
Select a value for each track, including zero to remove the stars, then sync.
Metadata import must be enabled to bring back player ratings. The two
catalogs are reconciled by audio path and phone matches use audio identity.

**Play history** shows sessions seen on this drive, archived on the phone.
Legacy DeviceSQL and OneLibrary entries keep their order and repeated plays.
A same-name session with the same ordered path prefix is treated as the same
set, even when the player renumbers its entries. Two distinct sets with
identical names and matching prefixes can therefore appear as one. The date
shown is when Recordbox first saw the set. History is not written back into
new player catalogs. Forgetting the drive deletes its local history archive.

### Audio analysis and USB verification

New local analyses reduce the influence of isolated clicks. Suggested grids
use a repeated four-beat accent only when at least three quarters of the bars
agree over at least four bars. Accents can fall on another beat, so review
the suggestion before accepting it. Existing saved grids remain unchanged.

Generated USB detail waveforms now measure 150 columns per second directly
from decoded audio. Imported hardware waveforms remain preferred. FLAC export
checks midpoint and tail decoding and adds a PVB2 seek index when Core Audio
can supply exact offsets. After a disconnect following catalog commit, sync
checks all published files before removing obsolete media. See the
[fixture checks and catalog benchmark](Tests/LEGACY_EXPORT_VALIDATION.md#flac-seek-and-interrupted-cleanup-checks).

### Incremental paired-USB sync (2026-12-18)

Unchanged drives do no export work. The automatic continuation of an initial USB
comparison reuses that same comparison; manual Sync still checks for newer drive
changes. A phone-side `last-export-tracks.json` records the last published track
inputs and catalog identity. Playlist creation, rename, ordering and membership
changes with an unchanged selected music set prepare only a new catalog, retaining
content IDs, audio, artwork, cue/grid and waveform files. Equivalent playlist
content with new internal IDs is a no-op.

Other content/selection changes prepare a checked candidate but publish only file
differences. Paired app-owned libraries are not cleared first: changed files replace
atomically, the catalog publishes last, and obsolete app-owned files are removed
after catalog commit. A durable `.recordbox-incremental.json` binds restart/resume
to its candidate and records expected previous bytes. Unexpected edits during an
interrupted update stop rather than being overwritten. New/unrecognized libraries
still use the confirmed replacement route. No full-drive backup is created.

Unchanged-media shortcuts use prior publication verification and file stamps;
unknown/stale proof falls back to hashing. Playlist-only publication refreshes only
its changed comparison entries, instead of rescanning all assets afterward. The
phone-side `last-usb-diff.json` reports written/reused/removed files and bytes.
Arbitrary track changes can still require full candidate preparation on the phone;
file-level publication and catalog-only playlist preparation eliminate full audio
copies for routine edits. A missing older track-state record is established from
an already current drive without rewriting it. An older dirty drive can need one
full candidate comparison to establish that checkpoint; unchanged audio is reused. See [coverage and limits](Tests/USB_INCREMENTAL_VALIDATION.md).

### Adding tracks to playlists (2026-12-18)

Empty playlists offer **Choose from Library** and **Add new**. Choose from Library
opens All Tracks as a full-screen selection list with search, Select All and a
selected count. **Done** adds the selected tracks in library order and returns to
the playlist; Cancel leaves membership unchanged. Already-added tracks stay
visible and marked, and cannot be added twice. Add new imports files or folders
into the current playlist as well as the library, reusing existing audio matches.
Folder imports retain the existing folder-playlist options.

The signed device build and StorageAndAudioIdentityTests pass, including repeated
file imports into a target playlist, new audio membership, and folder-import
deduplication. Native picker interactions still need a manual check on device.

### Interrupted USB replacement recovery (2026-12-18)

Replacement now writes and synchronizes `.recordbox-replacement.json` before the
first deletion. The marker records clearing/publication phases and the exact
candidate; reconnect resumes that candidate before inspecting the incomplete USB
catalog. It survives clearing and is removed only after publication validation.
A different candidate cannot take over the marked replacement. This retains no
extra full USB backup and cannot restore the previous library after a wipe.

For paired app-exported drives with missing audio, reconnect can restore absent
files from retained library/candidate bytes only when the export manifest checksum
matches exactly. All missing sources are verified before any repair copy starts.
Existing audio, USB catalogs, cues and ANLZ files are not overwritten by repair.
Unpaired drives and external exports without this app's manifest are not repaired
automatically. Unverifiable missing audio blocks automatic sync rather than
inventing a match. Detailed read failures stay in a small phone-side diagnostic
JSON file. See [regression coverage](Tests/USB_INTERRUPTED_CLEAR_VALIDATION.md).

### USB provider path correction (2026-12-18)

Folder scans retain paths from directory names during traversal instead of slicing
provider URL strings. Files coordination can substitute `/private/var` aliases or
an entirely different provider root; those aliases must never become catalog
paths or extra loose tracks. Both automatic inbound detection and the manual USB
audio scan now consume the traversal-relative path. Regression fixtures remap a
selected folder to a different provider directory and preserve every nested path.
The reported missing-file session retained all 1,548 local audio files and created
no loose phone records. This corrects path construction; it does not claim recovery
of physically missing USB files. A fresh physical comparison remains required.

### Confirmed analysis only on USB (2026-12-18)

USB exports use a separate persisted snapshot of BPM, key and beatgrid declarations
read during USB imports. App estimates and manual analysis edits remain app-only.
Tracks without confirmed analysis export without those fields; audio, waveform and
cue export remain available. Later USB declarations replace local analysis values
and update the confirmed snapshot, respecting selected sync data exclusions.
Existing library records without this provenance conservatively export no analysis
until refreshed from USB. This identifies USB declarations, not a cryptographic
attestation of which software produced them; old third-party/app USB catalogs can
contain estimates. Hardware analysis availability depends on the player model.

### Compare before sync (2026-12-18)

Paired drives now retain a phone-side `usb-comparison.json` receipt. Reconnection
compares file paths, sizes and modification stamps, plus content hashes for
catalogs/WAL and cue/grid DAT/EXT files. An unchanged USB reuses its prior inbound
comparison, and an unchanged selected library skips export preparation and USB
writes. The second full USB/audio scan in the same connection is removed.
An existing drive needs one full comparison to establish its first receipt.

New/removed files, changed timestamps/sizes, catalog changes and cue/grid content
changes trigger normal checking. **USB → Library → Check for updates** explicitly
bypasses the receipt and performs a deep content check. Large audio and waveform
payloads rely on filesystem change stamps during the quick comparison; external
tools that preserve those stamps require the deep check. Forgetting a USB removes
its receipt. Paired app-owned libraries now publish file differences; playlist-only edits use
a catalog-only candidate. The incremental section above supersedes earlier full-
replacement descriptions.

See [diff regression results and limits](Tests/USB_DIFF_VALIDATION.md).

### USB copy memory and Export orientation (2026-12-18)

USB audio publication drains temporary Foundation objects for every streamed
chunk/file, preventing temporary memory from growing with the copied library.
Matching interrupted exports resume before USB changes are imported. Export mode
uses portrait orientation; Practice retains rotation. iPad currently requires
full-screen presentation for that orientation policy. Card drags use screen
coordinates and one persistent bottom-anchored card: its opaque viewport expands
continuously to reveal the fixed-size editor while preview/editor content blends.
Only release/cancel uses spring animation; the card never leaves a gap below it.

See [memory, orientation and drag validation](Tests/SYNC_MEMORY_ORIENTATION_DRAG_VALIDATION.md)
for reproduced results and outstanding physical checks.

### Track cards and USB connections (2026-12-18)

The Library toolbar shows Export/Practice on the Library screen and Back inside
track lists. USB Sync Manager has its own circular button beside Back/Mode.
Pull the collapsed card up to expand it; pull down across the expanded player,
including blank space, to return to the list. Metadata forms keep normal scrolling
and support dismissal from their header. Horizontal waveform
scrubbing remains separate. Cue is one non-hotcue position: tap an empty Cue to
set it, tap a saved Cue to pause/return, and hold Cue to clear. The editor displays one primary Cue and retains imported memory cues until an
explicit edit; merely opening it does not change grids or cues. Hotcues A–H are retained. Changes autosave. The separate memory flag/trash rows
are removed. A folder-with-plus button beside play/pause adds the track to an
existing or new playlist using the shared destination picker.

A new USB can connect without pairing. **USB → Library → Copy to Library** imports
all or selected tracks without changing USB contents, existing library edits,
playlists, pairing, or saved sync choices. Audio-identity validation skips tracks
already present. **Set up automatic sync** is a separate explicit confirmation;
previously paired drives retain their automatic behavior. **Forget USB…** lists
paired drives, including disconnected ones, with multi-selection and a final
confirmation. Forgetting clears only selected drives' trust/preferences and keeps
music; selecting the connected drive stops its work and disconnects app access.
Older unnamed associations show a short identifier until reconnected. Temporary
storage maintenance continues automatically; its development UI is hidden.

See [validation and interaction limitations](Tests/CARD_CUE_USB_CONNECTION_VALIDATION.md).

### Current storage and duplicate validation (2026-12-18)

Unused export candidates and unreferenced hardware waveform caches are removed
automatically. Compatible audio in the one pending/interrupted candidate shares
library storage; successful sync removes that candidate. USB files publish directly,
with the database last, without moving whole directories through Files. Phone or
provider cache capacity is never treated as confirmed USB capacity. Temporary-data
cleanup runs automatically; its development storage screen is hidden.

Metadata-only variants are matched by encoded audio payload and codec/trim data,
not filenames or tag bytes, in USB and local imports. Copy checksums remain strict.
Known converted exports retain their original identity even after tag-only changes.
Other encodings/masters are not perceptually deduplicated, and existing unverified
duplicates are preserved. The editor now places the overview above a
larger detail waveform, shares hotcue pad/marker colors, groups artwork and track
info in the header, and provides a primary Cue return/set action. Track selection
includes Select All scoped to visible results.

See [validation and limitations](Tests/STORAGE_IDENTITY_EDITOR_VALIDATION.md).

### Current USB storage policy

Automatic full-USB backups are disabled. One-time named-drive pairing authorizes replacing managed catalogues and pruning unselected app-owned assets. Unrelated USB files and the phone music library remain. Publication stages changed files and verified rollback copies on the USB before switching catalogues; the candidate and journal support recovery. See [current legacy/OneLibrary transaction behaviour](Tests/LEGACY_EXPORT_VALIDATION.md). Temporary-build maintenance is kept out of the normal sync page; legacy USB backup copies have been removed separately from music and current exports. Older backup descriptions below are historical and superseded by this policy.

### Current pairing and sync policy

New USB volumes require one **Pair & Sync** confirmation authorizing automatic
bidirectional sync and replacement of drive contents using the saved selections.
Previously exported/authorized volumes remain paired. Paired reconnections first
apply included USB changes (including cues/hotcues), then publish changed library
selections. Unselected playlists and their unneeded audio are removed on successful
outbound sync. An unchanged drive does nothing silently. There are no routine
USB-change, replacement or success dialogs for paired drives; errors remain visible.

**Sync Manager → Forget USB** stops work, releases app access, clears that volume's
pairing, bookmark, sync history and saved choices, and requires approval again next
time. It works for the connected or last remembered disconnected drive. USB files
and phone library music/edits remain intact. Empty preference defaults prevent old
draft settings from resurrecting forgotten selections. iOS does not expose a public
filesystem unmount API; releasing app access is not an operating-system eject.

Changed app-owned exports now publish file differences. The earlier full-
replacement and per-sync confirmation descriptions below are historical
and superseded by this pairing policy. `PairedUSBSyncTests.swift` covers identity-
bound authorization, silent no-op, selected-playlist removal, automatic hardware/cue
import on reconnect, and forgetting without deleting music.

## v0.3 — Direct USB preparation

1. Import files or folders into the main iPhone/iPad library. Connecting a USB never replaces that library.
2. Open **USB Sync Manager**, connect a disposable drive, and select playlists or the entire library. Choose metadata/BPM, cues, hot cues, beatgrid, waveforms, key, known play counts, and tags/notes for the saved sync plan.
3. **Copy selected playlist preparation** copies audio and selected preparation fields into the separate `Recordbox Prep` folder, retaining both originals. This is not an XDJ-compatible export. **Build experimental XDJ-AZ export** creates a standalone OneLibrary/ANLZ candidate locally, then **Write to USB** publishes it to a verified external drive root after a named-drive replacement confirmation. Unrelated USB files are retained; changed-file rollback copies and a durable journal support recovery. See [current dual-format transaction behaviour](Tests/LEGACY_EXPORT_VALIDATION.md). See [hardware test and recovery instructions](Tests/XDJ_AZ_WRITER_VALIDATION.md).
4. The manager can import selected USB tracks and playlists into the main library. It reads legacy `export.pdb` and experimentally reads encrypted OneLibrary `exportLibrary.db`, including committed WAL changes. Blank drives can be scanned for audio.
5. Tap a row to play, its thumbnail to pause/resume, and the bottom waveform to open the editor. Hold a row to select tracks. Use the playlist menu’s **Reorder tracks** action for native drag handles; ordinary vertical scrolling remains available.
6. Disconnect through the app before unplugging. Preparation snapshots omit audio and cannot be loaded as Rekordbox databases.

### Safety and compatibility

- Legacy Device Library (DeviceSQL PDB) database and DAT/EXT cue tags are read directly with an independent Swift parser. It uses bounds checks, table chain validation, deleted-row flags, nested playlist reconstruction and restricted drive-relative paths.
- The original PDB is copied to the app's local Application Support USB draft directory. Drafts are isolated by a hash of the exact database bytes and selected root path. If the database or Files provider path changes, a separate draft opens; old drafts are retained, not merged.
- Normal draft/preparation operations leave existing `PIONEER` and audio untouched. The explicit experimental exporter creates a fresh `PIONEER` and audio tree; confirmed replacement stages changed files with rollback copies and preserves unrelated USB files. Hardware compatibility remains unverified. A prep JSON snapshot is a backup, not an importable Rekordbox database. It does not include audio content.
- OneLibrary is preferred when both formats exist. Its native authenticated reader loads metadata, ordered playlists and known play counts; ANLZ readers load supported cues and PQTZ grids. Independent synthetic SQLCipher/WAL fixtures and a real 49-track export comparison pass. The experimental writer now produces both OneLibrary and legacy Device Library catalogues sharing audio/ANLZ, with cross-format validation. See [legacy export validation](Tests/LEGACY_EXPORT_VALIDATION.md) for independent parser results and remaining hardware gates.
- This app does not perform DJ mixing. Experimental OneLibrary and ANLZ export is available for disposable-media testing; production writeback remains disabled. Optional on-device BPM/key estimates and energy-based phrase candidates are available in Track Details.
- Physical iOS folder access, drive disconnects, audio codecs, and CDJ interoperability must be validated using disposable media. The app is intentionally not advertised as gig-ready.
- Independent format documentation: [Deep Symmetry database exports](https://djl-analysis.deepsymmetry.org/rekordbox-export-analysis/exports.html) and [analysis files](https://djl-analysis.deepsymmetry.org/rekordbox-export-analysis/anlz.html).

### Verification

```sh
swiftc -module-cache-path /tmp/rb-mobile-test-cache RecordboxMobile/Sources/LibraryModel.swift RecordboxMobile/Sources/LibrarySync.swift RecordboxMobile/Sources/DeviceLibrary.swift Tests/DeviceLibraryTests.swift -o /tmp/rb-device-tests
/tmp/rb-device-tests
# Optional: test a disposable sample against the actual formats
/tmp/rb-device-tests /path/to/export.pdb /path/to/ANLZ0000.DAT
```

Synthetic fixtures cover multi-page PDB, deleted rows, multi-group row indices, Unicode metadata, ordered and duplicate playlist membership, malicious paths, cue data, and malformed files. Public sample database and DAT files from [rekordcrate](https://github.com/holzhaus/rekordcrate/tree/main/data/complete_export/demo_tracks) can also be used as read-only regression fixtures (not bundled).

### Next release gate

Implement full, transactional legacy PDB and OneLibrary database serialization with matching analysis data, verify output against known real drive fixtures and actual CDJ/XDJ equipment, and only then enable direct hardware-visible edits. Keep a full restore point and detect out-of-band drive changes before any writeback.

### On-device audio analysis (experimental)

Open a track → **Audio Analysis · Estimates** → **Analyze BPM, key & phrases**. Audio must be attached or available on the selected USB. Analysis streams decoded audio locally; no server, account, network, or subscription is involved. Canceling or closing the editor cancels analysis. Completed analysis estimates are persisted separately in the local draft; edited source metadata still requires **Save**. **Use estimated BPM / key** copies available estimates into the editor; existing metadata is otherwise retained.

- Tempo (version 3): positive log-compressed multiband energy changes, multi-period autocorrelation support, a broad octave prior, and comb phase-coherence fitting across repeated attacks. Default tempo search is approximately 70–190 BPM; known source/manual tempo supplies an optional prior. A fitted phase is not verified bar one. Half/double errors and weak/syncopated percussion remain possible. See [research and real-track comparisons](Tests/BEAT_DETECTION_RESEARCH.md).
- Key: sampled Hann-window FFT pitch-class energy correlated with major/minor Krumhansl–Schmuckler profiles. Ambiguous results are withheld. Relative major/minor confusion, harmonics, tuning, modulation, stereo phase cancellation, and percussion can affect results. This is not Rekordbox's proprietary algorithm or an accuracy-equivalent replacement. Method references: [key-profile correlation](https://extras.humdrum.org/man/keycor/) and [onset autocorrelation](https://librosa.org/doc/latest/auto_tutorials/01-intro/06-rhythm.html).
- Phrase candidates: sustained energy changes, at one-second resolution with eight-second spacing. Tap a candidate to seek and review by ear. These are not semantic intro/verse/chorus/breakdown/drop labels, bar-aligned phrases, or exported ANLZ phrase tags. Constant-energy phrases may be missed and volume changes may be false positives.
- Supports decodable audio from eight seconds to two hours. Bounded PCM buffers and decimation reduce memory use; the key spectrum samples one in four blocks. Simple averaging before decimation is not a studio-grade resampler. Long tracks can take time and consume battery; progress is indeterminate.
- Results persist only in local JSON/preparation snapshots. Analysis itself does not write USB files. Explicit experimental export can serialize selected preparation into OneLibrary/ANLZ; original audio remains unchanged. Reattaching audio clears analysis estimates; external changes to the same audio path are not fingerprinted. Real-music accuracy and physical-device performance still need evaluation against a labeled corpus. Synthetic regressions do not establish real-world accuracy.

```sh
swiftc -O -module-cache-path /tmp/rb-mobile-test-cache RecordboxMobile/Sources/LibraryModel.swift RecordboxMobile/Sources/LibrarySync.swift RecordboxMobile/Sources/AudioAnalysis.swift Tests/AudioAnalysisTests.swift -o /tmp/rb-analysis-tests
/tmp/rb-analysis-tests
```

## Optional desktop import (existing v0.2 functionality)

Pull track metadata and ordered playlists from the open-source Recordbox desktop database **or** a user-exported rekordbox collection XML. You can pull repeatedly without duplicating tracks or overwriting mobile edits. The companion never modifies the selected database, XML file, or audio files.

### A. Connect over your private Wi-Fi
Requires Python 3.9+ and OpenSSL available on the desktop's PATH. Both devices must be on the same trusted LAN. On Mac, find your Wi-Fi address in System Settings → Wi-Fi → Details → TCP/IP (or try `ipconfig getifaddr en0`). From this `mobile` directory:

```sh
python3 desktop/recordbox_sync.py --serve --bind 192.168.1.42
```

Replace the example address with your actual desktop address. By default the companion reads Recordbox's own `~/Library/Application Support/Recordbox/library.db` on macOS (or `PREPDECK_DATA/library.db` if configured). Use `--db /path/to/library.db` to select a different Recordbox database. It does **not** read the official rekordbox encrypted database.

If you have official rekordbox and not the open-source desktop app, export your collection as XML to a stable file path, then run:

```sh
python3 desktop/recordbox_sync.py --xml "$HOME/Desktop/collection.xml" --serve --bind 192.168.1.42
```

1. Launch Recordbox Mobile on your iPhone/iPad and open **Desktop Sync**.
2. Copy the private `RB1.…` code printed in your desktop terminal and paste it in the pairing field. Do not share this code with others.
3. Tap **Pull from desktop** and allow local-network access if iOS asks. Check the report for additions, updates and conflicts.
4. Pull again whenever the desktop library changes (or after re-exporting XML to the same path). The code is valid for the server session, up to eight hours. Closing the sync screen clears it in the client. Stop the server with Ctrl+C when finished. A restart generates a new pairing code.

The server binds only to a specific private IPv4 interface (or loopback by default), uses a temporary TLS certificate and a random session token, and exposes a single authenticated read-only endpoint. The client requires HTTPS, TLS 1.2+, a private address/Bonjour-style .local hostname, and the certificate fingerprint from your out-of-band pairing code. Redirects are rejected. No global ATS allowance is enabled: local network exceptions support the self-signed certificate under explicit pinning. Do not port-forward this service or run it on an untrusted network.

### B. File-based sync (no network required)
Export a read-only metadata snapshot to a **new** file:

```sh
python3 desktop/recordbox_sync.py --export "$HOME/Desktop/recordbox-library.json"
# Or from the official app's exported XML:
python3 desktop/recordbox_sync.py --xml "$HOME/Desktop/collection.xml" --export "$HOME/Desktop/recordbox-library.json"
```

Transfer the JSON via Files/AirDrop and choose Desktop Sync → **Import snapshot file**. Use a different destination filename for each new export; the companion refuses to overwrite an existing file. You can also import `Tests/Fixtures/sample-sync.json` to test without a real music library.

### How repeat sync works
- A stable per-desktop-source identifier is stored separately under `~/.recordbox-mobile-sync`; `--library-id` can explicitly preserve an identity when moving a source. Use the same source path/identity for repeat pulls.
- Desktop tracks are matched by original file location and stable remote ID; existing unlinked XML-imported tracks are reused when their paths match. The source audio remains untouched.
- A three-way merge compares incoming values to the previous desktop baseline. Unchanged local fields accept desktop edits; mobile edits are preserved. Conflicts are listed in the sync report. Playlist membership/order is treated as one ordered field, and the mobile version wins conflicting changes.
- Desktop deletions do not remove local tracks or playlists; a locally deleted synced playlist is not resurrected. Changes and baseline are committed atomically to the mobile library.
- Recordbox database playlist identity uses the desktop playlist ID. For exported XML, playlist identity uses folder/name occurrence because the format lacks persistent playlist IDs; renaming an XML playlist creates a new mobile playlist and retains the old one. A track moved to a new file path likewise comes in as a new track, retaining the old one.
- Smart playlists (database rules) are not evaluated by this companion. Unavailable/streaming XML tracks without file locations are skipped and counted. Nested folders are represented as display paths. For regular playlists, duplicate track occurrences and track order are preserved on import.
- Pulls synchronize metadata only, not audio, cues, grids, smart rules, or entire SQLite databases. Use the mobile track menu to attach a locally available audio file, or export an edited playlist as XML to return its supported metadata to desktop. **This release does not push changes to a desktop database.**

## Other current features
- Track rows are compact, with embedded artwork thumbnails, aligned BPM/duration, and key badges. The three-dot row menu is removed. Tap the row to start/resume audio; tap its thumbnail to pause/resume. Tap the bottom waveform to open the editor (audio attachment/replacement is available under Meta); hold and release to enter selection mode; tap rows to select multiple tracks, then use the floating delete or + buttons to remove tracks, add them to an existing playlist, or create a playlist containing the selection; hold and drag vertically to reorder the visible portion of a playlist. Reordering requires original playlist order with no search filter. Automatic edge scrolling during a reorder is not implemented. Accessibility actions also expose add/remove and move up/down.
- Embedded cover art is loaded from the available audio file, resized to a 256-pixel thumbnail, and cached in memory (48 entries). No artwork is downloaded. Missing, unreadable, or oversized artwork uses an original record placeholder; standalone USB artwork tables are not yet parsed. Colored waveform layers now represent low/mid/high proportions inside the full sample peak envelope.
- Track Details now has **Player**, **Cues**, **Meta**, and **Tags** tabs. The Player draws an original frequency-colored, sample-derived waveform (approximate low/mid/high bands), with horizontal drag seeking, pinch zoom (2–120 seconds), a whole-track overview, bottom playback controls, and ±4-beat jumps using the edited BPM. Jumps are disabled without valid BPM; timing guides follow the saved draft grid when present, otherwise they start at zero. These are not hardware-verified beatgrids. Local comma-separated tags are searchable and persist in drafts, but are not Rekordbox My Tags.
- Swipe a track right-to-left to slide the row aside and reveal the native red trash action. Tap trash to open a popup and choose **Remove from this playlist** (when viewing a playlist) or **Remove from library**. Playlist removal retains library membership; library removal clears membership in every playlist. Audio files are retained. On USB, only the local preparation draft changes.
- Batch file imports acquire access to all selected URLs before starting sequential copies. Audio imports validate decoded frames; missing M4A/container metadata is optional. Unsupported/protected or corrupt audio still fails. Summaries include error domains/codes; `last-import-report.json` is saved locally alongside folder diagnostics for investigation. These changes pass generated WAV, AAC/M4A, and Apple Lossless M4A tests; the user’s failing M4A batch is not yet reproduced.
- HomeBase NAS diagnostics confirmed **zero raw directory entries** despite granted access. This was not containment filtering. An independent POSIX directory read now runs when both Foundation listing methods return empty and propagates real read errors. NAS-specific success remains unverified. A [similar iOS SMB failure](https://github.com/cryptomator/ios/issues/265) was reported by another app, with some users associating it with Samba’s Apple interoperability module; this does not establish that cause on HomeBase. No NAS configuration is changed. If the provider still returns no files, multi-select **Import files**, or copy the folder into **On My iPhone** using Files before importing. Network shares remain optional sources; local and USB use need no server.
- **Import music folder** offers **Include subfolders** (on by default) and either **Each music folder** or **One combined playlist**. Each-folder mode groups audio by its immediate parent, naming playlists exactly after that folder; combined mode names its playlist after the selected root. Empty folders produce no playlist. Existing same-name playlists are retained; separate source folders with identical names get separate playlists with those names. Imports create fresh copies, including on repeat imports, and use natural path order rather than embedded track numbers.
- Folder scans skip hidden files, packages, symbolic links, and non-audio files, and stop above 10,000 audio files. Audio must decode successfully to be added. Failed files are reported; successfully imported tracks and playlists remain saved. Importing a large folder takes time and disk space. Copying goes to the app sandbox or the connected USB’s `Recordbox Prep/Audio`, with draft playlists only; originals and `PIONEER` are untouched. Physical Files-provider folder import still needs validation.
- Folder reads are coordinated with Files. Common audio extensions are recognized even when the system’s type lookup is unavailable; missing regular-file metadata alone does not exclude a candidate. Empty-scan errors report file/folder counts, extensions seen, and whether subfolders were enabled. A read-only Mac scan of the user’s HomeBase music folder found 1,609 audio candidates across 34 subfolders on December 15, 2026; that is not yet verification of the iPhone Files provider.
- Music folders use a native document picker explicitly configured to open directories in place, with security-scoped access retained throughout the import. The scan requests each directory’s immediate contents rather than relying on a deep enumerator; if the URL listing is empty, it also requests a shallow name listing. Both listings remain inside the selected root, skip symlinks, and preserve folder grouping. The earlier iPhone scan returned zero entries even for the populated HomeBase folder; this provider-specific issue still needs confirmation on the phone after the picker/listing changes.
- Diagnostic correction: the original zero-file count was measured after containment checks and did not prove the provider’s listing was empty. Scans now count raw entries and each hidden/symlink/outside-root rejection. Coordinator-supplied aliases for validated source directories are accepted as alternate roots (covered by regression tests); arbitrary outside paths and symlinks remain excluded. The latest scan writes `folder-import-diagnostics.json` in the app’s local Application Support/RecordboxMobile directory, including source/provider URLs and counts. It is overwritten on the next completed scan and is never uploaded or written to the source drive. HomeBase folder import remains unverified on iPhone; individual-file imports work per user testing.
- Adaptive library and playlist navigation on iPhone and iPad.
- Search titles, artists, genre, BPM and musical key; sort and preview metadata.
- Create, rename, delete, add/remove and reorder playlist tracks; display total set duration.
- Edit track details, rating, BPM, key and mixing notes.
- Import DJ_PLAYLISTS collection XML directly into an independent local library. This manual import creates uniquely named playlist snapshots rather than using the repeat-sync merge.
- Import and copy local audio into the app sandbox, read metadata with AVFoundation and preview supported files. Attach a selected file to an imported metadata-only track through its actions menu.
- Export a single playlist as interchange XML using original desktop locations. Export warns that tracks without those locations are omitted and cue/beat-grid data is not included.
- Persist metadata atomically as JSON under Application Support. No modifications to source audio or proprietary databases.

## Important limits and next milestones
The app is a standalone Swift implementation, not linked to the upstream Rust core. No desktop, server, network, or subscription is required for USB preparation. The optional desktop import tooling remains available separately.
1. Deploy to CJiPhone and validate Files folder access, audio playback, disconnects, and draft persistence using a disposable USB copy. Follow [physical-device validation](Tests/PHYSICAL_DEVICE_VALIDATION.md).
2. Implement legacy DeviceSQL serialization for playlist creation, ordering, membership, and metadata. Keep output isolated from production databases until independently parsed and verified on CDJ/XDJ hardware.
3. Implement ANLZ cue and analysis serialization, then OneLibrary reading/writing with dual-format consistency checks.
4. Add BPM/key analysis, exported waveform data, beatgrid adjustment, bulk editing, and improved search/filtering.
5. Improve native iPhone and iPad layouts. Any future writeback needs full backups, rollback, interruption recovery, and out-of-band change detection. Draft edits remain unverified for CDJ compatibility.

## Smoke tests
On macOS from the `mobile` directory:
```sh
swiftc -module-cache-path /tmp/rb-mobile-test-cache RecordboxMobile/Sources/FolderImport.swift Tests/FolderImportTests.swift -o /tmp/rb-folder-tests
/tmp/rb-folder-tests
swiftc -module-cache-path /tmp/rb-mobile-test-cache RecordboxMobile/Sources/LibraryModel.swift RecordboxMobile/Sources/LibrarySync.swift RecordboxMobile/Sources/WaveformData.swift RecordboxMobile/Sources/AudioImport.swift Tests/PlaybackImportTests.swift -o /tmp/rb-playback-tests
/tmp/rb-playback-tests
python3 -m unittest discover -s Tests -p 'test_desktop_sync.py' -v
swiftc -module-cache-path /tmp/rb-mobile-test-cache RecordboxMobile/Sources/LibraryModel.swift RecordboxMobile/Sources/LibrarySync.swift RecordboxMobile/Sources/CollectionXML.swift Tests/CoreTests.swift -o /tmp/rb-mobile-tests
/tmp/rb-mobile-tests Tests/Fixtures/sample-sync.json
swiftc -module-cache-path /tmp/rb-mobile-test-cache RecordboxMobile/Sources/LibraryModel.swift RecordboxMobile/Sources/LibrarySync.swift RecordboxMobile/Sources/DesktopSyncClient.swift Tests/PairingTests.swift -o /tmp/rb-pairing-tests
/tmp/rb-pairing-tests
```
The Python integration test binds localhost and tests TLS and bearer authorization; environments that prohibit loopback will skip that test. The no-network authorization and certificate-generation checks can still run.

Upstream is MIT-licensed (Adam Sardo, 2026). Retain the upstream license and third-party notices for any future Rust or asset reuse. This mobile implementation uses its own native interface and the public XML interchange format.

### Waveform and selection update — December 15, 2026

- The library's current-track strip is a waveform only: tap to expand the full editor and drag to seek, without a slider or separate playback button. Embedded artwork supplies a darkened backdrop, and the current row is highlighted.
- Native Core Animation waveform tiles use independent-channel low/mid/high filtering and a peak-preserving resolution pyramid. A display link requests the screen's supported refresh rate (60–120 Hz on supported devices); playback no longer publishes list-wide position updates. Actual frame rate and audible seek latency still need physical-device measurement, including Low Power Mode and long USB tracks.
- Audio preview uses AVAudioEngine with a bounded decoded PCM cache, background decoding, coalesced seek requests, and immediate visual scrubbing feedback. Nearby jumps can reuse decoded audio; cold seeks, storage stalls and audio-route latency can still delay audible output. This is preparation preview, not a performance latency guarantee.
- Opening audio without BPM or key automatically starts a preliminary local estimate using at most 90 seconds (starting 30 seconds into tracks longer than two minutes). Estimates are stored separately, marked as estimates, and do not overwrite source metadata. Full analysis remains available in Meta. Phrase candidates are experimental energy changes, not verified musical phrase labels or a CDJ beatgrid.
- Selection is cleared after successful batch addition/removal or changing playlists. Canceling the playlist chooser retains the selection. Native swipe deletion is disabled during selection mode. Audio files and production USB databases are retained.

### Live preparation controls — December 15, 2026

- Row taps start/resume audio without opening a sheet. The active thumbnail becomes pause while playing and play while paused. Opening the editor from the bottom waveform preserves playback and position. A track without available audio opens the editor so a file can be attached. Selection mode continues to select rows instead of playing them.
- **Player → Edit beatgrid** shows compact waveform/grid controls. Use the large square pad: the first tap establishes bar one; subsequent taps add beat anchors. Seeking elsewhere starts a new correction without discarding earlier anchors. The draft interpolates beat timing between anchors and uses the nearest interval outside them. Meter changes, audio-route latency calibration and imported ANLZ beatgrids are not implemented.
- **Auto snap · ML** fits an unsupervised two-component Gaussian mixture to transient onset strengths from up to 24 seconds of decoded audio near the anchor. It searches phase within ±150 ms and tempo within ±3% of the tapped/current grid. The user's tap supplies downbeat identity; the model does not know which transient is a kick or musical bar one. Poor alignment evidence leaves the grid unchanged; Undo snap restores the preceding manual grid. Its support score is not a calibrated probability. Syncopation, percussion, ambient intros and changing tempo can defeat this simple model. No downloaded model, network, account or cloud inference is used; real-music accuracy remains unvalidated.
- Player and Cues share the native colored, scrubbable waveform and overview. Cues provides direct A–H pads plus a memory-cue button. Each records the exact current app playback-clock position, playing or paused, without quantization. Setting an occupied hot slot replaces only that slot; other memory/hot cues remain. Cue placement waits for existing USB cue loading to finish successfully.
- Save persists the grid/cues in local JSON or the USB preparation draft. Cancel discards those unsaved edits. The grid is separate from source metadata. Timing guides use its anchor mapping; beat jumps advance four mapped beats through changing intervals. Replacing audio clears the draft grid. No production USB database or ANLZ writeback is enabled.

### Persistent preparation cache, additive grids and gestures

Waveforms preload sequentially in the background on library load, import and USB open. Completed envelopes are atomically cached in the app's Caches directory (version 4, SHA-256 integrity check, 256 MB disk budget, three in-memory pyramids). Cache keys include the source path, size, modification date, and sampled file head/tail bytes. Corrupt/incomplete or changed-key entries regenerate. iOS may purge cache files, and a first import or cache miss still takes time; browsing and playback do not wait for the full-library preload. This is sampled fingerprinting, not a full-file content hash.

Preloading also computes missing preliminary BPM/key estimates and a transient-aligned grid suggestion, retaining those in local JSON. Existing manual grids and estimates are preserved. Automatic suggestions have no verified bar-one identity. Estimates can fail or be musically wrong; unsaved editor drafts may precede a newly completed background estimate, so reopening the editor shows the latest saved values. Replacing audio through the app clears estimates/grids. External audio changes at the same path invalidate waveform cache keys; previously saved analysis/grid drafts still require user review.

Manual grids retain multiple numbered anchors, interpolating continuous beat phase between them with piecewise-linear time mapping. This models local tempo drift without replacing earlier anchors. Corrections beyond the existing range extrapolate the nearest interval. Taps that imply extreme tempo, duplicate/early touches, or strongly inconsistent consecutive timing are rejected. Repeated correction samples for the same beat use a rolling median of five. This reduces some mis-taps but cannot identify every incorrect beat or resolve drift exceeding half a beat automatically; review beat numbering by ear. Reset starts a fresh grid. Snap affects a beat near the current position; Undo restores the preceding whole draft. Grid lines and colored bar lines render above the waveform. The square pad and info icon replace the verbose controls; help contains the limits and gestures.

Pinch the detailed waveform to zoom between 2 and 120 seconds. A horizontal release adds decaying scrub momentum, returning to normal playback motion (or rest when paused); a new touch, seek, pause or track switch cancels it. Momentum is seek-based preparation preview, bounded to avoid runaway scrubbing, not continuous reverse vinyl audio or pitch/scratch emulation. Audio decoding/storage latency can still affect fast seeks. Native display updates and coalesced audio-queue seeks remain separate.

The user's reference track, **1 - Said The Sky & We The Kings - Check Yes Juliet x Emotion Sickness**, was tested from a read-only copy: 20,160 waveform bins survived a fresh cache-instance reload; earlier anchors remained fixed after a middle correction. This establishes cache/model behavior, not the musical correctness of an inferred tempo or grid. The original phone audio and saved grid were not edited during that check.

### XDJ-AZ export validation gate

The XDJ-AZ uses **OneLibrary / Device Library Plus**, per the [AlphaTheta manual](https://downloads.support.alphatheta.com/manuals/all-in-one-dj-systems/XDJ-AZ/XDJ-AZ_DRI1936B_manual.pdf). A legacy PDB-only export is insufficient for the intended hardware validation. The native experimental exporter creates both OneLibrary and legacy PDB catalogues with shared ANLZ/audio; physical player validation remains outstanding. Local preparation JSON alone is still not a player database.

For experimental serialization, use a disposable USB copy with a complete untouched backup. First compare both library formats and ANLZ output with independent readers. Then record AZ firmware, filesystem, codec and app revision; check library visibility, track/playlist counts and order, artwork/waveforms, cues, beat numbering and tempo changes at every manual anchor. Eject/reconnect, power-cycle, compare against the independent parse, and restore the full backup after interrupted-write/recovery tests. Keep production writeback disabled until this gate passes; do not modify a gig USB for these tests.

### Reliable row controls, steady beatgrid fitting and USB copies

Track artwork/play-pause and the remaining row are separate native buttons with independent hit targets. Decorative artwork does not intercept touches. Hold/drag state resets automatically after cancellation; selection checkmarks are buttons too. Simulator checks used disposable copies of the reported Finesse Remix and Le Freak files: pause/resume, selecting the lower row while the upper row plays, long-press selection and tapping a second checkmark all worked. Physical touch/reorder ergonomics still need hands-on review.

Manual grid edits now default to one robustly fitted tempo and phase across all taps. The latest 128 numbered tap anchors participate in median-slope initialization and reweighted regression, reducing the influence of stray taps. Older raw anchors remain in the draft. Existing multi-anchor drafts are refitted in the editor; Cancel retains the preceding saved draft. **First beat** sets beat one at the playhead and locks that phase while tempo is fitted. Without a known BPM, it records the first tap and waits for the next beat. Tap several consecutive beats, then a later group to refine the whole grid. Beat counts across long gaps can still be ambiguous if initial BPM is wrong by half/double tempo or more than half a beat of cumulative drift; this algorithm cannot infer the intended count with certainty.

Audio analysis v2 samples three windows near the beginning/middle/end, each up to 24 seconds. Variable-time mapping is allowed only when all three estimates have periodicity strength ≥0.6 and their tempo spread exceeds 4 BPM after resolving half/double candidates against the grid tempo. This is an experimental evidence gate, not proof of a tempo change or calibrated model confidence. Old analysis is refreshed by background preparation. Manual grids remain separate from automatic suggestions.

Use **USB Sync Manager** for separate library-to-USB planning and preparation copies, or USB-to-library import. Playlist selection preserves source order and duplicates. Preparation copies retain their separate JSON format. The explicit experimental exporter serializes supported selected fields; Metadata/BPM, Beatgrid and Waveforms must be enabled. Unknown source play counts do not erase destination counts. Matching selected prep playlists are replaced only after their selected tracks finish copying; unselected playlists remain.

Copies stream through unique partial files, publish completed audio without overwriting existing files, hash full audio with SHA-256 for retry deduplication, and atomically save each completed track before continuing. Missing files or disconnect errors retain completed work and leave original audio/databases untouched. Whole-library metadata backups are written before each transfer to local `Application Support/RecordboxMobile/Transfer Backups` (paired phone/USB JSON files). These support manual metadata rollback; there is no restore button yet. A hard process kill can leave an unreferenced partial/completed copy consuming space; partial files are ignored by scans and retries deduplicate committed tracks, but automatic orphan cleanup/resume is not implemented. Cross-device import of the preparation JSON snapshots is also not implemented. Keep an untouched full drive backup for hardware export tests.

Transfer regressions include an isolated iOS-store round trip with a OneLibrary sentinel, retry deduplication, target-edit preservation, playlist copying, reconnect persistence and missing-file failure. Pure file tests verify known SHA-256 output, unchanged source/production files and write-symlink rejection. `Tests/TransferStoreTests.swift` runs as a simulator command-line executable with an injected temporary library root; it never uses the user's app data. Physical USB power/disconnect behavior remains unvalidated.

### USB format investigation — December 15, 2026

The connected SANDISK USB was inspected read-only. Its 11 audio files match the preparation snapshot’s full SHA-256 hashes; neither `export.pdb` nor `exportLibrary.db` exists. Three ANLZ sets reference prep audio, but the JSON draft’s manual grid/cues were not exported into them. See [USB_FORMAT_ALIGNMENT.md](Tests/USB_FORMAT_ALIGNMENT.md) for findings, remaining compatibility gates and independent codec verification. A working Rekordbox-exported XDJ-AZ reference drive is still required. No production USB files were changed.

Row selection now uses a native cell long-press recognizer that permits the list’s scroll pan, replacing the previous hold/drag gesture chain. Playlist ordering uses explicit native reorder mode. Physical touch ergonomics, USB disconnect recovery, and hardware compatibility remain outstanding.

### Hardware analysis reconciliation — December 16, 2026

Connect/reconnect a USB, or choose **USB Sync Manager → Refresh from USB**. The app indexes `PIONEER/USBANLZ` by validated PPTH audio paths even when no catalog exists. It matches on-device music using full SHA-256 audio identity, never titles. New hardware analysis overrides available BPM, beatgrid, key, play count and waveform values. Missing hardware fields preserve library values. Key/play counts require a readable catalog; they are not provided by the observed ANLZ files. Reading OneLibrary real-world schema variants still needs a working catalog fixture.

Native PWV7 three-band detail is retained locally and used for waveform rendering without decoding audio again. DAT PQTZ timing is paired with validated EXT PQT2 fractional timing, supporting header words `0x01000002` and the observed AZ `0x03000002`. Mismatched counts/endpoints/checksums fall back to DAT millisecond timing. No source files are modified. The displayed overview currently reduces the hardware detail; native PWV6 overview import and older color-only waveform fallback are not implemented.

Content fingerprints identify hardware revisions. Unchanged revisions do not replace subsequent manual grid edits. A new hardware revision takes priority again. Player/Cues editing remains available; Meta’s **Use hardware waveform** switch can instead regenerate the visual waveform from audio. Save retains that preference; Cancel restores the saved one. This is analysis preparation editing, not destructive editing of the audio signal.

Cues/hot cues are never silently overwritten during hardware reconciliation. Differences (including a nonempty library set versus an explicitly empty hardware set) appear in Sync Manager with **Keep library cues**, **Use USB cues and hot cues**, and **Review later**. The USB option replaces the entire library cue/loop set, including deletions; keeping the library does not write it back to USB. Semantic comparison ignores generated cue UUIDs and uses millisecond timing, slot, label and loop endpoint. Pending differences survive relaunch. A new revision replaces an older pending review for that track. Metadata backups are retained in local `Hardware Merge Backups`; restoration remains manual.

Hardware scan safety limits include 100,000 directory entries, 64 MB per analysis file and 128 MB aggregate analysis bytes. Duplicate analysis sets for the same audio path and ambiguous identical-audio matches are skipped rather than selected arbitrarily. Such ambiguities need user review outside the app at present. Refresh requires a stable, readable drive and may take time because matching uses full audio hashes. Automatic connection/refresh does not serialize edits back to PIONEER. Production database/ANLZ export remains disabled.

### Mini-player card interaction follow-up

The collection mini-player shows the top of its card: artwork/title, grab handle and chevron above its scrubbable waveform. Its header and waveform both open Track Details. Tapping the body of the currently playing row opens the editor while playback continues; the thumbnail remains pause/resume. A paused current row resumes playback. Multi-selection retains priority. Waveform taps no longer wait for the pan recognizer to fail; horizontal drags continue to scrub.

### Unified track drawer and compact collection header

The current track is one bottom-anchored card. Tap its title/waveform or drag its header upward to expand in place; an upward waveform swipe also expands it. Drag the header down or tap its chevron to collapse. Playback continues. The thumbnail independently toggles pause/resume. Temporary editor state stays with the active card when collapsed; Save persists edits and Cancel discards them. Changing the active track or relaunching does not preserve unsaved drafts.

Collection and playlist screens now use one compact centered navigation title with track count and total duration below. The large duplicate title/import/action banner is removed. Playlist Add tracks, reorder, rename, XML export and delete are grouped first in the top-right menu; sorting is a submenu. Import remains available in that menu and the sidebar. Physical iPad split-view gestures and real-device touch ergonomics still need review.

### Directional USB sync and playlist browsing

**USB Sync Manager** opens a device screen with independent **USB → Library** and **Library → USB** workflows. It can be opened before connecting a drive. Select Connect USB to choose a folder. A connection is required to execute transfers.

USB → Library selects all or individual USB tracks and independently chooses new-track audio copying, playlist membership, metadata/BPM, memory cues/loops, hot cues, beatgrids, native waveform data, key, known play counts and tags/notes. With audio off, unmatched songs are skipped rather than creating broken library entries. Matching uses full audio hashes; existing identical audio is reused. Each completed update is atomically persisted, with a metadata backup before the operation. Missing media failures retain completed work and both source/destination audio. Missing hardware key/grid values preserve existing values. Cue replacement remains a separate review step; only checked cue types are replaced, and unchecked types use their current values when the user resolves the prompt. New tracks import only selected preparation fields. Explicit sync does not invoke an all-fields hardware refresh afterward.

The previously requested automatic hardware precedence still runs on connection or explicit hardware refresh; it is separate from the selective operation. Consequently, turning off a field in a subsequent explicit sync does not roll back a prior automatic update. Sync Manager states this distinction. Selections are stored with the connected catalog draft; changing the catalog revision/provider path may open fresh preferences. Duplicate identical-audio library entries are skipped as ambiguous. Cross-file hard-kill resume/orphan cleanup and a backup restore UI remain outstanding.

Library → USB selects individual playlists or **All** (the whole library, including songs outside playlists). A reviewable sync plan and separate preparation-copy action remain available. Experimental XDJ-AZ OneLibrary/ANLZ export is now a separate explicit action. Checking waveform/cue options alone does not turn a prep copy into a hardware export. Neither operation deletes a source copy.

The sidebar now has a single **Playlists** category. Select it to browse a full list of playlists, then select a playlist to drill into its full track list. The top-left back button returns to the playlist list. Sidebar/detail columns remain native on iPad; this is hierarchical browsing, not new nested playlist-folder storage. New playlist, rename/delete, reorder and track selection remain available through their existing controls.

**Import music** replaces the separate file/folder entries. It offers Choose files and Choose folder; folder import retains recursive scanning and folder-as-playlist options. NAS folder enumeration limitations remain unchanged. The simulator system folder picker initially rendered blank and later loaded slowly; a full picker-based USB connection was not completed during the UI checks. Physical provider access still requires hands-on validation.

### Experimental native writer — December 16

The exporter creates encrypted OneLibrary, ordered playlists, unchanged supported audio copies, artwork, grids, memory/hot cues and waveforms without desktop software or network access. Unchanged matching source analysis sections are preserved; edited grids remove stale phrase analysis. Generated waveform data is approximate. It does not generate phrase/vocal analysis, export My Tags/history, or offer cue-color editing. Newly serialized cues use default colors and zero decoder seek hints. Supported audio is validated before staging. Incompatible linear PCM WAV/AIFF gets a 24-bit WAV export copy; other unsupported codecs remain rejected. Changing BPM metadata alone does not retime an existing grid.

A complete local stage is hashed and read back before publishing. The publisher accepts an empty target or its own matching interrupted transaction, copies audio first, publishes PIONEER last and verifies destination hashes. Resume and rollback of an interrupted owned transaction are available. Rollback rejects unexpected files and does not delete completed exports. Provider folder moves and interruption recovery still require physical testing; these guarantees do not establish crash-proof filesystem behavior. Stages occupy additional device storage and failed builds are retained for diagnosis; automatic cleanup and mid-build resume are outstanding.

See [writer verification, XDJ-AZ checks and backup recovery](Tests/XDJ_AZ_WRITER_VALIDATION.md). New candidates include legacy `export.pdb` beside OneLibrary; [independent validation and hardware limitations](Tests/LEGACY_EXPORT_VALIDATION.md) describe the current gates.

USB Sync Manager is always available from the collection/playlist **…** menu, including before connecting a drive. It can open/close during background work; sync actions remain guarded while the operation runs, and closing the manager does not cancel it.

Saved hot cue pads jump on tap; empty pads set a cue. Hold a saved pad to show Delete, then Save to persist the edit. The search capsule stays at the top of the track list. USB Sync conflict rows open a comparison sheet; **Replace library cues with USB** replaces the selected local cue types, including deletions, and saves immediately. Unselected types are retained.

### Writer and large-library troubleshooting follow-up

Experimental export revision 2 uses observed Rekordbox ANLZ audio-path hashes, baseline analysis-link flags and one-based playlist membership positions. Earlier export stages must be rebuilt before publishing; rollback of their owned interrupted transactions remains available. These corrections await hardware/re-export validation and do not enable legacy PDB writing or dual-format consistency.

USB analysis indexing now retains metadata rather than all ANLZ payloads, removing the former 128 MB whole-library limit. Individual files remain bounded to 64 MB and one loaded track to 128 MB; revision changes between scan and load are rejected. Scanning still reads every analysis set and can take time. A valid catalog remains connected if a later analysis refresh fails, with a separate error message. See [the reported corruption and older-analysis investigation](Tests/XDJ_AZ_WRITER_VALIDATION.md).

USB → Library now shows a compact selected-track count instead of rendering every track on the sync screen. All syncs require no individual track list; turn All off and use Choose tracks for a separate searchable selector. Progress and errors stay on the main sync screen. Analysis payload loading during inbound sync runs off the main thread.

### USB connection freeze/termination follow-up

Automatic hardware reconciliation now matches audio against the phone library before decoding/caching waveforms. File size is only a candidate filter; full audio SHA-256 remains the identity check. Missing or ambiguous matches are skipped. Temporary Objective-C buffers are released between analysis sets and hash chunks, and preload work pauses during connection/inbound sync. Explicit inbound cue/grid/waveform parsing and cache writes run off the main thread. Connection progress reports analysis/matching phases; a local usb-operation-status.json marker records the latest phase at most once per second for diagnosis after an OS termination. It contains phase text, time and busy state, remains on the device, and is not a recovery journal. Completed transfers still use their existing atomic saves/backups; automatic resume after a killed import remains outstanding.

### Export artwork handling

Large valid covers are downsampled with ImageIO into 80/240-pixel JPEG artwork instead of failing at the old 10 MB cutoff. External covers are opened directly from their URL without caching the original decoded image. Source images remain unchanged. Encoded artwork still has a 64 MB read limit and a 40-megapixel decode limit; unreadable/over-limit covers are omitted with a per-track warning rather than aborting audio/database export. Cancellations and destination-file write errors still stop the operation. Review Artwork warnings under the last validated export; warnings also persist in the export manifest and survive app relaunch. No artwork is different from an unreadable cover and does not generate a warning.

### FLAC export validation correction

Compressed FLAC descriptions from Core Audio can report zero bits per channel. The writer now reads source precision from native FLAC STREAMINFO (including a bounded leading ID3 tag), checks sample rate/channels against the decoder, and writes the actual 16/24-bit precision into OneLibrary. FLAC remains untranscoded. Unsupported FLAC precision and decode errors name the track. See [FLAC's stream format](https://www.rfc-editor.org/rfc/rfc9639.html). Analysis-path hash collisions are resolved by choosing another generated audio filename and recalculating its path; rebuilding no longer repeats a collision from the same track UUIDs.

### End-of-track cue compatibility

The exporter preserves imported MP3/AAC end cues against the encoded packet timeline rather than rejecting them solely against the shorter decoded-audio duration. It reads valid/priming/remainder frames from Core Audio's packet table, checks the total against packet count, and bounds accepted padding to four compressed packets. One 150 Hz analysis frame is allowed at the endpoint. Cue timestamps and source audio are not shifted, clamped or deleted. Missing/inconsistent packet information falls back conservatively to the playable duration. Genuine invalid cue/loop errors include the track, memory/hot-cue identity and timing bounds. See [Apple's packet-table definition](https://developer.apple.com/documentation/audiotoolbox/audiofilepackettableinfo). Hardware EOF cue behavior remains to be tested.

Saved hot-cue pads now use distinct A–H colors with dark text; empty pads are gray. Setting/deleting a cue immediately changes the pad state. These are visual slot colors, not a saved cue-color editor or a change to USB cue-color metadata.

### Compatible PCM export copies and progress

Float/unsupported-bit-depth linear PCM WAV/AIFF is converted locally to 24-bit integer WAV for the export copy only. Sample rate, channels, frame count, cue/grid timing and the library original stay unchanged. This changes sample precision without resampling. A complete-signal scan measures headroom first; over-range float audio receives one uniform, stereo-linked attenuation before 24-bit quantization. Sparse nonfinite samples are counted and repaired in the export copy with a persistent conversion report; substantially corrupt signals are rejected. In-range audio retains unity gain. Seek-dependent analysis is rebuilt for the new audio bytes, so original phrase/vocal data and container-only markers/tags are not copied into the new WAV. Source metadata/artwork and modeled cues/grids remain in the export catalog/analysis. Other unsupported formats/sample rates/channels are still rejected.

Review **Converted audio** under the last validated export. The manifest records source/export audio hashes and paths. A returning USB's conversion record is considered only when the actual audio hash matches its recorded export hash and matching manifest entry; this lets the app update the existing original track instead of copying a duplicate. Modified audio or ambiguous identities are not automatically treated as that original. Cue differences still require consent. Keep the export manifest on the USB for this matching; moving/reorganizing converted audio outside the recorded paths is not supported yet.

USB progress is now a horizontal bar using completed-item counts/scan phases. Status text stays on one line and scales down to fit. When preparation has no known total yet the bar stays at zero; it does not show a spinning indicator.

### Export storage and compact player

Open **USB Sync Manager → Library → USB → Export storage** to measure and clear selected failed export attempts after confirmation. Cleanup preserves library audio/preparation, completed export candidates, and the active stage. Newly failed builds automatically remove their own incomplete temporary copies. Interrupted cleanup can be retried; unknown folders are preserved. Completed candidates and waveform caches are not cleared by this control.

Player and Cues share the same 90-point detail waveform and 44-point overview scrubber, with key, BPM and position underneath. Player omits the repeated title/artwork header and keeps optional beatgrid controls below. The collapsed collection card extends to the bottom safe-area edge.

### XDJ-AZ load reboot — hardware validation failed

The revision-2 app export displayed tracks/analysis but rebooted the user's XDJ-AZ during track load, before Play. Hardware playback is not validated. Revision 3 corrects codec-specific PVBR timing, a misused PQT2 field and memory-cue list headers; old revision-1/2 stages must be rebuilt before publication. These corrections have passed software checks but are not yet a demonstrated fix for the hardware reboot. See [preserved evidence, controlled USB comparisons and recovery](Tests/XDJ_AZ_CRASH_20261217.md). Production writeback remains disabled.

Hardware follow-up: reference analysis with the app-created catalog loaded successfully; corrected generated analysis still rebooted the XDJ-AZ, including with hot-cue autoload disabled. Revision 3 is therefore not a demonstrated hardware fix. A [section-isolation comparison](Tests/XDJ_AZ_CRASH_20261217.md#hardware-results-and-section-isolation--round-2) now separates generated waveforms, grids and cues. Do not treat generated analysis as hardware-compatible.

Hardware isolation now identifies generated PWV4 color-preview data as a sufficient reboot trigger in the test case; generated three-band data loaded. Revision 4 corrects demonstrated energy-lane/range errors and blocks older stages from publication, but awaits hardware confirmation. An app-only waveform export fallback is under hardware test; it is not yet a supported outbound mode. Existing native USB waveforms remain preserved where available. See the investigation's round-3 test cases.

Revision-4 corrected-preview tests loaded on XDJ-AZ without the earlier reboot in the reported cases. The waveform-free fallback loaded but displayed no waveform, so it is not being promoted. Revision 5 improves scrolling RGB/blue color generation, corrects native mid/high/low band order and safely interprets older hardware caches. Tone regressions and builds pass; native-generated visual quality remains under [round-4 hardware comparison](Tests/XDJ_AZ_CRASH_20261217.md#scrolling-color-follow-up--round-4). Existing native analysis remains preferred; production writeback stays disabled.

Preferred hardware visual target is the original Rekordbox RGB detail in diagnostic playlist 30: bass/low frequencies red, midrange green, higher-frequency detail blue. Colors indicate frequency content, not separated vocals/instruments. Original waveform sections are retained when matched ANLZ is available; the existing on-device three-band cache cannot reconstruct those original detailed RGB sections for disconnected exports. Generated waveforms remain an approximation.

### Export progress and variable-tempo grid validation

USB operation progress text uses a fixed font with one-line tail truncation, retaining the full accessibility label. Export build/write messages start with the completed count, e.g. `5/100 · Track title…`; the linear bar remains.

Grid validation now compares generated rows to the intended per-beat curve (timing, local tempo, bar number, boundary coverage and extended-grid integrity). A variable grid's nominal metadata BPM need not equal the median of its beat tempos. Constant-tempo BPM and bar-phase readback checks remain; errors include the track name. GridExportValidationTests stages a variable-tempo fixture and rejects corrupted tempo, fractional timing and truncated grids. The private phone snapshot validated 1,542 grids, including 38 nominal/median differences previously rejected. This checks grid serialization, not a completed full audio export or additional XDJ validation.

### Verified USB roots and replacement confirmation

Open USB Drive now validates that the selected directory is an external drive root. Internal/local folders, cloud/network locations and USB subfolders are rejected. Apple's Files picker still displays other providers; they are checked after selection. iOS can omit its internal-device flag for genuine removable USB media; positively reported removable/ejectable media is accepted when the remaining root/local/identity checks pass. This verifies external storage, not a guaranteed USB bus type.

**Write to USB** reuses the connected root and asks to replace the library on the named drive. It rechecks identity before changes, moves previous contents into a hidden USB recovery folder, then publishes the validated candidate. Existing legacy catalogs and other root conflicts can be replaced only through that explicit action. Recovery copies consume USB space. **Resume interrupted export** uses the exact matching transaction without replacing another completed library. See [root selection, recovery and tests](Tests/USB_ROOT_SELECTION.md). Hardware compatibility remains experimental; no USB was modified by the development tools during this change.

### USB reconnect and inbound confirmation

The home screen focuses on USB Sync Manager, Library (All Tracks followed by playlists), and Import Music, with Practice mode. The manager shows the connected drive name. The separate prep snapshot and preparation-copy actions are removed from the sync UI; export transactions retain their recovery data.

After the first Files permission grant, Recordbox remembers the verified drive bookmark and volume identity and attempts to reconnect it while the app is active. Unrecognized drives still need the initial Files grant. Reconnecting checks for USB music, playlists, supported metadata and ANLZ changes, then asks once before applying anything. Sync uses the last saved inclusions for that drive; Choose exclusions opens the inclusion controls. All supported fields start enabled. Included USB cue types replace local cues, including deletions, without another per-track conflict prompt. Audio content hashes and verified conversion origins match existing tracks; ambiguous matches are skipped. Playlist origin records avoid duplicating playlists exported by this app. Unsupported fields and ambiguous matches still need review.

Acknowledged USB revisions are remembered independently of the database draft. Unchanged reconnects do not repeatedly offer the same updates; excluded updates are acknowledged when the user completes sync. Later leaves them pending. Checks hash audio and may take time for large drives. No outbound export or drive replacement happens automatically.

Disconnect requests cancellation of active USB checks, copies and exports and waits for their file handles to close before releasing the app’s security-scoped access. iOS has no public filesystem unmount API: this is an app disconnect, not a system eject. Wait for drive activity to stop before unplugging. Manual disconnect suppresses immediate automatic reconnection while the same drive remains attached. Remembered access and physical removal behavior still require device validation.

### Library search and audio import recovery

Library search displays matching playlist names and matching tracks in one result list. Playlist results open the playlist; track results open its editor. The Library back control replaces the split-view back control inside playlists and All Tracks. Tapping list/background content or scrolling dismisses search input. The collapsed track card spans the available width and sits eight points above the bottom safe area.

Audio import first validates through AVAudioFile. If that decoder rejects the private copied file, an AVAssetReader fallback attempts a bounded streaming decode to 24-bit PCM WAV. Original selected files remain untouched, supported files retain their original encoding, and successful fallback imports preserve readable title/artist/album metadata. The alternate path may use more storage. Protected, incomplete and unsupported streams still fail with both decoder errors. The specific `Walk on Dust.m4a` Cocoa 259 failure requires the original file for diagnosis; a screenshot alone cannot establish its codec or integrity. Generated WAV, AAC and ALAC regressions exercise the alternate decoder and corrupt-file rejection. Live keyboard/back/card interactions and the specific file remain physical-device validation items.

### Direct Library workspace and unified track editor

The app now opens directly into Library. The leading mode menu switches Export and Practice. Export shows a gray USB icon without a connected drive and an accent icon with one; either state opens Sync Manager. The Plus menu contains only New Playlist and Import Music. Optional desktop/collection XML migration lives in Sync Manager and is unnecessary for standalone USB use.

Playlist rows use explicit full-row buttons. The collapsed card only overlays its own visible bounds; the expanded card overlays the whole workspace, including search, without rounded top corners or an accent border. Track hold menus offer playlist removal where applicable, library removal, adding to a playlist and multi-selection. Playlist hold menus retain rename/delete/add/reorder operations.

The track editor has a single waveform and cue view. Edit beatgrid switches between the eight hotcue pads/memory list and manual grid tools. The small CUE button records a memory cue. An information button next to the track title reveals combined metadata, tags and notes. Dedicated Player/Cues/Meta/Tags tabs and Media/Audio Analysis sections are removed; automatic preliminary analysis still runs locally when needed. Save keeps edits and closes the editor; close discards unsaved edits.

Waveform dragging now uses signed-rate interpolation of cached PCM, including reverse audio, rather than restarting normal playback for every movement. Short PCM buffers are prepared on the serial decoding queue and scheduled continuously; speed changes are smoothed, and momentum ends in the original play/pause state. Regular cue and beat-jump operations remain direct seeks. Very rapid movement beyond the warm PCM cache can still require decoder work. Physical listening, interrupted gestures, Bluetooth latency and iPad layout remain validation items; this is preparation preview, not a DJ mixing engine.

Saved hotcue pads now jump and start playback from either play or pause. A half-second hold opens a compact popover attached to that individual pad, with Clear hot cue; clearing and recording are draft edits until Save. Memory cue recording remains the smaller CUE control beside Play. The playback regression also exercises hotcue triggering from paused and playing states.

### Automatic track persistence and playlist repair

Track edits now save automatically after a short typing debounce, with a synchronous flush on close, disappearance and app backgrounding. There is no Save button or discard-on-close behavior. Cues (including deletion), grids, metadata and tags persist in the phone library. This never writes USB databases automatically. Incomplete invalid title/BPM input retains the last valid stored value while other valid edits still save; the fields show validation text. Only changed editor fields are merged, preserving unrelated analysis/media updates. Write failures remain visible and closing will not discard a failed edit.

All Tracks uses a full-row button and no longer enters reorder mode when no playlist reorder was requested. USB matching now recognizes membership changes in uniquely named playlists that share track identities, rather than making another playlist solely because its membership changed. Ambiguous or disjoint same-name playlists remain separate.

An explicitly requested duplicate-playlist repair combines the approved records, preserving the first order and the maximum occurrence count for each track across the lists. It retains an original full library snapshot under Transfer Backups, preserves audio and track records, and remaps saved USB playlist selections. The approved Funk/Sound Check repair is limited to the selected record IDs; it is not automatic name-based deletion.

### Saved outbound sync and replacement capacity

Sync preferences remain phone-side JSON under Application Support/RecordboxMobile/USB Preferences/<SHA-256 of volume UUID>/. Outbound selections use sync-profile.json, inbound exclusions use simple-inbound-profile.json, and reviewed USB revisions use inbound-baseline.json. A last-outbound fingerprint records the successfully published selection. USB manifests contain export ownership/checksums and origin mappings, not sync preferences. Reinstalling without restoring app data loses these preferences; reformatting can change the volume identity.

On reconnect, inbound changes are reviewed first. Once resolved, a drive with saved outbound selections checks for library changes and automatically prepares a current export. A named-drive replacement confirmation is still required before any USB mutation. Later defers the write. Manual Sync Library → USB also verifies/rebuilds the current candidate, rather than silently publishing an old stage after cue/playlist/profile edits. Unchanged successful outbound state suppresses repeated proposals.

Confirmed replacement no longer consumes USB capacity by keeping previous libraries there indefinitely. Existing visible root contents and app-owned recovery archives are backed up to the phone under USB Recovery Backups. Every backup file is checksum-verified, a durable inventory is marked verified, and only then are the corresponding USB archive files removed. Partial backup/deletion can resume. This requires enough phone storage for recovery; staged exports are also retained locally. Unknown hidden/system files are not silently cleared, and genuine remaining capacity limits still block publication.

Library → USB → Storage → USB recovery backups lists local backups and can restore a verified backup to the same, empty USB. A marked interrupted restore can resume. This is file replacement, not filesystem formatting. Keep the phone backup for rollback. Disposal/cleanup of verified recovery backups is not automatic. These paths remain experimental and require disposable-media validation.


### USB backup cleanup regression

USBBackupCleanupTests verifies measurement and deletion of complete/partial legacy USB backup copies, recovery of an interrupted cleanup quarantine, preservation of Audio, library JSON, metadata snapshots and validated export stages, safe retries and symlink rejection. USBReplacementStoreTests verifies that confirmed replacement creates no phone recovery directory and independently reads the resulting OneLibrary catalog. Small metadata snapshots and current staged export data are retained; they are not whole-USB backup copies. No USB is altered by local backup cleanup.

### Transport haptics

Play/pause (including row thumbnails and the collapsed card), memory cue recording, saved/empty hotcue pads, start-from-beginning and four-beat jumps provide native UIKit haptic feedback. Waveform dragging and momentum tick on crossed beats, using the current variable/constant beatgrid and its phase, or BPM when no valid grid exists. Both detail and overview waveforms use that timing. Normal playback does not pulse continuously. At very high scrub speeds, crossings within a single display update coalesce to one pulse to avoid delayed vibration backlogs. Devices without haptic hardware and system settings can suppress feedback. Physical feel still requires checking on an iPhone.


### Simplified Library → USB

The sync page has Music and Data sections only: All or Selected Playlists, and All or Selected Data. The selected rows open full-page selectors and show selection counts. Back returns to Library → USB; choices persist immediately, including the last custom choices when switching to All. Basic track information/BPM, beatgrid and waveforms remain mandatory playback data. Selected Data controls memory cues/loops, hotcues, key, play count and tags/notes; omitted optional fields are not included in the replaced USB library.

The top-right Sync action handles current-candidate preparation and publication. An empty connected USB writes directly; a matching interrupted transaction resumes. Replacing existing contents still asks a named-drive confirmation. Automatic outbound sync uses the same page/operation. Separate build/write controls, the Experimental XDJ-AZ banner and Storage/recovery menus are removed from this page. The native OneLibrary/ANLZ writer remains experimental beyond the documented hardware tests; legacy PDB export is now available, while broad hardware certification remains outstanding. Failed new-build temporary files still clean themselves up; prepared candidates and transaction records support interrupted-write recovery.

### Tracks without analysis (2026-12-17)

Library → USB no longer requires a pre-existing BPM or beatgrid. Preparation tries
local preliminary analysis; an uncertain result, or an unavailable analysis (for
example a track shorter than eight seconds), does not block otherwise valid audio.
Unknown BPM is stored as zero in the USB catalog and read back as absent. No PQTZ,
PQT2 or generated phrase grid is invented when tempo is unknown; cues and waveform
sections are still exported. Missing artist, album and key remain empty. Such
tracks conservatively use `analysedBits=0` rather than claiming full analysis.
Existing known-grid serialization and validation remain unchanged.

`UnanalysedExportTests.swift` covers a mixed playlist, missing metadata, short-audio
analysis fallback, cue/waveform retention, independent SQLite inspection, source
preservation and catalog/ANLZ readback. **Outstanding:** load and play an unknown-
tempo track on the XDJ-AZ, confirm waveform/cues and hardware analysis behavior,
then reconnect and verify USB → Library analysis updates. This newly supported
missing-grid case is not yet hardware verified. Audio decode failures still stop
export; no audio is silently skipped.

### Hardware analysis round trip and unchanged syncs (2026-12-17)

On reconnect the app checks catalog/WAL and ANLZ revisions before outbound sync.
New hardware BPM, key, beatgrid and supported waveforms are offered for USB →
Library import, including tracks exported without an initial grid. One approval
applies the included fields to the existing audio identity; source/conversion
hashes preserve the on-phone track and playlist instead of duplicating audio.
Cue/hotcue replacements are included in the USB-change approval and can be
excluded. A hardware display alone is insufficient: this relies on analysis
actually being saved to USB. Hardware generation/persistence varies by model and
firmware; the new unknown-tempo XDJ-AZ case still needs physical validation.

Manual Sync now refreshes USB changes first and reports **Already up to date**
when the saved selection/content fingerprint matches the last successful sync
and the published payload is still present. Missing audio and changed selections
require sync; hardware updates require review before outbound writes. Successful
publication saves an inbound baseline of the app's own serialized output so its
newly generated waveforms are not misclassified as subsequent hardware edits.
Accepting hardware updates on an otherwise current drive also advances the
outbound fingerprint, avoiding an immediate redundant overwrite.

This earlier unchanged-sync shortcut is now supplemented by file-level publication
and catalog-only playlist updates; the incremental section above supersedes its
full-replacement limitation. Tests in
`USBInboundSyncTests.swift` cover fresh-sync no-op, missing payload detection,
unknown-grid → hardware analysis → approved library update, no duplicates,
no redundant overwrite after import, exclusions and stale approvals.

### Selective USB updates and DJ Preferences

USB → Library now carries audio matches from comparison into import and processes
only changed/new tracks. Unchanged matches still map every playlist member.
Progress distinguishes metadata updates from copying new audio, and diagnostics
record processed versus copied counts. The investigated 1,548-track phone sync
copied **zero** audio files; the former implementation revisited all records.

Each paired volume keeps a small `inbound-content-index.json` on the phone with
verified audio hashes and analysis references. Fresh size/modified stamps reuse
audio hashes and unchanged ANLZ references/digests; changed files are read again.
Catalog/WAL contents are always fingerprinted. A first deep comparison builds the
analysis index once; subsequent cue-only changes read the changed analysis and
update only affected tracks. No audio backup is stored. As with Git's stat index,
external byte edits that preserve size and modification time cannot be detected
by the shortcut. `USBSelectiveInboundTests.swift` verifies one changed track out
of two, no duplicate/audio copies, full playlist mapping and index invalidation.

**Sync Manager → DJ Preferences** saves per-library choices automatically and
applies selected fields to connected USB My Settings files during paired sync.
There is no separate Apply button or introductory banner. It supports
classic/Camelot keys, Blue/RGB/3Band waveform,
overview/position, main/jog brightness and common playback options. Shared formats
target XDJ-AZ, CDJ-3000 and CDJ-3000X; load **My Settings** on each player. Model and
firmware support varies; no physical compatibility certification is implied.
Existing unknown bytes/header fields are preserved. Missing files use the existing
desktop writer's standard defaults. Invalid settings are rejected before any
write. Files replace atomically and retry idempotently after interruption; no
library database/audio is modified by the preferences update. Unselected existing settings
stay unchanged; returning a picker to Use USB/default stops managing that field
and does not restore its earlier value.

`DJPreferencesTests.swift` covers checksum/field encoding, unknown-byte/header
preservation, no-op writes and damaged-file protection. A separate Python
struct/binascii reader also validated generated lengths, CRCs and selected field
bytes. Physical validation remains: on **each** XDJ-AZ/CDJ-3000/CDJ-3000X, record
firmware, load USB My Settings, verify key format, waveform color and brightness,
check untouched settings, save back from hardware, and repeat after library sync.
References: [XDJ-AZ settings](https://downloads.support.alphatheta.com/manuals/all-in-one-dj-systems/XDJ-AZ/html/en/000COV_en/Settings/Settings.htm),
[CDJ-3000X settings](https://downloads.support.alphatheta.com/manuals/dj-players/CDJ-3000X/html/en/000_CDJ-3000X_IM_01_EN_DRI1956-A_en/Settings/Settings.htm),
[rekordcrate setting layout](https://docs.rs/rekordcrate/latest/src/rekordcrate/setting.rs.html),
and the existing `app/src/export/settings.rs` writer.

### Manual analysis export policy

Observed limitation: loading the waveform-only, no-BPM/grid "Walk on Dust" export
on the XDJ-AZ did not produce a beatgrid. The exact cause remains undetermined;
automatic hardware analysis of these exports must not be advertised as verified.
Its low-confidence app tempo was intentionally excluded. Explicit manual BPM and
first-beat placement are the available in-app preparation path.

Explicit manual BPM and beatgrid edits now export when their data categories are
selected. Automatic app estimates remain local. Manual provenance is saved
separately from hardware confirmation; older explicit BPM locks/first-beat/tap
records are recognized too. Resetting the grid removes that manual draft.
New USB analysis can update estimates automatically, but differing analysis for
a manual grid pauses sync for **Use USB Analysis**, **Keep My Manual Edits**, or
**Later**. Keeping manual edits still imports other selected data; an unchanged
app-exported manual grid is not a new hardware conflict. Background hardware
merges also preserve manual grids. This policy supersedes earlier descriptions
that all manual edits stayed local. Hardware confirmation is not fabricated.

`ManualAnalysisExportTests.swift` covers provenance, filtering and merge safety.
`USBIncrementalSyncTests.swift` reads back manual BPM/grid from catalog/ANLZ,
checks audio reuse, simulates later hardware analysis and verifies that approval
is required before replacing the local grid. Physical Rekordbox/XDJ validation
of this policy and the conflict UI remains outstanding.

### Playback beat haptics

USB preparation now uses a Git-index-style content-hash shortcut for audio on a
previously verified app export. The publication receipt must match and a fresh
USB snapshot must agree with the verified size/modified stamp before a saved
checksum is reused. Changed, missing, unknown or legacy-stamped files still get
read. This avoids rereading the entire USB audio payload before small updates.
Outbound fingerprints also exclude provider bookkeeping, cue UUIDs and unused
confirmation snapshots; local-only estimates/overrides do not trigger exports.
`USBVerifiedContentIndexTests.swift` covers invalidation and
`USBIncrementalSyncTests.swift` covers local-only no-op and publication behavior.
Full candidate preparation still walks the selected tracks for exportable track
changes; this does not promise constant-time preparation. Size/time indexing
cannot detect external byte edits that deliberately preserve both attributes.

Manual BPM edits in track information now set a fixed local grid tempo (30–300
BPM), retaining the existing first-beat position. In Edit beatgrid, **First beat**
places beat one at the playhead without refitting that manually entered tempo.
Subsequent fitting cannot replace the override with an estimate. These edits do
not change hardware-confirmed export analysis; later approved hardware analysis
can replace the local grid. `ManualBPMTests.swift` covers exact spacing, first-beat
placement, tap fitting, saved overrides and invalid BPM input.

While the full track card is expanded and audio is playing, the iPhone taps on
each available beatgrid beat, following the audio clock and manual grid edits.
Minimizing the card, pausing, leaving the active app, or having no beatgrid stops
playback taps. Seeking and reopening never replay missed beats. Existing scrub
haptics remain independent. `PlaybackBeatHapticsTests.swift` covers crossings,
downbeat offsets, pause/minimize suppression and seek/reset behavior; existing
scrub haptics tests also pass. Physical tactile strength/timing requires listening
and feeling on the iPhone; it cannot be validated by the automated tests.

### Legacy Device Library export (2026-12-19)

New mobile USB candidates include `PIONEER/rekordbox/export.pdb` alongside OneLibrary,
using the same audio and ANLZ files. The native Swift writer ports the desktop DeviceSQL
layout, preserves independent stable legacy IDs, and writes nested folders and ordered
playlist memberships. Full and playlist-only updates validate both formats before commit.
Confirmed replacement now preserves unrelated files and stages rollback copies instead of
clearing the drive. Preparation reports actual missing grid/waveform/phrase coverage;
creating a PDB does not generate any of that analysis.

[Validation and reproducible tests](Tests/LEGACY_EXPORT_VALIDATION.md) cover Crate Digger
through OneManBand's ExportIndex/ExportPlaylists, incremental updates and interruption.
Spare-USB browsing and selected-track/playlist downloads on physical hardware remain
uncompleted. No performance USB was written. PDB generation does not fix OneManBand's
separate live CDJ metadata-connection problem.
