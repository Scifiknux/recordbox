import Foundation
import AVFoundation

enum AudioImport {
    struct Details {
        let duration: Double
        let title: String
        let artist: String
        let album: String
    }

    /// Validate decoded frames, not optional container metadata. Some valid M4A
    /// files have unavailable metadata keys; those must not prevent audio import.
    static func inspect(_ url: URL) async throws -> Details {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let rate = file.processingFormat.sampleRate
        guard rate.isFinite, rate > 0, file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try file.read(into: buffer)
        guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let asset = AVURLAsset(url: url)
        let metadata = (try? await asset.load(.commonMetadata)) ?? []
        func value(_ identifier: AVMetadataIdentifier) async -> String {
            guard let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier).first else { return "" }
            return (try? await item.load(.stringValue)) ?? ""
        }
        return await Details(duration: Double(file.length) / rate, title: value(.commonIdentifierTitle),
                             artist: value(.commonIdentifierArtist), album: value(.commonIdentifierAlbumName))
    }
}

extension AudioImport {
    struct Prepared {
        let url:URL
        let details:Details
    }
    struct DecodeFailure:LocalizedError {
        let message:String
        var errorDescription:String? { message }
    }
    /// Some containers can be opened by AVAssetReader but not AVAudioFile.
    /// Normalize only the private import copy; the selected original is untouched.
    static func prepare(_ url:URL) async throws -> Prepared {
        do { return Prepared(url:url,details:try await inspect(url)) }
        catch {
            try Task.checkCancellation()
            let first=error as NSError
            let destination=url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+".wav")
            do {
                try await decodeWithAssetReader(url,to:destination)
                let decoded=try await inspect(destination)
                let metadata=(try? await AVURLAsset(url:url).load(.commonMetadata)) ?? []
                func value(_ identifier:AVMetadataIdentifier) async -> String {
                    guard let item=AVMetadataItem.metadataItems(from:metadata,filteredByIdentifier:identifier).first else { return "" }
                    return (try? await item.load(.stringValue)) ?? ""
                }
                let details=await Details(duration:decoded.duration,title:value(.commonIdentifierTitle),artist:value(.commonIdentifierArtist),album:value(.commonIdentifierAlbumName))
                return Prepared(url:destination,details:details)
            } catch {
                try? FileManager.default.removeItem(at:destination)
                if error is CancellationError { throw error }
                throw DecodeFailure(message:"Audio could not be decoded. The file may be incomplete, protected, or use an unsupported codec. Try playing the original in Files and copying it again. Primary decoder: \(first.domain) \(first.code). Alternate decoder: \(error.localizedDescription)")
            }
        }
    }
    static func decodeWithAssetReader(_ source:URL,to destination:URL) async throws {
        let asset=AVURLAsset(url:source)
        guard try await !asset.load(.hasProtectedContent) else { throw DecodeFailure(message:"This audio is protected.") }
        guard let track=try await asset.loadTracks(withMediaType:.audio).first,
              let description=try await track.load(.formatDescriptions).first,
              let asbd=CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              asbd.mSampleRate.isFinite,asbd.mSampleRate>0,asbd.mChannelsPerFrame>0,asbd.mChannelsPerFrame<=32 else {
            throw DecodeFailure(message:"No readable audio stream was found.")
        }
        let channels=Int(asbd.mChannelsPerFrame),rate=asbd.mSampleRate
        let reader=try AVAssetReader(asset:asset)
        let settings:[String:Any]=[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:rate,AVNumberOfChannelsKey:channels,AVLinearPCMBitDepthKey:32,AVLinearPCMIsFloatKey:true,AVLinearPCMIsBigEndianKey:false,AVLinearPCMIsNonInterleaved:false]
        let output=AVAssetReaderTrackOutput(track:track,outputSettings:settings)
        output.alwaysCopiesSampleData=false
        guard reader.canAdd(output) else { throw DecodeFailure(message:"No supported PCM decoder is available.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? DecodeFailure(message:"The audio reader could not start.") }
        defer { reader.cancelReading() }
        let file=try AVAudioFile(forWriting:destination,settings:[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:rate,AVNumberOfChannelsKey:channels,AVLinearPCMBitDepthKey:24,AVLinearPCMIsFloatKey:false,AVLinearPCMIsBigEndianKey:false,AVLinearPCMIsNonInterleaved:false],commonFormat:.pcmFormatFloat32,interleaved:false)
        var total:Int64=0
        while let sample=output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            try autoreleasepool {
                let frames=CMSampleBufferGetNumSamples(sample)
                guard frames>0,frames<=1_048_576,frames*channels*MemoryLayout<Float>.size<=16*1024*1024,let block=CMSampleBufferGetDataBuffer(sample),
                      CMBlockBufferGetDataLength(block)==frames*channels*MemoryLayout<Float>.size,
                      let buffer=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(frames)),
                      let planes=buffer.floatChannelData else { throw DecodeFailure(message:"The decoded audio buffer is invalid.") }
                var interleaved=[Float](repeating:0,count:frames*channels)
                let status=interleaved.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block,atOffset:0,dataLength:$0.count,destination:$0.baseAddress!) }
                guard status==kCMBlockBufferNoErr else { throw DecodeFailure(message:"The decoded audio buffer could not be read.") }
                buffer.frameLength=AVAudioFrameCount(frames)
                for channel in 0..<channels { for frame in 0..<frames { planes[channel][frame]=interleaved[frame*channels+channel] } }
                try file.write(from:buffer);total+=Int64(frames)
            }
        }
        guard reader.status == .completed,total>0 else { throw reader.error ?? DecodeFailure(message:"The audio stream is incomplete or empty.") }
    }
}
