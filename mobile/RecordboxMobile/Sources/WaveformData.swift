import Foundation
import AVFoundation
import Accelerate
import CryptoKit
import SQLite3
import ImageIO
import AudioToolbox
import Darwin

struct WaveformBin: Sendable {
    var peak: Float = 0
    var low: Float = 0
    var mid: Float = 0
    var high: Float = 0
}

enum PlaybackMath {
    static func jump(position: Double, beats: Double, bpm: Double?, duration: Double) -> Double? {
        guard let bpm, bpm.isFinite, bpm > 0, position.isFinite, beats.isFinite,
              duration.isFinite, duration >= 0 else { return nil }
        return min(duration, max(0, position + beats * 60 / bpm))
    }
    static func scrub(start: Double, translation: Double, width: Double, window: Double, duration: Double) -> Double {
        guard start.isFinite, translation.isFinite, width.isFinite, width > 0,
              window.isFinite, window > 0, duration.isFinite, duration >= 0 else { return 0 }
        return min(duration, max(0, start - translation / width * window))
    }
}

/// A monotonic clock shared with the audio queue; display updates never wait on decoding.
final class PlaybackClock: @unchecked Sendable {
    struct Snapshot {
        var position: Double
        var duration: Double
        var playing: Bool
    }
    private let lock = NSLock()
    private var position = 0.0
    private var duration = 0.0
    private var playing = false
    private var anchor = ProcessInfo.processInfo.systemUptime

    func snapshot(at now: Double = ProcessInfo.processInfo.systemUptime) -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        let value = min(duration, max(0, position + (playing ? max(0, now - anchor) : 0)))
        return Snapshot(position: value, duration: duration, playing: playing && value < duration)
    }

    func update(position newPosition: Double? = nil, duration newDuration: Double? = nil,
                playing newPlaying: Bool? = nil, at now: Double = ProcessInfo.processInfo.systemUptime) {
        lock.lock(); defer { lock.unlock() }
        let elapsed = playing ? max(0, now - anchor) : 0
        if let newDuration, newDuration.isFinite { duration = max(0, newDuration) }
        position = min(duration, max(0, newPosition ?? (position + elapsed)))
        if let newPlaying { playing = newPlaying }
        anchor = now
    }
}

enum AudioWaveform {
    /// 100 envelopes/second, bounded to about 16 MB for the highest-detail level.
    /// Independent channel filtering preserves the color of opposite-phase stereo.
    static func read(_ url: URL, forExport: Bool = false) throws -> [WaveformBin] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        guard file.length > 0, format.sampleRate.isFinite, format.sampleRate >= 8000,
              format.channelCount > 0, format.channelCount <= 8,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else { return [] }
        let sampleRate = format.sampleRate
        let count = max(1, Int(min(1_048_576, ceil(Double(file.length) / sampleRate * (forExport ? 150 : 100)))))
        var bins = [WaveformBin](repeating: WaveformBin(), count: count)
        func coefficients(_ cutoff: Double, highPass: Bool) -> [Double] {
            let w = 2 * Double.pi * min(cutoff, sampleRate * 0.45) / sampleRate
            let c = cos(w), alpha = sin(w) / sqrt(2), a0 = 1 + alpha
            let b0 = (highPass ? 1 + c : 1 - c) / 2
            let b1 = highPass ? -(1 + c) : 1 - c
            return [b0 / a0, b1 / a0, b0 / a0, -2 * c / a0, (1 - alpha) / a0]
        }
        let configs = [coefficients(200, highPass: false), coefficients(200, highPass: true),
                       coefficients(2500, highPass: false), coefficients(2500, highPass: true)]
        var setups: [vDSP_biquad_Setup] = []
        for config in configs {
            guard let setup = vDSP_biquad_CreateSetup(config, 1) else {
                setups.forEach { vDSP_biquad_DestroySetup($0) }
                throw CocoaError(.coderInvalidValue)
            }
            setups.append(setup)
        }
        defer { setups.forEach { vDSP_biquad_DestroySetup($0) } }
        var states = Array(repeating: Array(repeating: [Float](repeating: 0, count: 4), count: 4), count: Int(format.channelCount))
        var input = [Float](repeating: 0, count: 8192)
        var low = input, mid = input, high = input, temporary = input
        var offset: AVAudioFramePosition = 0
        let binScale = Double(count) / Double(file.length)
        while offset < file.length {
            try Task.checkCancellation()
            try file.read(into: buffer)
            let frames = Int(buffer.frameLength)
            guard frames > 0, let channels = buffer.floatChannelData else { break }
            for channel in 0..<Int(format.channelCount) {
                for i in 0..<frames {
                    let value = channels[channel][i]
                    input[i] = value.isFinite ? min(8, max(-8, value)) : 0
                }
                vDSP_biquad(setups[0], &states[channel][0], input, 1, &low, 1, vDSP_Length(frames))
                vDSP_biquad(setups[1], &states[channel][1], input, 1, &temporary, 1, vDSP_Length(frames))
                vDSP_biquad(setups[2], &states[channel][2], temporary, 1, &mid, 1, vDSP_Length(frames))
                vDSP_biquad(setups[3], &states[channel][3], input, 1, &high, 1, vDSP_Length(frames))
                for i in 0..<frames {
                    let index = min(count - 1, Int(Double(offset + Int64(i)) * binScale))
                    bins[index].peak = max(bins[index].peak, abs(input[i]))
                    bins[index].low += low[i] * low[i]
                    bins[index].mid += mid[i] * mid[i]
                    bins[index].high += high[i] * high[i]
                }
            }
            offset += Int64(frames)
        }
        if forExport && offset < file.length { throw CocoaError(.fileReadCorruptFile) }
        let maximum = bins.map(\.peak).max() ?? 0
        guard maximum > 0 else { return bins }
        for i in bins.indices {
            let from = ceil(Double(i) / binScale), to = min(Double(file.length), ceil(Double(i + 1) / binScale))
            let samples = Float(max(1, to - from) * Double(format.channelCount))
            bins[i].peak = min(1, bins[i].peak / maximum)
            // Gentle perceptual compression keeps cymbals and mids visible
            // without inventing energy in a band that is actually silent.
            bins[i].low = min(1, pow(sqrt(bins[i].low / samples) / maximum, 0.7))
            bins[i].mid = min(1, pow(sqrt(bins[i].mid / samples) / maximum * 1.7, 0.7))
            bins[i].high = min(1, pow(sqrt(bins[i].high / samples) / maximum * 2.8, 0.7))
        }
        return bins
    }

    static func levels(_ bins: [WaveformBin]) -> [[WaveformBin]] {
        guard !bins.isEmpty else { return [] }
        var levels = [bins]
        while let previous = levels.last, previous.count > 256 {
            var next = [WaveformBin]()
            next.reserveCapacity((previous.count + 1) / 2)
            for i in stride(from: 0, to: previous.count, by: 2) {
                let a = previous[i], b = previous[min(i + 1, previous.count - 1)]
                next.append(WaveformBin(peak: max(a.peak, b.peak), low: max(a.low, b.low),
                                        mid: max(a.mid, b.mid), high: max(a.high, b.high)))
            }
            levels.append(next)
        }
        return levels
    }

    static func overview(_ bins: [WaveformBin], count: Int = 240) -> [Float] {
        guard !bins.isEmpty, count > 0 else { return [] }
        var peaks = [Float](repeating: 0, count: count)
        for (i, bin) in bins.enumerated() {
            let index = min(count - 1, i * count / bins.count)
            peaks[index] = max(peaks[index], bin.peak)
        }
        return peaks
    }
}

/// Queue-confined decoded audio cache. Four-beat jumps normally land in a warm
/// PCM chunk, avoiding repeated compressed-file decoder seeks on the UI thread.
final class PCMPreviewCache {
    let file: AVAudioFile
    let chunkFrames: AVAudioFramePosition
    let maximumChunks: Int
    private var buffers: [AVAudioFramePosition: AVAudioPCMBuffer] = [:]
    private var order: [AVAudioFramePosition] = []
    var cachedChunkCount: Int { buffers.count }
    init(file: AVAudioFile) {
        self.file = file
        chunkFrames = max(1, AVAudioFramePosition(file.processingFormat.sampleRate.rounded()))
        let bytesPerChunk = max(1, Int(chunkFrames) * Int(file.processingFormat.channelCount) * 4)
        maximumChunks = max(4, min(24, 24 * 1024 * 1024 / bytesPerChunk))
    }

    func segment(at frame: AVAudioFramePosition) throws -> (buffer: AVAudioPCMBuffer, next: AVAudioFramePosition) {
        guard frame >= 0, frame < file.length else { throw CocoaError(.fileReadCorruptFile) }
        let index = frame / chunkFrames
        let source: AVAudioPCMBuffer
        if let cached = buffers[index] { source = cached }
        else {
            file.framePosition = index * chunkFrames
            let count = AVAudioFrameCount(min(chunkFrames, file.length - file.framePosition))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else { throw CocoaError(.fileReadCorruptFile) }
            try file.read(into: buffer, frameCount: count)
            guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
            source = buffer
            buffers[index] = buffer
            order.append(index)
            while order.count > maximumChunks { buffers.removeValue(forKey: order.removeFirst()) }
        }
        let skip = Int(frame - index * chunkFrames)
        let available = Int(source.frameLength) - skip
        guard available > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let next = min(file.length, index * chunkFrames + Int64(source.frameLength))
        if skip == 0 { return (source, next) }
        guard let target = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(available)),
              let input = source.floatChannelData, let output = target.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
        target.frameLength = AVAudioFrameCount(available)
        for channel in 0..<Int(file.processingFormat.channelCount) { output[channel].update(from: input[channel] + skip, count: available) }
        return (target, next)
    }

    func warm(around frame: AVAudioFramePosition, radius: Int = 10, shouldContinue: () -> Bool = { true }) throws {
        let center = frame / chunkFrames
        let last = max(0, (file.length - 1) / chunkFrames)
        for distance in 0...radius {
            for index in distance == 0 ? [center] : [center + Int64(distance), center - Int64(distance)] {
                guard shouldContinue() else { return }
                if index >= 0, index <= last { _ = try segment(at: index * chunkFrames) }
            }
        }
    }
}

/// File-backed, versioned waveform envelopes. The cache is disposable; drafts
/// remain in Application Support. Decoding is shared by preload and selection.
actor WaveformCache {
    static let shared = WaveformCache()
    private let directory: URL
    private var memory: [String: [[WaveformBin]]] = [:]
    private var order: [String] = []
    private var pending: [String: Task<[[WaveformBin]], Error>] = [:]
    init(directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("RecordboxWaveforms-v4")) {
        self.directory = directory
    }

    static func key(_ url: URL) throws -> String {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var digest = SHA256()
        digest.update(data: Data("v4|\(url.standardizedFileURL.path)|\(size)|\(modified)".utf8))
        digest.update(data: try file.read(upToCount: 32768) ?? Data())
        if size > 32768 { try file.seek(toOffset: size - 32768); digest.update(data: try file.read(upToCount: 32768) ?? Data()) }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static var hardwareDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("RecordboxMobile/Hardware Waveforms")
    }
    func levels(for url: URL, hardwareFile: String? = nil) async throws -> [[WaveformBin]] {
        if let hardwareFile, hardwareFile == URL(fileURLWithPath: hardwareFile).lastPathComponent {
            let source = Self.hardwareDirectory.appendingPathComponent(hardwareFile)
            if let data = try? Data(contentsOf: source), let bins = Self.decodeHardware(data,fileName:hardwareFile), !bins.isEmpty { return AudioWaveform.levels(bins) }
        }
        let key = try Self.key(url)
        if let cached = memory[key] { touch(key); return cached }
        if let task = pending[key] { return try await task.value }
        let destination = directory.appendingPathComponent(key + ".rbw")
        let task = Task.detached(priority: .utility) { () throws -> [[WaveformBin]] in
            if let data = try? Data(contentsOf: destination), let bins = Self.decode(data) {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
                return AudioWaveform.levels(bins)
            }
            let bins = try AudioWaveform.read(url)
            guard !bins.isEmpty else { return [] }
            try Task.checkCancellation()
            try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Self.encode(bins).write(to: destination, options: .atomic)
            return AudioWaveform.levels(bins)
        }
        pending[key] = task
        do {
            let result = try await task.value
            pending[key] = nil
            if !result.isEmpty { memory[key] = result; touch(key) }
            pruneDisk()
            return result
        } catch { pending[key] = nil; throw error }
    }

    private func touch(_ key: String) {
        order.removeAll { $0 == key }; order.append(key)
        // Worst case about 96 MB for three maximum-length pyramids.
        while order.count > 3 { memory.removeValue(forKey: order.removeFirst()) }
    }
    private func pruneDisk() {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        let entries = urls.compactMap { url -> (URL, Int, Date)? in
            guard url.pathExtension == "rbw", let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }.sorted { $0.2 > $1.2 }
        var bytes = 0
        for entry in entries {
            bytes += entry.1
            if bytes > 256 * 1024 * 1024 { try? FileManager.default.removeItem(at: entry.0) }
        }
    }
    /// Old hardware caches stored native mid/high/low lanes in low/mid/high fields.
    /// Rotate only those hardware files; local audio-derived caches already have semantic fields.
    static func decodeHardware(_ data: Data,fileName: String) -> [WaveformBin]? {
        guard let bins=decode(data) else { return nil }
        guard !fileName.hasPrefix("bands-v2-") else { return bins }
        return bins.map { .init(peak:$0.peak,low:$0.high,mid:$0.low,high:$0.mid) }
    }
    static func encode(_ bins: [WaveformBin]) -> Data {
        var data = Data("RBW4".utf8)
        var count = UInt32(bins.count).littleEndian
        withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }
        for bin in bins {
            for value in [bin.peak, bin.low, bin.mid, bin.high] {
                var bits = value.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
            }
        }
        data.append(contentsOf: SHA256.hash(data: data))
        return data
    }
    static func decode(_ data: Data) -> [WaveformBin]? {
        guard data.count >= 40, data.prefix(4) == Data("RBW4".utf8) else { return nil }
        let count = data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self))) }
        guard count > 0, count <= 1_048_576, data.count == 8 + count * 16 + 32,
              Data(SHA256.hash(data: data.dropLast(32))) == data.suffix(32) else { return nil }
        return data.withUnsafeBytes { bytes in
            var bins = [WaveformBin](); bins.reserveCapacity(count)
            for index in 0..<count {
                let values = (0..<4).map { Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 8 + index * 16 + $0 * 4, as: UInt32.self))) }
                guard values.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { return nil }
                bins.append(WaveformBin(peak: values[0], low: values[1], mid: values[2], high: values[3]))
            }
            return bins
        }
    }
}

/// Residual scrub velocity decays towards the current transport speed.
struct ScrubMomentum {
    var position: Double
    var velocity: Double
    var active: Bool { abs(velocity) > 0.05 }
    mutating func step(dt: Double, playing: Bool, duration: Double) {
        guard dt.isFinite, dt > 0, duration.isFinite else { velocity = 0; return }
        let elapsed = min(0.05, dt), decay = exp(-elapsed / 0.24)
        position += (playing ? elapsed : 0) + velocity * 0.24 * (1 - decay)
        velocity *= decay
        if position <= 0 || position >= duration { position = min(duration, max(0, position)); velocity = 0 }
    }
}


extension AudioWaveform {
    /// Hardware 3-band detail, retaining the three native byte channels without per-track normalization.
    static func hardware(_ data: Data) throws -> [WaveformBin]? {
        guard let section = try DeviceAnalysis.sections(data).first(where: { $0.0 == "PWV7" }) else { return nil }
        let bytes = section.1, header = section.2
        func n(_ at: Int) -> Int { bytes[at..<at+4].reduce(0) { ($0 << 8) | Int($1) } }
        guard header >= 24, n(12) == 3 else { throw DeviceLibrary.Failure.invalid }
        let count = n(16)
        guard count > 0, count <= 1_048_576, bytes.count-header == count*3 else { throw DeviceLibrary.Failure.invalid }
        return (0..<count).map { i in
            let at = header+i*3
            // Native PWV6/PWV7 lane order is mid, high, low.
            let low = Float(bytes[at+2])/127, mid = Float(bytes[at])/127, high = Float(bytes[at+1])/127
            return WaveformBin(peak: min(1,max(low,mid,high)), low: min(1,low), mid: min(1,mid), high: min(1,high))
        }
    }
}


/// Experimental native OneLibrary/DeviceSQL/ANLZ export. No desktop/runtime dependency.
enum ExperimentalUSBWriter {
    static let schema = """
CREATE TABLE album(album_id integer primary key, name varchar, artist_id integer, image_id integer, isComplation integer, nameForSearch varchar);
CREATE TABLE artist(artist_id integer primary key, name varchar, nameForSearch varchar);
CREATE TABLE category(category_id integer primary key, menuItem_id integer, sequenceNo integer, isVisible integer);
CREATE TABLE color(color_id integer primary key, name varchar);
CREATE TABLE content(content_id integer primary key, title varchar, titleForSearch varchar, subtitle varchar, bpmx100 integer, length integer, trackNo integer, discNo integer, artist_id_artist integer, artist_id_remixer integer, artist_id_originalArtist integer, artist_id_composer integer, artist_id_lyricist integer, album_id integer, genre_id integer, label_id integer, key_id integer, color_id integer, image_id integer, djComment varchar, rating integer, releaseYear integer, releaseDate varchar, dateCreated varchar, dateAdded varchar, path varchar, fileName varchar, fileSize integer, fileType integer, bitrate integer, bitDepth integer, samplingRate integer, isrc varchar, djPlayCount integer, isHotCueAutoLoadOn integer, isKuvoDeliverStatusOn integer, kuvoDeliveryComment varchar, masterDbId integer, masterContentId integer, analysisDataFilePath varchar, analysedBits integer, contentLink integer, hasModified integer, cueUpdateCount integer, analysisDataUpdateCount integer, informationUpdateCount integer);
CREATE TABLE cue(cue_id integer primary key, content_id integer, kind integer, colorTableIndex integer, cueComment varchar, isActiveLoop integer, beatLoopNumerator integer, beatLoopDenominator integer, inUsec integer, outUsec integer, in150FramePerSec integer, out150FramePerSec integer, inMpegFrameNumber integer, outMpegFrameNumber integer, inMpegAbs integer, outMpegAbs integer, inDecodingStartFramePosition integer, outDecodingStartFramePosition integer, inFileOffsetInBlock integer, OutFileOffsetInBlock integer, inNumberOfSampleInBlock integer, outNumberOfSampleInBlock integer);
CREATE TABLE genre(genre_id integer primary key, name varchar);
CREATE TABLE history(history_id integer primary key, sequenceNo integer, name varchar, attribute integer, history_id_parent integer);
CREATE TABLE history_content(history_id integer, content_id integer, sequenceNo integer);
CREATE TABLE hotCueBankList(hotCueBankList_id integer primary key, sequenceNo integer, name varchar, image_id integer, attribute integer, hotCueBankList_id_parent integer);
CREATE TABLE hotCueBankList_cue(hotCueBankList_id integer, cue_id integer, sequenceNo integer);
CREATE TABLE image(image_id integer primary key, path varchar);
CREATE TABLE key(key_id integer primary key, name varchar);
CREATE TABLE label(label_id integer primary key, name varchar);
CREATE TABLE menuItem(menuItem_id integer primary key, kind integer, name varchar);
CREATE TABLE myTag(myTag_id integer primary key, sequenceNo integer, name varchar, attribute integer, myTag_id_parent integer);
CREATE TABLE myTag_content(myTag_id integer, content_id integer);
CREATE TABLE playlist(playlist_id integer primary key, sequenceNo integer, name varchar, image_id integer, attribute integer, playlist_id_parent integer);
CREATE TABLE playlist_content(playlist_id integer, content_id integer, sequenceNo integer);
CREATE TABLE property(deviceName varchar, dbVersion varchar, numberOfContents integer, createdDate varchar, backGroundColorType integer, myTagMasterDBID integer);
CREATE TABLE recommendedLike(content_id_1 integer, content_id_2 integer, rating integer, createdDate integer);
CREATE TABLE sort(sort_id integer primary key, menuItem_id integer, sequenceNo integer, isVisible integer, isSelectedAsSubColumn integer);
CREATE INDEX index_hotCueBankList_cue_hotCueBankList_id on hotCueBankList_cue(hotCueBankList_id);
CREATE INDEX index_myTag_content_content_id on myTag_content(content_id);
CREATE INDEX index_myTag_content_myTag_id on myTag_content(myTag_id);
CREATE INDEX index_playlist_content_playlist_id on playlist_content(playlist_id);
"""
}

