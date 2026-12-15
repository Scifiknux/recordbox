import Foundation

struct Track: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var artist = ""
    var album = ""
    var genre = ""
    var bpm: Double?
    var key = ""
    var duration: Double = 0
    var rating = 0
    var notes = ""
    var sourceLocation: String?
    var localFile: String?
    var sourceTrackID: String?

    var durationLabel: String {
        guard duration.isFinite, duration >= 0, duration < Double(Int.max) else { return "—" }
        let seconds = Int(duration)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
    var bpmLabel: String { bpm.map { $0.formatted(.number.precision(.fractionLength(0...1))) } ?? "—" }
    func matches(_ query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace)
        let text = [title, artist, album, genre, key, bpmLabel, notes].joined(separator: " ")
        return terms.allSatisfy { text.localizedStandardContains(String($0)) }
    }
}

struct Playlist: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var trackIDs: [UUID] = []
}

struct Library: Codable, Equatable {
    var tracks: [Track] = []
    var playlists: [Playlist] = []
    // Optional for backward-compatible decoding of the 0.1 library.
    var syncStates: [SyncState]?

    mutating func addPlaylist(_ name: String) -> UUID? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let playlist = Playlist(name: name)
        playlists.append(playlist)
        return playlist.id
    }
    mutating func add(_ trackID: UUID, to playlistID: UUID) {
        guard tracks.contains(where: { $0.id == trackID }),
              let index = playlists.firstIndex(where: { $0.id == playlistID }),
              !playlists[index].trackIDs.contains(trackID) else { return }
        playlists[index].trackIDs.append(trackID)
    }
    func tracks(in playlist: Playlist) -> [Track] {
        let map = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return playlist.trackIDs.compactMap { map[$0] }
    }
    mutating func move(in playlistID: UUID, from offsets: IndexSet, to destination: Int) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        var ids = playlists[i].trackIDs
        guard offsets.allSatisfy({ ids.indices.contains($0) }), (0...ids.count).contains(destination) else { return }
        let moved = offsets.map { ids[$0] }
        let adjustment = offsets.filter { $0 < destination }.count
        for index in offsets.reversed() { ids.remove(at: index) }
        ids.insert(contentsOf: moved, at: destination - adjustment)
        playlists[i].trackIDs = ids
    }
    mutating func merge(_ imported: Library) {
        var map: [UUID: UUID] = [:]
        for track in imported.tracks {
            if let path = track.sourceLocation, !path.isEmpty,
               let existing = tracks.first(where: { $0.sourceLocation == path }) {
                map[track.id] = existing.id
            } else {
                tracks.append(track)
                map[track.id] = track.id
            }
        }
        // Import a new playlist snapshot rather than overwrite mobile edits.
        for original in imported.playlists {
            var playlist = original
            playlist.trackIDs = original.trackIDs.compactMap { map[$0] }
            let base = original.name
            var suffix = 2
            while playlists.contains(where: { $0.name == playlist.name }) {
                playlist.name = "\(base) (\(suffix))"
                suffix += 1
            }
            playlists.append(playlist)
        }
    }

    static var example: Library {
        let tracks = [
            Track(title: "High Altitude", artist: "Example Artist", genre: "Melodic House", bpm: 122, key: "8A", duration: 372, rating: 4),
            Track(title: "Blue Hour", artist: "Example Artist", genre: "Deep House", bpm: 124, key: "9A", duration: 361, rating: 3),
            Track(title: "Afterglow", artist: "Example Artist", genre: "Progressive House", bpm: 125, key: "9B", duration: 420, rating: 5),
            Track(title: "Northbound", artist: "Example Artist", genre: "House", bpm: 126, key: "10A", duration: 348),
            Track(title: "Night Signal", artist: "Example Artist", genre: "Tech House", bpm: 128, key: "10B", duration: 402),
            Track(title: "First Light", artist: "Example Artist", genre: "Melodic House", bpm: 123, key: "8B", duration: 390)
        ]
        return Library(tracks: tracks, playlists: [Playlist(name: "Example / Opening Set", trackIDs: tracks.prefix(4).map(\.id))])
    }
}
