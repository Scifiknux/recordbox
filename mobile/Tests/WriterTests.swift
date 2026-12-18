import Foundation
import AVFoundation
import SQLite3
import ImageIO

@main struct WriterTests {
    static func main() async throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("RB-writer-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let audio=root.appendingPathComponent("original.wav"),format=AVAudioFormat(standardFormatWithSampleRate:44100,channels:1)!
        do {
            let file=try AVAudioFile(forWriting:audio,settings:[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:44100,AVNumberOfChannelsKey:1,AVLinearPCMBitDepthKey:16,AVLinearPCMIsFloatKey:false,AVLinearPCMIsNonInterleaved:false],commonFormat:.pcmFormatFloat32,interleaved:false),buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:44100*12)!
            buffer.frameLength=44100*12
            for i in 0..<Int(buffer.frameLength) { let time=Double(i)/44100;let phase=time.truncatingRemainder(dividingBy:0.5);buffer.floatChannelData![0][i]=phase<0.025 ? Float(0.2*sin(2 * .pi * 200*time)) : 0 }
            try file.write(from:buffer)
        }
        // Independent observed path vectors; UTF-16 includes surrogate pairs for non-BMP titles.
        precondition(ExperimentalUSBWriter.analysisPath(for:"/Contents/Leo Portela/Bon Vibrant - Leo Portela.flac")=="/PIONEER/USBANLZ/P00E/000281CE/ANLZ0000.DAT")
        precondition(ExperimentalUSBWriter.analysisPath(for:"/Contents/Daniela Cast/Jazzy - Daniela Cast.flac")=="/PIONEER/USBANLZ/P00A/0000CC9C/ANLZ0000.DAT")
        let before=try LibraryTransfer.hash(audio)
        let cues=[CuePoint(seconds:2.123,name:"Memory 🎧"),CuePoint(seconds:4.5,hotSlot:0,name:"Loop's",loopEnd:6.5)]
        var track=Track(title:"O'Brien 🎶",artist:"Native artist",bpm:120,key:"8A",duration:12,notes:"Quoted ' metadata",cues:cues,playCount:7,beatGrid:BeatGrid(bpm:120,downbeat:2.25,steadyTempo:true))
        let playlist=Playlist(name:"Repeat's",trackIDs:[track.id,track.id]),empty=Playlist(name:"Empty")
        let library=Library(tracks:[track],playlists:[playlist,empty]),stage=root.appendingPathComponent("stage")
        // A valid >10 MB PNG previously aborted the entire export.
        let cover=root.appendingPathComponent("large-cover.png"),side=2048
        var pixels=Data(count:side*side*4)
        pixels.withUnsafeMutableBytes { raw in
            let bytes=raw.bindMemory(to:UInt8.self);var random:UInt32=17
            for i in 0..<(side*side) {
                random=random &* 1664525 &+ 1013904223
                bytes[i*4]=UInt8(truncatingIfNeeded:random>>24)
                bytes[i*4+1]=UInt8(truncatingIfNeeded:random>>16)
                bytes[i*4+2]=UInt8(truncatingIfNeeded:random>>8);bytes[i*4+3]=255
            }
        }
        let provider=CGDataProvider(data:pixels as CFData)!
        let image=CGImage(width:side,height:side,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:side*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)!
        let encoder=CGImageDestinationCreateWithURL(cover as CFURL,"public.png" as CFString,1,nil)!
        CGImageDestinationAddImage(encoder,image,nil);precondition(CGImageDestinationFinalize(encoder))
        let coverSize=try cover.resourceValues(forKeys:[.fileSizeKey]).fileSize!
        precondition(coverSize>10*1024*1024)
        let coverHash=try LibraryTransfer.hash(cover)
        let manifest=try await ExperimentalUSBWriter.stage([.init(track:track,audio:audio,artwork:cover)],library:library,at:stage)
        let encrypted=try Data(contentsOf:stage.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db")),parsed=try OneLibrary.read(encrypted)
        precondition(parsed.tracks[0].title==track.title && parsed.tracks[0].playCount==7 && parsed.tracks[0].key=="8A")
        precondition(parsed.playlists.count==2 && parsed.playlists[0].trackIDs.count==2 && parsed.playlists[1].trackIDs.isEmpty)
        let plainURL=root.appendingPathComponent("verified.sqlite")
        try OneLibrary.decode(encrypted).write(to:plainURL)
        var db: OpaquePointer?
        precondition(sqlite3_open_v2(plainURL.path,&db,SQLITE_OPEN_READONLY,nil)==SQLITE_OK)
        func integers(_ sql: String) -> [Int] {
            var statement: OpaquePointer?; precondition(sqlite3_prepare_v2(db,sql,-1,&statement,nil)==SQLITE_OK)
            defer { sqlite3_finalize(statement) }; var result=[Int]()
            while sqlite3_step(statement)==SQLITE_ROW { result.append(Int(sqlite3_column_int64(statement,0))) };return result
        }
        precondition(integers("select contentLink from content")==[788224])
        precondition(integers("select sequenceNo from playlist_content order by sequenceNo")==[1,2])
        sqlite3_close(db)
        precondition("/"+parsed.tracks[0].analysisRelativePath! == ExperimentalUSBWriter.analysisPath(for:"/"+parsed.tracks[0].usbRelativePath!))
        let path=parsed.tracks[0].analysisRelativePath!,dat=try Data(contentsOf:stage.appendingPathComponent(path)),ext=try Data(contentsOf:stage.appendingPathComponent(path).deletingPathExtension().appendingPathExtension("EXT"))
        let grid=try DeviceAnalysis.grid(dat,extended:ext)!
        // Earliest nonnegative downbeat is the same bar phase as the manual 2.25s origin.
        precondition(abs(grid.downbeat-0.25)<0.001)
        let read=try DeviceAnalysis.read(ext)
        precondition(HardwareMerge.sameCues((read.memory ?? [])+(read.hot ?? []),cues))
        let oldStage=root.appendingPathComponent("old-stage");try fm.copyItem(at:stage,to:oldStage)
        let oldTarget=root.appendingPathComponent("old-target");try fm.createDirectory(at:oldTarget,withIntermediateDirectories:true)
        for version in [1,2,3,4] {
            var oldManifest=manifest;oldManifest.version=version
            try JSONEncoder().encode(oldManifest).write(to:oldStage.appendingPathComponent("Recordbox-Experimental-Export.json"))
            do { try ExperimentalUSBWriter.publish(stage:oldStage,to:oldTarget);fatalError("Published superseded writer stage") }
            catch { precondition(error.localizedDescription.contains("earlier experimental writer")) }
        }
        let oldFiles=try fm.contentsOfDirectory(atPath:oldTarget.path);precondition(oldFiles.isEmpty)
        precondition(manifest.warnings==nil)
        for (suffix,maxSide) in [("",80),("_m",240)] {
            let exported=stage.appendingPathComponent("PIONEER/Artwork/00001/b1\(suffix).jpg")
            let imageSource=CGImageSourceCreateWithURL(exported as CFURL,nil)!
            let properties=CGImageSourceCopyPropertiesAtIndex(imageSource,0,nil) as! [CFString:Any]
            precondition((properties[kCGImagePropertyPixelWidth] as! Int)<=maxSide && (properties[kCGImagePropertyPixelHeight] as! Int)<=maxSide)
        }
        let afterCover=try LibraryTransfer.hash(cover);precondition(afterCover==coverHash)
        let brokenCover=root.appendingPathComponent("broken.jpg");try Data("not an image".utf8).write(to:brokenCover)
        let tooLarge=root.appendingPathComponent("too-large.jpg");try Data().write(to:tooLarge)
        let largeHandle=try FileHandle(forWritingTo:tooLarge);try largeHandle.truncate(atOffset:65*1024*1024);try largeHandle.close()
        let badTrack=Track(title:"Broken cover",bpm:120),hugeTrack=Track(title:"Too large cover",bpm:120)
        let warningStage=root.appendingPathComponent("warnings"),warningLibrary=Library(tracks:[badTrack,hugeTrack])
        let warningManifest=try await ExperimentalUSBWriter.stage([.init(track:badTrack,audio:audio,artwork:brokenCover),.init(track:hugeTrack,audio:audio,artwork:tooLarge)],library:warningLibrary,at:warningStage)
        precondition(warningManifest.tracks==2 && warningManifest.warnings?.count==2)
        precondition(!warningManifest.files.contains { $0.path.hasPrefix("PIONEER/Artwork/") })
        try ExperimentalUSBWriter.validate(warningManifest,under:warningStage)
        let warningRead=try OneLibrary.read(Data(contentsOf:warningStage.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db")))
        precondition(warningRead.tracks.count==2)
        let warningReload=try JSONDecoder().decode(ExperimentalUSBWriter.Manifest.self,from:Data(contentsOf:warningStage.appendingPathComponent("Recordbox-Experimental-Export.json")))
        precondition(warningReload.warnings==warningManifest.warnings)
        let protected=root.appendingPathComponent("protected");try fm.createDirectory(at:protected,withIntermediateDirectories:true)
        let sentinel=protected.appendingPathComponent("export.pdb");try Data("protected".utf8).write(to:sentinel)
        do { try ExperimentalUSBWriter.publish(stage:stage,to:protected);fatalError("Overwrote nonempty USB") } catch {}
        let sentinelData=try Data(contentsOf:sentinel);precondition(sentinelData==Data("protected".utf8))
        let target=root.appendingPathComponent("target");try fm.createDirectory(at:target,withIntermediateDirectories:true)
        try ExperimentalUSBWriter.publish(stage:stage,to:target);try ExperimentalUSBWriter.validate(manifest,under:target)
        precondition(!fm.fileExists(atPath:target.appendingPathComponent(".recordbox-export-transaction.json").path))
        let resume=root.appendingPathComponent("resume");try fm.createDirectory(at:resume,withIntermediateDirectories:true)
        try JSONEncoder().encode(manifest).write(to:resume.appendingPathComponent(".recordbox-export-transaction.json"))
        try fm.copyItem(at:stage.appendingPathComponent("Contents"),to:resume.appendingPathComponent("Contents"))
        try ExperimentalUSBWriter.publish(stage:stage,to:resume);try ExperimentalUSBWriter.validate(manifest,under:resume)
        let rollback=root.appendingPathComponent("rollback");try fm.createDirectory(at:rollback,withIntermediateDirectories:true)
        try JSONEncoder().encode(manifest).write(to:rollback.appendingPathComponent(".recordbox-export-transaction.json"))
        try fm.copyItem(at:stage.appendingPathComponent("Contents"),to:rollback.appendingPathComponent("Contents"))
        let foreign=rollback.appendingPathComponent("Contents/foreign.txt");try Data("user file".utf8).write(to:foreign)
        do { try ExperimentalUSBWriter.rollback(stage:stage,target:rollback);fatalError("Deleted foreign data") } catch {}
        precondition(fm.fileExists(atPath:foreign.path))
        try fm.removeItem(at:foreign)
        try ExperimentalUSBWriter.rollback(stage:stage,target:rollback)
        let rolledBack=try fm.contentsOfDirectory(atPath:rollback.path);precondition(rolledBack.isEmpty)
        let copyResume=root.appendingPathComponent("copy-resume");try fm.createDirectory(at:copyResume,withIntermediateDirectories:true)
        try JSONEncoder().encode(manifest).write(to:copyResume.appendingPathComponent(".recordbox-export-transaction.json"))
        let first=manifest.files[0],partial=copyResume.appendingPathComponent(".Recordbox-Export-"+manifest.id).appendingPathComponent(first.path+".partial")
        try fm.createDirectory(at:partial.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data("partial".utf8).write(to:partial)
        try ExperimentalUSBWriter.publish(stage:stage,to:copyResume);try ExperimentalUSBWriter.validate(manifest,under:copyResume)
        let float=root.appendingPathComponent("float.wav")
        do { let file=try AVAudioFile(forWriting:float,settings:format.settings),buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:44100)!;buffer.frameLength=44100;buffer.floatChannelData![0].initialize(repeating:0,count:44100);try file.write(from:buffer) }
        var floatTrack=track;floatTrack.cues=[];floatTrack.beatGrid=BeatGrid(bpm:120,downbeat:0)
        let floatManifest=try await ExperimentalUSBWriter.stage([.init(track:floatTrack,audio:float)],library:Library(tracks:[floatTrack]),at:root.appendingPathComponent("converted"))
        precondition(floatManifest.conversions?.count==1)
        let after=try LibraryTransfer.hash(audio);precondition(before==after)
        track.cues=[CuePoint(seconds:1,hotSlot:0),CuePoint(seconds:2,hotSlot:0)]
        do { _=try ExperimentalUSBWriter.analysis(.init(track:track,audio:audio),audioPath:"/Contents/test.wav",duration:12,samples:192000);fatalError("Accepted duplicate hot cues") } catch {}
        print("PASS: >10 MB cover resized to 80/240 JPEG; malformed/over-limit artwork skipped with persisted per-track warnings; source artwork unchanged")
        print("PASS: native encrypted catalog creation, reserved pages, Unicode/SQL quotes, ordered duplicate/empty playlists, generated waveforms, manual bar phase, memory/hot-loop cues, protected target, complete publication, interrupted resume, rollback, source identity and invalid-cue rejection")
    }
}