extension ExperimentalUSBWriter {
    struct Source: @unchecked Sendable {
        var track: Track
        var audio: URL
        var analysis: URL?
        var artwork: URL?
        var preserveGrid = true
        var includeKey = true
    }
    struct Entry: Codable, Equatable { var path: String; var bytes: Int; var sha256: String }
    struct AudioConversion: Codable, Equatable {
        var trackID: UUID
        var title: String
        var sourceSHA256: String
        var exportSHA256: String
        var path: String
        var reason: String
    }
    struct AnalysisCoverage:Codable,Equatable {
        var trackID:UUID
        var title:String
        var beatGrid:Bool
        var waveform:Bool
        var phrase:Bool
    }
    struct Manifest: Codable, Equatable {
        var version = 6
        var id: String
        var state = "validated-experimental-unverified-hardware"
        var target = "OneLibrary + legacy Device Library"
        var created: Date
        var tracks: Int
        var playlists: Int
        var files: [Entry]
        var warnings: [String]?
        var conversions: [AudioConversion]?
        var playlistOrigins: [PlaylistOrigin]?
        var sourceFingerprint:String?
        var analysisCoverage:[AnalysisCoverage]?
        var summary:String {
            var result="\(tracks) tracks · \(playlists) playlists"
            if let coverage=analysisCoverage {
                let grids=coverage.filter { !$0.beatGrid }.count,waves=coverage.filter { !$0.waveform }.count,phrases=coverage.filter { !$0.phrase }.count
                if grids>0 { result+=" · \(grids) without beat grids" }
                if waves>0 { result+=" · \(waves) without waveforms" }
                if phrases>0 { result+=" · \(phrases) without phrase analysis" }
            }
            return result
        }
        var limitations = ["Legacy catalogue does not generate grids, waveforms or phrase analysis", "Generated waveforms and beat-one identity require hardware review", "Changed grids omit stale phrase sections", "Edited cues use default colors and no decoder seek hints", "New phrase/vocal analysis is not generated", "My Tags, history and cue color editing are not exported"]
    }
    enum Failure: LocalizedError {
        case invalid(String)
        var errorDescription: String? { if case .invalid(let text) = self { return text }; return nil }
    }
    static func require(_ condition: Bool, _ message: String) throws { if !condition { throw Failure.invalid(message) } }
    static func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format:"%02x",$0) }.joined() }
    static func put(_ value: Int, at: Int, width: Int = 4, in data: inout Data) {
        for i in 0..<width { data[at+i] = UInt8(truncatingIfNeeded: value >> (8*(width-i-1))) }
    }
    static func number(_ data: Data, _ at: Int, _ width: Int = 4) -> Int { data[at..<at+width].reduce(0) { ($0 << 8) | Int($1) } }
    static func section(_ tag: String, header: Int, body: Data = Data()) -> Data {
        var data = Data(repeating:0,count:header); data.replaceSubrange(0..<4,with:tag.utf8)
        put(header,at:4,in:&data); put(header+body.count,at:8,in:&data); data.append(body); return data
    }
    static func container(_ sections: [Data]) -> Data {
        var data = section("PMAI",header:28,body:sections.reduce(into:Data()) { $0.append($1) })
        data.replaceSubrange(12..<28,with:[0,0,0,1,0,1,0,0,0,1,0,0,0,0,0,0]); return data
    }
    static func pathSection(_ path: String) -> Data {
        let body = (path+"\0").data(using:.utf16BigEndian)!
        var data = section("PPTH",header:16,body:body); put(body.count,at:12,in:&data); return data
    }
    static func read(_ url: URL) throws -> Data {
        let before = try FileManager.default.attributesOfItem(atPath:url.path)
        try require((before[.size] as? NSNumber)?.intValue ?? 0 <= 64*1024*1024,"Oversized analysis/artwork file")
        let data = try Data(contentsOf:url), after = try FileManager.default.attributesOfItem(atPath:url.path)
        try require(before[.size] as? NSNumber == after[.size] as? NSNumber && before[.modificationDate] as? Date == after[.modificationDate] as? Date,"Source changed during export")
        return data
    }
    static func cueList(_ cues: [CuePoint], hot: Bool, modern: Bool) throws -> Data {
        let list = cues.filter { ($0.hotSlot != nil) == hot }.sorted { hot ? ($0.hotSlot! < $1.hotSlot!) : ($0.seconds < $1.seconds) }
        try require(list.count <= 1024,"Too many cues")
        var body = Data()
        for (i,cue) in list.enumerated() {
            let milliseconds = Int((cue.seconds*1000).rounded()), end = cue.loopEnd.map { Int(($0*1000).rounded()) } ?? 0xffff_ffff
            if modern {
                let comment = cue.name.isEmpty ? Data() : (cue.name+"\0").data(using:.utf16BigEndian)!
                try require(comment.count <= 65536,"Cue comment is too long")
                var entry = section("PCP2",header:16,body:Data(repeating:0,count:72+comment.count))
                put((cue.hotSlot ?? -1)+1,at:12,in:&entry); entry[16] = cue.loopEnd == nil ? 1 : 2
                put(1000,at:18,width:2,in:&entry); put(milliseconds,at:20,in:&entry); put(end,at:24,in:&entry)
                entry[29] = 1; put(comment.count,at:40,in:&entry)
                if !comment.isEmpty { entry.replaceSubrange(44..<44+comment.count,with:comment) }
                if hot { entry[44+comment.count] = cue.loopEnd == nil ? 1 : 16; entry[45+comment.count] = cue.loopEnd == nil ? 0 : 255; entry[46+comment.count] = 180 }
                body.append(entry)
            } else {
                var entry = section("PCPT",header:28,body:Data(repeating:0,count:28))
                put((cue.hotSlot ?? -1)+1,at:12,in:&entry); put(0x00010000,at:20,in:&entry)
                put(hot || i==0 ? 65535 : i-1,at:24,width:2,in:&entry)
                put(hot || i+1==list.count ? 65535 : i+1,at:26,width:2,in:&entry)
                entry[28] = cue.loopEnd == nil ? 1 : 2; put(1000,at:30,width:2,in:&entry)
                put(milliseconds,at:32,in:&entry); put(end,at:36,in:&entry); body.append(entry)
            }
        }
        var data = section(modern ? "PCO2" : "PCOB",header:modern ? 20 : 24,body:body)
        put(hot ? 1 : 0,at:12,in:&data); put(list.count,at:modern ? 16 : 18,width:2,in:&data)
        if !modern { put(hot || list.isEmpty ? 0xffff_ffff : list.count-1,at:20,in:&data) }; return data
    }
    static func gridSections(_ grid: BeatGrid, duration: Double) throws -> (Data,Data) {
        try require(grid.valid,"Invalid beatgrid")
        var rows = Data(), fractions = Data(), sum: UInt32 = 0, count = 0
        let first = Int(floor(grid.beat(at:0)))-1, last = Int(ceil(grid.beat(at:duration)))
        try require(last-first <= 40000,"Beatgrid is too large")
        for beat in first...last {
            let seconds = grid.time(for:Double(beat))
            if seconds < 0 || seconds > duration { continue }
            let next = grid.time(for:Double(beat+1)), bpm = 60/(next-seconds)
            try require(seconds.isFinite && bpm.isFinite && (30...300).contains(bpm),"Beatgrid tempo is out of range")
            let micros = Int((seconds*1_000_000).rounded()), ms = micros/1000, tempo = Int((bpm*100).rounded()), barBeat = ((beat%4)+4)%4+1
            var row = Data(repeating:0,count:8); put(barBeat,at:0,width:2,in:&row); put(tempo,at:2,width:2,in:&row); put(ms,at:4,in:&row)
            rows.append(row); var fraction = Data(repeating:0,count:2); put(micros%1000,at:0,width:2,in:&fraction); fractions.append(fraction)
            sum = sum &+ UInt32(barBeat) &+ UInt32(tempo) &+ UInt32(ms); count += 1
        }
        try require(count>0,"No beats fit inside this track")
        var dat = section("PQTZ",header:24,body:rows); put(0,at:12,in:&dat); put(0x00080000,at:16,in:&dat); put(count,at:20,in:&dat)
        var ext = section("PQT2",header:56,body:fractions); put(0x01000002,at:16,in:&ext)
        ext.replaceSubrange(24..<32,with:rows.prefix(8)); ext.replaceSubrange(32..<40,with:rows.suffix(8))
        put(count,at:40,in:&ext); put(Int(sum),at:44,in:&ext); // Offset 48 is reserved in all 1,581 reference grids, not a downbeat index.
        put(0,at:48,in:&ext)
        return (dat,ext)
    }
    /// Validate generated beat rows against the source curve, not its nominal BPM.
    /// A variable grid's median serialized tempo can legitimately differ from track metadata.
    static func validateGeneratedGrid(_ dat: Data,extended: Data,expected grid: BeatGrid,duration: Double,title: String) throws {
        let context="Serialized grid differs: "+title
        try require(grid.valid && duration.isFinite && duration>0,context+" (invalid source grid)")
        guard let section=try DeviceAnalysis.sections(dat).first(where: { $0.0=="PQTZ" }),
              let precise=try DeviceAnalysis.sections(extended).first(where: { $0.0=="PQT2" }) else { throw Failure.invalid(context+" (missing beat rows)") }
        try require(section.1.count>=24 && precise.1.count>=56,context+" (truncated grid)")
        let rows=section.1,fractions=precise.1,count=number(rows,20)
        try require(section.2==24 && rows.count==24+count*8 && count>0 && count<=40000 && precise.2==56 && fractions.count==56+count*2 && number(fractions,40)==count,context+" (beat count)")
        let first=Int(grid.beat(at:Double(number(rows,28))/1000).rounded())
        try require(grid.time(for:Double(first-1))<0 && grid.time(for:Double(first+count))>duration,context+" (missing boundary beats)")
        var checksum:UInt32=0
        for i in 0..<count {
            let beat=first+i,at=24+i*8,time=grid.time(for:Double(beat)),next=grid.time(for:Double(beat+1))
            let bar=((beat%4)+4)%4+1,tempo=number(rows,at+2,2),ms=number(rows,at+4),fraction=number(fractions,56+i*2,2)
            let actual=Double(ms)/1000+Double(fraction)/1_000_000
            try require(time>=0 && time<=duration && number(rows,at,2)==bar && fraction<1000 && abs(actual-time)<=0.0000011 && abs(Double(tempo)/100-60/(next-time))<=0.0051,context+" (beat \(i+1) timing/tempo)")
            checksum=checksum &+ UInt32(bar) &+ UInt32(tempo) &+ UInt32(ms)
        }
        try require(fractions[24..<32]==rows[24..<32] && fractions[32..<40]==rows[rows.count-8..<rows.count] && number(fractions,44)==Int(checksum),context+" (extended grid integrity)")
    }
    /// Rekordbox derives analysis locations from UTF-16 audio paths, rather than track IDs.
    static func analysisPath(for audioPath: String) -> String {
        var hash: UInt32 = 0
        for unit in audioPath.utf16 {
            hash = (hash &* 0x5bc9 &+ UInt32(unit)) &* 0x93b5 &+ UInt32(unit)
        }
        hash %= 200003
        let folder = (hash & 1) | ((hash >> 1) & 2) | ((hash >> 4) & 12) |
            ((hash >> 5) & 16) | ((hash >> 8) & 32) | ((hash >> 10) & 64)
        return String(format: "/PIONEER/USBANLZ/P%03X/%08X/ANLZ0000.DAT", folder, hash)
    }
    /// PWV4 is a six-lane energy preview, not RGB plus three full-scale peaks.
    /// Lanes 2...5 are seven-bit heights in all 1,581 preserved reference previews.
    /// The two blue/whiteness lanes are approximate; original hardware sections remain preferred.
    static func colorPreviewColumn(_ bin: WaveformBin) -> Data {
        func height(_ value: Float) -> UInt8 {
            guard value.isFinite else { return 0 }
            return UInt8((min(1,max(0,value))*127).rounded())
        }
        let low=height(bin.low),mid=height(bin.mid),high=height(bin.high)
        let peak=max(height(bin.peak),low,mid,high)
        return Data([peak,255-peak,max(low,mid),low,mid,high])
    }
    /// RGB chroma is relative spectral balance; waveform height is an independent field.
    static func colorDetailWord(_ bin: WaveformBin) -> Int {
        func clean(_ value: Float) -> Float { value.isFinite ? min(1,max(0,value)) : 0 }
        let low=clean(bin.low),mid=clean(bin.mid),high=clean(bin.high),maximum=max(low,mid,high)
        func color(_ value: Float) -> Int { maximum>0 ? Int((pow(value/maximum,1.35)*7).rounded()) : 0 }
        let height=Int((clean(bin.peak)*31).rounded())
        return (color(low)<<13)|(color(mid)<<10)|(color(high)<<7)|(height<<2)
    }
    static func monochromeColumn(_ bin: WaveformBin) -> UInt8 {
        func clean(_ value: Float) -> Float { value.isFinite ? min(1,max(0,value)) : 0 }
        let low=clean(bin.low),mid=clean(bin.mid),high=clean(bin.high),total=low+mid+high
        let intensity=total>0 ? min(7,Int((high/total*14).rounded())) : 0
        return UInt8(Int((clean(bin.peak)*31).rounded())|(intensity<<5))
    }
    static func generatedWaves(_ bins: [WaveformBin], duration: Double, samples: Int) throws -> ([Data],[Data],[Data]) {
        let count = Int(ceil(duration*150)); try require(count>0 && count<=1_048_576 && !bins.isEmpty,"Waveform duration is unsupported")
        func columns(_ count: Int) -> [WaveformBin] {
            (0..<count).map { i in
                let start = min(bins.count-1,i*bins.count/count), end = min(bins.count,max(start+1,(i+1)*bins.count/count))
                var value = WaveformBin()
                for j in start..<end { value.peak=max(value.peak,bins[j].peak); value.low=max(value.low,bins[j].low); value.mid=max(value.mid,bins[j].mid); value.high=max(value.high,bins[j].high) }; return value
            }
        }
        func byte(_ value: Float, _ scale: Float) -> UInt8 { UInt8(min(scale,max(0,(value*scale).rounded()))) }
        func series(_ tag: String,_ width: Int,_ count: Int,_ flags: Int,_ body: Data, header: Int = 24) -> Data {
            var s = section(tag,header:header,body:body); put(width,at:12,in:&s); put(count,at:16,in:&s); if header>=24 { put(flags,at:20,in:&s) }; return s
        }
        let detail = columns(count), overview = columns(1200)
        let blue = Data(columns(400).map { monochromeColumn($0) }), small = Data(columns(100).map { byte($0.peak,15) })
        var a = section("PWAV",header:20,body:blue); put(400,at:12,in:&a); put(0x10000,at:16,in:&a)
        var b = section("PWV2",header:20,body:small); put(100,at:12,in:&b); put(0x10000,at:16,in:&b)
        var seek = section("PVBR",header:16,body:Data(repeating:0,count:1604)); put(min(samples,Int(UInt32.max)),at:1616,in:&seek)
        var rgb = Data(), bands = Data(), overviewRGB = Data(), overviewBands = Data()
        for bin in detail {
            let word = colorDetailWord(bin)
            rgb.append(UInt8(word>>8)); rgb.append(UInt8(word&255)); bands.append(contentsOf:[byte(bin.mid,127),byte(bin.high,127),byte(bin.low,127)])
        }
        for bin in overview {
            overviewRGB.append(colorPreviewColumn(bin))
            overviewBands.append(contentsOf:[byte(bin.mid,43),byte(bin.high,43),byte(bin.low,43)])
        }
        let ext = [series("PWV3",1,count,0x00960000,Data(detail.map { monochromeColumn($0) })),series("PWV5",2,count,0x00960305,rgb),series("PWV4",6,1200,0,overviewRGB)]
        let extra = [series("PWV7",3,count,0x00960000,bands),series("PWV6",3,1200,0,overviewBands,header:20),section("PWVC",header:14,body:Data([0,91,0,138,1,140]))]
        return ([seek,a,b],ext,extra)
    }
    /// PVBR's trailing sample count is populated for MP3 only. AAC/PCM/FLAC
    /// reference exports leave it zero; decoded audio length is not this field.
    static func mp3SeekSamples(_ url: URL, format: AudioStreamBasicDescription) throws -> Int {
        guard format.mFormatID == kAudioFormatMPEGLayer3 else { return 0 }
        var file: AudioFileID?
        try require(AudioFileOpenURL(url as CFURL,.readPermission,0,&file)==noErr && file != nil,"Cannot inspect MP3 seek timeline")
        defer { AudioFileClose(file!) }
        var packets: UInt64=0, size=UInt32(MemoryLayout<UInt64>.size)
        try require(AudioFileGetProperty(file!,kAudioFilePropertyAudioDataPacketCount,&size,&packets)==noErr && format.mFramesPerPacket>0,"Missing MP3 packet timeline")
        let (samples,overflow)=packets.multipliedReportingOverflow(by:UInt64(format.mFramesPerPacket))
        try require(!overflow && samples<=UInt64(UInt32.max),"MP3 seek timeline is too large")
        return Int(samples)
    }
    /// Preserve imported end cues in the encoded MP3/AAC timeline, including measured padding.
    static func cueTimelineEnd(_ url: URL, duration: Double, format: AudioStreamBasicDescription) -> Double {
        guard [kAudioFormatMPEGLayer3,kAudioFormatMPEG4AAC].contains(format.mFormatID),format.mFramesPerPacket>0,format.mSampleRate>0 else { return duration }
        var file:AudioFileID?
        guard AudioFileOpenURL(url as CFURL,.readPermission,0,&file)==noErr,let file else { return duration }
        defer { AudioFileClose(file) }
        var table=AudioFilePacketTableInfo(),size=UInt32(MemoryLayout<AudioFilePacketTableInfo>.size)
        guard AudioFileGetProperty(file,kAudioFilePropertyPacketTableInfo,&size,&table)==noErr,
              table.mNumberValidFrames>0,table.mPrimingFrames>=0,table.mRemainderFrames>=0 else { return duration }
        let padding=Double(table.mPrimingFrames)+Double(table.mRemainderFrames),rate=format.mSampleRate
        guard padding<=4*Double(format.mFramesPerPacket),abs(Double(table.mNumberValidFrames)/rate-duration)<=1/rate else { return duration }
        var packets:UInt64=0;size=UInt32(MemoryLayout<UInt64>.size)
        let total=Double(table.mNumberValidFrames)+padding
        guard AudioFileGetProperty(file,kAudioFilePropertyAudioDataPacketCount,&size,&packets)==noErr,
              packets>0,abs(Double(packets)*Double(format.mFramesPerPacket)-total)<0.5 else { return duration }
        return max(duration,total/rate)
    }
    static func validateCues(_ cues: [CuePoint], duration: Double, cueEnd: Double? = nil, title: String) throws {
        // Analysis has 150 columns/second; permit one boundary frame without moving stored cues.
        let end=max(duration,cueEnd ?? duration)+1/150.0
        try require(duration.isFinite && duration>0 && end.isFinite,"Invalid audio duration: "+title)
        for (index,cue) in cues.enumerated() {
            let label: String
            if let slot=cue.hotSlot {
                try require((0...7).contains(slot),title+": unsupported hot-cue slot "+String(slot))
                label="Hot "+String(UnicodeScalar(65+slot)!)
            } else { label="Memory cue \(index+1)" }
            let context=title+" · "+label
            try require(cue.seconds.isFinite && cue.seconds>=0 && cue.seconds<=end,
                        context+String(format:": cue at %.3fs is outside the audio timeline (playable end %.3fs, permitted encoded end %.3fs)",cue.seconds,duration,end))
            if let loopEnd=cue.loopEnd {
                try require(loopEnd.isFinite && loopEnd>cue.seconds && loopEnd<=end,
                            context+String(format:": invalid loop %.3fs–%.3fs (permitted end %.3fs)",cue.seconds,loopEnd,end))
            }
        }
        let slots=cues.compactMap(\.hotSlot)
        try require(Set(slots).count==slots.count,"Duplicate hot-cue slots: "+title)
    }
    static func analysis(_ source: Source, audioPath: String, duration: Double, samples: Int, cueEnd: Double? = nil) throws -> ([Data],BeatGrid?,[CuePoint]) {
        var originals = [Data](repeating:Data(),count:3)
        if let dat = source.analysis {
            for (i,ext) in ["DAT","EXT","2EX"].enumerated() {
                let url = dat.deletingPathExtension().appendingPathExtension(ext)
                if FileManager.default.fileExists(atPath:url.path) { originals[i] = try read(url) }
            }
        }
        let oldGrid = originals[0].isEmpty ? nil : try DeviceAnalysis.grid(originals[0],extended:originals[1])
        let desired = source.preserveGrid ? source.track.preparationGrid ?? oldGrid : source.track.preparationGrid
        // BPM alone does not establish a confirmed beat phase.
        // A missing grid stays absent; never invent beats for hardware quantization.
        let grid = desired
        let oldA = originals[0].isEmpty ? DeviceAnalysis.CueLists() : try DeviceAnalysis.read(originals[0])
        let oldB = originals[1].isEmpty ? DeviceAnalysis.CueLists() : try DeviceAnalysis.read(originals[1])
        let oldCues = (oldB.memory ?? oldA.memory ?? []) + (oldB.hot ?? oldA.hot ?? [])
        let cues = source.track.cues ?? oldCues
        try validateCues(cues,duration:duration,cueEnd:cueEnd,title:source.track.title)
        let unchangedGrid = oldGrid == grid, unchangedCues = HardwareMerge.sameCues(cues,oldCues)
        let gridTags = try grid.map { try gridSections($0,duration:duration) }
        let pqtz = gridTags?.0, pqt2 = gridTags?.1
        let bins: [WaveformBin]
        if originals.contains(where: { $0.isEmpty }) {
            if source.track.useLocalWaveform != true, let name=source.track.hardwareWaveformFile,
               let data=try? Data(contentsOf:WaveformCache.hardwareDirectory.appendingPathComponent(name)),let cached=WaveformCache.decodeHardware(data,fileName:name) { bins=cached }
            else { bins = try AudioWaveform.read(source.audio, forExport: true) }
        } else { bins=[] }
        let generated = bins.isEmpty ? ([Data](),[Data](),[Data]()) : try generatedWaves(bins,duration:duration,samples:samples)
        var result = [Data]()
        for i in 0..<3 {
            var list: [Data]
            if originals[i].isEmpty {
                if i==0 { list=[pathSection(audioPath),generated.0[0],pqtz ?? Data(),generated.0[1],generated.0[2],try cueList(cues,hot:true,modern:false),try cueList(cues,hot:false,modern:false)] }
                else if i==1 { list=[pathSection(audioPath),generated.1[0],try cueList([],hot:true,modern:false),try cueList([],hot:false,modern:false),try cueList(cues,hot:true,modern:true),try cueList(cues,hot:false,modern:true),pqt2 ?? Data(),generated.1[1],generated.1[2]] }
                else { list=[pathSection(audioPath)]+generated.2 }
            } else {
                list = try DeviceAnalysis.sections(originals[i]).compactMap { tag,bytes,_ in
                    if tag=="PPTH" { return pathSection(audioPath) }
                    if !unchangedGrid && tag=="PQTZ" { return pqtz }
                    if !unchangedGrid && tag=="PQT2" { return pqt2 }
                    if !unchangedGrid && tag=="PSSI" { return nil }
                    if !unchangedCues && (tag=="PCO2" || (tag=="PCOB" && i==0)) { return try cueList(cues,hot:number(bytes,12)==1,modern:tag=="PCO2") }
                    return bytes
                }
                if i==1 && !list.contains(where: { $0.prefix(4)==Data("PCO2".utf8) }) { list += [try cueList(cues,hot:true,modern:true),try cueList(cues,hot:false,modern:true)] }
                if i==0 && !list.contains(where: { $0.prefix(4)==Data("PQTZ".utf8) }) { if let pqtz { list.append(pqtz) } }
                if i==1 && !list.contains(where: { $0.prefix(4)==Data("PQT2".utf8) }) { if let pqt2 { list.append(pqt2) } }
            }
            if i == 1, audioPath.lowercased().hasSuffix(".flac"),
               !list.contains(where: { $0.prefix(4) == Data("PVB2".utf8) }),
               let index = try flacSeekIndex(source.audio, frames: flacInfo(source.audio).frames) {
                list.append(index)
            }
            result.append(container(list.filter { !$0.isEmpty }))
        }
        if !unchangedGrid, let grid { try validateGeneratedGrid(result[0],extended:result[1],expected:grid,duration:duration,title:source.track.title) }
        return (result,grid,cues)
    }
}

