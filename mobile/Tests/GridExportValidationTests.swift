import Foundation
import AVFoundation

@main struct GridExportValidationTests {
    static func main() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("rb-grid-validation-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let grid=BeatGrid(bpm:120,downbeat:0.25,anchors:[.init(beat:0,seconds:0.25),.init(beat:8,seconds:4.25),.init(beat:24,seconds:13.85)],steadyTempo:false)
        let (dat,ext)=try ExperimentalUSBWriter.gridSections(grid,duration:14)
        let data=ExperimentalUSBWriter.container([dat]),extended=ExperimentalUSBWriter.container([ext])
        let read=try DeviceAnalysis.grid(data,extended:extended)!
        precondition(abs(read.bpm-grid.bpm)>0.03,"Fixture must reproduce nominal/median BPM mismatch")
        try ExperimentalUSBWriter.validateGeneratedGrid(data,extended:extended,expected:grid,duration:14,title:"Variable tempo regression")
        var badTempo=dat
        ExperimentalUSBWriter.put(15000,at:26,width:2,in:&badTempo)
        do {
            try ExperimentalUSBWriter.validateGeneratedGrid(ExperimentalUSBWriter.container([badTempo]),extended:extended,expected:grid,duration:14,title:"Named tempo error")
            fatalError("Accepted corrupted tempo")
        } catch { precondition(error.localizedDescription.contains("Named tempo error")) }
        var badFraction=ext;badFraction[57] ^= 4
        do {
            try ExperimentalUSBWriter.validateGeneratedGrid(data,extended:ExperimentalUSBWriter.container([badFraction]),expected:grid,duration:14,title:"Fraction error")
            fatalError("Accepted corrupted sub-millisecond timing")
        } catch {}
        let short=ExperimentalUSBWriter.section("PQTZ",header:12)
        do {
            try ExperimentalUSBWriter.validateGeneratedGrid(ExperimentalUSBWriter.container([short]),extended:extended,expected:grid,duration:14,title:"Truncated")
            fatalError("Accepted truncated grid")
        } catch {}
        let audio=root.appendingPathComponent("source.wav"),format=AVAudioFormat(standardFormatWithSampleRate:44100,channels:1)!
        do {
            let file=try AVAudioFile(forWriting:audio,settings:[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:44100,AVNumberOfChannelsKey:1,AVLinearPCMBitDepthKey:16,AVLinearPCMIsFloatKey:false],commonFormat:.pcmFormatFloat32,interleaved:false)
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:44100*14)!
            buffer.frameLength=44100*14;memset(buffer.floatChannelData![0],0,Int(buffer.frameLength)*4);try file.write(from:buffer)
        }
        let track=Track(title:"Variable tempo regression",bpm:120,duration:14,cues:[],beatGrid:grid)
        let stage=root.appendingPathComponent("stage")
        let manifest=try await ExperimentalUSBWriter.stage([.init(track:track,audio:audio)],library:Library(tracks:[track]),at:stage)
        try ExperimentalUSBWriter.validate(manifest,under:stage)
        var count=0,mismatches=0
        if CommandLine.arguments.count>1 {
            let library=try JSONDecoder().decode(Library.self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])))
            for track in library.tracks {
                guard let grid=track.preparationGrid,grid.valid,track.duration>0 else { continue }
                let (a,b)=try ExperimentalUSBWriter.gridSections(grid,duration:track.duration)
                let d=ExperimentalUSBWriter.container([a]),e=ExperimentalUSBWriter.container([b])
                try ExperimentalUSBWriter.validateGeneratedGrid(d,extended:e,expected:grid,duration:track.duration,title:track.title)
                let read=try DeviceAnalysis.grid(d,extended:e)!
                if abs(read.bpm-grid.bpm)>=0.03 { mismatches+=1 }
                count+=1
            }
        }
        print("PASS: variable-tempo full staging; corrupt tempo/fraction/truncation rejection with track context; validated",count,"phone grids including",mismatches,"nominal/median differences")
    }
}
