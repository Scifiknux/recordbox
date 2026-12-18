import Foundation
import AVFoundation

@main struct PlaybackAnalysisExportTests {
    static func main() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("rb-playback-analysis-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let pcm=root.appendingPathComponent("test.wav"),format=AVAudioFormat(standardFormatWithSampleRate:44100,channels:1)!
        do {
            let file=try AVAudioFile(forWriting:pcm,settings:format.settings)
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:44100)!
            buffer.frameLength=44100; memset(buffer.floatChannelData![0],0,44100*4)
            try file.write(from:buffer)
        }
        let pcmFile=try AVAudioFile(forReading:pcm),pcmFormat=pcmFile.fileFormat
        let description=pcmFormat.streamDescription.pointee
        let pcmSamples=try ExperimentalUSBWriter.mp3SeekSamples(pcm,format:description)
        precondition(pcmSamples==0)
        let grid=BeatGrid(bpm:120,downbeat:0.25)
        let (basic,extended)=try ExperimentalUSBWriter.gridSections(grid,duration:12)
        var wrongOrigin=extended
        ExperimentalUSBWriter.put(4,at:48,in:&wrongOrigin)
        let parsed=try DeviceAnalysis.grid(ExperimentalUSBWriter.container([basic]),extended:ExperimentalUSBWriter.container([wrongOrigin]))!
        precondition(abs(parsed.downbeat-0.25)<0.001,"Unknown extended-grid field must not shift bar phase")
        precondition(ExperimentalUSBWriter.number(extended,48)==0,"Reserved field must not contain the first downbeat index")
        let cue=CuePoint(seconds:0.25,hotSlot:nil,name:"Start")
        for count in 0...3 {
            let list=try ExperimentalUSBWriter.cueList(Array(repeating:cue,count:count),hot:false,modern:false)
            precondition(ExperimentalUSBWriter.number(list,20)==(count==0 ? 0xffff_ffff : count-1))
        }
        let hot=try ExperimentalUSBWriter.cueList([CuePoint(seconds:0.25,hotSlot:0,name:"A")],hot:true,modern:false)
        precondition(ExperimentalUSBWriter.number(hot,20)==0xffff_ffff)
        let bins=[WaveformBin(peak:0.5,low:0.3,mid:0.2,high:0.1)]
        let waves=try ExperimentalUSBWriter.generatedWaves(bins,duration:1,samples:0)
        precondition(ExperimentalUSBWriter.number(waves.0[0],1616)==0)
        let quiet=ExperimentalUSBWriter.colorPreviewColumn(WaveformBin())
        precondition(Array(quiet)==[0,255,0,0,0,0])
        let colored=ExperimentalUSBWriter.colorPreviewColumn(.init(peak:1,low:1,mid:0.5,high:0.25))
        precondition(Array(colored)==[127,128,127,127,64,32])
        for i in 0..<1200 {
            let body=waves.1[2],at=24+i*6
            precondition((2...5).allSatisfy { body[at+$0]<=127 },"PWV4 heights exceed reference range")
            let back=max(Int(body[at+3]),Int(body[at+4]),Int(body[at+5]))
            if back>0 {
                // Independent reader's height/color interpretation must stay within RGB bounds.
                let colors=(3...5).map { Int(body[at+$0])*255/back }
                precondition(colors.allSatisfy { (0...255).contains($0) })
            }
        }
        let mp3=URL(fileURLWithPath:"mobile/Tests/Fixtures/writer-padded.mp3")
        let mp3File=try AVAudioFile(forReading:mp3),mp3AudioFormat=mp3File.fileFormat
        let mp3Format=mp3AudioFormat.streamDescription.pointee
        let mp3Samples=try ExperimentalUSBWriter.mp3SeekSamples(mp3,format:mp3Format)
        precondition(mp3Samples>0 && mp3Samples % Int(mp3Format.mFramesPerPacket)==0)
        if CommandLine.arguments.count==3 {
            let source=URL(fileURLWithPath:CommandLine.arguments[1]),reference=URL(fileURLWithPath:CommandLine.arguments[2])
            let file=try AVAudioFile(forReading:source),audioFormat=file.fileFormat
            let format=audioFormat.streamDescription.pointee
            let samples=try ExperimentalUSBWriter.mp3SeekSamples(source,format:format)
            let seek=try DeviceAnalysis.sections(Data(contentsOf:reference)).first { $0.0=="PVBR" }!.1
            precondition(samples==ExperimentalUSBWriter.number(seek,seek.count-4),"Generated seek timeline differs from matched Rekordbox reference")
        }
        print("PASS: codec-specific seek timeline, MP3 packet alignment, reserved grid field and memory/hot cue list headers")
    }
}