extension ExperimentalUSBWriter {
    final class Catalog {
        private var db: OpaquePointer?
        init(_ url: URL) throws {
            try require(!FileManager.default.fileExists(atPath:url.path),"Catalog staging path already exists")
            try require(sqlite3_open(url.path,&db)==SQLITE_OK,"Cannot create catalog")
            var reserve: Int32=80
            try require(sqlite3_file_control(db,"main",SQLITE_FCNTL_RESERVE_BYTES,&reserve)==SQLITE_OK,"SQLite cannot reserve SQLCipher page space")
            try execute("PRAGMA page_size=4096; PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; VACUUM; BEGIN IMMEDIATE;"+schema)
            let names = ["GENRE","ARTIST","ALBUM","TRACK","BPM","RATING","YEAR","REMIXER","LABEL","ORIGINAL ARTIST","KEY","CUE","COLOR","TIME","BITRATE","FILE NAME","PLAYLIST","HOT CUE BANK","HISTORY","SEARCH","COMMENTS","DATE ADDED","DJ PLAY COUNT","FOLDER","DEFAULT","ALPHABET","MATCHING"]
            let kinds = [128,129,130,131,133,134,135,136,137,138,139,141,142,146,147,148,132,152,149,145,150,140,151,144,161,162,170]
            for i in names.indices { try execute("INSERT INTO menuItem VALUES(\(i+1),\(kinds[i]),\(try Self.quote("\u{fffa}"+names[i]+"\u{fffb}")))") }
            try execute("INSERT INTO category VALUES(1,1,0,0),(2,2,1,1),(3,3,0,0),(4,4,2,1),(5,17,4,1),(6,5,9,1),(7,6,0,0),(8,7,0,0),(9,8,0,0),(10,9,0,0),(11,10,0,0),(12,11,3,1),(15,13,0,0),(17,24,8,1),(18,20,6,1),(19,14,0,0),(20,15,0,0),(21,16,0,0),(22,19,5,1),(23,18,0,0),(26,27,7,1),(27,22,0,0)")
            try execute("INSERT INTO sort VALUES(0,25,1,1,0),(1,26,2,1,0),(2,2,3,1,0),(3,3,0,0,0),(4,5,4,1,1),(5,6,5,1,0),(6,1,0,0,0),(7,21,0,0,0),(8,14,0,0,0),(9,8,0,0,0),(10,9,0,0,0),(11,10,0,0,0),(12,11,6,1,0),(13,15,0,0,0),(15,13,0,0,0),(16,23,0,0,0),(17,22,0,0,0)")
            for (i,name) in ["Pink","Red","Orange","Yellow","Green","Aqua","Blue","Purple"].enumerated() { try execute("INSERT INTO color VALUES(\(i+1),\(try Self.quote(name)))") }
        }
        deinit { if let db { sqlite3_close(db) } }
        static func quote(_ text: String) throws -> String {
            try require(!text.contains("\0") && text.utf8.count <= 1_048_576,"Invalid or oversized metadata text")
            return "'"+text.replacingOccurrences(of:"'",with:"''")+"'"
        }
        func execute(_ sql: String) throws {
            let status=sqlite3_exec(db,sql,nil,nil,nil)
            try require(status==SQLITE_OK,"Catalog SQL failed: "+String(cString:sqlite3_errmsg(db)))
        }
        func finish() throws { try execute("COMMIT; VACUUM;"); try require(sqlite3_close(db)==SQLITE_OK,"Cannot close staged catalog"); db=nil }
    }
    /// Core Audio reports byte offsets relative to the first audio packet.
    /// Emit only an exact index. Estimated offsets are unsafe for player seeks.
    static func flacSeekIndex(_ url: URL, frames: Int64) throws -> Data? {
        var handle: AudioFileID?
        guard frames >= 400, AudioFileOpenURL(url as CFURL, .readPermission, 0, &handle) == noErr,
              let file = handle else { return nil }
        defer { AudioFileClose(file) }
        var packetCount: UInt64 = 0
        var size = UInt32(MemoryLayout<UInt64>.size)
        guard AudioFileGetProperty(file, kAudioFilePropertyAudioDataPacketCount, &size, &packetCount) == noErr,
              packetCount > 0 else { return nil }
        var tag = section("PVB2", header: 32, body: Data(count: 8000))
        put(Int(frames), at: 16, width: 8, in: &tag)
        put(400, at: 24, in: &tag)
        put(20, at: 28, in: &tag)
        var lastStart: Int64 = -1, lastOffset: Int64 = -1
        for i in 0..<400 {
            try Task.checkCancellation()
            let target = Int64(i) * (frames / 400)
            var point = AudioFramePacketTranslation()
            point.mFrame = target
            size = UInt32(MemoryLayout<AudioFramePacketTranslation>.size)
            guard AudioFileGetProperty(file, kAudioFilePropertyFrameToPacket, &size, &point) == noErr,
                  point.mPacket >= 0, UInt64(point.mPacket) < packetCount else { return nil }
            let start = target - Int64(point.mFrameOffsetInPacket)
            var end = frames
            if UInt64(point.mPacket) + 1 < packetCount {
                var next = AudioFramePacketTranslation()
                next.mPacket = point.mPacket + 1
                size = UInt32(MemoryLayout<AudioFramePacketTranslation>.size)
                guard AudioFileGetProperty(file, kAudioFilePropertyPacketToFrame, &size, &next) == noErr else { return nil }
                end = next.mFrame
            }
            var offset = AudioBytePacketTranslation()
            offset.mPacket = point.mPacket
            size = UInt32(MemoryLayout<AudioBytePacketTranslation>.size)
            guard AudioFileGetProperty(file, kAudioFilePropertyPacketToByte, &size, &offset) == noErr,
                  offset.mFlags.rawValue == 0, start >= 0, start <= target, target < end,
                  end <= frames, end - start <= 65535,
                  i != 0 || offset.mByte == 0,
                  (start == lastStart && offset.mByte == lastOffset) ||
                  (start > lastStart && offset.mByte > lastOffset) else { return nil }
            let at = 32 + 20 * i
            put(Int(start), at: at, width: 8, in: &tag)
            put(Int(offset.mByte), at: at + 8, width: 8, in: &tag)
            put(Int(end - start), at: at + 16, in: &tag)
            lastStart = start
            lastOffset = offset.mByte
        }
        return tag
    }

    struct FLACInfo { var bits: Int; var sampleRate: Int; var channels: Int; var frames: Int64 }

