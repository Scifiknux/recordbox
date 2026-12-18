import Foundation
import AVFoundation

@main struct CueExportTests {
    static func main() async throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("RB-cue-export-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let fixture=URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/writer-padded.mp3")
        func verify(_ audio: URL, title: String, seconds: Double?, at destination: URL) async throws {
            let file=try AVAudioFile(forReading:audio),duration=Double(file.length)/file.processingFormat.sampleRate
            let end=ExperimentalUSBWriter.cueTimelineEnd(audio,duration:duration,format:file.fileFormat.streamDescription.pointee)
            let cueTime=seconds ?? (end*1000).rounded()/1000+0.002
            precondition(cueTime>duration && cueTime<=end+1/150.0)
            let cue=CuePoint(seconds:cueTime,hotSlot:6,name:"Keep end cue")
            let track=Track(title:title,bpm:120,cues:[cue]),before=try LibraryTransfer.hash(audio)
            let manifest=try await ExperimentalUSBWriter.stage([.init(track:track,audio:audio)],library:Library(tracks:[track]),at:destination)
            try ExperimentalUSBWriter.validate(manifest,under:destination)
            let catalog=try OneLibrary.read(Data(contentsOf:destination.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db")))
            let ext=destination.appendingPathComponent(catalog.tracks[0].analysisRelativePath!).deletingPathExtension().appendingPathExtension("EXT")
            let cues=try DeviceAnalysis.read(Data(contentsOf:ext)).hot ?? []
            precondition(cues.count==1 && cues[0].hotSlot==6 && abs(cues[0].seconds-cueTime)<0.0005)
            let copied=destination.appendingPathComponent(catalog.tracks[0].usbRelativePath!),after=try LibraryTransfer.hash(audio),copyHash=try LibraryTransfer.hash(copied)
            precondition(before==after && before==copyHash)
            print("PASS EOF cue preserved",title,"playable",duration,"encoded",end,"cue",cueTime)
        }
        try await verify(fixture,title:"Padded MP3 fixture",seconds:nil,at:root.appendingPathComponent("fixture"))
        if CommandLine.arguments.count>1 {
            try await verify(URL(fileURLWithPath:CommandLine.arguments[1]),title:"Like A Prayer - Autograf Remix",seconds:296.492,at:root.appendingPathComponent("real-source"))
        }
        let valid=CuePoint(seconds:1.006,hotSlot:0)
        try ExperimentalUSBWriter.validateCues([valid],duration:1,title:"Boundary")
        for invalid in [CuePoint(seconds:-0.1,hotSlot:6),CuePoint(seconds:1.1,hotSlot:6),CuePoint(seconds:.nan,hotSlot:6),CuePoint(seconds:0.5,hotSlot:6,loopEnd:0.4),CuePoint(seconds:0.5,hotSlot:6,loopEnd:1.2)] {
            do { try ExperimentalUSBWriter.validateCues([invalid],duration:1,title:"Named failure");fatalError("Accepted invalid cue/loop") }
            catch { precondition(error.localizedDescription.contains("Named failure") && error.localizedDescription.contains("Hot G")) }
        }
        print("PASS: one-frame EOF boundary, negative/nonfinite/far-out cue and reversed/out-of-range loop rejection with track/slot context")
    }
}
