import Foundation
import AVFoundation

@main struct PlaybackImportTests {
    static func main() async throws {
        precondition(PlaybackMath.jump(position: 10, beats: 4, bpm: 120, duration: 60) == 12)
        precondition(PlaybackMath.jump(position: 10, beats: -4, bpm: 120, duration: 60) == 8)
        precondition(PlaybackMath.jump(position: 1, beats: -4, bpm: 120, duration: 60) == 0)
        precondition(PlaybackMath.jump(position: 59, beats: 4, bpm: 120, duration: 60) == 60)
        precondition(PlaybackMath.jump(position: 10, beats: 4, bpm: nil, duration: 60) == nil)
        precondition(PlaybackMath.jump(position: 10, beats: 4, bpm: .nan, duration: 60) == nil)
        precondition(PlaybackMath.scrub(start: 10, translation: -100, width: 400, window: 16, duration: 60) == 14)
        precondition(PlaybackMath.scrub(start: 10, translation: 100, width: 400, window: 16, duration: 60) == 6)
        precondition(PlaybackMath.scrub(start: 1, translation: 100, width: 400, window: 16, duration: 60) == 0)
        precondition(PlaybackMath.scrub(start: 59, translation: -100, width: 400, window: 16, duration: 60) == 60)

        let clock = PlaybackClock()
        clock.update(position: 10, duration: 60, playing: true, at: 100)
        precondition(clock.snapshot(at: 101).position == 11)
        clock.update(position: 30, playing: false, at: 102)
        precondition(clock.snapshot(at: 120).position == 30)
        clock.update(position: 59, playing: true, at: 120)
        precondition(clock.snapshot(at: 125).position == 60)

        var momentum = ScrubMomentum(position: 20, velocity: 10)
        for _ in 0..<120 { momentum.step(dt: 1 / 60, playing: true, duration: 60) }
        precondition(abs(momentum.position - 24.4) < 0.02 && !momentum.active)
        var backwards = ScrubMomentum(position: 0.1, velocity: -24)
        backwards.step(dt: 0.05, playing: false, duration: 60)
        precondition(backwards.position == 0 && !backwards.active)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        for (ext, codec) in [("wav", kAudioFormatLinearPCM), ("aac.m4a", kAudioFormatMPEG4AAC), ("alac.m4a", kAudioFormatAppleLossless)] {
            let url = root.appendingPathComponent("Test." + ext)
            var settings: [String: Any] = codec == kAudioFormatLinearPCM ? format.settings : [AVFormatIDKey: codec, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2]
            if codec == kAudioFormatMPEG4AAC { settings[AVEncoderBitRateKey] = 128000 }
            if codec == kAudioFormatAppleLossless { settings[AVEncoderBitDepthHintKey] = 16 }
            do {
                let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100)!
                buffer.frameLength = 44100
                for second in 0..<3 {
                    let frequency = [80.0, 800.0, 6000.0][second]
                    for frame in 0..<44100 {
                        let value = Float(0.6 * sin(2 * .pi * frequency * Double(frame) / 44100))
                        buffer.floatChannelData![0][frame] = value
                        buffer.floatChannelData![1][frame] = value
                    }
                    try file.write(from: buffer)
                }
            }
            let normalized=root.appendingPathComponent("Fallback-"+ext+".wav")
            try await AudioImport.decodeWithAssetReader(url,to:normalized)
            let fallbackInfo=try await AudioImport.inspect(normalized)
            precondition(abs(fallbackInfo.duration-3)<0.15)
            let prepared=try await AudioImport.prepare(url)
            precondition(prepared.url==url,"Supported audio should retain its original bytes")
            let info = try await AudioImport.inspect(url)
            precondition(abs(info.duration - 3) < 0.15)
            let decoded = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            let cache = PCMPreviewCache(file: decoded)
            try cache.warm(around: 44100, radius: 2)
            let partial = try cache.segment(at: 44100 + 137)
            precondition(partial.next == 88200 && partial.buffer.frameLength == 44100 - 137)
            decoded.framePosition = 44100 + 137
            let reference = AVAudioPCMBuffer(pcmFormat: decoded.processingFormat, frameCapacity: 32)!
            try decoded.read(into: reference, frameCount: 32)
            for channel in 0..<2 {
                for frame in 0..<32 {
                    precondition(abs(partial.buffer.floatChannelData![channel][frame] - reference.floatChannelData![channel][frame]) < 0.00001)
                }
            }
            let bins = try AudioWaveform.read(url)
            let encoded = WaveformCache.encode(bins)
            let restoredBins = WaveformCache.decode(encoded)!
            precondition(restoredBins.count == bins.count && restoredBins[50].peak == bins[50].peak)
            var damaged = encoded; damaged[20] ^= 1
            precondition(WaveformCache.decode(damaged) == nil)
            let cacheDirectory = root.appendingPathComponent("wave-cache-" + ext)
            let cold = try await WaveformCache(directory: cacheDirectory).levels(for: url)
            let warm = try await WaveformCache(directory: cacheDirectory).levels(for: url)
            precondition(cold.first?.count == warm.first?.count && cold.first?[50].low == warm.first?[50].low)
            let keyBefore = try WaveformCache.key(url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 12345)], ofItemAtPath: url.path)
            let keyAfter = try WaveformCache.key(url)
            precondition(keyAfter != keyBefore)
            precondition(!bins.isEmpty && bins.count <= 1_048_576)
            precondition(bins.allSatisfy { $0.peak.isFinite && $0.low.isFinite && $0.mid.isFinite && $0.high.isFinite })
            let low = bins[bins.count / 6], mid = bins[bins.count / 2], high = bins[bins.count * 5 / 6]
            precondition(low.low > low.high)
            precondition(mid.mid > mid.low)
            precondition(high.high > high.low)
            precondition(AudioWaveform.overview(bins).count == 240)
        }
        let corrupt = root.appendingPathComponent("Corrupt.m4a")
        try Data("not audio".utf8).write(to: corrupt)
        do { _ = try await AudioImport.inspect(corrupt); fatalError("Accepted corrupt audio") }
        catch {}
        do { _=try await AudioImport.prepare(corrupt);fatalError("Accepted corrupt audio through fallback") }
        catch { precondition(error is AudioImport.DecodeFailure) }
        let tags = Track(title: "Tagged", tags: "warmup, sunset")
        precondition(tags.matches("sunset"))
        let restored = try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(tags))
        precondition(restored == tags)
        print("PASS: four-beat jumps, waveform drag/clamping, WAV, AAC/M4A and ALAC/M4A decode without metadata, low/mid/high envelopes, corrupt-file rejection and tag persistence/search")
    }
}