    // Exercise random access even when reusing an existing hardware waveform.
    static func checkFLAC(_ file: AVAudioFile, info: FLACInfo, title: String) throws {
        let format = file.processingFormat
        try require(Double(info.sampleRate) == format.sampleRate && info.channels == Int(format.channelCount)
                    && (info.frames == 0 || info.frames == file.length), title + ": FLAC header/decoder mismatch")
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024) else {
            throw Failure.invalid(title + ": Cannot allocate FLAC seek buffer")
        }
        let original = file.framePosition
        defer { file.framePosition = original }
        for frame in [max(0, file.length - 1024), file.length / 2] {
            try Task.checkCancellation()
            file.framePosition = frame
            let count = AVAudioFrameCount(min(1024, file.length - frame))
            do { try file.read(into: buffer, frameCount: count) }
            catch { throw Failure.invalid(title + ": FLAC seek failed at frame " + String(frame)) }
            try require(buffer.frameLength == count && file.framePosition == frame + Int64(count),
                        title + ": Incomplete FLAC audio at frame " + String(frame))
        }
    }
    /// RFC 9639 STREAMINFO; compressed Core Audio descriptions may report zero PCM bits.
    static func flacInfo(_ url: URL) throws -> FLACInfo {
        let file=try FileHandle(forReadingFrom:url);defer { try? file.close() }
        let prefix=try file.read(upToCount:10) ?? Data()
        var offset:UInt64=0
        if prefix.prefix(3)==Data("ID3".utf8) {
            try require(prefix.count==10 && (2...4).contains(prefix[3]) && prefix[6..<10].allSatisfy { $0<128 },"Invalid FLAC ID3 prefix")
            let length=prefix[6..<10].reduce(0) { ($0<<7)|Int($1) }
            try require(length<=64*1024*1024,"FLAC ID3 prefix exceeds 64 MB")
            offset=UInt64(10+length+(prefix[3]==4 && prefix[5]&0x10 != 0 ? 10 : 0))
        }
        try file.seek(toOffset:offset)
        let bytes=try file.read(upToCount:42) ?? Data()
        try require(bytes.count==42 && bytes.prefix(4)==Data("fLaC".utf8) && bytes[4]&0x7f==0 && number(bytes,5,3)==34,"Missing or invalid FLAC STREAMINFO")
        let packed=bytes[18..<26].reduce(UInt64(0)) { ($0<<8)|UInt64($1) }
        let info=FLACInfo(bits:Int((packed>>36)&31)+1,sampleRate:Int(packed>>44),channels:Int((packed>>41)&7)+1,frames:Int64(packed & 0xfffffffff))
        try require(info.sampleRate>0,"Invalid FLAC sample rate")
        return info
    }
    struct PCMConversionReport {
        var peak:Double
        var gain:Double
        var repairedSamples:Int64
        var reason:String {
            var value="24-bit PCM export; original preserved"
            if gain<1 { value+=String(format:"; uniform attenuation %.3f dB",20*log10(gain)) }
            if repairedSamples>0 { value+="; replaced \(repairedSamples) nonfinite sample(s) with silence" }
            return value
        }
    }
    /// Two streaming passes preserve dynamics and timing: measure the complete
    /// signal first, then apply one gain to every channel/sample of the copy.
    @discardableResult static func convertPCM24(_ source: URL, to target: URL, title: String) throws -> PCMConversionReport {
        try require(!FileManager.default.fileExists(atPath:target.path),"Conversion destination already exists")
        var complete=false
        defer { if !complete { try? FileManager.default.removeItem(at:target) } }
        let before=try LibraryTransfer.hash(source)
        var frames:AVAudioFramePosition=0,rate=0.0,channels:AVAudioChannelCount=0
        var report=PCMConversionReport(peak:0,gain:1,repairedSamples:0)
        do {
            let input=try AVAudioFile(forReading:source,commonFormat:.pcmFormatFloat32,interleaved:false)
            rate=input.processingFormat.sampleRate;channels=input.processingFormat.channelCount
            try require([44100,48000,88200,96000].contains(rate) && (1...2).contains(channels),"Cannot convert sample rate/channels without resampling: "+title)
            guard let buffer=AVAudioPCMBuffer(pcmFormat:input.processingFormat,frameCapacity:8192) else { throw Failure.invalid("Cannot allocate conversion buffer: "+title) }
            var measured:AVAudioFramePosition=0
            while input.framePosition<input.length {
                try Task.checkCancellation();try input.read(into:buffer)
                guard buffer.frameLength>0,let samples=buffer.floatChannelData else { throw Failure.invalid("Short audio read: "+title) }
                for channel in 0..<Int(channels) { for i in 0..<Int(buffer.frameLength) {
                    let value=Double(samples[channel][i])
                    if value.isFinite { report.peak=max(report.peak,abs(value)) }
                    else { report.repairedSamples+=1 }
                } }
                measured+=AVAudioFramePosition(buffer.frameLength)
            }
            try require(measured==input.length,"Conversion scan frame count differs: "+title)
            // Sparse corrupt samples can be explicitly repaired in the export
            // copy. A substantially corrupt signal must not turn into a silent
            // 'successful' export. Originals are never repaired or rewritten.
            let totalSamples=Int64(measured)*Int64(channels)
            try require(report.repairedSamples<totalSamples && report.repairedSamples<=max(32,totalSamples/1000),"Audio contains too many nonfinite samples (\(report.repairedSamples)/\(totalSamples)): "+title)
            if report.peak>1 { report.gain=(1-1/8_388_608.0)/report.peak }
            input.framePosition=0
            let output=try AVAudioFile(forWriting:target,settings:[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:rate,AVNumberOfChannelsKey:channels,AVLinearPCMBitDepthKey:24,AVLinearPCMIsFloatKey:false,AVLinearPCMIsNonInterleaved:false],commonFormat:.pcmFormatFloat32,interleaved:false)
            while input.framePosition<input.length {
                try Task.checkCancellation()
                try autoreleasepool {
                    try input.read(into:buffer)
                    guard buffer.frameLength>0,let samples=buffer.floatChannelData else { throw Failure.invalid("Short audio read: "+title) }
                    for channel in 0..<Int(channels) { for i in 0..<Int(buffer.frameLength) {
                        let value=Double(samples[channel][i])
                        samples[channel][i]=value.isFinite ? Float(value*report.gain) : 0
                    } }
                    try output.write(from:buffer);frames+=AVAudioFramePosition(buffer.frameLength)
                }
            }
            try require(frames==input.length,"Conversion frame count differs: "+title)
        }
        let check=try AVAudioFile(forReading:target),description=check.fileFormat.streamDescription.pointee
        try require(check.length==frames && check.processingFormat.sampleRate==rate && check.processingFormat.channelCount==channels && description.mBitsPerChannel==24 && description.mFormatFlags & kAudioFormatFlagIsFloat==0,"Converted audio verification failed: "+title)
        let after=try LibraryTransfer.hash(source);try require(before==after,"Source changed during conversion: "+title)
        complete=true;return report
    }
    /// A hash is checked by the caller against actual audio before using any recorded origin.
    static func conversionOrigins(under root: URL) throws -> [String:AudioConversion] {
        let url=root.appendingPathComponent("Recordbox-Experimental-Export.json")
        guard FileManager.default.fileExists(atPath:url.path) else { return [:] }
        let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard size>0,size<=8*1024*1024,let manifest=try? JSONDecoder().decode(Manifest.self,from:Data(contentsOf:url)),(1...6).contains(manifest.version),manifest.state=="validated-experimental-unverified-hardware" else { return [:] }
        let files=Dictionary(grouping:manifest.files,by: \.path)
        func hash(_ text: String) -> Bool { text.utf8.count==64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }
        var result=[String:AudioConversion](),duplicate=Set<String>()
        for item in manifest.conversions ?? [] {
            guard hash(item.sourceSHA256),hash(item.exportSHA256),item.path.hasPrefix("Contents/"),let entry=files[item.path],entry.count==1,entry[0].sha256==item.exportSHA256 else { continue }
            _=try DeviceLibrary.resolve(item.path,under:root)
            if result[item.path] != nil { duplicate.insert(item.path) } else { result[item.path]=item }
        }
        for path in duplicate { result[path]=nil }
        return result
    }
    static func artwork(_ source: Source) async throws -> Data? {
        try Task.checkCancellation()
        if let url=source.artwork {
            let larger=url.deletingPathExtension().appendingPathExtension("jpg")
            let medium=larger.deletingLastPathComponent().appendingPathComponent(larger.deletingPathExtension().lastPathComponent+"_m.jpg")
            let selected=FileManager.default.fileExists(atPath:medium.path) ? medium : url
            let size=try selected.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
            try require(size>0 && size<=64*1024*1024,"Artwork source exceeds the 64 MB read limit")
            return try autoreleasepool {
                guard let image=CGImageSourceCreateWithURL(selected as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary) else { throw Failure.invalid("Unreadable artwork") }
                if CGImageSourceGetType(image) as String? == "public.jpeg",
                   let properties=CGImageSourceCopyPropertiesAtIndex(image,0,nil) as? [CFString:Any],
                   let width=properties[kCGImagePropertyPixelWidth] as? Int,let height=properties[kCGImagePropertyPixelHeight] as? Int,
                   width>0,height>0,width<=240,height<=240,CGImageSourceCreateImageAtIndex(image,0,[kCGImageSourceShouldCache:false] as CFDictionary) != nil {
                    return try Data(contentsOf:selected)
                }
                return try thumbnail(image,side:240)
            }
        }
        let asset=AVURLAsset(url:source.audio)
        let metadata=try await asset.load(.commonMetadata)
        guard let item=AVMetadataItem.metadataItems(from:metadata,filteredByIdentifier:.commonIdentifierArtwork).first,
              let data=try await item.load(.dataValue) else { return nil }
        try Task.checkCancellation()
        try require(data.count<=64*1024*1024,"Embedded artwork exceeds the 64 MB read limit")
        return try sizedArtwork(data,side:240)
    }
    static func sizedArtwork(_ data: Data,side: Int) throws -> Data {
        try autoreleasepool {
            guard let image=CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary) else { throw Failure.invalid("Unreadable artwork") }
            return try thumbnail(image,side:side)
        }
    }
    private static func thumbnail(_ source: CGImageSource,side: Int) throws -> Data {
        guard let info=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width=info[kCGImagePropertyPixelWidth] as? Int,let height=info[kCGImagePropertyPixelHeight] as? Int,
              width>0,height>0,width<=40_000_000/height else { throw Failure.invalid("Artwork is invalid or exceeds the 40-megapixel decode limit") }
        guard let image=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:side,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceShouldCacheImmediately:false] as CFDictionary) else { throw Failure.invalid("Cannot resize artwork") }
        let output=NSMutableData()
        guard let encoder=CGImageDestinationCreateWithData(output,"public.jpeg" as CFString,1,nil) else { throw Failure.invalid("Cannot encode artwork") }
        CGImageDestinationAddImage(encoder,image,[kCGImageDestinationLossyCompressionQuality:0.85] as CFDictionary)
        try require(CGImageDestinationFinalize(encoder),"Cannot finish artwork JPEG")
        return output as Data
    }
    /// All paths and IDs are generated by this writer; no user title becomes a filesystem path.
    static func stage(_ sources: [Source], library: Library, at root: URL, progress: @Sendable (Int,Int,String)->Void = { _,_,_ in }) async throws -> Manifest {
        try require(!sources.isEmpty && sources.count<=10000,"Select 1–10000 tracks")
        let fm=FileManager.default
        try require(!fm.fileExists(atPath:root.path),"Export staging folder is not empty")
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        let id=UUID().uuidString, started=Date(), dbID=UInt32.random(in:1...UInt32.max)
        try Data("Experimental OneLibrary export building; not ready for hardware.\n".utf8).write(to:root.appendingPathComponent("BUILDING.txt"),options:.atomic)
        let catalogFolder=root.appendingPathComponent("PIONEER/rekordbox")
        try fm.createDirectory(at:catalogFolder,withIntermediateDirectories:true)
        let plain=root.appendingPathComponent("catalog-plain.sqlite"), catalog=try Catalog(plain)
        let quote=Catalog.quote
        var artworkWarnings=[String](), usedAnalysisPaths=Set<String>(), conversions=[AudioConversion]()
        var mapping=[UUID:Int](), intended=[(Track,String,String,[CuePoint],BeatGrid?)](), lookup=[String:[String:Int]]()
        func lookupID(_ table: String,_ name: String,artist: String? = nil,image: String? = nil) throws -> String {
            if name.isEmpty { return "NULL" }
            let identity=table=="album" ? (artist ?? "NULL")+"|"+name : name
            if let value=lookup[table]?[identity] { return String(value) }
            let value=(lookup[table]?.count ?? 0)+1
            let columns=table=="artist" ? "artist_id,name,nameForSearch" : (table=="album" ? "album_id,name,nameForSearch,artist_id,image_id,isComplation" : "\(table)_id,name")
            var values=table=="artist" || table=="album" ? "\(value),\(try quote(name)),\(try quote(name))" : "\(value),\(try quote(name))"
            if table=="album" { values += ","+(artist ?? "NULL")+","+(image ?? "NULL")+",0" }
            try catalog.execute("INSERT INTO \(table)(\(columns)) VALUES(\(values))"); lookup[table,default:[:]][identity]=value; return String(value)
        }
        for (index,originalSource) in sources.enumerated() {
            var source=originalSource
            try Task.checkCancellation(); progress(index,sources.count,source.track.title)
            try require(mapping[source.track.id]==nil,"Duplicate track identity")
            var ext=source.audio.pathExtension.lowercased()
            let detectedType=["mp3":1,"m4a":4,"aac":4,"mp4":4,"alac":4,"flac":5,"wav":11,"aif":12,"aiff":12][ext]
            guard var type=detectedType else { throw Failure.invalid("Unsupported hardware audio type: "+ext) }
            let flac: FLACInfo?
            do { flac=type==5 ? try flacInfo(source.audio) : nil }
            catch { throw Failure.invalid(source.track.title+": "+error.localizedDescription) }
            if let flac { try require([16,24].contains(flac.bits),source.track.title+": FLAC source is \(flac.bits)-bit; XDJ-AZ export requires 16/24-bit audio") }
            var audio: AVAudioFile
            do { audio=try AVAudioFile(forReading:source.audio) }
            catch { throw Failure.invalid(source.track.title+": audio could not be decoded — "+error.localizedDescription) }
            var conversionHash:String?,conversionReason:String?
            let originalDescription=audio.fileFormat.streamDescription.pointee
            if (type==11 || type==12) && originalDescription.mFormatID==kAudioFormatLinearPCM && (originalDescription.mFormatFlags & kAudioFormatFlagIsFloat != 0 || ![16,24].contains(Int(originalDescription.mBitsPerChannel))) {
                conversionHash=try LibraryTransfer.hash(source.audio)
                conversionReason="\(originalDescription.mBitsPerChannel)-bit \(originalDescription.mFormatFlags & kAudioFormatFlagIsFloat != 0 ? "floating-point" : "integer") PCM → 24-bit integer WAV"
                let folder=root.appendingPathComponent("Conversion Work")
                try fm.createDirectory(at:folder,withIntermediateDirectories:true)
                let converted=folder.appendingPathComponent(source.track.id.uuidString+".wav")
                let conversion=try convertPCM24(source.audio,to:converted,title:source.track.title)
                conversionReason=(conversionReason ?? "PCM conversion")+"; "+conversion.reason
                if conversion.repairedSamples>0 { artworkWarnings.append(source.track.title+": "+conversion.reason) }
                if let analysis=source.analysis {
                    let dat=try read(analysis),extURL=analysis.deletingPathExtension().appendingPathExtension("EXT")
                    let extended=fm.fileExists(atPath:extURL.path) ? try read(extURL) : Data()
                    if source.track.cues==nil {
                        let a=try DeviceAnalysis.read(dat),b=try DeviceAnalysis.read(extended)
                        source.track.cues=(b.memory ?? a.memory ?? [])+(b.hot ?? a.hot ?? [])
                    }
                    if source.track.preparationGrid==nil { source.track.beatGrid=try DeviceAnalysis.grid(dat,extended:extended) }
                }
                source.audio=converted;source.analysis=nil // Rebuild seek-dependent tags for the new PCM bytes.
                source.track.hardwareWaveformFile=nil;source.track.useLocalWaveform=true // Match the attenuated/repaired export signal.
                audio=try AVAudioFile(forReading:converted);ext="wav";type=11
            }
            let format=audio.processingFormat
            let duration=Double(audio.length)/format.sampleRate
            try require(duration.isFinite && duration>0 && duration<=6900,"Export supports decodable audio up to 115 minutes: "+source.track.title)
            let description=audio.fileFormat.streamDescription.pointee
            let lossless=type==11 || type==12 || type==5 || description.mFormatID==kAudioFormatAppleLossless
            let rates: [Double]=lossless ? [44100,48000,88200,96000] : [44100,48000]
            try require(rates.contains(format.sampleRate) && (1...2).contains(format.channelCount),"Unsupported XDJ-AZ sample rate/channels: "+source.track.title)
            if type==11 || type==12 {
                try require(description.mFormatID==kAudioFormatLinearPCM && [16,24].contains(Int(description.mBitsPerChannel)) && description.mFormatFlags & kAudioFormatFlagIsFloat == 0,"XDJ-AZ export requires 16/24-bit integer PCM WAV/AIFF: "+source.track.title)
            }
            if type==4 { try require([kAudioFormatMPEG4AAC,kAudioFormatAppleLossless].contains(description.mFormatID),"Unsupported AAC profile/container: "+source.track.title) }
            if description.mFormatID==kAudioFormatAppleLossless { try require([1,3].contains(Int(description.mFormatFlags)),"ALAC export requires a 16/24-bit source: "+source.track.title) }
            if let flac { try checkFLAC(audio, info: flac, title: source.track.title) }
            let sourceBits=flac?.bits ?? (description.mFormatID==kAudioFormatAppleLossless ? (description.mFormatFlags==3 ? 24 : 16) : (description.mBitsPerChannel>0 ? Int(description.mBitsPerChannel) : 16))
            let contentID=index+1, basename=source.track.id.uuidString.lowercased()
            var suffix=0,filename=basename+"."+ext,audioPath="/Contents/"+basename+"."+ext
            var analysisPath=analysisPath(for:audioPath)
            while !usedAnalysisPaths.insert(analysisPath).inserted {
                suffix += 1;try require(suffix<=128,"Cannot allocate a unique analysis location: "+source.track.title)
                filename=basename+"-\(suffix)."+ext;audioPath="/Contents/"+filename
                analysisPath=Self.analysisPath(for:audioPath)
            }
            let audioFolder=root.appendingPathComponent("Contents")
            let target=audioFolder.appendingPathComponent(filename)
            // Candidates share immutable app-owned audio, rather than retaining
            // a second full library. Removing a candidate only unlinks its name.
            try fm.createDirectory(at:audioFolder,withIntermediateDirectories:true)
            try fm.linkItem(at:source.audio,to:target)
            let copied=LibraryTransfer.Copied(url:target,hash:try LibraryTransfer.hash(target))
            if let conversionHash,let conversionReason {
                conversions.append(AudioConversion(trackID:source.track.id,title:source.track.title,sourceSHA256:conversionHash,exportSHA256:copied.hash,path:String(audioPath.dropFirst()),reason:conversionReason))
            }
            let analysisURL=root.appendingPathComponent(String(analysisPath.dropFirst()))
            try fm.createDirectory(at:analysisURL.deletingLastPathComponent(),withIntermediateDirectories:true)
            let input=source
            let (files,grid,cues)=try analysis(input,audioPath:audioPath,duration:duration,samples:try mp3SeekSamples(source.audio,format:description),cueEnd:cueTimelineEnd(source.audio,duration:duration,format:description))
            for (i,ext) in ["DAT","EXT","2EX"].enumerated() { try files[i].write(to:analysisURL.deletingPathExtension().appendingPathExtension(ext),options:.atomic) }
            var imageID="NULL", coverSizes: (Data,Data)?
            do {
                if let cover=try await artwork(originalSource) { coverSizes=(try sizedArtwork(cover,side:80),cover) }
            } catch is CancellationError { throw CancellationError() }
            catch { artworkWarnings.append(source.track.title+": artwork skipped — "+error.localizedDescription) }
            try Task.checkCancellation()
            if let (small,medium)=coverSizes {
                imageID=String(contentID)
                let folder=root.appendingPathComponent("PIONEER/Artwork/00001")
                try fm.createDirectory(at:folder,withIntermediateDirectories:true)
                for prefix in ["a","b"] { for suffix in ["","_m"] { try (suffix.isEmpty ? small : medium).write(to:folder.appendingPathComponent("\(prefix)\(contentID)\(suffix).jpg"),options:.atomic) } }
                try catalog.execute("INSERT INTO image VALUES(\(contentID),\(try quote("/PIONEER/Artwork/00001/b\(contentID).jpg")))")
            }
            let artist=try lookupID("artist",source.track.artist), album=try lookupID("album",source.track.album,artist:artist,image:imageID), genre=try lookupID("genre",source.track.genre), key=try lookupID("key",source.includeKey ? input.track.preparationKey : "")
            let size=(try fm.attributesOfItem(atPath:target.path)[.size] as? NSNumber)?.intValue ?? 0
            let bits=sourceBits
            let values=[String(contentID),try quote(source.track.title),try quote(source.track.title),"''",String(Int(((grid?.bpm ?? source.track.bpm ?? 0)*100).rounded())),String(Int(duration)),"0","0",artist,album,genre,key,imageID,try quote(source.track.notes),String(min(5,max(0,source.track.rating))),try quote(audioPath),try quote(filename),String(size),String(type),String(Int(Double(size)*8/duration/1000)),String(bits),String(Int(format.sampleRate)),String(max(0,source.track.playCount ?? 0)),"1","1","''",String(dbID),String(contentID),try quote(analysisPath),grid == nil ? "0" : "41","788224","0"]
            try catalog.execute("INSERT INTO content(content_id,title,titleForSearch,subtitle,bpmx100,length,trackNo,discNo,artist_id_artist,album_id,genre_id,key_id,image_id,djComment,rating,path,fileName,fileSize,fileType,bitrate,bitDepth,samplingRate,djPlayCount,isHotCueAutoLoadOn,isKuvoDeliverStatusOn,kuvoDeliveryComment,masterDbId,masterContentId,analysisDataFilePath,analysedBits,contentLink,hasModified) VALUES("+values.joined(separator:",")+")")
            mapping[source.track.id]=contentID; var track=source.track; track.duration=duration; track.bpm=grid?.bpm ?? source.track.bpm;track.key=source.includeKey ? input.track.preparationKey : "";track.rating=min(5,max(0,track.rating));track.playCount=max(0,track.playCount ?? 0)
            intended.append((track,audioPath,analysisPath,cues,grid))
            if conversionHash != nil { try fm.removeItem(at:source.audio) }
        }
        var playlistCount=0,playlistOrigins=[PlaylistOrigin]()
        for playlist in library.playlists {
            let ids=playlist.trackIDs.compactMap { mapping[$0] }
            playlistCount += 1
            playlistOrigins.append(.init(usbIdentity:"onelibrary:\(dbID):\(playlistCount)",libraryID:playlist.id))
            try catalog.execute("INSERT INTO playlist VALUES(\(playlistCount),\(playlistCount-1),\(try quote(playlist.name)),NULL,0,0)")
            for (i,id) in ids.enumerated() { try catalog.execute("INSERT INTO playlist_content VALUES(\(playlistCount),\(id),\(i+1))") }
        }
        let formatter=DateFormatter(); formatter.locale=Locale(identifier:"en_US_POSIX"); formatter.timeZone=TimeZone(secondsFromGMT:0); formatter.dateFormat="yyyy-MM-dd"
        try catalog.execute("INSERT INTO property VALUES('', '1000', \(sources.count), \(try quote(formatter.string(from:started))), 0, \(dbID))")
        try catalog.finish()
        let plainData=try Data(contentsOf:plain); try require(plainData[20]==80,"Catalog reserve-byte setup failed")
        let legacy=try LegacyDeviceLibrary.build(catalog:plain,library:library,assetsRoot:root)
        let legacyModel=Library(tracks:intended.map { $0.0 },playlists:library.playlists)
        try LegacyDeviceLibrary.validate(legacy,library:legacyModel,under:root)
        try legacy.write(to:root.appendingPathComponent(LegacyDeviceLibrary.path),options:.atomic)
        let encrypted=try OneLibrary.encode(plainData), dbURL=catalogFolder.appendingPathComponent("exportLibrary.db")
        try encrypted.write(to:dbURL,options:.atomic); try fm.removeItem(at:plain)
        let parsed=try OneLibrary.read(encrypted)
        try require(parsed.tracks.count==sources.count && parsed.playlists.count==playlistCount,"Serialized catalog counts differ")
        for (expected,audioPath,path,cues,grid) in intended {
            guard let actual=parsed.tracks.first(where: { $0.usbRelativePath==String(audioPath.dropFirst()) }) else { throw Failure.invalid("Missing serialized track") }
            try require(actual.title==expected.title && actual.artist==expected.artist && actual.album==expected.album && actual.genre==expected.genre && actual.key==expected.key && actual.notes==expected.notes && actual.rating==expected.rating && actual.playCount==expected.playCount && abs((actual.bpm ?? 0)-(expected.bpm ?? 0))<0.02,"Serialized metadata differs")
            let datURL=root.appendingPathComponent(String(path.dropFirst())),dat=try read(datURL),ext=try read(datURL.deletingPathExtension().appendingPathExtension("EXT"))
            let a=try DeviceAnalysis.read(dat),b=try DeviceAnalysis.read(ext),decoded=(b.memory ?? a.memory ?? [])+(b.hot ?? a.hot ?? [])
            try require(HardwareMerge.sameCues(decoded,cues),"Serialized cues differ")
            let decodedGrid=try DeviceAnalysis.grid(dat,extended:ext)
            if let grid {
                guard let readGrid=decodedGrid else { throw Failure.invalid("Missing serialized grid") }
                // The format stores bar phase, not the user's chosen absolute bar-zero index.
                let barBeat=(grid.beat(at:readGrid.downbeat)/4).rounded()*4
                let constant=grid.steadyTempo==true || grid.points.count==1
                try require((!constant || abs(readGrid.bpm-grid.bpm)<0.03) && abs(grid.time(for:barBeat)-readGrid.downbeat)<0.002,"Serialized grid differs: "+expected.title+" (bar phase or constant tempo)")
            } else {
                try require(decodedGrid == nil && abs((actual.bpm ?? 0)-(expected.bpm ?? 0))<0.02,"Unexpected serialized grid or BPM")
            }
            let extra=try read(datURL.deletingPathExtension().appendingPathExtension("2EX")); _=try AudioWaveform.hardware(extra)
        }
        try LegacyDeviceLibrary.validatePair(legacy:legacy,plus:encrypted,root:root)
        let entries=try entries(under:root,ignoreControlFiles:true)
        var manifest=Manifest(id:id,created:started,tracks:sources.count,playlists:playlistCount,files:entries.sorted { $0.path<$1.path })
        manifest.warnings=artworkWarnings.isEmpty ? nil : artworkWarnings
        manifest.conversions=conversions.isEmpty ? nil : conversions
        manifest.playlistOrigins=playlistOrigins
        manifest.analysisCoverage=try intended.map { track,_,path,_,grid in
            let url=root.appendingPathComponent(String(path.dropFirst()))
            let tags=try ["DAT","EXT","2EX"].flatMap { ext in try DeviceAnalysis.sections(read(url.deletingPathExtension().appendingPathExtension(ext))).map { $0.0 } }
            return AnalysisCoverage(trackID:track.id,title:track.title,beatGrid:grid != nil,waveform:tags.contains { ["PWAV","PWV2","PWV3","PWV4","PWV5","PWV6","PWV7"].contains($0) },phrase:tags.contains("PSSI"))
        }
        try JSONEncoder().encode(manifest).write(to:root.appendingPathComponent("Recordbox-Experimental-Export.json"),options:.atomic)
        try fm.removeItem(at:root.appendingPathComponent("BUILDING.txt")); progress(sources.count,sources.count,"USB sync prepared")
        return manifest
    }
}

extension ExperimentalUSBWriter {
    static func entries(under root: URL,ignoreControlFiles: Bool = false) throws -> [Entry] {
        let canonical=root.resolvingSymlinksInPath().standardizedFileURL
        guard let enumerator=FileManager.default.enumerator(at:canonical,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey]) else { throw Failure.invalid("Cannot enumerate export") }
        var result=[Entry]()
        for case let url as URL in enumerator {
            let values=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            try require(values.isSymbolicLink != true,"Symbolic link in export")
            guard values.isRegularFile==true else { continue }
            let path=String(url.resolvingSymlinksInPath().standardizedFileURL.path.dropFirst(canonical.path.count+1))
            if ignoreControlFiles && ["BUILDING.txt","Recordbox-Experimental-Export.json",".recordbox-export-transaction.json"].contains(path) { continue }
            result.append(Entry(path:path,bytes:(try FileManager.default.attributesOfItem(atPath:url.path)[.size] as? NSNumber)?.intValue ?? 0,sha256:try LibraryTransfer.hash(url)))
        }
        return result
    }
    static func copyFile(_ source: URL,to destination: URL,expected: String) throws {
        let fm=FileManager.default,partial=URL(fileURLWithPath:destination.path+".partial")
        if fm.fileExists(atPath:partial.path) { try fm.removeItem(at:partial) }
        try Data().write(to:partial,options:.withoutOverwriting)
        let input=try FileHandle(forReadingFrom:source),output=try FileHandle(forWritingTo:partial)
        defer { try? input.close(); try? output.close() }
        var digest=SHA256()
        while try autoreleasepool(invoking:{ () throws -> Bool in
            try Task.checkCancellation()
            guard let data=try input.read(upToCount:524288),!data.isEmpty else { return false }
            digest.update(data:data);try output.write(contentsOf:data)
            return true
        }) {}
        try output.synchronize();try output.close();try input.close()
        let actual=digest.finalize().map { String(format:"%02x",$0) }.joined()
        try require(actual==expected,"Source checksum changed during publication")
        try fm.moveItem(at:partial,to:destination)
    }
    static func validate(_ manifest: Manifest, under root: URL, prefix: String? = nil) throws {
        try require((1...6).contains(manifest.version) && UUID(uuidString:manifest.id) != nil && manifest.state=="validated-experimental-unverified-hardware" && manifest.tracks>0 && !manifest.files.isEmpty,"Invalid USB sync manifest")
        try require(Set(manifest.files.map(\.path)).count==manifest.files.count && manifest.files.allSatisfy { ($0.path.hasPrefix("Contents/") || $0.path.hasPrefix("PIONEER/")) && $0.bytes>=0 },"Invalid or duplicate manifest paths")
        try require(manifest.files.contains { $0.path=="PIONEER/rekordbox/exportLibrary.db" },"Manifest has no OneLibrary catalog")
        if manifest.version>=6 { try require(manifest.files.contains { $0.path==LegacyDeviceLibrary.path },"Manifest has no legacy catalogue") }
        for entry in manifest.files where prefix == nil || entry.path.hasPrefix(prefix!) {
            try Task.checkCancellation()
            try autoreleasepool {
                let url=try DeviceLibrary.resolve(entry.path,under:root)
                let size=(try FileManager.default.attributesOfItem(atPath:url.path)[.size] as? NSNumber)?.intValue
                try require(size==entry.bytes && (try LibraryTransfer.hash(url))==entry.sha256,"Export checksum mismatch: "+entry.path)
            }
        }
        if let prefix {
            let folder=root.appendingPathComponent(String(prefix.dropLast()))
            let actual=try entries(under:folder).map { prefix+$0.path }.sorted()
            try require(actual==manifest.files.filter { $0.path.hasPrefix(prefix) }.map(\.path).sorted(),"Unexpected files in export tree")
        }
    }
    /// Destination must be empty, or carry this exact interrupted transaction. Existing libraries are rejected.
    static func publish(stage: URL, to target: URL, progress: @Sendable (Int,Int,String)->Void = { _,_,_ in }) throws {
        let fm=FileManager.default, manifestURL=stage.appendingPathComponent("Recordbox-Experimental-Export.json")
        let data=try Data(contentsOf:manifestURL),manifest=try JSONDecoder().decode(Manifest.self,from:data)
        try require(manifest.version >= 5,"This USB sync was prepared by an older app version. Prepare it again before writing; the previous candidate is retained for recovery.")
        try validate(manifest,under:stage)
        try USBPreflight.checkFiles(manifest.files, format: USBPreflight.format(target))
        let marker=target.appendingPathComponent(".recordbox-export-transaction.json"), partial=target.appendingPathComponent(".Recordbox-Export-"+manifest.id)
        let visible=try fm.contentsOfDirectory(at:target,includingPropertiesForKeys:nil).filter { !$0.lastPathComponent.hasPrefix(".") }
        if fm.fileExists(atPath:marker.path) {
            let existing=try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:marker))
            try require(existing==manifest,"A different interrupted export owns this USB")
            try require(visible.allSatisfy { ["Contents","PIONEER","Recordbox-Experimental-Export.json"].contains($0.lastPathComponent) },"Unexpected files appeared on this USB drive")
        } else {
            try require(visible.isEmpty,"This USB drive is not empty. Pair it in Sync Manager before replacing its contents.")
            try require(!fm.fileExists(atPath:partial.path),"Unmarked staging directory already exists")
            try data.write(to:marker,options:.atomic)
        }
        let catalog="PIONEER/rekordbox/exportLibrary.db"
        let ordered=manifest.files.sorted { a,b in
            if (a.path==catalog) != (b.path==catalog) { return b.path==catalog }
            return a.path<b.path
        }
        for (index,entry) in ordered.enumerated() {
            try Task.checkCancellation();progress(index,ordered.count,entry.path)
            try autoreleasepool {
                let source=try DeviceLibrary.resolve(entry.path,under:stage)
                let destination=try DeviceLibrary.resolve(entry.path,under:target)
                if fm.fileExists(atPath:destination.path) {
                    try require(try LibraryTransfer.hash(destination)==entry.sha256,"Interrupted USB file changed: "+entry.path)
                    return
                }
                try fm.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true)
                // Migrate an old interrupted directory-staged export one file at a
                // time. Never move a complete directory through a Files provider.
                let old=try DeviceLibrary.resolve(entry.path,under:partial)
                if fm.fileExists(atPath:old.path) {
                    try require(try LibraryTransfer.hash(old)==entry.sha256,"Interrupted staging file changed")
                    try copyFile(old,to:destination,expected:entry.sha256);try fm.removeItem(at:old)
                } else { try copyFile(source,to:destination,expected:entry.sha256) }
            }
        }
        progress(0,1,"Validating USB files…")
        try validate(manifest,under:target)
        let final=target.appendingPathComponent("Recordbox-Experimental-Export.json")
        if fm.fileExists(atPath:final.path) { try require(try Data(contentsOf:final)==data,"Export manifest changed") }
        else { try data.write(to:final,options:.atomic) }
        if fm.fileExists(atPath:partial.path) { try fm.removeItem(at:partial) }
        try fm.removeItem(at:marker)
        progress(manifest.files.count,manifest.files.count,"USB sync complete")
    }
    /// Rollback is limited to a marked, writer-owned export. It never removes pre-existing data.
    static func rollback(stage: URL, target: URL) throws {
        let fm=FileManager.default,manifest=try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:stage.appendingPathComponent("Recordbox-Experimental-Export.json")))
        let marker=target.appendingPathComponent(".recordbox-export-transaction.json")
        try require(fm.fileExists(atPath:marker.path),"No interrupted writer transaction to roll back")
        let owned=try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:marker))
        try require(owned==manifest,"Rollback transaction does not match")
        for top in ["PIONEER","Contents"] where fm.fileExists(atPath:target.appendingPathComponent(top).path) {
            let allowed=Dictionary(uniqueKeysWithValues:manifest.files.map { ($0.path,$0) })
            for entry in try entries(under:target.appendingPathComponent(top)) {
                let path=top+"/"+entry.path
                let completed=path.hasSuffix(".partial") ? String(path.dropLast(8)) : path
                guard let expected=allowed[completed] else { throw Failure.invalid("Unknown file in interrupted USB export") }
                if !path.hasSuffix(".partial") { try require(entry.sha256==expected.sha256,"Interrupted USB file changed") }
            }
        }
        let partial=target.appendingPathComponent(".Recordbox-Export-"+manifest.id)
        if fm.fileExists(atPath:partial.path) {
            let allowed=Set(manifest.files.flatMap { [$0.path,$0.path+".partial"] })
            try require(try entries(under:partial).allSatisfy { allowed.contains($0.path) },"Unknown files in interrupted staging directory")
        }
        for top in ["PIONEER","Contents"] where fm.fileExists(atPath:target.appendingPathComponent(top).path) { try fm.removeItem(at:target.appendingPathComponent(top)) }
        if fm.fileExists(atPath:partial.path) { try fm.removeItem(at:partial) }
        try fm.removeItem(at:marker)
    }
}


