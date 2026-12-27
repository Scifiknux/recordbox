import Foundation
#if canImport(AVFoundation)
import AVFoundation
#endif

/// Independent offline DSP. Estimates are suggestions, never hardware analysis exports.
enum AudioAnalysis {
    enum Failure: LocalizedError {
        case unsupported, tooLong, tooShort
        var errorDescription: String? {
            switch self {
            case .unsupported: return "This audio could not be decoded for analysis."
            case .tooLong: return "Analysis currently supports tracks up to two hours."
            case .tooShort: return "At least eight seconds of audio are needed for analysis."
            }
        }
    }

    #if canImport(AVFoundation)
    static func analyze(_ url: URL, preliminary: Bool = false, expectedBPM: Double? = nil) throws -> TrackAnalysis {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        guard format.sampleRate.isFinite, format.sampleRate >= 8000, format.channelCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else { throw Failure.unsupported }
        let duration = Double(file.length) / format.sampleRate
        guard duration <= 7200 else { throw Failure.tooLong }
        guard duration >= 8 else { throw Failure.tooShort }
        let sampleDuration = preliminary ? min(90, duration) : duration
        let sampleStart = preliminary && duration > 120 ? min(30, duration - sampleDuration) : 0
        file.framePosition = AVAudioFramePosition(sampleStart * format.sampleRate)
        let endFrame = min(file.length, file.framePosition + AVAudioFramePosition(sampleDuration * format.sampleRate))
        // Average adjacent frames before decimation; bounded storage, no full PCM copy.
        let stride = max(1, Int(format.sampleRate / 11025))
        var collector = Collector(sampleRate: format.sampleRate / Double(stride))
        var sum = 0.0, count = 0
        while file.framePosition < endFrame {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(Int64(buffer.frameCapacity), endFrame - file.framePosition)))
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { throw Failure.unsupported }
            for frame in 0..<Int(buffer.frameLength) {
                var mono = 0.0
                for channel in 0..<Int(format.channelCount) { mono += Double(channels[channel][frame]) }
                mono /= Double(format.channelCount)
                sum += mono.isFinite ? mono : 0
                count += 1
                if count == stride {
                    collector.append(sum / Double(stride))
                    sum = 0; count = 0
                }
            }
        }
        var result = try collector.finish(duration: sampleDuration, expectedBPM: expectedBPM)
        result.preliminary = preliminary
        result.sampleStart = sampleStart
        result.version = 3
        result.tempoRegions = try tempoRegions(url: url, duration: duration)
        if preliminary { result.sections = [] }
        return result
    }
    static func tempoRegions(url: URL, duration: Double) throws -> [TrackAnalysis.TempoRegion] {
        guard duration >= 48 else { return [] }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat, rate = format.sampleRate
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else { return [] }
        let length = min(24, duration / 3), hop = max(1, Int(rate / 50))
        var regions = [TrackAnalysis.TempoRegion]()
        for start in [0.0, max(0, duration / 2 - length / 2), max(0, duration - length)] {
            file.framePosition = Int64(start * rate)
            let end = min(file.length, Int64((start + length) * rate))
            var energies = [Double](), energy = 0.0, count = 0
            while file.framePosition < end {
                try Task.checkCancellation()
                try file.read(into: buffer, frameCount: AVAudioFrameCount(min(Int64(buffer.frameCapacity), end - file.framePosition)))
                guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
                for i in 0..<Int(buffer.frameLength) {
                    for channel in 0..<Int(format.channelCount) { let value = Double(channels[channel][i]); if value.isFinite { energy += value * value } }
                    count += 1
                    if count == hop { energies.append(sqrt(energy / Double(hop * Int(format.channelCount)))); count = 0; energy = 0 }
                }
            }
            let estimate = try tempo(energies: energies, rate: rate / Double(hop))
            if let bpm = estimate.0 { regions.append(.init(seconds: start, bpm: bpm, strength: estimate.1)) }
        }
        return regions
    }
    #endif

    struct Collector {
        let sampleRate: Double
        private var block = [Double]()
        private var energy = 0.0
        private var hopCount = 0
        private var energies = [Double]()
        private var bandEnergy = [Double](repeating: 0, count: 3)
        private var lastBands = [Double](repeating: 0, count: 3)
        private var onsets = [Double]()
        private var low = 0.0, smooth = 0.0
        private let lowAlpha: Double
        private let highAlpha: Double
        private var chroma = [Double](repeating: 0, count: 12)
        private var spectralBlocks = 0
        init(sampleRate: Double) {
            self.sampleRate = sampleRate
            lowAlpha = 1-exp(-2 * .pi * 200/sampleRate)
            highAlpha = 1-exp(-2 * .pi * 2500/sampleRate)
            block.reserveCapacity(4096)
        }

        mutating func append(_ sample: Double) {
            let sample = sample.isFinite ? sample : 0
            // Three inexpensive bands retain kicks and high-frequency attacks independently.
            low += lowAlpha * (sample-low)
            smooth += highAlpha * (sample-smooth)
            bandEnergy[0] += low*low
            bandEnergy[1] += (smooth-low)*(smooth-low)
            bandEnergy[2] += (sample-smooth)*(sample-smooth)
            energy += sample * sample; hopCount += 1
            if hopCount == 256 {
                energies.append(sqrt(energy / 256))
                var flux = 0.0
                for i in 0..<3 {
                    let value = log1p(100 * sqrt(bandEnergy[i]/256))
                    flux += max(0, value-lastBands[i]) * (i == 0 ? 1.5 : 1)
                    lastBands[i] = value; bandEnergy[i] = 0
                }
                onsets.append(flux)
                energy = 0; hopCount = 0
            }
            block.append(sample)
            if block.count == 4096 {
                // Analyze one block in four; tempo still uses every audio frame.
                if spectralBlocks % 4 == 0 {
                    let spectrum = AudioAnalysis.spectrum(block)
                    let peak = spectrum.max() ?? 0
                    if peak > 0.000001 {
                        for bin in 1..<spectrum.count {
                            let frequency = Double(bin) * sampleRate / 4096
                            guard frequency >= 65, frequency <= 3500, spectrum[bin] > peak * 0.025 else { continue }
                            let note = 69 + 12 * log2(frequency / 440)
                            let rounded = note.rounded()
                            guard abs(note - rounded) < 0.35 else { continue }
                            let pitch = (Int(rounded) % 12 + 12) % 12
                            chroma[pitch] += sqrt(spectrum[bin] / peak)
                        }
                    }
                }
                spectralBlocks += 1
                block.removeAll(keepingCapacity: true)
            }
        }

        func finish(duration: Double, expectedBPM: Double? = nil) throws -> TrackAnalysis {
            guard duration >= 8 else { throw Failure.tooShort }
            let rate = sampleRate / 256
            let rhythm = AudioAnalysis.limitIsolatedAttacks(onsets)
            let tempo = try AudioAnalysis.tempo(energies: energies, rate: rate, onsetEnvelope: rhythm, expectedBPM: expectedBPM)
            let key = AudioAnalysis.key(chroma)
            let sections = try AudioAnalysis.sections(energies: energies, rate: rate)
            let fit = try tempo.0.flatMap { try AudioAnalysis.steadyFit(onsets: rhythm, rate: rate, bpm: $0) }
            return TrackAnalysis(bpm: fit?.bpm ?? tempo.0, tempoStrength: tempo.1, key: key.0,
                                 keyStrength: key.1, sections: sections, analyzedDuration: duration, beatPhase: fit?.phase)
        }
    }

    /// Radix-2 FFT with Hann window, returning positive-frequency magnitudes.
    static func spectrum(_ samples: [Double]) -> [Double] {
        let n = samples.count
        guard n > 1, n.nonzeroBitCount == 1 else { return [] }
        var real = samples.enumerated().map { Double($0.element) * (0.5 - 0.5 * cos(2 * .pi * Double($0.offset) / Double(n - 1))) }
        var imaginary = [Double](repeating: 0, count: n)
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j ^= bit
            if i < j { real.swapAt(i, j); imaginary.swapAt(i, j) }
        }
        var length = 2
        while length <= n {
            let angle = -2 * Double.pi / Double(length)
            let wr = cos(angle), wi = sin(angle)
            for start in stride(from: 0, to: n, by: length) {
                var ur = 1.0, ui = 0.0
                for offset in 0..<(length / 2) {
                    let a = start + offset, b = a + length / 2
                    let vr = real[b] * ur - imaginary[b] * ui
                    let vi = real[b] * ui + imaginary[b] * ur
                    real[b] = real[a] - vr; imaginary[b] = imaginary[a] - vi
                    real[a] += vr; imaginary[a] += vi
                    let next = ur * wr - ui * wi
                    ui = ur * wi + ui * wr; ur = next
                }
            }
            length *= 2
        }
        return (0..<(n / 2)).map { hypot(real[$0], imaginary[$0]) }
    }

    // Keep isolated clicks from dominating autocorrelation and the phase gate.
    // Use four distinct local peaks so the threshold follows the track level.
    static func limitIsolatedAttacks(_ values: [Double]) -> [Double] {
        guard values.count >= 8 else { return values }
        var peaks = [Double](repeating: 0, count: 4)
        for i in 1..<(values.count - 1) where values[i] > peaks[0]
            && values[i] >= values[i-1] && values[i] > values[i+1] {
            peaks[0] = values[i]
            peaks.sort()
        }
        let ceiling = 2 * peaks[0]
        guard ceiling > 0, peaks[3] > ceiling else { return values }
        return values.map { min($0, ceiling) }
    }

    /// Estimate tempo by normalized autocorrelation of onset strength.
    static func tempo(energies: [Double], rate: Double, onsetEnvelope: [Double]? = nil, expectedBPM: Double? = nil) throws -> (Double?, Double) {
        guard rate.isFinite, rate > 0, Double(energies.count) > rate * 4 else { return (nil, 0) }
        var onset = [Double](repeating: 0, count: energies.count)
        for i in 1..<energies.count { onset[i] = max(0, energies[i] - energies[i - 1]) }
        if let envelope = onsetEnvelope, envelope.count == energies.count { onset = envelope }
        let mean = onset.reduce(0, +) / Double(onset.count)
        guard mean > 0.000001 else { return (nil, 0) }
        onset = onset.map { max(0, $0 - mean) }
        // Soften frame quantization: a beat split across adjacent hops should
        // not favor a two-beat lag solely because it lands on an integer hop.
        let raw = onset
        for i in 1..<(onset.count - 1) {
            onset[i] = 0.25 * raw[i - 1] + 0.5 * raw[i] + 0.25 * raw[i + 1]
        }
        let onsetMean = onset.reduce(0, +) / Double(onset.count)
        onset = onset.map { $0 - onsetMean }
        let expectedBPM = expectedBPM.flatMap { $0.isFinite && (30...300).contains($0) ? $0 : nil }
        let minimumBPM = expectedBPM.map { min(70, max(30, $0*0.8)) } ?? 70
        let low = max(1, Int(ceil(rate * 60 / 190))), high = min(onset.count / 2, Int(rate * 60 / minimumBPM))
        guard low < high else { return (nil, 0) }
        var correlations = [Double](repeating: 0, count: high * 4 + 1)
        for lag in low...min(high * 4, onset.count / 2) {
            try Task.checkCancellation()
            var cross = 0.0, a = 0.0, b = 0.0
            for i in lag..<onset.count {
                cross += onset[i] * onset[i - lag]
                a += onset[i] * onset[i]; b += onset[i - lag] * onset[i - lag]
            }
            correlations[lag] = cross / max(0.000000001, sqrt(a * b))
        }
        // Multi-period support rejects dotted/triplet aliases. A broad octave prior
        // resolves some half/double ambiguity; it is not musical certainty.
        let best = (low...high).max {
            func score(_ lag: Int) -> Double {
                let bpm = 60 * rate / Double(lag)
                return (correlations[lag] + 0.5 * correlations[lag * 2] + 0.25 * correlations[lag * 4]) * (0.5 + 0.5 * exp(-2 * pow(log2(bpm / (expectedBPM ?? 100)), 2)))
            }
            return score($0) < score($1)
        }!
        let strength = correlations[best]
        guard strength >= 0.15 else { return (nil, strength) }
        var lag = Double(best)
        if best > low, best < high {
            let a = correlations[best - 1], b = correlations[best], c = correlations[best + 1]
            let denominator = a - 2 * b + c
            if abs(denominator) > 0.000001 { lag += max(-0.5, min(0.5, 0.5 * (a - c) / denominator)) }
        }
        return ((60 * rate / lag * 10).rounded() / 10, strength)
    }

    /// Comb phase coherence over many attacks refines tempo without introducing variable-tempo drift.
    static func steadyFit(onsets: [Double], rate: Double, bpm: Double) throws -> (bpm: Double, phase: Double)? {
        guard rate.isFinite, rate > 0, bpm.isFinite, (30...300).contains(bpm), onsets.count > Int(rate*4),
              let peak = onsets.max(), peak.isFinite, peak > 0.000001 else { return nil }
        let attacks = onsets.indices.filter { onsets[$0].isFinite && onsets[$0] > peak*0.08 && ($0 == 0 || onsets[$0] >= onsets[$0-1]) && ($0 == onsets.count-1 || onsets[$0] > onsets[$0+1]) }
        guard attacks.count >= 8 else { return nil }
        var best = (bpm: bpm, phase: 0.0), bestScore = -Double.infinity
        for step in -100...100 {
            try Task.checkCancellation()
            let candidate = bpm + Double(step)*0.02
            guard (30...300).contains(candidate) else { continue }
            let period = 60/candidate
            var histogram = [Double](repeating: 0,count: 96)
            for index in attacks {
                let phase = (Double(index)/rate).truncatingRemainder(dividingBy: period)/period*96
                let bin = Int(phase), fraction = phase-Double(bin), weight = sqrt(onsets[index]/peak)
                histogram[bin%96] += weight*(1-fraction); histogram[(bin+1)%96] += weight*fraction
            }
            for phase in 0..<96 {
                let score = histogram[phase] + 0.7*(histogram[(phase+95)%96]+histogram[(phase+1)%96]) + 0.3*(histogram[(phase+94)%96]+histogram[(phase+2)%96])
                if score > bestScore { bestScore = score; best = (candidate,Double(phase)/96*period) }
            }
        }
        let period = 60 / best.bpm
        // Vote once per complete bar. A single loud fill cannot choose beat one.
        // Leave the beat phase alone for ambiguous accents or short passages.
        let beats = Int((Double(onsets.count) / rate - best.phase) / period)
        if beats >= 16 {
            var votes = [Int](repeating: 0, count: 4)
            let radius = max(1, Int(rate * min(0.035, period * 0.1)))
            for bar in 0..<(beats / 4) {
                try Task.checkCancellation()
                var strengths = [Double]()
                for beat in 0..<4 {
                    let center = Int(((best.phase + Double(bar * 4 + beat) * period) * rate).rounded())
                    let window = max(0, center - radius)..<min(onsets.count, center + radius + 1)
                    strengths.append(onsets[window].max() ?? 0)
                }
                let ranked = strengths.indices.sorted { strengths[$0] > strengths[$1] }
                if strengths[ranked[0]] > max(peak * 0.12, strengths[ranked[1]] * 1.35),
                   strengths[ranked[2]] > peak * 0.05 {
                    votes[ranked[0]] += 1
                }
            }
            if let winner = votes.indices.first(where: { votes[$0] * 4 >= (beats / 4) * 3 }) {
                best.phase += Double(winner) * period
            }
        }
        return best
    }

    /// Krumhansl–Schmuckler profile correlation against global pitch-class energy.
    static func key(_ chroma: [Double]) -> (String?, Double) {
        guard chroma.count == 12, chroma.allSatisfy({ $0.isFinite }), chroma.reduce(0, +) > 0 else { return (nil, 0) }
        let profiles = [
            [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88],
            [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
        ]
        let names = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
        let mean = chroma.reduce(0, +) / 12
        let centered = chroma.map { $0 - mean }
        var scores = [(String, Double)]()
        for mode in 0..<2 {
            let profileMean = profiles[mode].reduce(0, +) / 12
            for root in 0..<12 {
                var cross = 0.0, a = 0.0, b = 0.0
                for pitch in 0..<12 {
                    let x = centered[pitch], y = profiles[mode][(pitch - root + 12) % 12] - profileMean
                    cross += x * y; a += x * x; b += y * y
                }
                scores.append((names[root] + (mode == 0 ? " major" : " minor"), cross / max(0.000001, sqrt(a * b))))
            }
        }
        scores.sort { $0.1 > $1.1 }
        let margin = max(0, scores[0].1 - scores[1].1)
        guard scores[0].1 > 0.5, margin > 0.025 else { return (nil, margin) }
        return (scores[0].0, margin)
    }

    /// Energy-change candidates, not downbeats or semantic intro/drop labels.
    static func sections(energies: [Double], rate: Double) throws -> [Double] {
        guard rate.isFinite, rate > 0 else { return [] }
        let seconds = Int(Double(energies.count) / rate)
        guard seconds >= 24 else { return [] }
        var values = [Double](repeating: 0, count: seconds)
        for second in 0..<seconds {
            let start = Int(Double(second) * rate), end = min(energies.count, Int(Double(second + 1) * rate))
            if end > start { values[second] = energies[start..<end].reduce(0, +) / Double(end - start) }
        }
        var candidates = [(Int, Double)]()
        for second in 8..<(seconds - 8) {
            try Task.checkCancellation()
            let before = values[(second - 4)..<second].reduce(0, +) / 4
            let after = values[second..<(second + 4)].reduce(0, +) / 4
            let contrast = abs(after - before) / max(0.00001, max(after, before))
            if contrast > 0.45 { candidates.append((second, contrast)) }
        }
        var selected = [Int]()
        for candidate in candidates.sorted(by: { $0.1 > $1.1 }) {
            if selected.allSatisfy({ abs($0 - candidate.0) >= 8 }) { selected.append(candidate.0) }
            if selected.count == 128 { break }
        }
        return selected.sorted().map(Double.init)
    }
}

