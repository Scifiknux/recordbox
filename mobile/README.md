# Recordbox Mobile — iPhone and iPad
An independent native SwiftUI companion to [Recordbox](https://github.com/adamsardo/recordbox), designed for DJ library preparation and playlist management on iOS and iPadOS 17 or later. No affiliation with AlphaTheta or Pioneer DJ.

## Start
Open `RecordboxMobile/RecordboxMobile.xcodeproj` in Xcode, select the shared RecordboxMobile scheme and choose an iPhone/iPad simulator or your physical device. For a device, select your own development team in Signing & Capabilities. No accounts or cloud services are required.

The first launch starts empty. Tap Import Files to select DJ collection XML or supported local audio from Files. Load Example Tracks for an explicit, metadata-only demo.

### Current features
- Adaptive library and playlist navigation on iPhone and iPad.
- Search titles, artists, genre, BPM and musical key; sort and preview metadata.
- Create, rename, delete, add/remove and reorder playlist tracks; display total set duration.
- Edit track details, rating, BPM, key and mixing notes.
- Import DJ_PLAYLISTS collection XML into an independent local library. Playlist folders are flattened into display paths; order is preserved. Reimports with matching source locations retain existing track edits and create uniquely named playlist snapshots.
- Import and copy local audio into the app sandbox, read metadata with AVFoundation and preview supported files. Attach a selected file to an imported metadata-only track through its actions menu.
- Export a single playlist as interchange XML using original desktop locations. Export warns that tracks without those locations are omitted and cue/beat-grid data is not included.
- Persist metadata atomically as JSON under Application Support; no direct access to the official rekordbox database or modification of source audio.

### Important limits
The initial app is a standalone Swift implementation, not yet linked to the upstream Rust core. XML interchange is intentionally limited to supported metadata and ordered track-based playlists. No cloud sync, remote audio, cues, beat analysis, smart rules, playback grids, or USB device export yet. Import/export is not a replacement for a full rekordbox backup. Validate with a disposable collection before relying on export for gigs. The desktop project is unmodified.

### Next milestones
1. Export a versioned, revisioned library manifest from Recordbox desktop, and securely pair devices via LAN. Keep canonical audio on desktop, preview cached copies; never sync a live SQLite database file. Provide explicit conflicts and change review.
2. Extract portable Rust library and analysis components into a library crate; build for iOS devices and simulator architectures with a small audited Swift bridge. Port cues, beat grids, smart playlists and waveform previews.
3. Implement bulk local-file relinking, offline sync, and iPad multi-column track editing; test USB export on disposable media and real supported hardware.

## Core smoke tests
On macOS:
```sh
swiftc -module-cache-path /tmp/rb-mobile-test-cache RecordboxMobile/Sources/LibraryModel.swift RecordboxMobile/Sources/CollectionXML.swift Tests/CoreTests.swift -o /tmp/rb-mobile-tests
/tmp/rb-mobile-tests
```

Upstream is MIT-licensed (Adam Sardo, 2026). Retain the upstream license and third-party notices for any future Rust or asset reuse. This mobile implementation uses its own native interface and the public XML interchange format.
