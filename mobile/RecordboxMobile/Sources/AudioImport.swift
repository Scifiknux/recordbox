import Foundation
import AVFoundation
import AudioToolbox
import CryptoKit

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

/// Audio packets only: ID3/MP4/FLAC/RIFF metadata and container artwork are
/// deliberately excluded. A title/duration match alone is never an identity.
enum AudioPayloadIdentity {
    static func fingerprint(_ url:URL) throws -> String {
        var opened:AudioFileID?
        guard AudioFileOpenURL(url as CFURL,.readPermission,0,&opened)==noErr,let file=opened else { throw CocoaError(.fileReadCorruptFile) }
        defer { AudioFileClose(file) }
        var format=AudioStreamBasicDescription(),size=UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFileGetProperty(file,kAudioFilePropertyDataFormat,&size,&format)==noErr else { throw CocoaError(.fileReadCorruptFile) }
        var maximum:UInt32=0;size=4
        guard AudioFileGetProperty(file,kAudioFilePropertyPacketSizeUpperBound,&size,&maximum)==noErr,maximum>0,maximum<=4*1024*1024 else { throw CocoaError(.fileReadCorruptFile) }
        let batch=max(1,min(format.mBytesPerPacket==0 ? 512 : 262144,Int(1024*1024/maximum)))
        var data=Data(count:batch*Int(maximum)),descriptions=[AudioStreamPacketDescription](repeating:.init(),count:format.mBytesPerPacket==0 ? batch : 1)
        var hash=SHA256(),packet:Int64=0
        hash.update(data:Data("payload-v1|\(format.mFormatID)|\(format.mSampleRate)|\(format.mChannelsPerFrame)|\(format.mBitsPerChannel)|\(format.mFormatFlags)|".utf8))
        var table=AudioFilePacketTableInfo();size=UInt32(MemoryLayout<AudioFilePacketTableInfo>.size)
        if AudioFileGetProperty(file,kAudioFilePropertyPacketTableInfo,&size,&table)==noErr {
            hash.update(data:Data("trim|\(table.mNumberValidFrames)|\(table.mPrimingFrames)|\(table.mRemainderFrames)|".utf8))
        }
        var cookieSize:UInt32=0
        if AudioFileGetPropertyInfo(file,kAudioFilePropertyMagicCookieData,&cookieSize,nil)==noErr,cookieSize>0,cookieSize<=1024*1024 {
            var cookie=Data(count:Int(cookieSize))
            let status=cookie.withUnsafeMutableBytes { AudioFileGetProperty(file,kAudioFilePropertyMagicCookieData,&cookieSize,$0.baseAddress!) }
            if status==noErr { hash.update(data:cookie.prefix(Int(cookieSize))) }
        }
        while true {
            try Task.checkCancellation()
            var bytes=UInt32(data.count),count=UInt32(batch)
            let status=data.withUnsafeMutableBytes { raw in
                descriptions.withUnsafeMutableBufferPointer { descriptions in
                    AudioFileReadPacketData(file,false,&bytes,format.mBytesPerPacket==0 ? descriptions.baseAddress : nil,packet,&count,raw.baseAddress!)
                }
            }
            guard status==noErr || status==kAudioFileEndOfFileError else { throw CocoaError(.fileReadCorruptFile) }
            if count==0 { break }
            guard bytes>0,bytes<=data.count else { throw CocoaError(.fileReadCorruptFile) }
            hash.update(data:data.prefix(Int(bytes)));packet+=Int64(count)
        }
        guard packet>0 else { throw CocoaError(.fileReadCorruptFile) }
        return "payload-v1:"+hash.finalize().map { String(format:"%02x",$0) }.joined()
    }
}

struct AudioIdentityCache {
    let file:URL
    private var values:[String:String]
    init(file:URL) { self.file=file;values=(try? Data(contentsOf:file)).flatMap { try? JSONDecoder().decode([String:String].self,from:$0) } ?? [:] }
    mutating func identity(_ url:URL,hash:String) throws -> String? {
        if let cached=values[hash] { return cached }
        do { let identity=try AudioPayloadIdentity.fingerprint(url);values[hash]=identity;return identity }
        catch is CancellationError { throw CancellationError() }
        catch { return nil }
    }
    mutating func index(_ tracks:[Track],audio:URL) throws -> [String:[Track]] {
        var result=[String:[Track]]()
        for track in tracks {
            try Task.checkCancellation()
            guard let name=track.localFile,name==URL(fileURLWithPath:name).lastPathComponent else { continue }
            let url=audio.appendingPathComponent(name)
            guard let hash=track.transferHash ?? (try? LibraryTransfer.hash(url)),let identity=try identity(url,hash:hash) else { continue }
            result[identity,default:[]].append(track)
        }
        return result
    }
    mutating func recordConversions(_ manifest:ExperimentalUSBWriter.Manifest,under stage:URL) throws {
        for conversion in manifest.conversions ?? [] {
            let url=try DeviceLibrary.resolve(conversion.path,under:stage)
            if try identity(url,hash:conversion.exportSHA256) != nil { values["origin2|"+conversion.exportSHA256+"|"+conversion.sourceSHA256]="verified" }
        }
    }
    func knownIdentity(hash:String) -> String? { values[hash] }
    func originalForConverted(hash:String,source:String,payload:String?) -> String? {
        guard let payload,values[hash]==payload else { return nil }
        // Distinct float masters can quantize to identical exported bytes.
        // Preserve every verified origin instead of letting the last one win.
        guard values["origin2|"+hash+"|"+source]=="verified" || values["origin|"+hash]==source else { return nil }
        return source
    }
    func save() throws { try JSONEncoder().encode(values).write(to:file,options:.atomic) }
    static func preferred(_ tracks:[Track]) -> Track? {
        tracks.sorted {
            let a=($0.cues?.count ?? 0)*10+($0.beatGrid==nil ? 0 : 5)+($0.notes.isEmpty ? 0 : 1)
            let b=($1.cues?.count ?? 0)*10+($1.beatGrid==nil ? 0 : 5)+($1.notes.isEmpty ? 0 : 1)
            return a==b ? $0.id.uuidString<$1.id.uuidString : a>b
        }.first
    }
}