extension ExperimentalUSBWriter {
    static func artworkPaths(encrypted: Data,wal: Data = Data()) throws -> [String:String] {
        let data=try OneLibrary.checkpoint(encrypted,wal:wal),url=FileManager.default.temporaryDirectory.appendingPathComponent("RB-artwork-"+UUID().uuidString+".db")
        try data.write(to:url,options:.atomic);defer { try? FileManager.default.removeItem(at:url) }
        var db: OpaquePointer?
        try require(sqlite3_open_v2("file:"+url.path+"?immutable=1",&db,SQLITE_OPEN_READONLY|SQLITE_OPEN_URI,nil)==SQLITE_OK,"Cannot read artwork references")
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db,"SELECT c.path,i.path FROM content c JOIN image i ON i.image_id=c.image_id",-1,&statement,nil)==SQLITE_OK,let statement else { return [:] }
        defer { sqlite3_finalize(statement) }
        var result=[String:String](),count=0,status=sqlite3_step(statement)
        while status==SQLITE_ROW {
            count+=1;try require(count<=100000,"Too many artwork references")
            if let audio=sqlite3_column_text(statement,0),let image=sqlite3_column_text(statement,1) {
                result[String(cString:audio).trimmingCharacters(in:CharacterSet(charactersIn:"/"))]=String(cString:image).trimmingCharacters(in:CharacterSet(charactersIn:"/"))
            }
            status=sqlite3_step(statement)
        }
        try require(status==SQLITE_DONE,"Invalid artwork references");return result
    }
}

extension ExperimentalUSBWriter {
    struct FailedExport: Identifiable, Sendable {
        var id: String
        var bytes: Int64
        var created: Date
    }
    private static let buildingMarker=Data("Experimental OneLibrary export building; not ready for hardware.\n".utf8)
    private static func failedExport(_ name: String, under parent: URL, keeping: Set<String>) throws -> FailedExport? {
        let fm=FileManager.default,root=parent.resolvingSymlinksInPath().standardizedFileURL
        guard name==URL(fileURLWithPath:name).lastPathComponent,name.hasSuffix(".stage"),UUID(uuidString:String(name.dropLast(6))) != nil,!keeping.contains(name) else { return nil }
        let folder=root.appendingPathComponent(name)
        guard fm.fileExists(atPath:folder.path) else { return nil }
        let values=try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey,.creationDateKey])
        guard values.isDirectory==true,values.isSymbolicLink != true,folder.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent()==root else { return nil }
        guard !fm.fileExists(atPath:folder.appendingPathComponent("Recordbox-Experimental-Export.json").path),!fm.fileExists(atPath:folder.appendingPathComponent(".recordbox-export-transaction.json").path) else { return nil }
        let marker=folder.appendingPathComponent("BUILDING.txt")
        guard fm.fileExists(atPath:marker.path) else { return nil }
        let markerValues=try marker.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard markerValues.isRegularFile==true,markerValues.isSymbolicLink != true,markerValues.fileSize==buildingMarker.count,try Data(contentsOf:marker)==buildingMarker else { return nil }
        let allowed:Set<String>=["BUILDING.txt","Contents","PIONEER","Conversion Work","catalog-plain.sqlite","catalog-plain.sqlite-journal","catalog-plain.sqlite-wal","catalog-plain.sqlite-shm"]
        guard try fm.contentsOfDirectory(atPath:folder.path).allSatisfy({ allowed.contains($0) }) else { return nil }
        guard let entries=fm.enumerator(at:folder,includingPropertiesForKeys:[.isSymbolicLinkKey,.isRegularFileKey,.fileSizeKey]) else { return nil }
        var bytes:Int64=0,count=0
        for case let url as URL in entries {
            try Task.checkCancellation();count += 1
            try require(count<=100_000,"Too many files in failed export storage")
            let attributes=try url.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey,.fileSizeKey])
            guard attributes.isSymbolicLink != true,url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(folder.path+"/") else { return nil }
            if attributes.isRegularFile==true { bytes += Int64(max(0,attributes.fileSize ?? 0)) }
        }
        return FailedExport(id:name,bytes:bytes,created:values.creationDate ?? .distantPast)
    }
    static func failedExports(under parent: URL, keeping: Set<String> = []) throws -> [FailedExport] {
        let fm=FileManager.default
        guard fm.fileExists(atPath:parent.path) else { return [] }
        guard try parent.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else { throw Failure.invalid("Export storage is a symbolic link; nothing was cleared") }
        var result=[FailedExport]()
        for name in try fm.contentsOfDirectory(atPath:parent.path) {
            if let item=try failedExport(name,under:parent,keeping:keeping) { result.append(item) }
        }
        return result.sorted { $0.created<$1.created }
    }
    @discardableResult static func clearFailedExports(_ names: Set<String>, under parent: URL, keeping: Set<String> = [], progress: @Sendable (Int,Int)->Void = { _,_ in }) throws -> Int {
        guard FileManager.default.fileExists(atPath:parent.path) else { return 0 }
        try require(try parent.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true,"Export storage is a symbolic link; nothing was cleared")
        let fm=FileManager.default,root=parent.resolvingSymlinksInPath().standardizedFileURL
        var removed=0
        for name in names.sorted() {
            try Task.checkCancellation()
            guard try failedExport(name,under:root,keeping:keeping) != nil else { continue }
            let folder=root.appendingPathComponent(name)
            // Keep the ownership marker until large data is gone, so interrupted cleanup can retry.
            for child in try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) where child.lastPathComponent != "BUILDING.txt" { try fm.removeItem(at:child) }
            try fm.removeItem(at:folder.appendingPathComponent("BUILDING.txt"));try fm.removeItem(at:folder)
            removed += 1;progress(removed,names.count)
        }
        return removed
    }
}

extension ExperimentalUSBWriter {
    struct TestUSBReset: Codable {
        var id: String
        var entries: [String]
        var manifestSHA256: String
        var archiveName: String { ".recordbox-reset-"+id }
    }
    /// Narrow development reset: only the user's named disposable, with our export marker.
    /// Visible contents are moved, never deleted. A durable plan resumes partial moves.
    static func prepareDisposableTestUSB(_ target: URL) throws -> URL {
        try archiveUSBContents(target,testOnly:true)
    }
    /// Call only after a verified drive identity and the user's replacement confirmation.
    static func archiveUSBContents(_ target: URL,testOnly: Bool) throws -> URL {
        let fm=FileManager.default
        if testOnly { try require(target.lastPathComponent=="5859028099","This reset is restricted to disposable USB 5859028099. Other drives are protected.") }
        let values=try target.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        try require(values.isDirectory==true && values.isSymbolicLink != true,"Choose the test USB root folder")
        let journalURL=target.appendingPathComponent(".recordbox-test-reset.json")
        if testOnly { try require(!fm.fileExists(atPath:target.appendingPathComponent(".recordbox-export-transaction.json").path),"This USB has an interrupted export. Use Write / resume with its original staged candidate.") }
        func visible() throws -> [URL] { try fm.contentsOfDirectory(at:target,includingPropertiesForKeys:nil).filter {
            let name=$0.lastPathComponent
            return !name.hasPrefix(".") || (!testOnly && (name==".recordbox-export-transaction.json" || name.hasPrefix(".Recordbox-Export-")))
        } }
        func bounded(_ url: URL,_ maximum: Int) throws -> Data {
            let info=try url.resourceValues(forKeys:[.isSymbolicLinkKey,.fileSizeKey])
            try require(info.isSymbolicLink != true && (info.fileSize ?? maximum+1)<=maximum,"Invalid test reset control file")
            return try Data(contentsOf:url)
        }
        let plan: TestUSBReset
        if fm.fileExists(atPath:journalURL.path) {
            plan=try JSONDecoder().decode(TestUSBReset.self,from:bounded(journalURL,1024*1024))
        } else {
            let manifestURL=target.appendingPathComponent("Recordbox-Experimental-Export.json")
            let marked=fm.fileExists(atPath:manifestURL.path)
            if testOnly { try require(marked,"This USB has no Recordbox test-export marker. Its contents are protected.") }
            let data=marked ? try bounded(manifestURL,8*1024*1024) : Data()
            if testOnly {
                let object=try JSONSerialization.jsonObject(with:data) as? [String:Any]
                try require(["hardware-crash-diagnostic-unverified","validated-experimental-unverified-hardware"].contains(object?["state"] as? String ?? "") && object?["files"] is [[String:Any]],"This is not a recognized Recordbox test export")
                try require(!fm.fileExists(atPath:target.appendingPathComponent("PIONEER/rekordbox/export.pdb").path),"A legacy Rekordbox library is present. This test reset will not move it.")
            }
            let entries=try visible().map(\.lastPathComponent).sorted()
            plan=TestUSBReset(id:UUID().uuidString,entries:entries,manifestSHA256:marked ? sha(data) : "")
            let archive=target.appendingPathComponent(plan.archiveName,isDirectory:true)
            try fm.createDirectory(at:archive,withIntermediateDirectories:false)
            try JSONEncoder().encode(plan).write(to:journalURL,options:.atomic)
        }
        try require(UUID(uuidString:plan.id) != nil && plan.entries.count<=10000 && Set(plan.entries).count==plan.entries.count && plan.entries.allSatisfy { (!$0.hasPrefix(".") || (!testOnly && ($0==".recordbox-export-transaction.json" || $0.hasPrefix(".Recordbox-Export-")))) && $0==URL(fileURLWithPath:$0).lastPathComponent && !$0.contains("/") },"Invalid reset recovery plan")
        let archive=target.appendingPathComponent(plan.archiveName,isDirectory:true)
        let archiveValues=try archive.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        try require(archiveValues.isDirectory==true && archiveValues.isSymbolicLink != true,"Invalid reset recovery folder")
        let originalManifest=target.appendingPathComponent("Recordbox-Experimental-Export.json")
        let savedManifest=archive.appendingPathComponent("Recordbox-Experimental-Export.json")
        let manifestURL=fm.fileExists(atPath:originalManifest.path) ? originalManifest : savedManifest
        if !plan.manifestSHA256.isEmpty { try require(try sha(bounded(manifestURL,8*1024*1024))==plan.manifestSHA256,"The test export marker changed during reset") }
        try require(try visible().allSatisfy { plan.entries.contains($0.lastPathComponent) },"Unexpected files appeared during reset. Recovery contents are retained.")
        for name in plan.entries {
            try Task.checkCancellation()
            let source=target.appendingPathComponent(name),saved=archive.appendingPathComponent(name)
            let sourceExists=fm.fileExists(atPath:source.path),savedExists=fm.fileExists(atPath:saved.path)
            try require(sourceExists != savedExists,"Reset recovery conflict: "+name)
            if sourceExists {
                let info=try source.resourceValues(forKeys:[.isSymbolicLinkKey])
                try require(info.isSymbolicLink != true,"A symbolic link cannot be reset: "+name)
                try fm.moveItem(at:source,to:saved)
            }
        }
        try require(try visible().isEmpty,"The test destination is not empty after reset")
        try fm.moveItem(at:journalURL,to:archive.appendingPathComponent("RESET.json"))
        return archive
    }
    static func exportPayloadBytes(_ manifest: Manifest) throws -> Int64 {
        var total:Int64=0
        for file in manifest.files {
            try require(file.bytes>=0,"Invalid staged file size")
            let (next,overflow)=total.addingReportingOverflow(Int64(file.bytes))
            try require(!overflow,"Staged export is too large");total=next
        }
        return total
    }
}

/// The Files picker grants directory access; volume metadata determines whether it is a drive root.
struct USBDriveRoot: Identifiable, Sendable {
    let url: URL
    let name: String
    let identity: String
    let readOnly: Bool
    var id: String { identity }
    struct Facts: Codable, Sendable {
        var directory: Bool?
        var symbolicLink: Bool?
        var ubiquitous: Bool?
        var root: Bool?
        var local: Bool?
        var internalDevice: Bool?
        var removable: Bool?
        var ejectable: Bool?
        var readOnly: Bool?
        var uuid: String?
        var name: String?
    }
    static func inspect(_ url: URL) throws -> USBDriveRoot {
        let values=try url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey,.isUbiquitousItemKey,.isVolumeKey,.volumeURLKey,.volumeIsLocalKey,.volumeIsInternalKey,.volumeIsRemovableKey,.volumeIsEjectableKey,.volumeIsReadOnlyKey,.volumeUUIDStringKey,.volumeLocalizedNameKey])
        let canonical=url.standardizedFileURL.resolvingSymlinksInPath()
        let volume=values.volume?.standardizedFileURL.resolvingSymlinksInPath()
        let facts=Facts(directory:values.isDirectory,symbolicLink:values.isSymbolicLink,ubiquitous:values.isUbiquitousItem,root:values.isVolume==true || volume?.path==canonical.path,local:values.volumeIsLocal,internalDevice:values.volumeIsInternal,removable:values.volumeIsRemovable,ejectable:values.volumeIsEjectable,readOnly:values.volumeIsReadOnly,uuid:values.volumeUUIDString,name:values.volumeLocalizedName)
        // Keep the latest volume facts locally for diagnosing provider/platform differences.
        let diagnostics=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("RecordboxMobile",isDirectory:true)
        try? FileManager.default.createDirectory(at:diagnostics,withIntermediateDirectories:true)
        if let data=try? JSONEncoder().encode(facts) { try? data.write(to:diagnostics.appendingPathComponent("usb-root-inspection.json"),options:.atomic) }
        return try verified(url,facts:facts)
    }
    static func verified(_ url: URL,facts: Facts) throws -> USBDriveRoot {
        try ExperimentalUSBWriter.require(url.isFileURL && facts.directory==true && facts.symbolicLink != true,"Choose the USB drive itself under Locations.")
        try ExperimentalUSBWriter.require(facts.root==true,"Select the USB drive root, rather than PIONEER, Contents, or another folder inside it.")
        // iOS USB roots can omit internalDevice while positively reporting removable media.
        let external=facts.internalDevice==false || (facts.internalDevice==nil && (facts.removable==true || facts.ejectable==true))
        try ExperimentalUSBWriter.require(facts.ubiquitous != true && facts.local==true && external,"Choose a connected removable USB drive. On My iPhone, cloud storage and network locations cannot be used as a USB.")
        guard let uuid=facts.uuid,!uuid.isEmpty else { throw ExperimentalUSBWriter.Failure.invalid("iOS could not verify this drive's identity. Reconnect it and choose the drive itself under Locations.") }
        return USBDriveRoot(url:url,name:facts.name ?? url.lastPathComponent,identity:uuid+"|"+url.standardizedFileURL.resolvingSymlinksInPath().path,readOnly:facts.readOnly==true)
    }
}

extension ExperimentalUSBWriter {
    struct PlaylistOrigin: Codable, Equatable { var usbIdentity: String;var libraryID: UUID }
    static func inboundPlaylistOrigins(under root: URL) -> ([String:UUID],Bool) {
        let path=root.appendingPathComponent("Recordbox-Experimental-Export.json")
        guard let size=try? path.resourceValues(forKeys:[.fileSizeKey]).fileSize,size<=8*1024*1024,
              let data=try? Data(contentsOf:path),let manifest=try? JSONDecoder().decode(Manifest.self,from:data),
              manifest.state=="validated-experimental-unverified-hardware" else { return ([:],false) }
        var origins=[String:UUID]()
        for item in manifest.playlistOrigins ?? [] { origins[item.usbIdentity]=item.libraryID }
        return (origins,true)
    }
}

