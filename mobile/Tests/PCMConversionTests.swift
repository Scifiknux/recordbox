import Foundation
import AVFoundation

@main struct PCMConversionTests {
    static func main() async throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("RB-pcm-conversion-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let audio=root.appendingPathComponent("source.wav"),format=AVAudioFormat(standardFormatWithSampleRate:44100,channels:2)!
        do {
            let file=try AVAudioFile(forWriting:audio,settings:format.settings)
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:44100*2)!;buffer.frameLength=44100*2
            for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![0][i]=Float(0.5*sin(Double(i)*0.07));buffer.floatChannelData![1][i]=Float(0.4*cos(Double(i)*0.09)) }
            try file.write(from:buffer)
        }
        func verify(_ source: URL, title: String, at stage: URL) async throws {
            let before=try LibraryTransfer.hash(source),input=try AVAudioFile(forReading:source)
            let cues=[CuePoint(seconds:0.249)],track=Track(title:title,bpm:126.03,cues:cues,beatGrid:BeatGrid(bpm:126.03,downbeat:0.249))
            let manifest=try await ExperimentalUSBWriter.stage([.init(track:track,audio:source)],library:Library(tracks:[track]),at:stage)
            guard let conversion=manifest.conversions?.first else { fatalError("No conversion report") }
            let converted=stage.appendingPathComponent(conversion.path),output=try AVAudioFile(forReading:converted)
            precondition(output.fileFormat.streamDescription.pointee.mBitsPerChannel==24 && output.fileFormat.streamDescription.pointee.mFormatFlags & kAudioFormatFlagIsFloat==0)
            precondition(output.length==input.length && output.processingFormat.sampleRate==input.processingFormat.sampleRate && output.processingFormat.channelCount==input.processingFormat.channelCount)
            let a=AVAudioPCMBuffer(pcmFormat:input.processingFormat,frameCapacity:8192)!,b=AVAudioPCMBuffer(pcmFormat:output.processingFormat,frameCapacity:8192)!
            var error:Float=0
            while input.framePosition<input.length {
                try input.read(into:a);try output.read(into:b);precondition(a.frameLength==b.frameLength)
                for c in 0..<Int(input.processingFormat.channelCount) { for i in 0..<Int(a.frameLength) { error=max(error,abs(a.floatChannelData![c][i]-b.floatChannelData![c][i])) } }
            }
            precondition(error<=2/8_388_608)
            let after=try LibraryTransfer.hash(source),exportHash=try LibraryTransfer.hash(converted)
            precondition(before==after && conversion.sourceSHA256==before && conversion.exportSHA256==exportHash)
            let catalog=try OneLibrary.read(Data(contentsOf:stage.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db")))
            let path=stage.appendingPathComponent(catalog.tracks[0].analysisRelativePath!)
            let dat=try Data(contentsOf:path),ext=try Data(contentsOf:path.deletingPathExtension().appendingPathExtension("EXT"))
            let decodedCues=try DeviceAnalysis.read(ext).memory ?? []
            precondition(HardwareMerge.sameCues(decodedCues,cues))
            let grid=try DeviceAnalysis.grid(dat,extended:ext)!
            precondition(abs(grid.downbeat-0.249)<0.00001 && abs(grid.bpm-126.03)<0.01)
            let origins=try ExperimentalUSBWriter.conversionOrigins(under:stage)
            precondition(origins[conversion.path]?.sourceSHA256==before)
            try ExperimentalUSBWriter.validate(manifest,under:stage)
            print("PASS PCM source preserved, 24-bit frames/rate/channels, sample error",error,"cue/grid roundtrip and conversion identity",title)
        }
        try await verify(audio,title:"Synthetic float WAV",at:root.appendingPathComponent("stage"))
        if CommandLine.arguments.count>1 { try await verify(URL(fileURLWithPath:CommandLine.arguments[1]),title:"Last Night (Anthony Rubinetti Remix)",at:root.appendingPathComponent("real")) }
        let clipped=root.appendingPathComponent("clipped.wav")
        do {
            let file=try AVAudioFile(forWriting:clipped,settings:format.settings),buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:16)!;buffer.frameLength=16
            for c in 0..<2 { buffer.floatChannelData![c].initialize(repeating:1.2,count:16) };try file.write(from:buffer)
        }
        let rejected=root.appendingPathComponent("rejected.wav")
        do { try ExperimentalUSBWriter.convertPCM24(clipped,to:rejected,title:"Clipped source");fatalError("Silently clipped source") }
        catch { precondition(error.localizedDescription.contains("Clipped source")) }
        precondition(!fm.fileExists(atPath:rejected.path))
        let protected=root.appendingPathComponent("protected.wav");try Data("sentinel".utf8).write(to:protected)
        do { try ExperimentalUSBWriter.convertPCM24(audio,to:protected,title:"Protected");fatalError("Overwrote target") } catch {}
        let sentinel=try Data(contentsOf:protected);precondition(sentinel==Data("sentinel".utf8))
        print("PASS clipping rejection, partial conversion cleanup and existing-file protection")
    }
}
