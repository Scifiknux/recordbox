# Recordbox Mobile — iPhone and iPad
An independent native SwiftUI companion to [Recordbox](https://github.com/adamsardo/recordbox), designed for DJ library preparation and playlist management on iOS and iPadOS 17 or later. No affiliation with AlphaTheta or Pioneer DJ.

## Start
Open `RecordboxMobile/RecordboxMobile.xcodeproj` in Xcode, select the shared RecordboxMobile scheme and choose an iPhone/iPad simulator or your physical device. For a device, select your own development team in Signing & Capabilities. No accounts or cloud services are required.

The first launch starts empty. Tap Desktop Sync to import your desktop library, Import Files to select DJ collection XML or local audio from Files, or Load Example Tracks for a metadata-only demo.

## v0.2 — Desktop Sync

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
- Adaptive library and playlist navigation on iPhone and iPad.
- Search titles, artists, genre, BPM and musical key; sort and preview metadata.
- Create, rename, delete, add/remove and reorder playlist tracks; display total set duration.
- Edit track details, rating, BPM, key and mixing notes.
- Import DJ_PLAYLISTS collection XML directly into an independent local library. This manual import creates uniquely named playlist snapshots rather than using the repeat-sync merge.
- Import and copy local audio into the app sandbox, read metadata with AVFoundation and preview supported files. Attach a selected file to an imported metadata-only track through its actions menu.
- Export a single playlist as interchange XML using original desktop locations. Export warns that tracks without those locations are omitted and cue/beat-grid data is not included.
- Persist metadata atomically as JSON under Application Support. No modifications to source audio or proprietary databases.

## Important limits and next milestones
The app is a standalone Swift implementation, not yet linked to the upstream Rust core. Test with a disposable collection before relying on export for gigs. The upstream desktop application is unmodified; the companion is a separate script.
1. Add opt-in mobile-to-desktop change review and authenticated on-demand audio caching/transfer. Validate live pairing on physical iOS/iPadOS devices.
2. Extract portable Rust library and analysis components into a library crate, then build for iOS devices and simulator architectures with a small audited Swift bridge. Port cues, beat grids, smart playlists and waveform previews.
3. Implement bulk local-file relinking, iPad multi-column track editing, and USB export tests on disposable media and supported hardware.

## Smoke tests
On macOS from the `mobile` directory:
```sh
python3 -m unittest discover -s Tests -p 'test_desktop_sync.py' -v
swiftc -module-cache-path /tmp/rb-mobile-test-cache RecordboxMobile/Sources/LibraryModel.swift RecordboxMobile/Sources/LibrarySync.swift RecordboxMobile/Sources/CollectionXML.swift Tests/CoreTests.swift -o /tmp/rb-mobile-tests
/tmp/rb-mobile-tests Tests/Fixtures/sample-sync.json
swiftc -module-cache-path /tmp/rb-mobile-test-cache RecordboxMobile/Sources/LibraryModel.swift RecordboxMobile/Sources/LibrarySync.swift RecordboxMobile/Sources/DesktopSyncClient.swift Tests/PairingTests.swift -o /tmp/rb-pairing-tests
/tmp/rb-pairing-tests
```
The Python integration test binds localhost and tests TLS and bearer authorization; environments that prohibit loopback will skip that test. The no-network authorization and certificate-generation checks can still run.

Upstream is MIT-licensed (Adam Sardo, 2026). Retain the upstream license and third-party notices for any future Rust or asset reuse. This mobile implementation uses its own native interface and the public XML interchange format.