enum USBInboundFingerprint {
    /// Baseline our own serialized output, so generated waveforms/metadata are
    /// not mistaken for new hardware edits on the next connection.
    static func exportedBaseline(under root:URL) throws -> USBInboundBaseline {
        let manifest=try JSONDecoder().decode(ExperimentalUSBWriter.Manifest.self,from:Data(contentsOf:root.appendingPathComponent("Recordbox-Experimental-Export.json")))
        let library=try OneLibrary.read(Data(contentsOf:root.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db")))
        let references=try DeviceAnalysis.hardwareIndex(under:root)
        let hashes=Dictionary(uniqueKeysWithValues:manifest.files.map { ($0.path,$0.sha256) })
        var baseline=USBInboundBaseline(ratings: [:]),trackHashes=[UUID:String]()
        for item in library.tracks {
            guard let path=item.usbRelativePath,let hash=hashes[path] else { throw DeviceLibrary.Failure.invalid }
            let revision=references.first { $0.audioPath==path }?.revision ?? ""
            baseline.ratings?[path] = item.rating
            baseline.tracks[path]=try track(item,hash:hash,revision:revision)
            trackHashes[item.id]=hash
        }
        for item in library.playlists {
            baseline.playlists[item.transferIdentity ?? item.id.uuidString]=try playlist(item,hashes:trackHashes)
        }
        return baseline
    }
    static func track(_ track: Track,hash: String,revision: String) throws -> String {
        let object:[String:Any] = ["title":track.title,"artist":track.artist,"album":track.album,"genre":track.genre,"bpm":track.bpm.map { $0 as Any } ?? NSNull(),"key":track.key,"rating":track.rating,"notes":track.notes,"tags":track.tags.map { $0 as Any } ?? NSNull(),"playCount":track.playCount.map { $0 as Any } ?? NSNull(),"hash":hash,"analysis":revision]
        return ExperimentalUSBWriter.sha(try JSONSerialization.data(withJSONObject:object,options:.sortedKeys))
    }
    static func playlist(_ playlist: Playlist,hashes: [UUID:String]) throws -> String {
        ExperimentalUSBWriter.sha(try JSONSerialization.data(withJSONObject:["name":playlist.name,"tracks":playlist.trackIDs.map { hashes[$0] ?? "missing" }],options:.sortedKeys))
    }
    static func catalog(under root: URL) throws -> String {
        let fm=FileManager.default
        let plus=try DeviceLibrary.resolve("PIONEER/rekordbox/exportLibrary.db",under:root)
        let legacy=try DeviceLibrary.resolve("PIONEER/rekordbox/export.pdb",under:root)
        let file=fm.fileExists(atPath:plus.path) ? plus : legacy
        guard fm.fileExists(atPath:file.path) else { return "audio" }
        var digest=SHA256()
        for url in [file,URL(fileURLWithPath:file.path+"-wal")] + (file == plus ? [legacy] : []) where fm.fileExists(atPath:url.path) {
            let handle=try FileHandle(forReadingFrom:url);defer { try? handle.close() }
            while let data=try handle.read(upToCount:524288),!data.isEmpty { try Task.checkCancellation();digest.update(data:data) }
        }
        return digest.finalize().map { String(format:"%02x",$0) }.joined()
    }
}


/// Position is in source sample frames; signed speed changes pitch like vinyl.
struct VinylScratchState {
    var position:Double
    var velocity=0.0
    mutating func advance(toward target:Double,rate:Double,length:Int64) -> Double {
        let frame=position
        let bounded=target.isFinite ? min(24,max(-24,target)) : 0
        velocity+=(bounded-velocity)*(1-exp(-1/(rate*0.008)))
        position=min(Double(max(0,length-1)),max(0,position+velocity))
        return frame
    }
}
extension PCMPreviewCache {
    /// Runs on the serial decoder queue, never on the realtime audio callback.
    func scratch(state:inout VinylScratchState,targetVelocity:Double,frames:Int,fadeIn:Bool=false) throws -> AVAudioPCMBuffer {
        guard frames>0,frames<=4096,file.length>0,
              let result=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(frames)),
              let output=result.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
        result.frameLength=AVAudioFrameCount(frames)
        var current:AVAudioPCMBuffer?,currentIndex:Int64 = -1
        func sample(_ frame:Int64,_ channel:Int) throws -> Float {
            let frame=min(file.length-1,max(0,frame)),index=frame/chunkFrames
            if currentIndex != index { current=try segment(at:index*chunkFrames).buffer;currentIndex=index }
            guard let current,let input=current.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
            let offset=Int(frame-index*chunkFrames)
            guard offset<Int(current.frameLength) else { throw CocoaError(.fileReadCorruptFile) }
            return input[channel][offset]
        }
        for i in 0..<frames {
            let position=state.advance(toward:targetVelocity,rate:file.processingFormat.sampleRate,length:file.length)
            let lower=Int64(position.rounded(.down)),fraction=Float(position-Double(lower))
            let outside=(position<=0 && state.velocity<0) || (position>=Double(file.length-1) && state.velocity>0)
            let gain:Float=outside ? 0 : Float(min(1,abs(state.velocity)*30))*(fadeIn ? Float(min(1,Double(i)/64)) : 1)
            for channel in 0..<Int(file.processingFormat.channelCount) {
                let a=try sample(lower,channel),b=try sample(lower+1,channel)
                output[channel][i]=(a+(b-a)*fraction)*gain
            }
        }
        return result
    }
}

extension ExperimentalUSBWriter {
    struct USBRecoveryRecord:Codable {
        var driveIdentity:String
        var archiveName:String
        var created:Date?
        var driveName:String?
        var files:[Entry]
        var verified:Bool
    }
    /// A verified phone copy replaces on-USB recovery storage before space is reclaimed.
    /// Partial copies/deletions resume from the durable local inventory.
    static func moveRecoveryToPhone(from target:URL,to backups:URL,identity:String,driveName:String?=nil,progress:@Sendable (Int,Int,String)->Void = {_,_,_ in}) throws {
        let identity=String(identity.split(separator:"|").first ?? Substring(identity))
        let fm=FileManager.default
        let archives=try fm.contentsOfDirectory(at:target,includingPropertiesForKeys:nil).filter {
            $0.lastPathComponent.hasPrefix(".recordbox-reset-") && UUID(uuidString:String($0.lastPathComponent.dropFirst(".recordbox-reset-".count))) != nil
        }.sorted { $0.lastPathComponent<$1.lastPathComponent }
        for archive in archives {
            try Task.checkCancellation()
            let name=archive.lastPathComponent
            let destination=backups.appendingPathComponent(sha(Data(identity.utf8)),isDirectory:true).appendingPathComponent(name,isDirectory:true)
            let control=destination.appendingPathComponent("RECOVERY.json"),payload=destination.appendingPathComponent("Files",isDirectory:true)
            func inventory(_ root:URL) throws -> [Entry] {
                var entries=[Entry]()
                let info=try root.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
                try require(info.isDirectory==true && info.isSymbolicLink != true,"Invalid USB recovery folder")
                var enumerationError:Error?
                guard let iterator=fm.enumerator(at:root,includingPropertiesForKeys:[.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey,.fileSizeKey],errorHandler:{ _,error in enumerationError=error;return false }) else { throw Failure.invalid("Cannot list USB recovery contents") }
                for case let url as URL in iterator {
                    try Task.checkCancellation()
                    let values=try url.resourceValues(forKeys:[.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey,.fileSizeKey])
                    try require(values.isSymbolicLink != true,"Recovery contains a symbolic link")
                    if values.isDirectory==true { continue }
                    try require(values.isRegularFile==true,"Unsupported recovery file")
                    let path=String(url.path.dropFirst(root.path.count+1))
                    _=try DeviceLibrary.resolve(path,under:root)
                    entries.append(Entry(path:path,bytes:values.fileSize ?? 0,sha256:try LibraryTransfer.hash(url)))
                    try require(entries.count<=200_000,"Too many USB recovery files")
                }
                if let enumerationError { throw enumerationError }
                return entries.sorted { $0.path<$1.path }
            }
            var record:USBRecoveryRecord
            if fm.fileExists(atPath:control.path) {
                let info=try control.resourceValues(forKeys:[.isSymbolicLinkKey,.fileSizeKey])
                try require(info.isSymbolicLink != true && (info.fileSize ?? Int.max)<=32*1024*1024,"Invalid recovery inventory")
                record=try JSONDecoder().decode(USBRecoveryRecord.self,from:Data(contentsOf:control))
                try require(record.driveIdentity==identity && record.archiveName==name,"Recovery inventory belongs to another USB")
            } else {
                let reset=try JSONDecoder().decode(TestUSBReset.self,from:Data(contentsOf:archive.appendingPathComponent("RESET.json")))
                try require(reset.archiveName==name,"Unrecognized USB recovery archive")
                record=USBRecoveryRecord(driveIdentity:identity,archiveName:name,created:Date(),driveName:driveName,files:try inventory(archive),verified:false)
                try fm.createDirectory(at:payload,withIntermediateDirectories:true)
                try JSONEncoder().encode(record).write(to:control,options:.atomic)
            }
            try require(Set(record.files.map(\.path)).count==record.files.count && record.files.allSatisfy { $0.bytes>=0 },"Invalid recovery entries")
            var remaining:Int64=0
            for entry in record.files {
                let saved=try DeviceLibrary.resolve(entry.path,under:payload)
                if !fm.fileExists(atPath:saved.path) { remaining+=Int64(entry.bytes) }
            }
            let free=try? destination.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity
            if let free { try require(Int64(free)>=remaining+16*1024*1024,"The iPhone needs "+ByteCountFormatter.string(fromByteCount:remaining,countStyle:.file)+" free to retain the USB recovery backup. Existing USB recovery files are kept.") }
            for (i,entry) in record.files.enumerated() {
                try Task.checkCancellation();progress(i,record.files.count,"Backing up USB · "+entry.path)
                let saved=try DeviceLibrary.resolve(entry.path,under:payload),source=try DeviceLibrary.resolve(entry.path,under:archive)
                if fm.fileExists(atPath:saved.path) { try require(try LibraryTransfer.hash(saved)==entry.sha256,"Phone recovery copy differs: "+entry.path) }
                else {
                    try require(!record.verified,"A verified recovery file is missing on the phone")
                    try fm.createDirectory(at:saved.deletingLastPathComponent(),withIntermediateDirectories:true)
                    try copyFile(source,to:saved,expected:entry.sha256)
                }
            }
            // Recheck everything before reclaiming any USB space, including resume.
            for entry in record.files {
                let saved=try DeviceLibrary.resolve(entry.path,under:payload)
                try require(try LibraryTransfer.hash(saved)==entry.sha256,"Phone recovery validation failed")
            }
            let existing=try inventory(archive),expected=Dictionary(uniqueKeysWithValues:record.files.map { ($0.path,$0) })
            try require(existing.allSatisfy { expected[$0.path]==$0 },"USB recovery contents changed; nothing will be removed")
            if !record.verified { try require(existing.count==record.files.count,"USB recovery files went missing before verification") }
            record.verified=true
            try JSONEncoder().encode(record).write(to:control,options:.atomic)
            try Task.checkCancellation()
            try fm.removeItem(at:archive)
        }
    }
    static func restorePhoneRecovery(_ backup:URL,to emptyTarget:URL,identity:String) throws {
        let identity=String(identity.split(separator:"|").first ?? Substring(identity))
        let fm=FileManager.default,data=try Data(contentsOf:backup.appendingPathComponent("RECOVERY.json"))
        let record=try JSONDecoder().decode(USBRecoveryRecord.self,from:data)
        try require(record.verified && record.driveIdentity==identity,"Recovery does not belong to this USB")
        let marker=emptyTarget.appendingPathComponent(".recordbox-recovery-restore.json")
        if fm.fileExists(atPath:marker.path) { try require(try Data(contentsOf:marker)==data,"Another recovery owns this USB") }
        else {
            try require(try fm.contentsOfDirectory(at:emptyTarget,includingPropertiesForKeys:nil).allSatisfy { $0.lastPathComponent.hasPrefix(".") },"Restore requires an empty destination; existing files are protected")
            try data.write(to:marker,options:.withoutOverwriting)
        }
        let source=backup.appendingPathComponent("Files")
        for entry in record.files where entry.path != "RESET.json" {
            try Task.checkCancellation()
            let from=try DeviceLibrary.resolve(entry.path,under:source),to=try DeviceLibrary.resolve(entry.path,under:emptyTarget)
            if fm.fileExists(atPath:to.path) { try require(try LibraryTransfer.hash(to)==entry.sha256,"An existing file differs from this recovery");continue }
            try fm.createDirectory(at:to.deletingLastPathComponent(),withIntermediateDirectories:true)
            try copyFile(from,to:to,expected:entry.sha256)
        }
        try fm.removeItem(at:marker)
    }
}


extension ExperimentalUSBWriter {
    static let replacementMarker = ".recordbox-replacement.json"
    struct Replacement: Codable {
        var manifest: Manifest
        var clearing: Bool
    }
    static func replacement(under target: URL) throws -> Replacement? {
        let url=target.appendingPathComponent(replacementMarker)
        guard FileManager.default.fileExists(atPath:url.path) else { return nil }
        let info=try url.resourceValues(forKeys:[.isSymbolicLinkKey,.fileSizeKey])
        try require(info.isSymbolicLink != true && (info.fileSize ?? Int.max)<=8*1024*1024,"Invalid USB replacement marker")
        return try JSONDecoder().decode(Replacement.self,from:Data(contentsOf:url))
    }
    static func saveReplacement(_ state:Replacement,under target:URL) throws {
        let url=target.appendingPathComponent(replacementMarker)
        try JSONEncoder().encode(state).write(to:url,options:.atomic)
        let handle=try FileHandle(forWritingTo:url);defer { try? handle.close() };try handle.synchronize()
    }
    /// Persist before the first deletion. Repeated clears keep this ownership record.
    static func beginReplacement(_ manifest:Manifest,under target:URL) throws -> Bool {
        if let saved=try replacement(under:target) {
            try require(saved.manifest==manifest,"Another candidate owns the interrupted USB replacement")
            return saved.clearing
        }
        try saveReplacement(Replacement(manifest:manifest,clearing:true),under:target)
        return true
    }
    static func markReplacementCleared(_ manifest:Manifest,under target:URL) throws {
        guard let state=try replacement(under:target),state.manifest==manifest else { throw Failure.invalid("USB replacement ownership changed") }
        try saveReplacement(Replacement(manifest:manifest,clearing:false),under:target)
    }
    /// Restore only absent audio with exact manifest bytes; never change catalog/ANLZ.
    static func restoreMissingAudio(under target:URL,tracks:[Track],audio:URL,candidate:URL?,progress:@Sendable(Int,Int,String)->Void={_,_,_ in}) throws -> Int {
        let fm=FileManager.default,manifestURL=target.appendingPathComponent("Recordbox-Experimental-Export.json")
        guard fm.fileExists(atPath:manifestURL.path) else { return 0 }
        let info=try manifestURL.resourceValues(forKeys:[.isSymbolicLinkKey,.fileSizeKey])
        try require(info.isSymbolicLink != true && (info.fileSize ?? Int.max)<=8*1024*1024,"Invalid audio recovery manifest")
        let manifest=try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:manifestURL))
        try require(manifest.state=="validated-experimental-unverified-hardware" && Set(manifest.files.map(\.path)).count==manifest.files.count,"Invalid audio recovery inventory")
        let local=Dictionary(grouping:tracks,by: { $0.transferHash ?? "" })
        let contents=target.appendingPathComponent("Contents")
        let names=fm.fileExists(atPath:contents.path) ? try fm.contentsOfDirectory(atPath:contents.path) : []
        let visibleAudio=Set(names.map { "Contents/"+$0 })
        var plan=[(URL,URL,String)](),unavailable=0
        for entry in manifest.files where entry.path.hasPrefix("Contents/") {
            try Task.checkCancellation()
            if visibleAudio.contains(entry.path) { continue }
            let destination=try DeviceLibrary.resolve(entry.path,under:target)
            guard !fm.fileExists(atPath:destination.path) else { continue }
            var options=[URL]()
            let id=UUID(uuidString:destination.deletingPathExtension().lastPathComponent)
            let candidates=(local[entry.sha256] ?? []) + tracks.filter { id != nil && $0.id==id }
            for track in candidates {
                if let name=track.localFile,name==URL(fileURLWithPath:name).lastPathComponent { options.append(try DeviceLibrary.resolve(name,under:audio)) }
            }
            if let candidate { options.append(try DeviceLibrary.resolve(entry.path,under:candidate)) }
            if let source=options.first(where: { (try? LibraryTransfer.hash($0))==entry.sha256 }) { plan.append((source,destination,entry.sha256)) }
            else { unavailable += 1 }
        }
        try require(unavailable==0,"USB audio is incomplete; \(unavailable) missing file(s) cannot be restored with verified library bytes. USB cues and analysis were kept.")
        for (i,item) in plan.enumerated() {
            try Task.checkCancellation();progress(i,plan.count,item.1.lastPathComponent)
            try fm.createDirectory(at:item.1.deletingLastPathComponent(),withIntermediateDirectories:true)
            try copyFile(item.0,to:item.1,expected:item.2)
            try require(try LibraryTransfer.hash(item.1)==item.2,"Restored USB audio differs")
        }
        return plan.count
    }
    /// Caller must verify the exact disposable volume and explicit erase authorization.
    static func eraseDisposableContents(_ target:URL,preserving:Set<String>=[],progress:@Sendable (Int,Int,String)->Void = {_,_,_ in}) throws {
        let fm=FileManager.default
        let root=try target.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        try require(root.isDirectory==true && root.isSymbolicLink != true,"Invalid USB drive root")
        let system=Set([".Spotlight-V100",".fseventsd",".TemporaryItems"]).union(preserving)
        let entries=try fm.contentsOfDirectory(at:target,includingPropertiesForKeys:nil).filter { !system.contains($0.lastPathComponent) }
        for (i,entry) in entries.enumerated() {
            try Task.checkCancellation()
            try require(entry.deletingLastPathComponent().standardizedFileURL==target.standardizedFileURL,"Unsafe USB erase path")
            progress(i,entries.count,"Clearing USB drive · "+entry.lastPathComponent)
            // Removing a symlink removes only the link, never its destination.
            try fm.removeItem(at:entry)
        }
        let remaining=try fm.contentsOfDirectory(atPath:target.path)
        try require(remaining.allSatisfy { system.contains($0) },"Some USB files could not be cleared")
        progress(entries.count,entries.count,"USB drive cleared")
    }
}

enum USBBackupStorage {
    private static let names=["USB Recovery Backups",".USB Backup Cleanup"]
    static func measure(under root:URL) throws -> Int64 {
        let fm=FileManager.default
        var total:Int64=0
        for name in names {
            let folder=root.appendingPathComponent(name,isDirectory:true)
            guard fm.fileExists(atPath:folder.path) else { continue }
            let values=try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            try ExperimentalUSBWriter.require(values.isDirectory==true && values.isSymbolicLink != true,"Invalid app-owned USB backup directory")
            var failure:Error?
            guard let files=fm.enumerator(at:folder,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey],errorHandler:{ _,error in failure=error;return false }) else { throw CocoaError(.fileReadUnknown) }
            for case let file as URL in files {
                try Task.checkCancellation()
                let info=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                try ExperimentalUSBWriter.require(info.isSymbolicLink != true,"USB backup storage contains a symbolic link; nothing was cleared")
                if info.isRegularFile==true { total+=Int64(max(0,info.fileSize ?? 0)) }
            }
            if let failure { throw failure }
        }
        return total
    }
    static func clear(under root:URL) throws -> Int64 {
        let fm=FileManager.default,bytes=try measure(under:root)
        let source=root.appendingPathComponent(names[0],isDirectory:true),quarantine=root.appendingPathComponent(names[1],isDirectory:true)
        if fm.fileExists(atPath:quarantine.path) { try Task.checkCancellation();try fm.removeItem(at:quarantine) }
        if fm.fileExists(atPath:source.path) {
            try Task.checkCancellation()
            try fm.moveItem(at:source,to:quarantine)
            try fm.removeItem(at:quarantine)
        }
        return bytes
    }
}

/// Only app-owned scratch/cache directories are pruned. Never library audio.
enum MobileStorageMaintenance {
    @discardableResult static func shareAudio(in candidate:URL,tracks:[Track],audio:URL) throws -> Int {
        guard let data=try? Data(contentsOf:candidate.appendingPathComponent("Recordbox-Experimental-Export.json")),let manifest=try? JSONDecoder().decode(ExperimentalUSBWriter.Manifest.self,from:data) else { return 0 }
        var shared=0
        let fm=FileManager.default,byID=Dictionary(grouping:tracks,by: \.id)
        for entry in manifest.files where entry.path.hasPrefix("Contents/") {
            try Task.checkCancellation()
            let id=UUID(uuidString:URL(fileURLWithPath:entry.path).deletingPathExtension().lastPathComponent)
            guard let id,let track=byID[id]?.first,let name=track.localFile,name==URL(fileURLWithPath:name).lastPathComponent else { continue }
            let source=audio.appendingPathComponent(name),target=try DeviceLibrary.resolve(entry.path,under:candidate)
            guard let sourceInfo=try? fm.attributesOfItem(atPath:source.path),let targetInfo=try? fm.attributesOfItem(atPath:target.path) else { continue }
            if let inode=sourceInfo[.systemFileNumber] as? NSNumber,let device=sourceInfo[.systemNumber] as? NSNumber,
               inode==targetInfo[.systemFileNumber] as? NSNumber,device==targetInfo[.systemNumber] as? NSNumber { continue }
            guard (sourceInfo[.size] as? NSNumber)?.intValue==entry.bytes,try LibraryTransfer.hash(source)==entry.sha256 else { continue }
            let link=URL(fileURLWithPath:target.path+".shared-link")
            try? fm.removeItem(at:link)
            try fm.linkItem(at:source,to:link)
            defer { try? fm.removeItem(at:link) }
            let status=link.path.withCString { from in target.path.withCString { to in Darwin.rename(from,to) } }
            guard status==0 else { throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO) }
            shared+=1
        }
        return shared
    }
    static func canonicalDirectory(_ url:URL) -> String {
        var path=URL(fileURLWithPath:url.path,isDirectory:true).resolvingSymlinksInPath().standardizedFileURL.path
        while path.count>1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }
    static func prune(root:URL,keeping:URL?,waveforms:Set<String>) throws {
        let fm=FileManager.default,exports=root.appendingPathComponent("Experimental Exports")
        let retained=keeping.map(canonicalDirectory)
        if let retained {
            try ExperimentalUSBWriter.require((retained as NSString).deletingLastPathComponent==canonicalDirectory(exports),"Active export is outside the owned cache; nothing was cleared")
        }
        if fm.fileExists(atPath:exports.path) {
            try ExperimentalUSBWriter.require(try exports.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true,"Unsafe export cache path")
            for item in try fm.contentsOfDirectory(at:exports,includingPropertiesForKeys:[.isSymbolicLinkKey]) {
                if canonicalDirectory(item)==retained { continue }
                guard UUID(uuidString:item.deletingPathExtension().lastPathComponent) != nil,["stage","failed"].contains(item.pathExtension) else { continue }
                guard try item.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else { continue }
                try fm.removeItem(at:item)
            }
        }
        let folder=root.appendingPathComponent("Hardware Waveforms")
        if fm.fileExists(atPath:folder.path),try folder.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true {
            for item in try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.isSymbolicLinkKey]) where item.pathExtension=="rbw" && !waveforms.contains(item.lastPathComponent) {
                if try item.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true { try fm.removeItem(at:item) }
            }
        }
    }
    static func bytes(_ folder:URL) -> Int64 {
        guard let files=FileManager.default.enumerator(at:folder,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]) else { return 0 }
        var total:Int64=0
        for case let file as URL in files {
            guard let info=try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),info.isRegularFile==true,info.isSymbolicLink != true else { continue }
            total+=Int64(info.fileSize ?? 0)
        }
        return total
    }
}

/// Files-provider URLs can report the phone/cache volume's capacity. Such a
/// value must never reject an otherwise writable external USB destination.
enum USBStorageCapacity {
    struct Values { var total:Int64?;var available:Int64? }
    static func trusted(_ url:URL) -> Values? {
        var fresh=URL(fileURLWithPath:url.path);fresh.removeAllCachedResourceValues()
        guard !url.path.contains("/LiveFiles/"),!url.path.contains("/File Provider Storage/"),
              let info=try? fresh.resourceValues(forKeys:[.volumeIsInternalKey,.volumeIsLocalKey,.volumeTotalCapacityKey,.volumeAvailableCapacityKey]),
              info.volumeIsInternal==false,info.volumeIsLocal==true else { return nil }
        return Values(total:info.volumeTotalCapacity.map(Int64.init),available:info.volumeAvailableCapacity.map(Int64.init))
    }
}

