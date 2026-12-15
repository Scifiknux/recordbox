import Foundation

@main struct CoreTests {
    static func main() throws {
        let input = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DJ_PLAYLISTS Version="1.0.0">
          <COLLECTION Entries="2">
            <TRACK TrackID="12" Name="Night &amp; Day" Artist="Example" AverageBpm="126.5" Tonality="8A" TotalTime="305" Rating="204" Location="file://localhost/Music/night.mp3"/>
            <TRACK TrackID="99" Name="Afterglow" Artist="Example" AverageBpm="128" Tonality="9A" TotalTime="360" Location="file://localhost/Music/after.mp3"/>
          </COLLECTION>
          <PLAYLISTS><NODE Type="0" Name="ROOT"><NODE Type="0" Name="Gig"><NODE Type="1" Name="Opening" KeyType="0" Entries="2"><TRACK Key="99"/><TRACK Key="12"/></NODE></NODE></NODE></PLAYLISTS>
        </DJ_PLAYLISTS>
        """
        let imported = try CollectionXML.read(Data(input.utf8))
        precondition(imported.tracks.count == 2 && imported.playlists.count == 1)
        precondition(imported.tracks[0].title == "Night & Day" && imported.tracks[0].rating == 4)
        precondition(imported.tracks[0].bpm == 126.5 && imported.tracks[0].matches("night 8A"))
        precondition(imported.playlists[0].name == "Gig / Opening")
        precondition(imported.tracks(in: imported.playlists[0]).map(\.title) == ["Afterglow", "Night & Day"])

        var local = imported
        let id = local.playlists[0].id
        local.move(in: id, from: IndexSet(integer: 0), to: 2)
        precondition(local.tracks(in: local.playlists[0]).map(\.title) == ["Night & Day", "Afterglow"])
        local.add(local.tracks[0].id, to: id)
        precondition(local.playlists[0].trackIDs.count == 2)
        local.tracks[0].notes = "Mobile edit"
        local.merge(try CollectionXML.read(Data(input.utf8)))
        precondition(local.tracks.count == 2 && local.tracks[0].notes == "Mobile edit")
        precondition(local.playlists.count == 2 && local.playlists[1].name == "Gig / Opening (2)")
        precondition(local.addPlaylist("  ") == nil)
        let added = local.addPlaylist("New")!
        local.add(local.tracks[0].id, to: added)
        precondition(local.playlists.last?.trackIDs == [local.tracks[0].id])

        let (export, omitted) = CollectionXML.write(playlist: local.playlists[0], library: local)
        precondition(omitted == 0)
        let roundtrip = try CollectionXML.read(export)
        precondition(roundtrip.tracks(in: roundtrip.playlists[0]).map(\.title) == ["Night & Day", "Afterglow"])
        precondition(roundtrip.tracks[0].notes == "Mobile edit")
        let demo = Library.example
        precondition(CollectionXML.write(playlist: demo.playlists[0], library: demo).1 == 4)

        let persisted = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(local))
        precondition(persisted == local)

        do {
            _ = try CollectionXML.read(Data("<not-a-collection/>".utf8))
            fatalError("Accepted unsupported XML")
        } catch CollectionError.unsupported {}
        try verifySync()
        print("PASS: XML import/export, order, search, rating, deduplication, safe reimport, local-only export, playlist edits, JSON round trip and unsupported XML")
    }

    static func verifySync() throws {
        let source = UUID()
        let a = SyncTrack(id: UUID(), location: "file:///Music/night.mp3", title: "Night", artist: "Example",
                          album: "", genre: "House", bpm: 126, key: "8A", duration: 300, rating: 3, notes: "")
        let b = SyncTrack(id: UUID(), location: "file:///Music/day.mp3", title: "Day", artist: "Example",
                          album: "", genre: "House", bpm: 128, key: "9A", duration: 330, rating: 0, notes: "")
        let c = SyncTrack(id: UUID(), location: "file:///Music/dusk.mp3", title: "Dusk", artist: "Example",
                          album: "", genre: "", bpm: nil, key: "", duration: 350, rating: 0, notes: "")
        let pl = SyncPlaylist(id: UUID(), name: "Gig / Opening", trackIDs: [a.id, b.id, c.id])
        func manifest(_ tracks: [SyncTrack], _ playlists: [SyncPlaylist]) -> SyncManifest {
            SyncManifest(version: 1, libraryID: source, tracks: tracks, playlists: playlists, skippedSmartPlaylists: 1)
        }

        // A pre-existing XML track is matched despite URI spelling differences.
        var existing = Track(title: "Night", artist: "Example", genre: "House", bpm: 126, key: "8A", duration: 300,
                             rating: 3, sourceLocation: "file://localhost/Music/night.mp3", localFile: "local.mp3")
        existing.notes = "Pre-sync note"
        var library = Library(tracks: [existing])
        let first = try library.pull(manifest([a,b,c], [pl]))
        precondition(first.addedTracks == 2 && first.matchedTracks == 1 && first.addedPlaylists == 1)
        precondition(library.tracks.count == 3 && library.tracks.first?.localFile == "local.mp3")
        precondition(library.tracks.first?.notes == "Pre-sync note")
        let localPlaylistID = library.playlists[0].id
        let localIDs = library.playlists[0].trackIDs
        precondition(localIDs.first == existing.id)
        let second = try library.pull(manifest([a,b,c], [pl]))
        precondition(second.addedTracks == 0 && second.addedPlaylists == 0 && second.conflicts.isEmpty)
        precondition(library.playlists[0].id == localPlaylistID && library.playlists[0].trackIDs == localIDs)

        // A local and desktop edit can coexist on separate fields.
        library.tracks[0].rating = 5
        library.tracks[0].notes = "Mobile mixing note"
        var updated = a
        updated.rating = 1
        updated.title = "Night (Updated)"
        updated.notes = "Desktop note"
        // A playlist edited on both devices keeps the mobile ordering and takes the remote rename.
        library.move(in: localPlaylistID, from: IndexSet(integer: 0), to: 3)
        let mobileOrder = library.playlists[0].trackIDs
        var renamed = pl
        renamed.name = "Gig / Warmup"
        renamed.trackIDs = [c.id, a.id, b.id]
        let third = try library.pull(manifest([updated,b,c], [renamed]))
        precondition(third.updatedTracks == 1 && third.updatedPlaylists == 1 && third.conflicts.count == 2)
        precondition(library.tracks[0].rating == 5 && library.tracks[0].title == "Night (Updated)" && library.tracks[0].notes == "Mobile mixing note")
        precondition(library.tracks[0].localFile == "local.mp3")
        precondition(library.playlists[0].name == renamed.name && library.playlists[0].trackIDs == mobileOrder)

        // With no local edits, desktop updates are automatically applied.
        var transfer = b
        transfer.rating = 4
        _ = try library.pull(manifest([updated, transfer, c], [renamed]))
        precondition(library.tracks.first { $0.title == "Day" }?.rating == 4)
        // A locally deleted playlist is not re-created on the next pull.
        library.playlists.removeAll()
        let deletion = try library.pull(manifest([updated, transfer, c], [renamed]))
        precondition(deletion.locallyDeletedPlaylists == 1 && library.playlists.isEmpty)
        let removed = try library.pull(manifest([updated, transfer], []))
        precondition(removed.retainedDesktopDeletions == 1 && library.tracks.count == 3)

        let saved = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(library))
        precondition(saved == library)
        // Old 0.1 JSON has no sync state.
        let oldJSON = Data("{\"tracks\":[],\"playlists\":[]}".utf8)
        let old = try JSONDecoder().decode(Library.self, from: oldJSON)
        precondition(old.syncStates == nil)

        let invalid = SyncManifest(version: 1, libraryID: source, tracks: [a,a], playlists: [], skippedSmartPlaylists: 0)
        let before = library
        do { _ = try library.pull(invalid); fatalError("Accepted duplicate remote track IDs") }
        catch SyncError.invalidManifest {}
        precondition(before == library)

        if CommandLine.arguments.count > 1 {
            let snapshot = try SyncManifest.decode(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
            var fromDesktop = Library()
            _ = try fromDesktop.pull(snapshot)
            precondition(fromDesktop.tracks.count == snapshot.tracks.count)
            precondition(fromDesktop.playlists.count == snapshot.playlists.count)
            print("PASS: desktop-generated JSON decoded and merged by Swift")
        }
        print("PASS: repeat sync, XML matching, three-way field and playlist conflicts, local/remote deletions, old library decoding and invalid snapshot rejection")
    }

}
