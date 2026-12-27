import Foundation

/// Only declarations read from a USB catalog/analysis file populate this snapshot.
/// App analysis and manual edits never modify it.
struct ConfirmedAnalysis: Codable, Hashable, Sendable {
    var bpm: Double?
    var key: String
    var grid: BeatGrid?
}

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
    var usbRelativePath: String?
    var analysisRelativePath: String?
    var cues: [CuePoint]?
    var audioAnalysis: TrackAnalysis?
    var tags: String?
    var transferHash: String?
    var playCount: Int?
    var beatGrid: BeatGrid?
    var manualBeatGrid: Bool?
    var hasManualBeatGrid: Bool {
        guard let beatGrid else { return false }
        // Earlier versions already recorded explicit BPM locks and tap samples.
        return manualBeatGrid == true || beatGrid.manualBPM != nil ||
            (manualBeatGrid == nil && (beatGrid.firstBeatSeconds != nil || beatGrid.points.contains { $0.samples != nil }))
    }
    var confirmedAnalysis: ConfirmedAnalysis?
    var hardwareRevision: String?
    var hardwareWaveformFile: String?
    var useLocalWaveform: Bool?
    var suggestedBeatGrid: BeatGrid?
    var preparationGrid: BeatGrid? { beatGrid ?? suggestedBeatGrid }

    var preparationBPM: Double? {
        if let grid = beatGrid, grid.valid { return grid.bpm }
        return bpm ?? audioAnalysis?.bpm
    }
    var preparationKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (audioAnalysis?.key ?? "") : key }
    var estimatedBPM: Bool { beatGrid == nil && bpm == nil && audioAnalysis?.bpm != nil }
    var estimatedKey: Bool { key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && audioAnalysis?.key != nil }


    var durationLabel: String {
        guard duration.isFinite, duration >= 0, duration < Double(Int.max) else { return "—" }
        let seconds = Int(duration)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
    var bpmLabel: String { preparationBPM.map { $0.formatted(.number.precision(.fractionLength(0...1))) } ?? "—" }
    func matches(_ query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace)
        let text = [title, artist, album, genre, preparationKey, bpmLabel, notes, tags ?? ""].joined(separator: " ")
        return terms.allSatisfy { text.localizedStandardContains(String($0)) }
    }
}

/// Local estimates only; never serialized into a Rekordbox database or ANLZ file.
struct TrackAnalysis: Codable, Hashable {
    var version = 1
    var bpm: Double?
    var tempoStrength: Double
    var key: String?
    var keyStrength: Double
    var sections: [Double]
    var analyzedDuration: Double
    var preliminary: Bool?
    var sampleStart: Double?
    var tempoRegions: [TempoRegion]?
    var beatPhase: Double?
    struct TempoRegion: Codable, Hashable { var seconds: Double; var bpm: Double; var strength: Double }
    func tempoSpread(reference: Double) -> Double? {
        let values = (tempoRegions ?? []).filter { $0.strength >= 0.6 }.map { region in
            [region.bpm / 2, region.bpm, region.bpm * 2].filter { (30...300).contains($0) }.min { abs($0 - reference) < abs($1 - reference) } ?? region.bpm
        }
        guard values.count >= 3 else { return nil }; return (values.max() ?? 0) - (values.min() ?? 0)
    }
}

struct CuePoint: Identifiable, Codable, Hashable {
    var id = UUID()
    var seconds: Double
    /// nil is a memory cue, 0...7 are hot cues A...H.
    var hotSlot: Int?
    var name = ""
    var loopEnd: Double?
}

struct Playlist: Identifiable, Codable, Hashable {
    var id = UUID()
    var transferIdentity: String?
    var name: String
    var trackIDs: [UUID] = []
}

enum PlaylistDrag {
    static func isRemovalSwipe(x: Double, y: Double) -> Bool {
        x.isFinite && y.isFinite && x < -60 && abs(x) > abs(y) * 1.5
    }
    static func destination(from index: Int, dropY: Double, rowCenters: [Int: Double]) -> Int? {
        guard dropY.isFinite, !rowCenters.isEmpty else { return nil }
        let rows = rowCenters.filter { $0.key != index && $0.value.isFinite }.sorted { $0.value < $1.value }
        guard !rows.isEmpty else { return nil }
        return rows.first(where: { dropY < $0.value })?.key ?? ((rows.map(\.key).max() ?? index) + 1)
    }
}

struct Library: Codable, Equatable {
    var playerSessions: [PlayerSession]?
    var secondaryRatings: [String:Int]?
    var tracks: [Track] = []
    var playlists: [Playlist] = []
    // Optional for backward-compatible decoding of the 0.1 library.
    var syncStates: [SyncState]?
    var hardwareCueConflicts: [HardwareCueConflict]?

    mutating func removeTrack(_ id: UUID) {
        removeTracks([id])
    }

    mutating func removeTrack(_ id: UUID, from playlistID: UUID) {
        removeTracks([id], from: playlistID)
    }

