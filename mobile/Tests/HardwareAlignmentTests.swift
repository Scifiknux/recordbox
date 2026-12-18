import Foundation

@main struct HardwareAlignmentTests {
    static func main() throws {
        var estimated = Track(title: "App estimate", bpm: 110, key: "8A", beatGrid: BeatGrid(bpm: 110, downbeat: 1))
        let profile = USBSyncProfile()
        let unconfirmed = profile.preparationTrack(estimated, forUSB: true)
        precondition(unconfirmed.preparationBPM == nil && unconfirmed.preparationKey.isEmpty && unconfirmed.preparationGrid == nil)
        estimated.confirmedAnalysis = ConfirmedAnalysis(bpm: 123, key: "9A", grid: BeatGrid(bpm: 123, downbeat: 0.5))
        let confirmed = profile.preparationTrack(estimated, forUSB: true)
        precondition(confirmed.preparationBPM == 123 && confirmed.preparationKey == "9A" && confirmed.preparationGrid == estimated.confirmedAnalysis?.grid)
        precondition(estimated.bpm == 110 && estimated.key == "8A")
        var incomingTempo = Track(title: "Hardware tempo", bpm: 126)
        incomingTempo.confirmedAnalysis = ConfirmedAnalysis(bpm: 126, key: "", grid: nil)
        var fitted = Track(title: "Local", bpm: 110, beatGrid: BeatGrid(bpm: 110, downbeat: 1))
        fitted = USBSyncFields().applying(incomingTempo, to: fitted)
        precondition(fitted.preparationBPM == 126 && fitted.preparationGrid == nil)
        let decoded = try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(estimated))
        precondition(decoded.confirmedAnalysis == estimated.confirmedAnalysis)
        let cue = CuePoint(seconds: 2.5, hotSlot: 1, name: "Keep me")
        var local = Track(title: "Library", bpm: 110, key: "8A", cues: [cue], beatGrid: BeatGrid(bpm: 110, downbeat: 1))
        let hardware = Track(title: "Hardware", bpm: 122, key: "9B", cues: [], playCount: 7,
                             beatGrid: BeatGrid(bpm: 122, downbeat: 0.054036), hardwareWaveformFile: "hardware.rbw")
        local = HardwareMerge.applying(hardware, revision: "first", to: local)
        precondition(local.bpm == 122 && local.key == "9B" && local.beatGrid == hardware.beatGrid && local.cues == [cue])
        precondition(local.title == "Library" && local.playCount == 7 && local.hardwareWaveformFile == "hardware.rbw")
        local.beatGrid = BeatGrid(bpm: 121, downbeat: 0.2)
        precondition(HardwareMerge.applying(hardware, revision: "first", to: local).beatGrid == local.beatGrid)
        precondition(HardwareMerge.applying(hardware, revision: "second", to: local).beatGrid == hardware.beatGrid)
        var unknown = hardware; unknown.key = ""; unknown.bpm = nil; unknown.playCount = nil; unknown.beatGrid = nil
        let retained = HardwareMerge.applying(unknown, revision: "third", to: local)
        precondition(retained.key == local.key && retained.bpm == local.bpm && retained.playCount == 7)
        var sameCue = cue; sameCue.id = UUID()
        precondition(HardwareMerge.sameCues([cue], [sameCue]))
        sameCue.seconds += 0.01
        precondition(!HardwareMerge.sameCues([cue], [sameCue]))
        precondition(!HardwareMerge.sameCues([cue], []))
        var pending = Library(tracks: [local])
        pending.hardwareCueConflicts = [HardwareCueConflict(id: "revision", trackID: local.id, title: local.title, usbCues: [])]
        let restored = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(pending))
        precondition(restored == pending)
        if CommandLine.arguments.count > 1 {
            let root = URL(fileURLWithPath: CommandLine.arguments[1])
            let files = try DeviceAnalysis.hardwareFiles(under: root)
            precondition(files.count == 3)
            for file in files {
                let grid = try DeviceAnalysis.grid(file.dat, extended: file.ext)!
                let simple = try DeviceAnalysis.grid(file.dat)!
                let bins = try AudioWaveform.hardware(file.extra)!
                precondition(!bins.isEmpty && bins.contains { $0.peak > 0 })
                precondition(abs(grid.downbeat-simple.downbeat) < 0.001)
                precondition(grid.downbeat != simple.downbeat)
                if let section = try DeviceAnalysis.sections(file.ext).first(where: { $0.0 == "PQT2" }) {
                    var corruptSection = section.1; corruptSection[44] ^= 1
                    var badEXT = file.ext
                    let at = file.ext.range(of: section.1)!.lowerBound
                    badEXT.replaceSubrange(at..<at+section.1.count, with: corruptSection)
                    let fallback = try DeviceAnalysis.grid(file.dat, extended: badEXT)!
                    precondition(fallback.downbeat == simple.downbeat)
                }
                do { _ = try AudioWaveform.hardware(Data(file.extra.dropLast())); fatalError("Accepted truncated waveform") } catch DeviceLibrary.Failure.invalid {}
                print("HARDWARE", file.audioPath, grid.bpm, grid.downbeat, bins.count)
            }
        }
        print("PASS: hardware precedence, revision gating, manual-edit retention, unavailable-field preservation, cue semantic comparison and durable conflicts")
    }
}
