import Foundation
import AVFoundation
import SQLite3

@main struct CodecExportTests {
    static func main() async throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("RB-codec-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let fixtures=URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let f16=fixtures.appendingPathComponent("writer-16bit.flac"),f24=fixtures.appendingPathComponent("writer-24bit.flac")
        let i16=try ExperimentalUSBWriter.flacInfo(f16),i24=try ExperimentalUSBWriter.flacInfo(f24)
        precondition(i16.bits==16 && i24.bits==24 && i16.sampleRate==44100 && i24.channels==1)
        for url in [f16,f24] {
            let file=try AVAudioFile(forReading:url)
            print("FLAC Core Audio bits",file.fileFormat.streamDescription.pointee.mBitsPerChannel,"STREAMINFO",try ExperimentalUSBWriter.flacInfo(url).bits)
        }
        let before16=try LibraryTransfer.hash(f16),before24=try LibraryTransfer.hash(f24)
        let t16=Track(title:"FLAC 16 test",bpm:120),t24=Track(title:"FLAC 24 test",bpm:120)
        let stage=root.appendingPathComponent("stage")
        let manifest=try await ExperimentalUSBWriter.stage([.init(track:t16,audio:f16),.init(track:t24,audio:f24)],library:Library(tracks:[t16,t24]),at:stage)
        try ExperimentalUSBWriter.validate(manifest,under:stage)
        let encrypted=try Data(contentsOf:stage.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db"))
        let plain=root.appendingPathComponent("plain.sqlite");try OneLibrary.decode(encrypted).write(to:plain)
        var db:OpaquePointer?,statement:OpaquePointer?
        precondition(sqlite3_open_v2(plain.path,&db,SQLITE_OPEN_READONLY,nil)==SQLITE_OK)
        precondition(sqlite3_prepare_v2(db,"select bitDepth from content order by content_id",-1,&statement,nil)==SQLITE_OK)
        var depths=[Int]();while sqlite3_step(statement)==SQLITE_ROW { depths.append(Int(sqlite3_column_int(statement,0))) }
        sqlite3_finalize(statement);sqlite3_close(db);precondition(depths==[16,24])
        let tracks=try OneLibrary.read(encrypted).tracks
        for (i,url) in [f16,f24].enumerated() {
            let before=try LibraryTransfer.hash(url),after=try LibraryTransfer.hash(stage.appendingPathComponent(tracks[i].usbRelativePath!))
            precondition(before==after)
        }
        var bytes=try Data(contentsOf:f16);bytes[20] |= 1;bytes[21] |= 0xf0
        let unsupported=root.appendingPathComponent("32bit.flac");try bytes.write(to:unsupported)
        do { _=try await ExperimentalUSBWriter.stage([.init(track:t16,audio:unsupported)],library:Library(tracks:[t16]),at:root.appendingPathComponent("bad"));fatalError("Accepted 32-bit FLAC") }
        catch { precondition(error.localizedDescription.contains("32-bit") && error.localizedDescription.contains(t16.title)) }
        let truncated=root.appendingPathComponent("truncated.flac");try Data("fLaC".utf8).write(to:truncated)
        do { _=try ExperimentalUSBWriter.flacInfo(truncated);fatalError("Accepted truncated STREAMINFO") } catch {}
        var id3=Data([0x49,0x44,0x33,4,0,0,0,0,0,0]);id3.append(try Data(contentsOf:f24))
        let tagged=root.appendingPathComponent("tagged.flac");try id3.write(to:tagged)
        let taggedInfo=try ExperimentalUSBWriter.flacInfo(tagged);precondition(taggedInfo.bits==24)
        let audio=root.appendingPathComponent("decoded.wav")
        do {
            let reader=try AVAudioFile(forReading:f16)
            let writer=try AVAudioFile(forWriting:audio,settings:[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:44100,AVNumberOfChannelsKey:1,AVLinearPCMBitDepthKey:16,AVLinearPCMIsFloatKey:false],commonFormat:.pcmFormatFloat32,interleaved:false)
            let buffer=AVAudioPCMBuffer(pcmFormat:reader.processingFormat,frameCapacity:8192)!
            while reader.framePosition<reader.length { try reader.read(into:buffer);if buffer.frameLength==0 { break };try writer.write(from:buffer) }
        }
        let a=Track(id:UUID(uuidString:"b09b2a5c-badc-432a-8159-0f538a0f4efb")!,title:"Collision A",bpm:120)
        let b=Track(id:UUID(uuidString:"bc0a6a5d-6e99-4e3e-a3b1-37fc0a3450fc")!,title:"Collision B",bpm:120)
        let oldA=ExperimentalUSBWriter.analysisPath(for:"/Contents/"+a.id.uuidString.lowercased()+".wav")
        let oldB=ExperimentalUSBWriter.analysisPath(for:"/Contents/"+b.id.uuidString.lowercased()+".wav");precondition(oldA==oldB)
        let collision=root.appendingPathComponent("collision")
        _=try await ExperimentalUSBWriter.stage([.init(track:a,audio:audio),.init(track:b,audio:audio)],library:Library(tracks:[a,b]),at:collision)
        let collisionTracks=try OneLibrary.read(Data(contentsOf:collision.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db"))).tracks
        precondition(Set(collisionTracks.compactMap(\.analysisRelativePath)).count==2)
        for t in collisionTracks { precondition("/"+t.analysisRelativePath! == ExperimentalUSBWriter.analysisPath(for:"/"+t.usbRelativePath!)) }
        let after16=try LibraryTransfer.hash(f16),after24=try LibraryTransfer.hash(f24);precondition(before16==after16 && before24==after24)
        print("PASS: 16/24-bit FLAC catalog depths, byte-identical/source-preserved audio, named 32-bit rejection, truncated/ID3 headers and collision-safe analysis allocation")
    }
}