    mutating func removeTracks(_ ids: Set<UUID>, from playlistID: UUID? = nil) {
        if let playlistID {
            guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
            playlists[index].trackIDs.removeAll { ids.contains($0) }
        } else {
            tracks.removeAll { ids.contains($0.id) }
            hardwareCueConflicts?.removeAll { ids.contains($0.trackID) }
            for index in playlists.indices { playlists[index].trackIDs.removeAll { ids.contains($0) } }
        }
    }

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

/// Constant-tempo preparation grid; downbeat is the user-chosen bar-one anchor.
/// Kept in the app draft only, never exported as verified hardware analysis.
struct BeatGrid: Codable, Hashable, Sendable {
    var bpm: Double
    var downbeat: Double
    var machineAligned = false
    var alignmentScore: Double?
    var anchors: [BeatAnchor]?
    var steadyTempo: Bool?
    var firstBeatSeconds: Double?
    var manualBPM: Double?

    func overridingBPM(_ value:Double,firstBeat:Double?=nil) -> BeatGrid {
        let origin=firstBeat ?? firstBeatSeconds ?? downbeat
        var result=BeatGrid(bpm:value,downbeat:origin)
        result.steadyTempo=true;result.firstBeatSeconds=origin;result.manualBPM=value
        return result
    }

    var valid: Bool {
        guard bpm.isFinite, (30...300).contains(bpm), downbeat.isFinite, downbeat >= 0 else { return false }
        guard let anchors else { return true }
        guard !anchors.isEmpty, anchors.count <= 4096, anchors.allSatisfy({ $0.seconds.isFinite && $0.seconds >= 0 && abs(Double($0.beat)) < 10_000_000 }) else { return false }
        return zip(anchors, anchors.dropFirst()).allSatisfy { a, b in
            guard b.beat > a.beat else { return false }
            return (0.2...2).contains((b.seconds - a.seconds) / Double(b.beat - a.beat))
        }
    }