/// Read-only filesystem diff. Bulky audio/waveform payloads use filesystem change
/// stamps; catalogs/WAL and cue/grid DAT/EXT files are content-checked even when
/// their timestamps are preserved. Explicit deep checking bypasses this cache.
/// Git-index style fast path: reuse content hashes only for the same published
/// receipt and unchanged, freshly observed file stamps. Unknown files are read.
enum USBVerifiedContentIndex {
    static func hashes(receipt:ExperimentalUSBWriter.Manifest?,expectedManifestID:String?,verified:USBChangeSnapshot?,current:USBChangeSnapshot?) -> [String:String] {
        guard let receipt,receipt.id==expectedManifestID,let verified,let current,
              verified.version==2,current.version==2 else { return [:] }
        var result=[String:String]()
        for entry in receipt.files {
            guard entry.path.hasPrefix("Contents/"),let old=verified.files[entry.path],
                  let now=current.files[entry.path],old==now,now.bytes==Int64(entry.bytes) else { continue }
            result[entry.path]=entry.sha256
        }
        return result
    }
}

/// Per-volume metadata cache, never an audio backup. Unknown or changed stamps
/// require reading their bytes; catalog/WAL fingerprints are always refreshed.
struct USBInboundContentIndex:Codable {
    struct Audio:Codable { var stamp:USBChangeSnapshot.File;var sha256:String }
    var version=1
    var audio:[String:Audio]=[:]
    var snapshot:USBChangeSnapshot?
    var analysis:[DeviceAnalysis.HardwareReference]=[]
    func hash(_ path:String,in current:USBChangeSnapshot?) -> String? {
        guard version==1,current?.version==2,let saved=audio[path],let stamp=current?.files[path],saved.stamp==stamp else { return nil }
        return saved.sha256
    }
    mutating func hardware(under root:URL,current:USBChangeSnapshot) throws -> [DeviceAnalysis.HardwareReference] {
        let old=Dictionary(grouping:analysis,by:\.analysisPath)
        var references=[DeviceAnalysis.HardwareReference]()
        for path in current.files.keys.sorted() where path.hasPrefix("PIONEER/USBANLZ/") && path.hasSuffix(".DAT") {
            try Task.checkCancellation()
            let base=(path as NSString).deletingPathExtension
            let same=version==1 && snapshot?.version==2 && [".DAT",".EXT",".2EX"].allSatisfy { snapshot?.files[base+$0]==current.files[base+$0] }
            if same,let candidates=old[path],candidates.count==1 { references.append(candidates[0]);continue }
            let file=try DeviceAnalysis.hardwareFile(path,under:root)
            references.append(.init(audioPath:file.audioPath,analysisPath:path,revision:file.revision))
        }
        analysis=references;snapshot=current
        return Dictionary(grouping:references,by:\.audioPath).values.compactMap { $0.count==1 ? $0.first : nil }.sorted { $0.audioPath<$1.audioPath }
    }
    mutating func record(_ hashes:[String:String],snapshot:USBChangeSnapshot?) {
        guard let snapshot,snapshot.version==2 else { return }
        audio=hashes.reduce(into:[:]) { result,pair in if let stamp=snapshot.files[pair.key] { result[pair.key]=Audio(stamp:stamp,sha256:pair.value) } }
    }
}

struct USBChangeSnapshot:Codable,Equatable,Sendable {
    struct File:Codable,Equatable,Sendable {
        var bytes:Int64
        var modified:Date
        var digest:String?
    }
    var version=2
    var files:[String:File]
    static func relativePath(_ url:URL,depth:Int) throws -> String {
        let parts=Array(url.pathComponents.suffix(depth))
        guard depth>0,depth<=256,parts.count==depth,parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }) else { throw DeviceLibrary.Failure.invalid }
        return parts.joined(separator:"/")
    }
    func matches(_ previous:USBChangeSnapshot)->Bool {
        if self==previous { return true }
        // Version 1 sliced a provider URL prefix. A provider may return /var and
        // /private/var aliases; migrate only a single, fully verified prefix.
        guard version==2,previous.version==1,files.count==previous.files.count else { return false }
        guard let first=files.keys.first else { return true }
        for key in previous.files.keys where key==first || key.hasSuffix("/"+first) {
            let prefix=String(key.dropLast(first.count))
            if files.allSatisfy({ previous.files[prefix+$0.key]==$0.value }) { return true }
        }
        return false
    }
    static func capture(under root:URL,previous:USBChangeSnapshot?=nil) throws -> USBChangeSnapshot {
        let fm=FileManager.default,root=root.resolvingSymlinksInPath().standardizedFileURL
        guard !fm.fileExists(atPath:root.appendingPathComponent(".recordbox-export-transaction.json").path), !fm.fileExists(atPath:root.appendingPathComponent(ExperimentalUSBWriter.replacementMarker).path), !fm.fileExists(atPath:root.appendingPathComponent(USBIncrementalSync.marker).path) else { throw DeviceLibrary.Failure.invalid }
        let keys:Set<URLResourceKey>=[.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey]
        var failure:Error?
        guard let enumerator=fm.enumerator(at:root,includingPropertiesForKeys:Array(keys),options:[.skipsHiddenFiles],errorHandler:{ _,error in failure=error;return false }) else { throw DeviceLibrary.Failure.invalid }
        var files=[String:File]()
        for case let url as URL in enumerator {
            try Task.checkCancellation()
            try autoreleasepool {
                let values=try url.resourceValues(forKeys:keys)
                guard values.isSymbolicLink != true else { throw DeviceLibrary.Failure.invalid }
                if values.isDirectory==true {
                    if url.lastPathComponent=="System Volume Information" { enumerator.skipDescendants() }
                    return
                }
                guard values.isRegularFile==true,let bytes=values.fileSize,let modified=values.contentModificationDate,files.count<200000 else { throw DeviceLibrary.Failure.invalid }
                let path=try relativePath(url,depth:enumerator.level),name=url.lastPathComponent.lowercased(),ext=url.pathExtension.lowercased()
                if name.hasSuffix("-shm") { return }
                let control=["dat","ext","pdb","db"].contains(ext) || name.hasSuffix("-wal") || name=="recordbox-experimental-export.json"
                let cached=previous?.version==2 ? previous?.files[path] : nil
                let unchangedAnalysis=path.hasPrefix("PIONEER/USBANLZ/") && cached?.bytes==Int64(bytes) && cached?.modified==modified && cached?.digest != nil
                let digest=control ? (unchangedAnalysis ? cached?.digest : try LibraryTransfer.hash(url)) : nil
                if control {
                    var fresh=url;fresh.removeAllCachedResourceValues()
                    let after=try fresh.resourceValues(forKeys:keys)
                    guard values.fileSize==after.fileSize,values.contentModificationDate==after.contentModificationDate else { throw DeviceLibrary.Failure.invalid }
                }
                files[path]=File(bytes:Int64(bytes),modified:modified,digest:digest)
            }
        }
        if let failure { throw failure }
        return USBChangeSnapshot(files:files)
    }
}

/// File-level publication for already paired, app-owned libraries. No drive clear.
enum USBIncrementalSync {
    static let marker = ".recordbox-incremental.json"
    static let sparseFile = "playlist-delta.json"
    struct Sparse: Codable { var baseID:String; var catalogSHA:String }
    struct State: Codable {
        var manifest:ExperimentalUSBWriter.Manifest
        var previous:ExperimentalUSBWriter.Manifest
        var changed:[String]
        var removed:[String]
        var before:[String:String]
        var published=false
        var recoverable:Bool? // nil for transactions prepared by the older writer
        var prepared:Bool?
    }
    struct Result: Codable { var written:Int;var reused:Int;var removed:Int;var bytes:Int64;var writtenPaths:[String];var removedPaths:[String] }
    static func manifest(under root:URL) throws -> ExperimentalUSBWriter.Manifest {
        let url=root.appendingPathComponent("Recordbox-Experimental-Export.json")
        let info=try url.resourceValues(forKeys:[.isSymbolicLinkKey,.fileSizeKey])
        try ExperimentalUSBWriter.require(info.isSymbolicLink != true && (info.fileSize ?? Int.max)<=8*1024*1024,"Invalid incremental manifest")
        let value=try JSONDecoder().decode(ExperimentalUSBWriter.Manifest.self,from:Data(contentsOf:url))
        try ExperimentalUSBWriter.require((5...6).contains(value.version) && UUID(uuidString:value.id) != nil && value.state=="validated-experimental-unverified-hardware" && Set(value.files.map(\.path)).count==value.files.count,"Unsupported incremental manifest")
        for entry in value.files {
            try ExperimentalUSBWriter.require((entry.path.hasPrefix("Contents/") || entry.path.hasPrefix("PIONEER/")) && entry.bytes>=0,"Invalid incremental file")
            let parts=entry.path.split(separator:"/")
            try ExperimentalUSBWriter.require(parts.map(String.init).joined(separator:"/")==entry.path && parts.allSatisfy { $0 != "." && $0 != ".." && !$0.contains(":") } && !entry.path.contains("\\") && !entry.path.contains("\0"),"Unsafe incremental path")
            try ExperimentalUSBWriter.require(entry.sha256.utf8.count==64 && entry.sha256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) },"Invalid incremental checksum")
        }
        return value
    }
    static func pending(under root:URL) throws -> State? {
        let url=root.appendingPathComponent(marker)
        guard FileManager.default.fileExists(atPath:url.path) else { return nil }
        let info=try url.resourceValues(forKeys:[.isSymbolicLinkKey,.fileSizeKey])
        try ExperimentalUSBWriter.require(info.isSymbolicLink != true && (info.fileSize ?? Int.max)<=24*1024*1024,"Invalid incremental transaction")
        let state=try JSONDecoder().decode(State.self,from:Data(contentsOf:url))
        try ExperimentalUSBWriter.require(UUID(uuidString:state.manifest.id) != nil,"Invalid transaction identity")
        let wanted=Set(state.manifest.files.map(\.path)),owned=Set(state.previous.files.map(\.path)).union(["PIONEER/rekordbox/exportLibrary.db-wal","PIONEER/rekordbox/exportLibrary.db-shm"])
        for path in wanted.union(owned) {
            let parts=path.split(separator:"/")
            try ExperimentalUSBWriter.require((path.hasPrefix("Contents/") || path.hasPrefix("PIONEER/")) && parts.map(String.init).joined(separator:"/")==path && parts.allSatisfy { $0 != "." && $0 != ".." && !$0.contains(":") } && !path.contains("\\") && !path.contains("\0"),"Unsafe incremental ownership path")
        }
        try ExperimentalUSBWriter.require(Set(state.changed).count==state.changed.count && Set(state.changed).isSubset(of:wanted) && Set(state.removed).count==state.removed.count && Set(state.removed).isSubset(of:owned) && Set(state.removed).isDisjoint(with:wanted) && Set(state.before.keys).isSubset(of:Set(state.changed+state.removed)),"Invalid incremental ownership record")
        return state
    }
    static func save(_ state:State,under root:URL) throws {
        let url=root.appendingPathComponent(marker)
        try JSONEncoder().encode(state).write(to:url,options:.atomic)
        let file=try FileHandle(forWritingTo:url);defer { try? file.close() };try file.synchronize()
    }
    static func replace(_ source:URL,to destination:URL,hash:String) throws {
        let temporary=destination.deletingLastPathComponent().appendingPathComponent(".rb-delta-"+hash)
        let partial=URL(fileURLWithPath:temporary.path+".partial")
        defer { try? FileManager.default.removeItem(at:temporary);try? FileManager.default.removeItem(at:partial) }
        if FileManager.default.fileExists(atPath:temporary.path) {
            try ExperimentalUSBWriter.require(try LibraryTransfer.hash(temporary)==hash,"Interrupted replacement temporary file differs")
        } else { try ExperimentalUSBWriter.copyFile(source,to:temporary,expected:hash) }
        guard rename(temporary.path,destination.path)==0 else { throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO) }
        try ExperimentalUSBWriter.require(try LibraryTransfer.hash(destination)==hash,"Incremental USB file differs")
    }
    /// Shared read-only planner for both the review screen and publication.
    static func plan(stage: URL, root: URL, wanted: ExperimentalUSBWriter.Manifest,
                     verified: USBChangeSnapshot?, replaceExisting: Bool, resumed: State? = nil,
                     progress: @Sendable (Int,Int,String)->Void = {_,_,_ in}) throws -> State {
        let fm = FileManager.default, catalog = "PIONEER/rekordbox/exportLibrary.db"
        var state:State
        if let resumed {
            try ExperimentalUSBWriter.require(resumed.manifest==wanted,"Another candidate owns the interrupted incremental update")
            state=resumed
        } else {
            let previous:ExperimentalUSBWriter.Manifest
            if replaceExisting {
                // Replace only catalogue control files. Older assets and unrelated
                // USB data remain; no whole-drive erase or whole-audio backup.
                let controls=[catalog,LegacyDeviceLibrary.path,catalog+"-wal",catalog+"-shm"]
                var files=[ExperimentalUSBWriter.Entry]()
                for path in controls {
                    let url=try DeviceLibrary.resolve(path,under:root)
                    if fm.fileExists(atPath:url.path) {
                        let info=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                        try ExperimentalUSBWriter.require(info.isRegularFile==true && info.isSymbolicLink != true,"Unsafe existing catalogue")
                        files.append(.init(path:path,bytes:info.fileSize ?? 0,sha256:try LibraryTransfer.hash(url)))
                    }
                }
                previous = .init(id:"replacement",created:Date(),tracks:0,playlists:0,files:files)
            } else { previous=try manifest(under:root) }
            let sparseData=try? Data(contentsOf:stage.appendingPathComponent(sparseFile))
            if let data=sparseData {
                let sparse=try JSONDecoder().decode(Sparse.self,from:data)
                try ExperimentalUSBWriter.require(sparse.baseID==previous.id && sparse.catalogSHA == LibraryTransfer.hash(DeviceLibrary.resolve(catalog,under:root)),"USB changed after playlist preparation")
            }
            let old=Dictionary(uniqueKeysWithValues:previous.files.map { ($0.path,$0) })
            var changed=[String](),before=[String:String]()
            let sparse=sparseData != nil
            if sparse { try ExperimentalUSBWriter.require(wanted.files.filter { $0.path != catalog && $0.path != LegacyDeviceLibrary.path }==previous.files.filter { $0.path != catalog && $0.path != LegacyDeviceLibrary.path },"Playlist update changed non-catalog assets") }
            for (i,entry) in wanted.files.enumerated() {
                if sparse && entry.path != catalog && entry.path != LegacyDeviceLibrary.path { continue }
                try Task.checkCancellation();if i%64==0 { progress(i,wanted.files.count,"Comparing USB files…") }
                let destination=try DeviceLibrary.resolve(entry.path,under:root)
                if fm.fileExists(atPath:destination.path) {
                    let info=try destination.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey])
                    try ExperimentalUSBWriter.require(info.isRegularFile==true && info.isSymbolicLink != true,"Unsafe incremental destination")
                    if old[entry.path]==entry,let stamp=verified?.files[entry.path],stamp.bytes==Int64(entry.bytes),
                       info.fileSize==entry.bytes,info.contentModificationDate==stamp.modified { continue }
                    let hash=try LibraryTransfer.hash(destination)
                    if hash==entry.sha256 { continue }
                    try ExperimentalUSBWriter.require(old[entry.path] != nil,"An unrelated USB file occupies an export path; it was kept: "+entry.path)
                    before[entry.path]=hash
                }
                let source=try DeviceLibrary.resolve(entry.path,under:stage)
                try ExperimentalUSBWriter.require(fm.fileExists(atPath:source.path),"USB assets changed; prepare a complete candidate before updating")
                changed.append(entry.path)
            }
            let desired=Set(wanted.files.map(\.path))
            var removed=previous.files.map(\.path).filter { !desired.contains($0) }
            for suffix in ["-wal","-shm"] where fm.fileExists(atPath:root.appendingPathComponent(catalog+suffix).path) { removed.append(catalog+suffix) }
            removed=Array(Set(removed)).sorted()
            for path in removed {
                let url=try DeviceLibrary.resolve(path,under:root)
                if fm.fileExists(atPath:url.path) { before[path]=try LibraryTransfer.hash(url) }
            }
            state=State(manifest:wanted,previous:previous,changed:changed,removed:removed,before:before)
            state.recoverable=true;state.prepared=false
        }
        return state
    }
    static func publish(stage:URL,to root:URL,verified:USBChangeSnapshot?=nil,replaceExisting:Bool=false,progress:@Sendable(Int,Int,String)->Void={_,_,_ in}) throws -> Result {
        let fm=FileManager.default,wanted=try manifest(under:stage),catalog="PIONEER/rekordbox/exportLibrary.db"
        if fm.fileExists(atPath:stage.appendingPathComponent(sparseFile).path) {
            if wanted.version>=6 { try LegacyDeviceLibrary.validatePair(legacy:Data(contentsOf:stage.appendingPathComponent(LegacyDeviceLibrary.path)),plus:Data(contentsOf:stage.appendingPathComponent(catalog)),root:root) }
        } else {
            try ExperimentalUSBWriter.validate(wanted,under:stage)
            if wanted.version>=6 { try LegacyDeviceLibrary.validatePair(legacy:Data(contentsOf:stage.appendingPathComponent(LegacyDeviceLibrary.path)),plus:Data(contentsOf:stage.appendingPathComponent(catalog)),root:stage) }
        }
        let resumed = try pending(under: root)
        var state = try plan(stage: stage, root: root, wanted: wanted, verified: verified,
                             replaceExisting: replaceExisting, resumed: resumed, progress: progress)
        try USBPreflight.checkFiles(wanted.files, format: USBPreflight.format(root))
        if resumed == nil {
            try USBPreflight.checkSpace(state, root: root)
            try save(state,under:root)
        }
        let recovery=root.appendingPathComponent(".recordbox-transaction-"+wanted.id)
        let entries=Dictionary(uniqueKeysWithValues:wanted.files.map { ($0.path,$0) })
        if state.recoverable==true && state.prepared != true {
            for path in state.before.keys.sorted() {
                let source=try DeviceLibrary.resolve(path,under:root)
                let backup=try DeviceLibrary.resolve("old/"+path,under:recovery)
                try fm.createDirectory(at:backup.deletingLastPathComponent(),withIntermediateDirectories:true)
                if fm.fileExists(atPath:backup.path) {
                    try ExperimentalUSBWriter.require(try LibraryTransfer.hash(backup)==state.before[path],"Rollback copy differs")
                } else { try ExperimentalUSBWriter.copyFile(source,to:backup,expected:state.before[path]!) }
            }
            // Copy/check every replacement before publishing even the first file.
            for path in state.changed {
                guard let entry=entries[path] else { throw DeviceLibrary.Failure.invalid }
                let target=try DeviceLibrary.resolve("new/"+path,under:recovery)
                try fm.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
                if fm.fileExists(atPath:target.path) {
                    try ExperimentalUSBWriter.require(try LibraryTransfer.hash(target)==entry.sha256,"Staged USB replacement differs")
                } else { try ExperimentalUSBWriter.copyFile(DeviceLibrary.resolve(path,under:stage),to:target,expected:entry.sha256) }
            }
            state.prepared=true;try save(state,under:root)
        }
        if resumed != nil {
            let changed=Set(state.changed)
            for (i,entry) in wanted.files.enumerated() where state.published || !changed.contains(entry.path) {
                try Task.checkCancellation()
                if i%64==0 { progress(i,wanted.files.count,"Checking interrupted USB update…") }
                try ExperimentalUSBWriter.require(try LibraryTransfer.hash(DeviceLibrary.resolve(entry.path,under:root))==entry.sha256,"USB data changed during interrupted update; its new data was kept")
            }
        }
        let ordered=state.changed.sorted { a,b in a==catalog ? false : b==catalog ? true : a<b }
        if !state.published {
            do {
            // Old committed WAL frames must never accompany a new database.
            // Their verified rollback copies were made before this point.
            if state.recoverable==true {
                for path in state.removed where path==catalog+"-wal" || path==catalog+"-shm" {
                    let url=try DeviceLibrary.resolve(path,under:root)
                    if fm.fileExists(atPath:url.path) {
                        try ExperimentalUSBWriter.require(try LibraryTransfer.hash(url)==state.before[path],"USB WAL changed during publication")
                        try fm.removeItem(at:url)
                    }
                }
            }
            for (i,path) in ordered.enumerated() {
                try Task.checkCancellation();progress(i,max(1,ordered.count),"Updating · "+path)
                guard let entry=entries[path] else { throw DeviceLibrary.Failure.invalid }
                let destination=try DeviceLibrary.resolve(path,under:root)
                if fm.fileExists(atPath:destination.path) {
                    let hash=try LibraryTransfer.hash(destination)
                    if hash==entry.sha256 { continue }
                    try ExperimentalUSBWriter.require(hash==state.before[path],"USB file changed during an interrupted update; its new data was kept")
                } else { try ExperimentalUSBWriter.require(state.before[path]==nil,"An existing USB file disappeared during update") }
                try fm.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true)
                let source=state.recoverable==true ? try DeviceLibrary.resolve("new/"+path,under:recovery) : try DeviceLibrary.resolve(path,under:stage)
                try replace(source,to:destination,hash:entry.sha256)
            }
            let parsed=try OneLibrary.read(Data(contentsOf:DeviceLibrary.resolve(catalog,under:root)))
            try ExperimentalUSBWriter.require(parsed.tracks.count==wanted.tracks && parsed.playlists.count==wanted.playlists,"Incremental catalog counts differ")
            if wanted.version>=6 {
                try LegacyDeviceLibrary.validatePair(legacy:Data(contentsOf:DeviceLibrary.resolve(LegacyDeviceLibrary.path,under:root)),plus:Data(contentsOf:DeviceLibrary.resolve(catalog,under:root)),root:root)
                let legacy=try DeviceLibrary.read(Data(contentsOf:DeviceLibrary.resolve(LegacyDeviceLibrary.path,under:root)))
                try ExperimentalUSBWriter.require(legacy.tracks.count==wanted.tracks && legacy.playlists.count==wanted.playlists,"Incremental legacy catalogue counts differ")
            }
            state.published=true;try save(state,under:root)
            } catch {
                if state.recoverable==true {
                    // Cancellation must not prevent restoring the prior catalogue.
                    // Keep journal + backups if the volume has disconnected; the
                    // next sync can resume from either the old or new file hashes.
                    state.published=false
                    try restore(state,under:root)
                    state.prepared=false;try save(state,under:root)
                }
                throw error
            }
        }
        for path in state.removed {
            try Task.checkCancellation()
            let url=try DeviceLibrary.resolve(path,under:root)
            if fm.fileExists(atPath:url.path) {
                try ExperimentalUSBWriter.require(try LibraryTransfer.hash(url)==state.before[path],"Obsolete USB file changed; it was kept")
                try fm.removeItem(at:url)
            }
        }
        try JSONEncoder().encode(wanted).write(to:root.appendingPathComponent("Recordbox-Experimental-Export.json"),options:.atomic)
        try fm.removeItem(at:root.appendingPathComponent(marker))
        if fm.fileExists(atPath:recovery.path) { try fm.removeItem(at:recovery) }
        let result=Result(written:state.changed.count,reused:wanted.files.count-state.changed.count,removed:state.removed.count,bytes:state.changed.reduce(0) { $0+Int64(entries[$1]?.bytes ?? 0) },writtenPaths:state.changed,removedPaths:state.removed)
        progress(1,1,"USB changes synced")
        return result
    }
    /// Restore only journaled replacements. No cancellation checks: failure
    /// recovery must complete even when the export task was cancelled.
    static func restore(_ state:State,under root:URL) throws {
        let fm=FileManager.default,recovery=root.appendingPathComponent(".recordbox-transaction-"+state.manifest.id)
        let entries=Dictionary(uniqueKeysWithValues:state.manifest.files.map { ($0.path,$0) })
        func hash(_ url:URL) throws -> String {
            let file=try FileHandle(forReadingFrom:url);defer { try? file.close() }
            var digest=SHA256()
            while let data=try file.read(upToCount:524288),!data.isEmpty { digest.update(data:data) }
            return digest.finalize().map { String(format:"%02x",$0) }.joined()
        }
        for path in (state.changed+state.removed).reversed() {
            let destination=try DeviceLibrary.resolve(path,under:root)
            let current=fm.fileExists(atPath:destination.path) ? try hash(destination) : nil
            if let old=state.before[path] {
                if current==old { continue }
                try ExperimentalUSBWriter.require(current==nil || current==entries[path]?.sha256,"USB file changed externally; rollback kept it")
                let backup=try DeviceLibrary.resolve("old/"+path,under:recovery)
                try ExperimentalUSBWriter.require(try hash(backup)==old,"Rollback copy differs")
                try Data(contentsOf:backup).write(to:destination,options:.atomic)
            } else if let current {
                try ExperimentalUSBWriter.require(current==entries[path]?.sha256,"New USB file changed externally; rollback kept it")
                try fm.removeItem(at:destination)
            }
        }
    }
    /// Create a catalog-only candidate while preserving content IDs and every asset.
    static func playlists(_ library:Library,from root:URL,at stage:URL,baseline:USBInboundBaseline) throws -> ExperimentalUSBWriter.Manifest {
        let fm=FileManager.default,base=try manifest(under:root),catalog="PIONEER/rekordbox/exportLibrary.db"
        let source=try DeviceLibrary.resolve(catalog,under:root),encrypted=try Data(contentsOf:source)
        try ExperimentalUSBWriter.require(!fm.fileExists(atPath:source.path+"-wal"),"Playlist update requires a checkpointed catalog")
        let parsed=try OneLibrary.read(encrypted)
        var mapping=[UUID:Track]()
        for track in parsed.tracks {
            guard let path=track.usbRelativePath,let id=UUID(uuidString:String(URL(fileURLWithPath:path).deletingPathExtension().lastPathComponent.prefix(36))),mapping[id]==nil else { throw DeviceLibrary.Failure.invalid }
            mapping[id]=track
        }
        try ExperimentalUSBWriter.require(Set(mapping.keys)==Set(library.tracks.map(\.id)),"Playlist-only update cannot change music selection")
        try fm.createDirectory(at:stage,withIntermediateDirectories:true)
        let plain=stage.appendingPathComponent("playlist-work.sqlite")
        try OneLibrary.decode(encrypted).write(to:plain,options:.atomic)
        defer { try? fm.removeItem(at:plain) }
        var db:OpaquePointer?
        try ExperimentalUSBWriter.require(sqlite3_open_v2(plain.path,&db,SQLITE_OPEN_READWRITE,nil)==SQLITE_OK,"Cannot prepare playlist catalog")
        defer { sqlite3_close(db) }
        func execute(_ sql:String) throws { try ExperimentalUSBWriter.require(sqlite3_exec(db,sql,nil,nil,nil)==SQLITE_OK,"Playlist catalog update failed") }
        try execute("PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; BEGIN IMMEDIATE; DELETE FROM playlist_content; DELETE FROM playlist;")
        let hashes=Dictionary(uniqueKeysWithValues:base.files.map { ($0.path,$0.sha256) })
        var origins=[ExperimentalUSBWriter.PlaylistOrigin](),master:String?
        for track in parsed.tracks {
            if let value=track.sourceTrackID { try ExperimentalUSBWriter.require(Int(value) != nil,"Invalid USB content ID") }
        }
        // Keep the existing master database identity used by playlist transfer IDs.
        master=parsed.playlists.first?.transferIdentity?.split(separator:":").dropFirst().first.map(String.init)
        if master==nil {
            var statement:OpaquePointer?
            if sqlite3_prepare_v2(db,"SELECT myTagMasterDBID FROM property LIMIT 1",-1,&statement,nil)==SQLITE_OK,sqlite3_step(statement)==SQLITE_ROW { master=String(sqlite3_column_int64(statement,0)) }
            sqlite3_finalize(statement)
        }
        guard let master else { throw DeviceLibrary.Failure.invalid }
        for (index,list) in library.playlists.enumerated() {
            let id=index+1
            try execute("INSERT INTO playlist VALUES(\(id),\(index),\(try ExperimentalUSBWriter.Catalog.quote(list.name)),NULL,0,0)")
            for (offset,trackID) in list.trackIDs.enumerated() {
                guard let content=mapping[trackID]?.sourceTrackID,Int(content) != nil else { throw DeviceLibrary.Failure.invalid }
                try execute("INSERT INTO playlist_content VALUES(\(id),\(content),\(offset+1))")
            }
            origins.append(.init(usbIdentity:"onelibrary:\(master):\(id)",libraryID:list.id))
        }
        try execute("COMMIT;")
        try fm.createDirectory(at:stage.appendingPathComponent("PIONEER/rekordbox"),withIntermediateDirectories:true)
        let legacy=try LegacyDeviceLibrary.build(catalog:plain,library:library,assetsRoot:root)
        // Assets remain on the paired drive for this sparse candidate.
        try legacy.write(to:stage.appendingPathComponent(LegacyDeviceLibrary.path),options:.atomic)
        let updated=try OneLibrary.encode(Data(contentsOf:plain)),destination=try DeviceLibrary.resolve(catalog,under:stage)
        try fm.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true)
        try updated.write(to:destination,options:.atomic)
        let check=try OneLibrary.read(updated)
        try ExperimentalUSBWriter.require(check.tracks.count==parsed.tracks.count && check.playlists.count==library.playlists.count,"Serialized playlist catalog differs")
        for (actual,expected) in zip(check.playlists,library.playlists) {
            let expectedPaths=expected.trackIDs.compactMap { mapping[$0]?.usbRelativePath }
            let actualPaths=check.tracks(in:actual).compactMap(\.usbRelativePath)
            try ExperimentalUSBWriter.require(actual.name==expected.name && actualPaths==expectedPaths,"Serialized playlist order differs")
        }
        try LegacyDeviceLibrary.validatePair(legacy:legacy,plus:updated,root:root)
        var result=base;result.id=UUID().uuidString;result.created=Date();result.playlists=library.playlists.count;result.playlistOrigins=origins
        guard let index=result.files.firstIndex(where: { $0.path==catalog }) else { throw DeviceLibrary.Failure.invalid }
        result.files[index] = .init(path:catalog,bytes:updated.count,sha256:ExperimentalUSBWriter.sha(updated))
        result.version=6;result.target="OneLibrary + legacy Device Library"
        result.limitations.removeAll { $0=="No legacy export.pdb" }
        result.files.removeAll { $0.path==LegacyDeviceLibrary.path }
        result.files.append(.init(path:LegacyDeviceLibrary.path,bytes:legacy.count,sha256:ExperimentalUSBWriter.sha(legacy)))
        result.files.sort { $0.path<$1.path }
        try JSONEncoder().encode(result).write(to:stage.appendingPathComponent("Recordbox-Experimental-Export.json"),options:.atomic)
        try JSONEncoder().encode(Sparse(baseID:base.id,catalogSHA:ExperimentalUSBWriter.sha(encrypted))).write(to:stage.appendingPathComponent(sparseFile),options:.atomic)
        var next=baseline;next.playlists=[:]
        let byID=Dictionary(uniqueKeysWithValues:check.tracks.compactMap { t in t.usbRelativePath.flatMap { hashes[$0].map { (t.id,$0) } } })
        for list in check.playlists { next.playlists[list.transferIdentity ?? list.id.uuidString]=try USBInboundFingerprint.playlist(list,hashes:byID) }
        try JSONEncoder().encode(next).write(to:stage.appendingPathComponent("playlist-baseline.json"),options:.atomic)
        return result
    }
}

