import Foundation

@main struct CoreTests {
    static func main() throws {
        let memory = CuePoint(seconds: 2.123, name: "Original memory")
        let originalHot = CuePoint(seconds: 5, hotSlot: 0, loopEnd: 8)
        let otherHot = CuePoint(seconds: 12, hotSlot: 1)
        let live = CuePoint.recording([memory, originalHot, otherHot], seconds: 7.345, hotSlot: 0)
        precondition(live.contains(memory) && live.contains(otherHot) && !live.contains(originalHot))
        precondition(live.first(where: { $0.hotSlot == 0 })?.seconds == 7.345)
        let paused = CuePoint.recording(live, seconds: 9.876, hotSlot: nil)
        precondition(paused.count == 4 && paused.contains(where: { $0.seconds == 9.876 && $0.hotSlot == nil }))
        precondition(CuePoint.recording(paused, seconds: .nan, hotSlot: 0) == paused)
        let initial = BeatGrid(bpm: 120, downbeat: 0.2)
        let firstAnchor = initial.adding(beat: 4, seconds: 2.2)!
        let corrected = firstAnchor.adding(beat: 240, seconds: 121.3)!
        precondition(corrected.time(for: 0) == 0.2 && corrected.time(for: 4) == 2.2)
        precondition(abs(corrected.time(for: 240) - 121.3) < 0.0001)
        precondition(abs(corrected.beat(at: corrected.time(for: 120)) - 120) < 0.0001)
        precondition(corrected.time(for: 120) > initial.time(for: 120))
        let following = corrected.addingTap(seconds: 121.8, previous: .init(beat: 240, seconds: 121.3))!
        precondition(following.1.beat == 241)
        precondition(corrected.addingTap(seconds: 121.32, previous: .init(beat: 240, seconds: 121.3)) == nil)
        precondition(corrected.adding(beat: 241, seconds: 121.31) == nil)
        let smoothed = corrected.adding(beat: 240, seconds: 121.32)!.adding(beat: 240, seconds: 121.28)!
        precondition(abs(smoothed.time(for: 240) - 121.3) < 0.0001)
        let legacyGrid = try JSONDecoder().decode(BeatGrid.self, from: Data("{\"bpm\":120,\"downbeat\":0.2,\"machineAligned\":false}".utf8))
        precondition(legacyGrid.valid && legacyGrid.time(for: 4) == 2.2)
        var global = BeatGrid(bpm: 119.5, downbeat: 0.2)
        for beat in [0, 1, 2, 3, 60, 61, 62, 120, 121] {
            let jitter = beat % 2 == 0 ? 0.018 : -0.018
            global = global.adding(beat: beat, seconds: 0.2 + Double(beat) * 0.5 + jitter)!
        }
        global = global.adding(beat: 40, seconds: 20.45)!.fittingSteadyTempo()
        precondition(global.steadyTempo == true && abs(global.bpm - 120) < 0.15)
        precondition(abs(global.time(for: 160) - 80.2) < 0.05)
        let locked = global.settingFirstBeat(at: 30.2)!
        precondition(abs(locked.time(for: 0) - 30.2) < 0.00001 && locked.firstBeatSeconds == 30.2)
        precondition(abs(locked.time(for: 100) - 80.2) < 0.05)
        var stableAnalysis = TrackAnalysis(bpm: 120, tempoStrength: 0.9, key: nil, keyStrength: 0, sections: [], analyzedDuration: 180)
        stableAnalysis.tempoRegions = [.init(seconds: 0, bpm: 120, strength: 0.9), .init(seconds: 60, bpm: 60, strength: 0.9), .init(seconds: 120, bpm: 120, strength: 0.9)]
        precondition(stableAnalysis.tempoSpread(reference: 120) == 0)
        stableAnalysis.tempoRegions?[2].bpm = 125
        precondition(stableAnalysis.tempoSpread(reference: 120) == 5)
        stableAnalysis.tempoRegions?[2].strength = 0.2
        precondition(stableAnalysis.tempoSpread(reference: 120) == nil)
        var syncSource = Track(title: "Sync source", key: "8A", notes: "new notes", cues: [CuePoint(seconds: 1), CuePoint(seconds: 2, hotSlot: 0)], tags: "new tag", playCount: 3)
        syncSource.beatGrid = BeatGrid(bpm: 120, downbeat: 0)
        let targetCue = CuePoint(seconds: 9, hotSlot: 0)
        let syncTarget = Track(title: "target", key: "9B", notes: "keep notes", localFile: "keep.mp3", cues: [targetCue], tags: "keep tag", playCount: 17)
        var fields = USBSyncFields(); fields.hotCues = false; fields.key = false; fields.playCount = false; fields.tags = false
        let selectivelySynced = fields.applying(syncSource, to: syncTarget)
        precondition(selectivelySynced.localFile == "keep.mp3" && selectivelySynced.key == "9B" && selectivelySynced.playCount == 17)
        precondition(selectivelySynced.cues?.contains(targetCue) == true && selectivelySynced.cues?.contains(where: { $0.seconds == 1 }) == true)
        precondition(selectivelySynced.notes == "keep notes" && selectivelySynced.tags == "keep tag")
        var syncProfile = USBSyncProfile(); syncProfile.fields = fields
        let payload = syncProfile.preparationTrack(syncSource)
        precondition(payload.key.isEmpty && payload.playCount == nil && payload.cues?.allSatisfy({ $0.hotSlot == nil }) == true)
        var playlistSource = Library(); playlistSource.tracks = [syncSource, syncTarget]
        let chosen = Playlist(name: "Chosen", trackIDs: [syncSource.id, syncSource.id])
        playlistSource.playlists = [chosen, Playlist(name: "Other", trackIDs: [syncTarget.id])]
        syncProfile.playlistIDs = [chosen.id]
        precondition(syncProfile.selectedTrackIDs(in: playlistSource) == [syncSource.id])
        precondition(syncProfile.selectedLibrary(playlistSource).playlists.count == 1)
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

        var batch = imported
        let batchIDs = Set(batch.tracks.map(\.id))
        let otherPlaylist = batch.addPlaylist("Keep membership")!
        for track in batch.tracks { batch.add(track.id, to: otherPlaylist) }
        batch.removeTracks(batchIDs, from: batch.playlists[0].id)
        precondition(batch.tracks.count == 2 && batch.playlists[0].trackIDs.isEmpty)
        precondition(Set(batch.playlists[1].trackIDs) == batchIDs)
        let removed = batch.tracks[0].id
        batch.removeTracks([removed])
        precondition(batch.tracks.count == 1 && !batch.playlists[1].trackIDs.contains(removed))
        precondition(batch.playlists[1].trackIDs == [batch.tracks[0].id])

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
        precondition(PlaylistDrag.isRemovalSwipe(x: -100, y: 5))
        precondition(!PlaylistDrag.isRemovalSwipe(x: 100, y: 5))
        precondition(!PlaylistDrag.isRemovalSwipe(x: -70, y: 100))
        precondition(!PlaylistDrag.isRemovalSwipe(x: .nan, y: 0))
        precondition(PlaylistDrag.destination(from: 0, dropY: 130, rowCenters: [0: 25, 1: 75, 2: 125]) == 3)
        precondition(PlaylistDrag.destination(from: 2, dropY: 0, rowCenters: [0: 25, 1: 75, 2: 125]) == 0)
        precondition(PlaylistDrag.destination(from: 0, dropY: .nan, rowCenters: [0: 25, 1: 75]) == nil)
        precondition(PlaylistDrag.destination(from: 0, dropY: 30, rowCenters: [0: 25]) == nil)
        var playlistRemoval = demo
        let selectedTrack = demo.tracks[0].id
        let selectedPlaylist = demo.playlists[0].id
        let secondPlaylist = Playlist(name: "Keep", trackIDs: [selectedTrack])
        playlistRemoval.playlists.append(secondPlaylist)
        playlistRemoval.playlists[0].trackIDs.append(selectedTrack)
        playlistRemoval.removeTrack(selectedTrack, from: selectedPlaylist)
        precondition(playlistRemoval.tracks == demo.tracks)
        precondition(playlistRemoval.playlists[0].trackIDs == demo.playlists[0].trackIDs.filter { $0 != selectedTrack })
        precondition(playlistRemoval.playlists[1] == secondPlaylist)
        let unchangedRemoval = playlistRemoval
        playlistRemoval.removeTrack(selectedTrack, from: UUID())
        precondition(playlistRemoval == unchangedRemoval)
        var removable = demo
        let removedID = removable.tracks[0].id
        let retainedTracks = removable.tracks.filter { $0.id != removedID }
        removable.playlists[0].trackIDs.append(removedID)
        removable.removeTrack(removedID)
        precondition(removable.tracks == retainedTracks)
        precondition(removable.playlists.allSatisfy { !$0.trackIDs.contains(removedID) })
        let afterRemoval = removable
        removable.removeTrack(UUID())
        precondition(removable == afterRemoval)
        let restoredRemoval = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(removable))
        precondition(restoredRemoval == removable)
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