    struct BeatAnchor: Codable, Hashable, Sendable {
        var beat: Int
        var seconds: Double
        var samples: [Double]?
    }
    var points: [BeatAnchor] {
        guard let anchors, !anchors.isEmpty else { return [BeatAnchor(beat: 0, seconds: downbeat)] }
        return anchors
    }
    func time(for beat: Double) -> Double {
        if steadyTempo == true { return downbeat + beat * 60 / bpm }
        let p = points
        guard p.count > 1 else { return downbeat + beat * 60 / bpm }
        let upper = p.firstIndex { Double($0.beat) > beat } ?? (p.count - 1)
        let i = max(0, upper - 1), a = p[i], b = p[i + 1]
        return a.seconds + (beat - Double(a.beat)) * (b.seconds - a.seconds) / Double(b.beat - a.beat)
    }
    func beat(at seconds: Double) -> Double {
        if steadyTempo == true { return (seconds - downbeat) * bpm / 60 }
        let p = points
        guard p.count > 1 else { return (seconds - downbeat) * bpm / 60 }
        let upper = p.firstIndex { $0.seconds > seconds } ?? (p.count - 1)
        let i = max(0, upper - 1), a = p[i], b = p[i + 1]
        return Double(a.beat) + (seconds - a.seconds) * Double(b.beat - a.beat) / (b.seconds - a.seconds)
    }
    func bpm(at seconds: Double) -> Double {
        // Read the segment slope directly. Differencing two nearby timestamps
        // introduces position-dependent noise even on a constant grid.
        guard steadyTempo != true, let anchors, anchors.count > 1 else { return bpm }
        let upper = anchors.firstIndex { $0.seconds > seconds } ?? (anchors.count - 1)
        let i = max(0,upper-1), a = anchors[i], b = anchors[i+1]
        guard b.seconds > a.seconds, b.beat > a.beat else { return bpm }
        return 60 * (Double(b.beat)-Double(a.beat)) / (b.seconds-a.seconds)
    }
    func adding(beat: Int, seconds: Double, average: Bool = true) -> BeatGrid? {
        guard valid, seconds.isFinite, seconds >= 0, points.count < 4096 else { return nil }
        var result = self, p = points
        if let index = p.firstIndex(where: { $0.beat == beat }) {
            var samples = average ? (p[index].samples ?? [p[index].seconds]) : []
            samples.append(seconds); samples = Array(samples.suffix(5))
            let sorted = samples.sorted()
            let median = sorted.count % 2 == 0 ? (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2 : sorted[sorted.count / 2]
            p[index] = BeatAnchor(beat: beat, seconds: median, samples: samples)
        } else { p.append(BeatAnchor(beat: beat, seconds: seconds, samples: [seconds])) }
        p.sort { $0.beat < $1.beat }
        for (a, b) in zip(p, p.dropFirst()) {
            let period = (b.seconds - a.seconds) / Double(b.beat - a.beat)
            guard period.isFinite, (0.2...2).contains(period) else { return nil }
        }
        result.anchors = p
        // Keep bar identity and the initial anchor; later corrections reshape only nearby intervals.
        if let origin = p.first(where: { $0.beat == 0 }) { result.downbeat = origin.seconds }
        result.machineAligned = false; result.alignmentScore = nil
        return result
    }
    func addingTap(seconds: Double, previous: BeatAnchor?) -> (BeatGrid, BeatAnchor)? {
        guard valid, seconds.isFinite, seconds >= 0 else { return nil }
        let period = 60 / bpm(at: seconds)
        let number: Int
        if let previous, seconds > previous.seconds, seconds - previous.seconds < period * 1.8 {
            // Suppress duplicate/early accidental touches; keep the last good tap.
            guard (period * 0.65...period * 1.35).contains(seconds - previous.seconds) else { return nil }
            number = previous.beat + 1
        } else { number = Int(beat(at: seconds).rounded()) }
        guard let grid = adding(beat: number, seconds: seconds) else { return nil }
        return (grid, BeatAnchor(beat: number, seconds: seconds))
    }

    func fittingSteadyTempo() -> BeatGrid {
        if let manualBPM { return overridingBPM(manualBPM) }
        guard valid else { return self }
        let p = Array(points.suffix(128))
        var slopes = [Double]()
        for i in p.indices {
            for j in p.indices where j > i && p[j].beat - p[i].beat >= 2 {
                let slope = (p[j].seconds - p[i].seconds) / Double(p[j].beat - p[i].beat)
                if (0.2...2).contains(slope) { slopes.append(slope) }
            }
        }
        func median(_ values: [Double]) -> Double {
            let sorted = values.sorted(); guard !sorted.isEmpty else { return 0 }
            return sorted.count % 2 == 0 ? (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2 : sorted[sorted.count / 2]
        }
        var period = slopes.isEmpty ? 60 / bpm : median(slopes)
        var phase = firstBeatSeconds ?? median(p.map { $0.seconds - Double($0.beat) * period })
        // Robust reweighted regression shares evidence across distant tap groups.
        // A stray tap receives less weight than taps agreeing on one tempo.
        for _ in 0..<5 where p.count >= 2 {
            let residuals = p.map { abs($0.seconds - phase - Double($0.beat) * period) }
            let tolerance = max(0.045, min(period * 0.2, median(residuals) * 2))
            let weights = residuals.map { min(1, tolerance / max(0.00001, $0)) }
            let total = weights.reduce(0, +)
            if let locked = firstBeatSeconds {
                var numerator = 0.0, denominator = 0.0
                for (i, point) in p.enumerated() {
                    let x = Double(point.beat)
                    numerator += weights[i] * x * (point.seconds - locked); denominator += weights[i] * x * x
                }
                if denominator > 0 { period = numerator / denominator }; phase = locked
            } else {
                let xMean = zip(p, weights).reduce(0) { $0 + Double($1.0.beat) * $1.1 } / total
                let yMean = zip(p, weights).reduce(0) { $0 + $1.0.seconds * $1.1 } / total
                var numerator = 0.0, denominator = 0.0
                for (i, point) in p.enumerated() {
                    numerator += weights[i] * (Double(point.beat) - xMean) * (point.seconds - yMean)
                    denominator += weights[i] * pow(Double(point.beat) - xMean, 2)
                }
                if denominator > 0 { period = numerator / denominator }; phase = yMean - period * xMean
            }
        }
        guard period.isFinite, (0.2...2).contains(period), phase.isFinite else { return self }
        var result = self; result.bpm = 60 / period; result.downbeat = max(0, phase); result.steadyTempo = true
        return result
    }

    func settingFirstBeat(at seconds: Double) -> BeatGrid? {
        guard valid, seconds.isFinite, seconds >= 0 else { return nil }
        if let manualBPM { return overridingBPM(manualBPM,firstBeat:seconds) }
        let offset = Int(beat(at: seconds).rounded())
        var result = self
        result.anchors = points.filter { $0.beat != offset }.map {
            BeatAnchor(beat: $0.beat - offset, seconds: $0.seconds, samples: $0.samples)
        } + [BeatAnchor(beat: 0, seconds: seconds, samples: [seconds])]
        result.anchors?.sort { $0.beat < $1.beat }
        result.downbeat = seconds; result.firstBeatSeconds = seconds
        guard result.valid else { return nil }
        return result.fittingSteadyTempo()
    }

    static func tapped(_ times: [Double], fallbackBPM: Double?) -> BeatGrid? {
        guard let first = times.first, first.isFinite, first >= 0,
              times.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        if times.count == 1 {
            guard let fallbackBPM else { return nil }
            let grid = BeatGrid(bpm: fallbackBPM, downbeat: first)
            return grid.valid ? grid : nil
        }
        let intervals = zip(times.dropFirst(), times).map(-)
        guard intervals.allSatisfy({ (0.2...2).contains($0) }) else { return nil }
        // Least-squares slope reduces human tap jitter without moving the chosen downbeat.
        let n = Double(times.count), meanX = (n - 1) / 2
        let meanY = times.reduce(0, +) / n
        var numerator = 0.0, denominator = 0.0
        for (index, time) in times.enumerated() {
            let x = Double(index) - meanX
            numerator += x * (time - meanY); denominator += x * x
        }
        let period = numerator / denominator
        guard period > 0, intervals.allSatisfy({ abs($0 - period) < period * 0.35 }) else { return nil }
        let grid = BeatGrid(bpm: 60 / period, downbeat: first)
        return grid.valid ? grid : nil
    }
}


extension CuePoint {
    static func recording(_ existing: [CuePoint], seconds: Double, hotSlot: Int?) -> [CuePoint] {
        guard seconds.isFinite, seconds >= 0, hotSlot == nil || (0..<8).contains(hotSlot!) else { return existing }
        var cues = existing
        if let hotSlot { cues.removeAll { $0.hotSlot == hotSlot } }
        cues.append(CuePoint(seconds: seconds, hotSlot: hotSlot, name: hotSlot == nil ? "Memory cue" : ""))
        return cues.sorted { $0.seconds < $1.seconds }
    }
}

struct USBSyncFields: Codable, Hashable {
    var metadata = true
    var memoryCues = true
    var hotCues = true
    var beatgrid = true
    var waveforms = true
    var key = true
    var playCount = true
    var tags = true
    func applying(_ source: Track, to target: Track,allowManualAnalysis:Bool=false) -> Track {
        var result = target
        if metadata {
            result.title = source.title; result.artist = source.artist; result.album = source.album
            result.genre = source.genre; result.bpm = source.preparationBPM; result.rating = source.rating
        }
        if key { result.key = source.preparationKey }
        if let confirmed = source.confirmedAnalysis {
            var saved = target.confirmedAnalysis ?? ConfirmedAnalysis(bpm: nil, key: "", grid: nil)
            if metadata, let bpm = confirmed.bpm { saved.bpm = bpm }
            if key { saved.key = confirmed.key }
            if beatgrid { saved.grid = confirmed.grid }
            result.confirmedAnalysis = saved
            if metadata || beatgrid { result.suggestedBeatGrid = nil }
        }
        if playCount, let count = source.playCount { result.playCount = count }
        if tags { result.tags = source.tags; result.notes = source.notes }
        if beatgrid { result.beatGrid = source.beatGrid; result.suggestedBeatGrid = source.suggestedBeatGrid }
        if metadata, let confirmed = source.confirmedAnalysis, confirmed.bpm != nil, confirmed.grid == nil,
           target.confirmedAnalysis?.grid == nil {
            // A new hardware tempo outranks a local fitted/estimated phase.
            result.beatGrid = nil; result.suggestedBeatGrid = nil
        }
        if waveforms, let file = source.hardwareWaveformFile { result.hardwareWaveformFile = file; result.useLocalWaveform = source.useLocalWaveform }
        if memoryCues || hotCues {
            let kept = (target.cues ?? []).filter { $0.hotSlot == nil ? !memoryCues : !hotCues }
            let incoming = (source.cues ?? []).filter { $0.hotSlot == nil ? memoryCues : hotCues }
            if source.cues != nil { result.cues = (kept + incoming).sorted { $0.seconds < $1.seconds } }
        }
        if source.confirmedAnalysis != nil,target.hasManualBeatGrid {
            if !allowManualAnalysis || !beatgrid {
                result.bpm=target.bpm;result.beatGrid=target.beatGrid;result.manualBeatGrid=target.manualBeatGrid
            } else if metadata || beatgrid { result.manualBeatGrid=nil }
        }
        return result
    }
}
struct USBSyncProfile: Codable, Hashable {
    var playlistIDs: Set<UUID> = []
    var entireLibrary = false
    var fields = USBSyncFields()
    var useSelectedData:Bool? = nil
    var selectsData:Bool { useSelectedData ?? (fields != USBSyncFields()) }
    var effectiveFields:USBSyncFields { selectsData ? fields : USBSyncFields() }
    var usbExportFields:USBSyncFields {
        var value=effectiveFields
        value.metadata=true;value.beatgrid=true;value.waveforms=true
        return value
    }
    var usbExportProfile:USBSyncProfile { var copy=self;copy.fields=usbExportFields;copy.useSelectedData=true;return copy }
    mutating func selectAllMusic() { entireLibrary=true }
    mutating func selectPlaylists(available:Set<UUID>) { entireLibrary=false;playlistIDs.formIntersection(available) }
    mutating func selectAllData() { useSelectedData=false }
    mutating func selectData() { useSelectedData=true;fields.metadata=true;fields.beatgrid=true;fields.waveforms=true }
    func selectedPlaylistCount(in library:Library) -> Int { playlistIDs.intersection(Set(library.playlists.map(\.id))).count }
    func selectedTrackIDs(in library: Library) -> Set<UUID> {
        if entireLibrary { return Set(library.tracks.map(\.id)) }
        return Set(library.playlists.filter { playlistIDs.contains($0.id) }.flatMap(\.trackIDs))
    }
    func preparationTrack(_ source: Track, forUSB: Bool = false) -> Track {
        let fields=effectiveFields
        var clean = source
        clean.artist = ""; clean.album = ""; clean.genre = ""; clean.bpm = nil; clean.rating = 0; clean.notes = ""
        clean.cues = nil; clean.beatGrid = nil; clean.suggestedBeatGrid = nil; clean.key = ""; clean.tags = nil; clean.playCount = nil
        clean.audioAnalysis = nil; clean.hardwareWaveformFile = nil; clean.hardwareRevision = nil; clean.useLocalWaveform = nil
        var result = fields.applying(source, to: clean)
        if fields.beatgrid {
            result.audioAnalysis = source.audioAnalysis
            if !fields.key { result.audioAnalysis?.key = nil; result.audioAnalysis?.keyStrength = 0 }
        }
        if forUSB {
            result.audioAnalysis = nil
            result.suggestedBeatGrid = nil
            result.bpm = fields.metadata ? source.confirmedAnalysis?.bpm : nil
            result.key = fields.key ? (source.confirmedAnalysis?.key ?? "") : ""
            result.beatGrid = fields.beatgrid ? source.confirmedAnalysis?.grid : nil
            if source.hasManualBeatGrid {
                result.bpm=fields.metadata ? source.beatGrid?.bpm : nil
                result.beatGrid=fields.beatgrid ? source.beatGrid : nil
            }
            result.manualBeatGrid=nil
        }
        return result
    }
    func selectedLibrary(_ library: Library) -> Library {
        let ids = selectedTrackIDs(in: library)
        var result = Library()
        result.tracks = library.tracks.filter { ids.contains($0.id) }
        result.playlists = library.playlists.filter { entireLibrary || playlistIDs.contains($0.id) }
        return result
    }
}

/// Hardware revisions are content fingerprints, never inferred from FAT timestamps.
struct HardwareCueConflict: Identifiable, Codable, Equatable {
    var id: String
    var trackID: UUID
    var title: String
    var usbCues: [CuePoint]
    var memoryCues: Bool?
    var hotCues: Bool?
    func resolvedCues(current: [CuePoint]) -> [CuePoint] {
        let memory = memoryCues ?? true, hot = hotCues ?? true
        return (current.filter { $0.hotSlot == nil ? !memory : !hot } + usbCues.filter { $0.hotSlot == nil ? memory : hot }).sorted { $0.seconds < $1.seconds }
    }
}

enum HardwareMerge {
    static func sameCues(_ lhs: [CuePoint], _ rhs: [CuePoint]) -> Bool {
        func values(_ cues: [CuePoint]) -> [String] {
            cues.map { "\(Int(($0.seconds * 1000).rounded()))|\($0.hotSlot ?? -1)|\($0.name)|\($0.loopEnd.map { Int(($0 * 1000).rounded()) } ?? -1)" }.sorted()
        }
        return values(lhs) == values(rhs)
    }
    static func applying(_ hardware: Track, revision: String, to local: Track) -> Track {
        guard local.hardwareRevision != revision else { return local }
        var result = local
        if let grid = hardware.beatGrid { result.beatGrid = grid; result.suggestedBeatGrid = nil }
        if let bpm = hardware.bpm { result.bpm = bpm; if hardware.beatGrid == nil { result.beatGrid = nil; result.suggestedBeatGrid = nil } }
        if !hardware.key.isEmpty { result.key = hardware.key }
        if let count = hardware.playCount { result.playCount = count }
        if let waveform = hardware.hardwareWaveformFile { result.hardwareWaveformFile = waveform; result.useLocalWaveform = false }
        var confirmed = local.confirmedAnalysis ?? ConfirmedAnalysis(bpm: nil, key: "", grid: nil)
        if let bpm = hardware.bpm { confirmed.bpm = bpm }
        if !hardware.key.isEmpty { confirmed.key = hardware.key }
        if let grid = hardware.beatGrid { confirmed.grid = grid }
        else if hardware.bpm != nil { confirmed.grid = nil }
        result.confirmedAnalysis = confirmed
        result.hardwareRevision = revision
        if local.hasManualBeatGrid {
            result.bpm=local.bpm;result.beatGrid=local.beatGrid;result.manualBeatGrid=local.manualBeatGrid
        }
        // Cue replacement is exclusively handled by an explicit user decision.
        return result
    }
}


struct USBImportProfile: Codable, Hashable {
    var audio = true
    var playlists = true
    var allTracks = true
    var trackIDs: Set<UUID> = []
    var fields = USBSyncFields()
    func selectedIDs(in library: Library) -> Set<UUID> { allTracks ? Set(library.tracks.map(\.id)) : trackIDs.intersection(Set(library.tracks.map(\.id))) }
}

struct USBInboundBaseline: Codable, Sendable {
    var ratings: [String:Int]?
    var tracks: [String:String] = [:]
    var playlists: [String:String] = [:]
}
struct USBInboundOffer: Identifiable, Sendable {
    var id = UUID()
    var connection: UUID
    var newTracks: Int
    var updatedTracks: Int
    var changedPlaylists: Int
    var changedIDs: Set<UUID>
    var changedPlaylistIDs: Set<String>
    var hashes: [String:String]
    var revisions: [String:String]
    var fingerprints: USBInboundBaseline
    var catalogDigest: String
    var playlistOrigins: [String:UUID]
    var ownExport: Bool
    var manualAnalysisTitles:[String] = []
    var trackMapping:[UUID:UUID] = [:]
    var ratingOnly = Set<UUID>()
    var ratingConflicts = [PlayerRatingConflict]()
    var redistributeRatings = false
    var hasChanges: Bool { newTracks+updatedTracks+changedPlaylists>0 }
    var summary: String { "\(newTracks) new · \(updatedTracks) updated tracks · \(changedPlaylists) playlists" }
}

enum USBInboundComparison {
    static func fields(for source: inout Track,existing: Track,selected: USBSyncFields) -> USBSyncFields {
        var fields=selected
        if source.sourceTrackID?.hasPrefix("loose:")==true { fields.metadata=false;fields.tags=false;fields.playCount=false }
        if source.preparationKey.isEmpty { fields.key=false }
        if source.preparationGrid==nil { fields.beatgrid=false }
        if source.preparationBPM==nil { source.bpm=existing.bpm }
        return fields
    }
    static func equivalentGrid(_ a: BeatGrid?,_ b: BeatGrid?) -> Bool {
        guard let a,let b else { return a==nil && b==nil }
        guard a.valid,b.valid else { return a==b }
        let shift=(b.beat(at:a.downbeat)/4).rounded()*4
        guard abs(b.time(for:shift)-a.downbeat)<0.002 else { return false }
        for point in a.points where abs(a.time(for:Double(point.beat))-b.time(for:Double(point.beat)+shift))>=0.002 { return false }
        for point in b.points where abs(b.time(for:Double(point.beat))-a.time(for:Double(point.beat)-shift))>=0.002 { return false }
        if a.points.count==1 && b.points.count==1 { return abs(a.bpm-b.bpm)<0.01 }
        return true
    }
    static func differs(_ source: Track,from existing: Track) -> Bool {
        var incoming=source
        let fields=fields(for:&incoming,existing:existing,selected:USBSyncFields())
        let result=fields.applying(incoming,to:existing)
        return result.title != existing.title || result.artist != existing.artist || result.album != existing.album || result.genre != existing.genre || result.bpm != existing.bpm || result.key != existing.key || result.rating != existing.rating || result.tags != existing.tags || result.notes != existing.notes || result.playCount != existing.playCount || !HardwareMerge.sameCues(result.cues ?? [],existing.cues ?? []) || !equivalentGrid(result.preparationGrid,existing.preparationGrid) || result.hardwareWaveformFile != existing.hardwareWaveformFile || result.useLocalWaveform != existing.useLocalWaveform
    }
    static func playlistIndex(_ source: Playlist,mapped: [UUID],in target: Library,origin: UUID?,ownExport: Bool) -> Int? {
        let identity=source.transferIdentity ?? source.id.uuidString
        if let origin,let i=target.playlists.firstIndex(where: { $0.id==origin }) { return i }
        if let i=target.playlists.firstIndex(where: { ($0.transferIdentity ?? $0.id.uuidString)==identity }) { return i }
        let names=target.playlists.indices.filter { target.playlists[$0].name==source.name }
        guard names.count==1,let i=names.first else { return nil }
        if ownExport { return i }
        // A membership change in an existing, uniquely named USB playlist is an update,
        // not a second playlist. Require shared track identity before adopting it.
        let shared = !Set(target.playlists[i].trackIDs).isDisjoint(with:mapped)
        return shared || target.playlists[i].trackIDs.map(\.uuidString).sorted()==mapped.map(\.uuidString).sorted() ? i : nil
    }
    static func mergePlaylists(_ source: Library,mapping: [UUID:UUID],into target: inout Library,origins: [String:UUID],ownExport: Bool,authoritative: Bool) {
        for playlist in source.playlists {
            let mapped=playlist.trackIDs.compactMap { mapping[$0] }
            let identity=playlist.transferIdentity ?? playlist.id.uuidString
            if let i=playlistIndex(playlist,mapped:mapped,in:target,origin:origins[identity],ownExport:ownExport) {
                if authoritative && mapped.count==playlist.trackIDs.count { target.playlists[i].trackIDs=mapped;target.playlists[i].name=playlist.name }
                else { var seen=Set(target.playlists[i].trackIDs);for id in mapped where seen.insert(id).inserted { target.playlists[i].trackIDs.append(id) } }
                target.playlists[i].transferIdentity=identity
            } else if !mapped.isEmpty || playlist.trackIDs.isEmpty {
                var copy=playlist
                if target.playlists.contains(where: { $0.id==copy.id }) { copy.id=UUID() }
                copy.transferIdentity=identity;copy.trackIDs=mapped;target.playlists.append(copy)
            }
        }
    }
}

/// Apply only fields changed by this editor, retaining concurrent library updates.
enum TrackEditPersistence {
    struct Draft:Hashable { var track:Track;var tempo:String }
    static func merging(original:Track,edited:Track,current:Track,originalTempo:String,tempo:String) -> Track {
        var result=current
        func copy<Value:Equatable>(_ key:WritableKeyPath<Track,Value>) {
            if original[keyPath:key] != edited[keyPath:key] { result[keyPath:key]=edited[keyPath:key] }
        }
        if !edited.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { copy(\.title) }
        copy(\.artist);copy(\.album);copy(\.genre);copy(\.key);copy(\.rating)
        copy(\.notes);copy(\.tags);copy(\.playCount);copy(\.cues)
        copy(\.beatGrid);copy(\.suggestedBeatGrid);copy(\.hardwareWaveformFile);copy(\.useLocalWaveform)
        if original.beatGrid != edited.beatGrid { result.manualBeatGrid=edited.beatGrid != nil }
        if tempo != originalTempo {
            let text=tempo.trimmingCharacters(in:.whitespacesAndNewlines)
            if text.isEmpty { result.bpm=nil }
            else if let value=Double(text),value.isFinite,(30...300).contains(value) {
                result.bpm=value
                result.beatGrid=(result.preparationGrid ?? BeatGrid(bpm:value,downbeat:0)).overridingBPM(value)
                result.manualBeatGrid=true
            }
        } else if original.bpm != edited.bpm,edited.bpm.map({ $0.isFinite && $0>0 }) ?? true { result.bpm=edited.bpm }
        if original.audioAnalysis != edited.audioAnalysis,(edited.audioAnalysis?.version ?? 0)>=(current.audioAnalysis?.version ?? 0) { result.audioAnalysis=edited.audioAnalysis }
        return result
    }
}


enum PlaylistRepair {
    static func combining(_ groups:[[UUID]],in library:Library) throws -> Library {
        var result=library
        for ids in groups {
            guard ids.count>=2,Set(ids).count==ids.count else { throw CocoaError(.fileReadCorruptFile) }
            let lists=ids.compactMap { id in result.playlists.first { $0.id==id } }
            guard lists.count==ids.count,let first=lists.first,lists.allSatisfy({ $0.name==first.name }) else { throw CocoaError(.fileReadCorruptFile) }
            var combined=first
            // Keep the first order and retain the largest multiplicity from each list.
            var counts=Dictionary(grouping:combined.trackIDs,by:{$0}).mapValues(\.count)
            for list in lists.dropFirst() {
                var seen=[UUID:Int]()
                for id in list.trackIDs {
                    seen[id,default:0]+=1
                    if seen[id,default:0]>counts[id,default:0] { combined.trackIDs.append(id);counts[id,default:0]+=1 }
                }
                if combined.transferIdentity==nil { combined.transferIdentity=list.transferIdentity }
            }
            guard let index=result.playlists.firstIndex(where: { $0.id==combined.id }) else { throw CocoaError(.fileReadCorruptFile) }
            result.playlists[index]=combined
            let removed=Set(ids.dropFirst())
            result.playlists.removeAll { removed.contains($0.id) }
        }
        return result
    }
}

struct USBOutboundOffer:Identifiable {
    var id=UUID()
    var connection:UUID
    var driveName:String
    var profile:USBSyncProfile
}

/// Counts crossed beat boundaries, excluding the starting boundary in either direction.
struct ScrubBeatCrossings {
    private var previous:Double?
    mutating func reset(to seconds:Double?=nil) { previous=seconds.flatMap { $0.isFinite ? $0 : nil } }
    mutating func update(_ seconds:Double,grid:BeatGrid?,bpm:Double?) -> Int {
        defer { previous=seconds.isFinite ? seconds : nil }
        guard seconds.isFinite,let previous,previous != seconds else { return 0 }
        let a:Double,b:Double
        if let grid,grid.valid { a=grid.beat(at:previous);b=grid.beat(at:seconds) }
        else if let bpm,bpm.isFinite,bpm>0 { a=previous*bpm/60;b=seconds*bpm/60 }
        else { return 0 }
        guard a.isFinite,b.isFinite,abs(a)<Double(Int.max/4),abs(b)<Double(Int.max/4) else { return 0 }
        return max(0,Int(b>a ? floor(b)-floor(a) : ceil(a)-ceil(b)))
    }
}


extension CuePoint {
    static func primary(in cues:[CuePoint]) -> CuePoint? {
        let memory=cues.filter { $0.hotSlot==nil && $0.seconds.isFinite && $0.seconds>=0 }
        return memory.first { $0.name=="Main Cue" } ?? memory.min { $0.seconds<$1.seconds }
    }
    static func singlePrimary(_ cues:[CuePoint]) -> [CuePoint] {
        let primary=primary(in:cues)
        return cues.filter { $0.hotSlot != nil || $0.id==primary?.id }
    }
    static func clearingPrimary(_ cues:[CuePoint]) -> [CuePoint] {
        guard let point=primary(in:cues) else { return cues }
        return cues.filter { $0.id != point.id }
    }
    static func settingPrimary(_ cues:[CuePoint],seconds:Double) -> [CuePoint] {
        guard seconds.isFinite,seconds>=0 else { return cues }
        return (clearingPrimary(cues)+[CuePoint(seconds:seconds,name:"Main Cue")]).sorted { $0.seconds<$1.seconds }
    }
}

/// Vertical card gestures must never consume horizontal waveform scrubbing.
enum TrackCardMotion {
    static func expansion(expanded:Bool,translation:Double,available:Double)->Double {
        guard translation.isFinite,available.isFinite,available>142 else { return expanded ? 1 : 0 }
        return min(1,max(0,(expanded ? 1 : 0)-translation/(available-142)))
    }
    static func dragOffset(expanded:Bool,horizontal:Double,vertical:Double,limit:Double)->Double {
        guard horizontal.isFinite,vertical.isFinite,limit.isFinite,limit>=0,abs(vertical)>abs(horizontal) else { return 0 }
        return expanded ? min(limit,max(0,vertical)) : max(-limit,min(0,vertical))
    }
    static func destination(horizontal:Double,vertical:Double,predictedVertical:Double)->Bool? {
        guard horizontal.isFinite,vertical.isFinite,predictedVertical.isFinite,abs(vertical)>abs(horizontal) else { return nil }
        if vertical < -35 || vertical<0 && predictedVertical < -100 { return true }
        if vertical > 55 || vertical>0 && predictedVertical > 150 { return false }
        return nil
    }
}

/// One pulse on a naturally played beat crossing; never replay missed/seeked beats.
struct PlaybackBeatPulse {
    /// Small actuator lead; keep transport/seek detection on the actual clock.
    static let actuatorLead:Double=0.020
    mutating func update(position:Double,grid:BeatGrid?,time:Double,frameDuration:Double,enabled:Bool,playing:Bool) -> Bool {
        let frameLead=frameDuration.isFinite ? min(1.0/60,max(0,frameDuration))/2 : 0
        let projected=position+Self.actuatorLead+frameLead
        return update(position:position,beat:grid.flatMap { $0.valid ? $0.beat(at:projected) : nil },time:time,enabled:enabled,playing:playing)
    }
    private var previous:(position:Double,beat:Double,time:Double)?
    mutating func reset() { previous=nil }
    mutating func update(position:Double,beat:Double?,time:Double,enabled:Bool,playing:Bool) -> Bool {
        guard enabled,playing,position.isFinite,time.isFinite,let beat,beat.isFinite else { reset();return false }
        defer { previous=(position,beat,time) }
        guard let previous else { return false }
        let elapsed=time-previous.time,travel=position-previous.position
        guard elapsed>0,elapsed<=0.15,travel>=0,abs(travel-elapsed)<=0.08,
              beat>=previous.beat,beat-previous.beat<=1.5 else { return false }
        return floor(beat)>floor(previous.beat)
    }
}

/// Player history uses audio paths because the two catalogs assign different IDs.
struct PlayerSession: Codable, Equatable, Identifiable {
    struct Play: Codable, Equatable {
        var path: String
        var title: String
        init(_ track: Track) {
            path = String((track.usbRelativePath ?? "").drop(while: { $0 == "/" }))
            title = track.artist.isEmpty ? track.title : track.artist + " – " + track.title
        }
    }
    var id = UUID()
    var name: String
    var plays: [Play]
    var observed = Date()

    static func merge(_ sessions: [Self], into archive: inout [Self]) {
        // Match ordered paths, never titles or catalog ordinals alone. A player
        // may append to a set between connections. Preserve repeated plays.
        var used = Set<UUID>()
        for session in sessions where !session.plays.isEmpty {
            let paths = session.plays.map(\.path)
            let match = archive.indices.reversed().first { i in
                let old = archive[i]
                guard old.name == session.name, !used.contains(old.id) else { return false }
                let previous = old.plays.map(\.path)
                return paths.starts(with: previous) || previous.starts(with: paths)
            }
            if let i = match {
                if paths.count > archive[i].plays.count { archive[i].plays = session.plays }
                used.insert(archive[i].id)
            } else {
                archive.append(session)
                used.insert(session.id)
            }
        }
    }
}

struct PlayerRatingConflict: Identifiable, Equatable {
    var id: String
    var title: String
    var phone: Int
    var plus: Int
    var legacy: Int?
    var choices: [Int] { Array(Set([phone, plus] + [legacy].compactMap { $0 })).sorted() }

    func resolve(base: Int?) -> Int? {
        // An unchanged catalog has no vote against a later edit. Zero is
        // an explicit removal of stars, not an absent value.
        guard let base else { return legacy == nil || legacy == plus ? plus : nil }
        let edits = choices.filter { $0 != base }
        return edits.count > 1 ? nil : edits.first ?? base
    }
}