extension USBChangeSnapshot {
    /// Publication changes only the journaled paths. Reuse the reviewed remainder.
    func refreshing(_ paths:Set<String>,removing:Set<String>,under root:URL) throws -> USBChangeSnapshot {
        var result=self
        for path in removing { result.files[path]=nil }
        for path in paths {
            let url=try DeviceLibrary.resolve(path,under:root)
            let info=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey])
            guard info.isRegularFile==true,info.isSymbolicLink != true,let bytes=info.fileSize,let modified=info.contentModificationDate else { throw DeviceLibrary.Failure.invalid }
            let control=["dat","ext","pdb","db"].contains(url.pathExtension.lowercased()) || path.hasSuffix("-wal") || path=="Recordbox-Experimental-Export.json"
            let digest=control ? try LibraryTransfer.hash(url) : nil
            result.files[path]=File(bytes:Int64(bytes),modified:modified,digest:digest)
        }
        return result
    }
}

enum USBPreflight {
    static func format(_ root: URL) -> String? {
        var info = statfs()
        guard root.path.withCString({ statfs($0, &info) }) == 0 else { return nil }
        let name = withUnsafeBytes(of: &info.f_fstypename) {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self).lowercased()
        }
        return ["msdos", "fat", "fat32", "exfat", "apfs", "hfs"].contains(name) ? name : nil
    }

    static func checkFiles(_ files: [ExperimentalUSBWriter.Entry], format: String?) throws {
        guard let format, ["msdos","fat","fat32"].contains(format.lowercased()) else { return }
        if let large = files.first(where: { $0.bytes > Int(UInt32.max) }) {
            throw ExperimentalUSBWriter.Failure.invalid("FAT cannot store a file of 4 GiB or larger. Deselect this file or choose a compatible drive. " + large.path)
        }
    }

    static func required(_ state: USBIncrementalSync.State, root: URL) throws -> Int64 {
        let changed = Set(state.changed)
        var bytes: Int64 = 0
        func add(_ amount: Int) throws {
            let (sum, overflow) = bytes.addingReportingOverflow(Int64(amount))
            guard amount >= 0, !overflow else { throw DeviceLibrary.Failure.invalid }
            bytes = sum
        }
        // The recovery directory holds old and new files until commit. The
        // publisher then copies replacements into place before removing old media.
        for entry in state.manifest.files where changed.contains(entry.path) {
            try add(entry.bytes)
            if state.recoverable == true { try add(entry.bytes) }
        }
        if state.recoverable == true {
            for path in state.before.keys {
                let url = try DeviceLibrary.resolve(path, under: root)
                try add(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            }
        }
        return bytes
    }

    static func checkSpace(_ state: USBIncrementalSync.State, root: URL) throws {
        if let free = USBStorageCapacity.trusted(root)?.available {
            let needed = try required(state, root: root)
            try ExperimentalUSBWriter.require(free >= needed, "Insufficient USB space for changes and recovery copies. Estimated peak is " + ByteCountFormatter.string(fromByteCount: needed, countStyle: .file))
        }
    }

    static func recovery(_ state: USBIncrementalSync.State, root: URL) throws -> [String] {
        var remaining = [String]()
        let changed = Set(state.changed)
        let recovery = root.appendingPathComponent(".recordbox-transaction-" + state.manifest.id)
        for entry in state.manifest.files {
            try Task.checkCancellation()
            let url = try DeviceLibrary.resolve(entry.path, under: root)
            let hash = FileManager.default.fileExists(atPath: url.path) ? try LibraryTransfer.hash(url) : nil
            if hash == entry.sha256 { continue }
            guard !state.published, changed.contains(entry.path), hash == state.before[entry.path] else {
                throw ExperimentalUSBWriter.Failure.invalid("Recovery stopped. USB file changed or missing · " + entry.path)
            }
            if state.prepared == true && state.recoverable == true {
                let saved = try DeviceLibrary.resolve("new/" + entry.path, under: recovery)
                try ExperimentalUSBWriter.require(try LibraryTransfer.hash(saved) == entry.sha256, "Recovery copy differs · " + entry.path)
            }
            remaining.append(entry.path)
        }
        if state.prepared == true && state.recoverable == true && !state.published {
            for (path, hash) in state.before {
                let backup = try DeviceLibrary.resolve("old/" + path, under: recovery)
                try ExperimentalUSBWriter.require(try LibraryTransfer.hash(backup) == hash, "Rollback copy differs · " + path)
            }
        }
        for path in state.removed {
            let url = try DeviceLibrary.resolve(path, under: root)
            if FileManager.default.fileExists(atPath: url.path) {
                try ExperimentalUSBWriter.require(try LibraryTransfer.hash(url) == state.before[path], "File marked for removal changed · " + path)
            }
        }
        return remaining
    }
}

struct USBReview: Identifiable, Equatable {
    enum Mode { case initial, update, replacement, recovery }
    var id: String
    var identity: String
    var mode: Mode
    var drive: String
    var format: String?
    var available: Int64?
    var required: Int64?
    var writes: [String]
    var removals: [String]
    var reused: Int
    var payload: Int64
    var message: String
    var digest: String
    var added = [String](), updated = [String](), unchanged = 0
    var playlists = [String]()
    var warnings: [String]
    var prior: [String:String] = [:]

    static func hasJournal(_ root: URL) -> Bool {
        [USBIncrementalSync.marker, ExperimentalUSBWriter.replacementMarker, ".recordbox-export-transaction.json"]
            .contains { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }
    }

    static func make(stage: URL, drive: USBDriveRoot, mode: Mode, current: Library,
                     verified: USBChangeSnapshot?) throws -> Self {
        let root = drive.url, fm = FileManager.default
        let wanted = try USBIncrementalSync.manifest(under: stage)
        let format = USBPreflight.format(root)
        try USBPreflight.checkFiles(wanted.files, format: format)
        let free = USBStorageCapacity.trusted(root)?.available
        let digest = try USBInboundFingerprint.catalog(under: root)
        try ExperimentalUSBWriter.require((mode == .recovery) == hasJournal(root), "USB transaction changed. Review again.")
        var writes = wanted.files.map(\.path), removals = [String]()
        var required: Int64? = try ExperimentalUSBWriter.exportPayloadBytes(wanted)
        var prior = [String:String]()
        var message = "Write the selected library to this empty drive."
        if mode == .recovery, let state = try USBIncrementalSync.pending(under: root) {
            try ExperimentalUSBWriter.require(state.manifest == wanted, "Recovery requires the original candidate.")
            writes = try USBPreflight.recovery(state, root: root)
            removals = state.removed.filter { fm.fileExists(atPath: root.appendingPathComponent($0).path) }
            prior = state.before
            required = nil
            message = state.published ? "The catalogs were committed. Verify the published files and finish cleanup." :
                (state.prepared == true ? "Resume verified replacements, then finish cleanup." : "Complete recovery copies before resuming publication.")
        } else if mode == .recovery && !fm.fileExists(atPath: root.appendingPathComponent(ExperimentalUSBWriter.replacementMarker).path) {
            message = "Resume the interrupted first export. Already verified files will be reused."
            writes = try wanted.files.compactMap { entry in
                try Task.checkCancellation()
                let url = try DeviceLibrary.resolve(entry.path, under: root)
                guard fm.fileExists(atPath: url.path) else { return entry.path }
                try ExperimentalUSBWriter.require(try LibraryTransfer.hash(url) == entry.sha256, "Interrupted export changed · " + entry.path)
                return nil
            }
            required = nil
        } else if mode != .initial {
            let state = try USBIncrementalSync.plan(stage: stage, root: root, wanted: wanted,
                verified: verified, replaceExisting: mode != .update)
            writes = state.changed
            prior = state.before
            removals = state.removed
            required = try USBPreflight.required(state, root: root)
            message = mode == .update ? "Publish changed files and remove obsolete managed files after verification." :
                "Replace the player catalogs. Older audio may remain on disk but disappear from player browsing."
        }
        try ExperimentalUSBWriter.require(try USBInboundFingerprint.catalog(under: root) == digest, "Player catalogs changed during review.")
        let changed = Set(writes)
        let payload = wanted.files.filter { changed.contains($0.path) }.reduce(Int64(0)) { $0 + Int64($1.bytes) }
        var review = Self(id: wanted.id, identity: drive.identity, mode: mode, drive: drive.name, format: format,
            available: free, required: required, writes: writes, removals: removals, reused: wanted.files.count - writes.count,
            payload: payload, message: message, digest: digest, warnings: wanted.warnings ?? [], prior: prior)
        if mode != .recovery {
            let candidate = try OneLibrary.read(Data(contentsOf: DeviceLibrary.resolve("PIONEER/rekordbox/exportLibrary.db", under: stage)))
            try review.compare(current, candidate, changed: changed)
        }
        return review
    }

    mutating func compare(_ current: Library, _ candidate: Library, changed: Set<String>) throws {
        func path(_ track: Track) -> String { String((track.usbRelativePath ?? "").drop(while: { $0 == "/" })) }
        let old = Dictionary(grouping: current.tracks, by: path)
        for track in candidate.tracks {
            let key = path(track)
            guard let matches = old[key], matches.count == 1 else { added.append(track.title); continue }
            let base = ((track.analysisRelativePath ?? "") as NSString).deletingPathExtension
            let analysis = ["DAT","EXT","2EX"].contains { changed.contains(base + "." + $0) }
            if try analysis || changed.contains(key) ||
                USBInboundFingerprint.track(track,hash:"",revision:"") != USBInboundFingerprint.track(matches[0],hash:"",revision:"") {
                updated.append(track.title)
            } else { unchanged += 1 }
        }
        struct ListKey: Hashable { var name: String; var paths: [String] }
        func lists(_ library: Library) -> [ListKey] {
            let paths = Dictionary(uniqueKeysWithValues: library.tracks.map { ($0.id, path($0)) })
            return library.playlists.map { ListKey(name: $0.name, paths: $0.trackIDs.compactMap { paths[$0] }) }
        }
        let before = lists(current), after = lists(candidate)
        for i in 0..<max(before.count, after.count) {
            if i >= after.count { playlists.append("Remove · " + before[i].name) }
            else if i >= before.count { playlists.append("Add · " + after[i].name) }
            else if before[i] != after[i] { playlists.append(before[i].name == after[i].name ? after[i].name : before[i].name + " → " + after[i].name) }
        }
    }
}

extension WaveformCache {
    /// Read cached waveform density only. Browsing should never start a full decode.
    func practiceEnergy(_ url: URL) -> Double? {
        guard let key = try? Self.key(url) else { return nil }
        let bins: [WaveformBin]
        if let existing = memory[key]?.first { bins = existing }
        else if let data = try? Data(contentsOf: directory.appendingPathComponent(key + ".rbw")),
                let decoded = Self.decode(data) { bins = decoded }
        else { return nil }
        guard !bins.isEmpty else { return nil }
        return min(1,sqrt(bins.reduce(0.0) { $0 + Double($1.peak * $1.peak) } / Double(bins.count)))
    }
}
