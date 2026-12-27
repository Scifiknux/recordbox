import Foundation
import AVFoundation

@main struct AudioAnalysisTests {
    static func main() async throws {
        for accent in [0, 1, 2, 3, -1] {
            var pulses = [Double](repeating: 0, count: 6400)
            for beat in 0..<64 {
                pulses[beat * 100 + 20] = beat % 4 == accent || beat == 5 ? 1 : 0.4
            }
            let fit = try AudioAnalysis.steadyFit(onsets: pulses, rate: 200, bpm: 120.4)!
            precondition(abs(fit.bpm - 120) < 0.05)
            precondition(abs(fit.phase - (0.1 + Double(max(accent, 0)) * 0.5)) < 0.01)
        }
        var noisy = [Double](repeating: 0, count: 6400)
        for i in stride(from: 20, to: noisy.count, by: 100) { noisy[i] = 0.3 }
        noisy[433] = 100
        noisy[2277] = 80
        let rhythm = AudioAnalysis.limitIsolatedAttacks(noisy)
        let tempo = try AudioAnalysis.tempo(energies: noisy, rate: 200, onsetEnvelope: rhythm)
        precondition(abs((tempo.0 ?? 0) - 120) < 0.1)
        let stable = try AudioAnalysis.steadyFit(onsets: rhythm, rate: 200, bpm: tempo.0!)!
        precondition(abs(stable.phase - 0.1) < 0.01)
        let tapped = BeatGrid.tapped([2.08, 2.57, 3.09, 3.58, 4.08], fallbackBPM: nil)!
        precondition(abs(tapped.bpm - 120) < 1 && tapped.downbeat == 2.08)
        precondition(BeatGrid.tapped([1, 1], fallbackBPM: 120) == nil)
        precondition(BeatGrid.tapped([1, 3, 3.5], fallbackBPM: 120) == nil)
        precondition(BeatGrid.tapped([1], fallbackBPM: nil) == nil)
        precondition(BeatGrid.tapped([1], fallbackBPM: 120)?.downbeat == 1)
        var pulseEnergy = [Double](repeating: 0.02, count: 4800)
        for beat in 0..<46 {
            let index = 200 + beat * 100
            pulseEnergy[index] = 1; pulseEnergy[index + 1] = 0.6
            pulseEnergy[index + 50] = 0.1 // weaker offbeat distractor
        }
        let aligned = try GridAlignment.fit(energies: pulseEnergy, rate: 200, start: 0,
                                             grid: BeatGrid(bpm: 120.6, downbeat: 1.08))!
        precondition(abs(aligned.downbeat - 1) < 0.025 && abs(aligned.bpm - 120) < 0.35)
        precondition(aligned.machineAligned)
        let silenceGrid = try GridAlignment.fit(energies: Array(repeating: 0, count: 4800), rate: 200, start: 0, grid: tapped)
        precondition(silenceGrid == nil)
        let constantGrid = try GridAlignment.fit(energies: Array(repeating: 0.3, count: 4800), rate: 200, start: 0, grid: tapped)
        precondition(constantGrid == nil)
        var gridTrack = Track(title: "Grid")
        gridTrack.beatGrid = aligned
        let restoredGrid = try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(gridTrack))
        precondition(restoredGrid == gridTrack)
        let rate = 11025.0
        for bpm in [84.0, 85.5, 96.0, 120.0, 122.0, 128.0] {
            var collector = AudioAnalysis.Collector(sampleRate: rate)
            for frame in 0..<Int(rate * 24) {
                let time = Double(frame) / rate
                let phase = time.truncatingRemainder(dividingBy: 60 / bpm)
                collector.append(phase < 0.025 ? sin(2 * .pi * 180 * time) * exp(-phase * 100) : 0)
            }
            let result = try collector.finish(duration: 24)
            precondition(result.bpm.map { abs($0 - bpm) < 2 } == true, "Tempo \(bpm): \(String(describing: result.bpm))")
        }
        let major = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
        let minor = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
        precondition(AudioAnalysis.key(major).0 == "C major")
        let aMinor = (0..<12).map { minor[($0 - 9 + 12) % 12] }
        precondition(AudioAnalysis.key(aMinor).0 == "A minor")
        precondition(AudioAnalysis.key([Double](repeating: 1, count: 12)).0 == nil)
        precondition(AudioAnalysis.key([Double](repeating: 0, count: 12)).0 == nil)
        // Tonal audio through the actual spectral front end, not only profiles.
        var tonal = AudioAnalysis.Collector(sampleRate: rate)
        let tones = [261.6256, 329.6276, 391.9954]
        for frame in 0..<Int(rate * 12) {
            let time = Double(frame) / rate
            let sample = sin(2 * .pi * tones[0] * time) * 0.5
                + sin(2 * .pi * tones[1] * time) * 0.25
                + sin(2 * .pi * tones[2] * time) * 0.3
            tonal.append(sample)
        }
        let tonalResult = try tonal.finish(duration: 12)
        precondition(tonalResult.key == "C major", "Tonal audio: \(String(describing: tonalResult.key))")
        let spectrum = AudioAnalysis.spectrum((0..<4096).map { sin(2 * .pi * 128 * Double($0) / 4096) })
        precondition(spectrum.enumerated().max(by: { $0.element < $1.element })?.offset == 128)
        let silence = try AudioAnalysis.tempo(energies: [Double](repeating: 0, count: 2000), rate: 40)
        precondition(silence.0 == nil)
        let constant = try AudioAnalysis.sections(energies: [Double](repeating: 0.5, count: 2400), rate: 40)
        precondition(constant.isEmpty)
        let changing = [Double](repeating: 0.1, count: 1200) + [Double](repeating: 0.8, count: 1200)
        let boundaries = try AudioAnalysis.sections(energies: changing, rate: 40)
        precondition(boundaries.count == 1 && abs(boundaries[0] - 30) <= 1)