/// A per-track unsupervised two-component Gaussian mixture learns background vs
/// transient onset strengths. The user's downbeat supplies bar identity; the
/// model only proposes a nearby phase/tempo alignment, never semantic downbeats.
enum GridAlignment {
    #if canImport(AVFoundation)
    static func align(url: URL, grid: BeatGrid) throws -> BeatGrid? {
        guard grid.valid else { return nil }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        guard format.sampleRate.isFinite, format.sampleRate >= 8000, (1...8).contains(format.channelCount),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else { throw AudioAnalysis.Failure.unsupported }
        let duration = Double(file.length) / format.sampleRate
        let start = max(0, min(grid.downbeat - 2, duration - 24))
        let end = min(duration, start + 24)
        guard end - start >= 4 else { return nil }
        file.framePosition = Int64(start * format.sampleRate)
        let hop = max(1, Int(format.sampleRate / 200))
        var energy = 0.0, count = 0, rms = [Double]()
        while Double(file.framePosition) / format.sampleRate < end {
            try Task.checkCancellation()
            let remaining = Int64(end * format.sampleRate) - file.framePosition
            guard remaining > 0 else { break }
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(Int64(buffer.frameCapacity), remaining)))
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            for i in 0..<Int(buffer.frameLength) {
                for channel in 0..<Int(format.channelCount) {
                    let value = Double(channels[channel][i]); if value.isFinite { energy += value * value }
                }
                count += 1
                if count == hop {
                    rms.append(sqrt(energy / Double(hop * Int(format.channelCount))))
                    energy = 0; count = 0
                }
            }
        }
        return try fit(energies: rms, rate: format.sampleRate / Double(hop), start: start, grid: grid)
    }
    #endif

    static func fit(energies: [Double], rate: Double, start: Double, grid: BeatGrid) throws -> BeatGrid? {
        guard grid.valid, rate.isFinite, rate > 0, start.isFinite, energies.count > Int(rate * 4),
              energies.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        var onset = [Double](repeating: 0, count: energies.count)
        for i in 1..<energies.count { onset[i] = max(0, energies[i] - energies[i - 1]) }
        guard let peak = onset.max(), peak > 0.00001 else { return nil }
        let x = onset.map { log1p(20 * $0 / peak) }
        var means = [0.0, x.max()!], variances = [0.15, 0.15], weights = [0.9, 0.1]
        var posterior = [Double](repeating: 0, count: x.count)
        for _ in 0..<20 {
            try Task.checkCancellation()
            for i in x.indices {
                let a = weights[0] / sqrt(variances[0]) * exp(-0.5 * pow(x[i] - means[0], 2) / variances[0])
                let b = weights[1] / sqrt(variances[1]) * exp(-0.5 * pow(x[i] - means[1], 2) / variances[1])
                posterior[i] = b / max(1e-20, a + b)
            }
            for component in 0...1 {
                let responsibilities = posterior.map { component == 1 ? $0 : 1 - $0 }
                let total = max(1e-9, responsibilities.reduce(0, +))
                means[component] = zip(x, responsibilities).reduce(0) { $0 + $1.0 * $1.1 } / total
                variances[component] = max(0.01, zip(x, responsibilities).reduce(0) { $0 + pow($1.0 - means[component], 2) * $1.1 } / total)
                weights[component] = total / Double(x.count)
            }
        }
        guard means[1] > means[0] + 0.2 else { return nil }
        // Gate learned probabilities by actual onset energy; do not align silence/noise.
        let strengths = zip(posterior, onset).map { $0 * sqrt($1 / peak) }
        let end = start + Double(x.count) / rate
        var best: (score: Double, support: Double, bpm: Double, anchor: Double)?
        for step in -12...12 {
            try Task.checkCancellation()
            let bpm = grid.bpm * (1 + Double(step) * 0.0025)
            let period = 60 / bpm
            for phase in -30...30 {
                let anchor = grid.downbeat + Double(phase) * 0.005
                guard anchor >= 0 else { continue }
                let first = Int(ceil((start - anchor) / period))
                let last = Int(floor((end - anchor) / period))
                guard last - first >= 7 else { continue }
                var sum = 0.0, hits = 0
                for beat in first...last {
                    let i = Int(((anchor + Double(beat) * period - start) * rate).rounded())
                    guard strengths.indices.contains(i) else { continue }
                    let strength = strengths[i]
                    sum += strength; if strength > 0.3 { hits += 1 }
                }
                let count = Double(last - first + 1)
                let support = Double(hits) / count
                let score = sum / count - abs(Double(step)) * 0.0005 - abs(Double(phase)) * 0.0001
                if best == nil || score > best!.score { best = (score, support, bpm, anchor) }
            }
        }
        guard let best, best.score > 0.2, best.support >= 0.5 else { return nil }
        return BeatGrid(bpm: best.bpm, downbeat: best.anchor, machineAligned: true, alignmentScore: best.support)
    }
}
