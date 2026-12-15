import Foundation

/// Versioned interchange between the desktop companion and the mobile app.
/// No executable instructions, credentials or audio data are accepted in a manifest.
struct SyncManifest: Codable, Equatable {
    let version: Int
    let libraryID: UUID
    let tracks: [SyncTrack]
    let playlists: [SyncPlaylist]
    let skippedSmartPlaylists: Int
    var skippedUnsupportedTracks: Int? = nil
}

struct SyncTrack: Codable, Equatable, Identifiable {
    let id: UUID
    let location: String
    var title: String
    var artist: String
    var album: String
    var genre: String
    var bpm: Double?
    var key: String
    var duration: Double
    var rating: Int
    var notes: String

    func makeTrack() -> Track {
        Track(title: title, artist: artist, album: album, genre: genre, bpm: bpm, key: key,
              duration: duration, rating: rating, notes: notes, sourceLocation: location)
    }
}

struct SyncPlaylist: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var trackIDs: [UUID]
}

struct SyncState: Codable, Equatable {
    let libraryID: UUID
    var trackLinks: [UUID: SyncTrackLink] = [:]
    var playlistLinks: [UUID: SyncPlaylistLink] = [:]
    var lastReport: SyncReport?
}
struct SyncTrackLink: Codable, Equatable {
    let localID: UUID
    var baseline: SyncTrack
}
struct SyncPlaylistLink: Codable, Equatable {
    let localID: UUID
    var baselineName: String
    var baselineTracks: [UUID]
}
struct SyncReport: Codable, Equatable {
    var at = Date()
    var addedTracks = 0
    var updatedTracks = 0
    var addedPlaylists = 0
    var updatedPlaylists = 0
    var matchedTracks = 0
    var locallyDeletedPlaylists = 0
    var retainedDesktopDeletions = 0
    var skippedSmartPlaylists = 0
    var skippedUnsupportedTracks = 0
    var conflicts: [String] = []
}

enum SyncError: LocalizedError {
    case incompatible, invalidManifest, tooLarge, invalidPairing, serverRejected(Int)
    var errorDescription: String? {
        switch self {
        case .incompatible: return "This desktop sync format is not supported. Update both apps."
        case .invalidManifest: return "The desktop library snapshot contains invalid or inconsistent records."
        case .tooLarge: return "The library snapshot exceeds the 32 MB limit."
        case .invalidPairing: return "The pairing code is not valid. Copy a fresh code from the desktop companion."
        case .serverRejected(let code): return "The desktop companion returned HTTP \(code). Check the pairing code and server."
        }
    }
}

extension SyncManifest {
    static let maxBytes = 32 * 1024 * 1024

    static func decode(_ data: Data) throws -> SyncManifest {
        guard data.count <= maxBytes else { throw SyncError.tooLarge }
        let decoded = try JSONDecoder().decode(Self.self, from: data)
        try decoded.validate()
        return decoded
    }
    func validate() throws {
        guard version == 1 else { throw SyncError.incompatible }
        guard tracks.count <= 100_000, playlists.count <= 10_000, skippedSmartPlaylists >= 0, (skippedUnsupportedTracks ?? 0) >= 0,
              Set(tracks.map(\.id)).count == tracks.count,
              Set(playlists.map(\.id)).count == playlists.count,
              Set(tracks.map { normalizedLocation($0.location) }).count == tracks.count else {
            throw SyncError.invalidManifest
        }
        let remoteIDs = Set(tracks.map(\.id))
        guard everyTrackValid, playlists.allSatisfy({
            !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            $0.trackIDs.allSatisfy { remoteIDs.contains($0) }
        }) else { throw SyncError.invalidManifest }
    }
    private var everyTrackValid: Bool {
        tracks.allSatisfy { t in
            URL(string: t.location)?.isFileURL == true &&
            !t.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            t.duration.isFinite && t.duration >= 0 &&
            (t.bpm.map { $0.isFinite && $0 > 0 } ?? true) &&
            (0...5).contains(t.rating)
        }
    }
}

/// Compare URI spelling without opening or resolving the desktop's file.
private func normalizedLocation(_ location: String) -> String {
    if let url = URL(string: location), url.isFileURL {
        let host = url.host?.lowercased() ?? ""
        let prefix = (host.isEmpty || host == "localhost") ? "" : "//" + host
        return prefix + url.standardizedFileURL.path
    }
    return location
}