        // Real WAV decode -> streaming downsample -> FFT/chroma -> estimates.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100)!
            buffer.frameLength = 44100
            for second in 0..<24 {
                for frame in 0..<44100 {
                    let time = Double(second) + Double(frame) / 44100
                    let beat = time.truncatingRemainder(dividingBy: 0.5)
                    let sample = Float(beat < 0.025 ? sin(2 * .pi * 180 * time) * exp(-beat * 100) : 0)
                    buffer.floatChannelData![0][frame] = sample
                    buffer.floatChannelData![1][frame] = sample
                }
                try file.write(from: buffer)
            }
        }
        let decodedGrid = try GridAlignment.align(url: url, grid: BeatGrid(bpm: 120, downbeat: 0.08))
        precondition(decodedGrid != nil && abs(decodedGrid!.downbeat) < 0.025)
        let decoded = try AudioAnalysis.analyze(url)
        precondition(decoded.bpm.map { abs($0 - 120) < 2 } == true)
        precondition(abs(decoded.analyzedDuration - 24) < 0.01)
        var track = Track(title: "Analysis persistence")
        track.audioAnalysis = decoded
        let restored = try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(track))
        precondition(restored == track)

        let changingURL = url.deletingLastPathComponent().appendingPathComponent("Tempo-regions.wav")
        defer { try? FileManager.default.removeItem(at: changingURL) }
        do {
            let regionFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
            let output = try AVAudioFile(forWriting: changingURL, settings: regionFormat.settings)
            let frames = AVAudioPCMBuffer(pcmFormat: regionFormat, frameCapacity: 16000)!
            frames.frameLength = 16000
            for second in 0..<72 {
                let tempo = second < 48 ? 120.0 : 126.0
                for i in 0..<16000 {
                    let t = Double(second) + Double(i) / 16000
                    let phase = t.truncatingRemainder(dividingBy: 60 / tempo)
                    frames.floatChannelData![0][i] = Float(phase < 0.025 ? sin(2 * .pi * 180 * t) * exp(-phase * 100) : 0)
                }
                try output.write(from: frames)
            }
        }
        let regions = try AudioAnalysis.tempoRegions(url: changingURL, duration: 72)
        var changes = TrackAnalysis(bpm: 120, tempoStrength: 1, key: nil, keyStrength: 0, sections: [], analyzedDuration: 72)
        changes.tempoRegions = regions
        precondition(regions.count == 3 && (changes.tempoSpread(reference: 120) ?? 0) > 4)
        let canceled = Task.detached { () throws -> TrackAnalysis in
            while !Task.isCancelled { await Task.yield() }
            return try AudioAnalysis.analyze(url)
        }
        canceled.cancel()
        do { _ = try await canceled.value; fatalError("Ignored cancellation") }
        catch is CancellationError {}
        print("PASS: tap-grid fitting, learned phase/tempo alignment, weak-input rejection, decoded grid alignment, grid persistence, click tempos 84/85.5/96/120/122/128, key profiles, uncertain/silent input, FFT frequency, energy boundaries, WAV decode, persistence and cancellation")
    }
}