extension Library {
    /// A three-way pull: compare desktop values with the last imported baseline.
    /// Phone/tablet edits win conflicts; desktop deletions never cascade to local data.
    /// The caller commits the entire result and its baseline together.
    mutating func pull(_ manifest: SyncManifest) throws -> SyncReport {
        try manifest.validate()
        var report = SyncReport()
        report.skippedSmartPlaylists = manifest.skippedSmartPlaylists
        report.skippedUnsupportedTracks = manifest.skippedUnsupportedTracks ?? 0
        var states = syncStates ?? []
        let stateIndex = states.firstIndex { $0.libraryID == manifest.libraryID }
        var state = stateIndex.map { states[$0] } ?? SyncState(libraryID: manifest.libraryID)
        let linkedTracks = Set(states.flatMap { $0.trackLinks.values.map(\.localID) })
        var linkedPlaylists = Set(states.flatMap { $0.playlistLinks.values.map(\.localID) })
        var trackIndex = Dictionary(tracks.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        var playlistIndex = Dictionary(playlists.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        // Existing XML tracks may be linked by a matching original file URI, but never link a track from another source.
        var unlinkedPathIndex: [String: Int] = [:]
        for (i, track) in tracks.enumerated() where !linkedTracks.contains(track.id) {
            if let path = track.sourceLocation, !path.isEmpty {
                let location = normalizedLocation(path)
                if unlinkedPathIndex[location] == nil { unlinkedPathIndex[location] = i }
            }
        }

        func choose<T: Equatable>(_ local: T, _ old: T, _ remote: T,
                                  name: String, fields: inout [String]) -> T {
            if local == old { return remote }
            if local != remote && old != remote { fields.append(name) }
            return local
        }
        for incoming in manifest.tracks {
            if let link = state.trackLinks[incoming.id], let i = trackIndex[link.localID] {
                let old = link.baseline
                let original = tracks[i]
                var track = original
                var fields: [String] = []
                track.title = choose(track.title, old.title, incoming.title, name: "title", fields: &fields)
                track.artist = choose(track.artist, old.artist, incoming.artist, name: "artist", fields: &fields)
                track.album = choose(track.album, old.album, incoming.album, name: "album", fields: &fields)
                track.genre = choose(track.genre, old.genre, incoming.genre, name: "genre", fields: &fields)
                track.bpm = choose(track.bpm, old.bpm, incoming.bpm, name: "BPM", fields: &fields)
                track.key = choose(track.key, old.key, incoming.key, name: "key", fields: &fields)
                track.duration = choose(track.duration, old.duration, incoming.duration, name: "duration", fields: &fields)
                track.rating = choose(track.rating, old.rating, incoming.rating, name: "rating", fields: &fields)
                track.notes = choose(track.notes, old.notes, incoming.notes, name: "notes", fields: &fields)
                tracks[i] = track
                if original != track { report.updatedTracks += 1 }
                if !fields.isEmpty { report.conflicts.append("\(track.title): kept mobile \(fields.joined(separator: ", "))") }
                state.trackLinks[incoming.id]?.baseline = incoming
            } else if state.trackLinks[incoming.id] == nil {
                let location = normalizedLocation(incoming.location)
                if let i = unlinkedPathIndex.removeValue(forKey: location) {
                    // There is no known common ancestor; don't overwrite existing mobile metadata.
                    let local = tracks[i]
                    var differing: [String] = []
                    if local.title != incoming.title { differing.append("title") }
                    if local.artist != incoming.artist { differing.append("artist") }
                    if local.album != incoming.album { differing.append("album") }
                    if local.genre != incoming.genre { differing.append("genre") }
                    if local.bpm != incoming.bpm { differing.append("BPM") }
                    if local.key != incoming.key { differing.append("key") }
                    if local.duration != incoming.duration { differing.append("duration") }
                    if local.rating != incoming.rating { differing.append("rating") }
                    if local.notes != incoming.notes { differing.append("notes") }
                    if !differing.isEmpty { report.conflicts.append("\(local.title): retained existing mobile \(differing.joined(separator: ", "))") }
                    state.trackLinks[incoming.id] = SyncTrackLink(localID: local.id, baseline: incoming)
                    report.matchedTracks += 1
                } else {
                    let track = incoming.makeTrack()
                    trackIndex[track.id] = tracks.count
                    tracks.append(track)
                    state.trackLinks[incoming.id] = SyncTrackLink(localID: track.id, baseline: incoming)
                    report.addedTracks += 1
                }
            }
        }

        // Treat memberships as ordered lists, including duplicate occurrences.
        for incoming in manifest.playlists {
            let localTracks = incoming.trackIDs.compactMap { state.trackLinks[$0]?.localID }
                .filter { trackIndex[$0] != nil }
            if let link = state.playlistLinks[incoming.id] {
                if let i = playlistIndex[link.localID] {
                    let original = playlists[i]
                    var fields: [String] = []
                    playlists[i].name = choose(original.name, link.baselineName, incoming.name, name: "name", fields: &fields)
                    playlists[i].trackIDs = choose(original.trackIDs, link.baselineTracks, localTracks, name: "track order/membership", fields: &fields)
                    if playlists[i] != original { report.updatedPlaylists += 1 }
                    if !fields.isEmpty { report.conflicts.append("\(playlists[i].name): kept mobile \(fields.joined(separator: ", "))") }
                } else {
                    // A locally deleted playlist remains deleted on subsequent pulls.
                    report.locallyDeletedPlaylists += 1
                }
                state.playlistLinks[incoming.id]?.baselineName = incoming.name
                state.playlistLinks[incoming.id]?.baselineTracks = localTracks
            } else {
                let matches = playlists.filter { !linkedPlaylists.contains($0.id) &&
                    $0.name == incoming.name && $0.trackIDs == localTracks }
                let local: Playlist
                if matches.count == 1 { local = matches[0] }
                else {
                    let base = incoming.name
                    var name = base
                    var n = 2
                    while playlists.contains(where: { $0.name == name }) { name = "\(base) (\(n))"; n += 1 }
                    local = Playlist(name: name, trackIDs: localTracks)
                    playlistIndex[local.id] = playlists.count
                    playlists.append(local)
                    report.addedPlaylists += 1
                }
                linkedPlaylists.insert(local.id)
                // A disambiguated name is a local presentation choice; keep it until a future user edit.
                state.playlistLinks[incoming.id] = SyncPlaylistLink(localID: local.id, baselineName: incoming.name, baselineTracks: localTracks)
            }
        }

        let currentTracks = Set(manifest.tracks.map(\.id))
        let currentLists = Set(manifest.playlists.map(\.id))
        report.retainedDesktopDeletions =
            state.trackLinks.filter { !currentTracks.contains($0.key) && trackIndex[$0.value.localID] != nil }.count +
            state.playlistLinks.filter { !currentLists.contains($0.key) && playlistIndex[$0.value.localID] != nil }.count
        state.lastReport = report
        if let stateIndex { states[stateIndex] = state }
        else { states.append(state) }
        syncStates = states
        return report
    }
}
