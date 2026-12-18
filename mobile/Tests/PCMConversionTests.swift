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
            var peak:Float=0
            while input.framePosition<input.length {
                try input.read(into:a)
                for c in 0..<Int(input.processingFormat.channelCount) { for i in 0..<Int(a.frameLength) { if a.floatChannelData![c][i].isFinite { peak=max(peak,abs(a.floatChannelData![c][i])) } } }
            }
            input.framePosition=0
            let gain=peak>1 ? (1-1/8_388_608.0)/Double(peak) : 1
            var error:Float=0
            while input.framePosition<input.length {
                try input.read(into:a);try output.read(into:b);precondition(a.frameLength==b.frameLength)
                for c in 0..<Int(input.processingFormat.channelCount) { for i in 0..<Int(a.frameLength) { let sample=a.floatChannelData![c][i];let expected=sample.isFinite ? Float(Double(sample)*gain) : 0;error=max(error,abs(expected-b.floatChannelData![c][i]));precondition(b.floatChannelData![c][i].isFinite && abs(b.floatChannelData![c][i])<=1) } }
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
        if CommandLine.arguments.count>1 { try await verify(URL(fileURLWithPath:CommandLine.arguments[1]),title:"Private source fixture",at:root.appendingPathComponent("real")) }
        let clipped=root.appendingPathComponent("clipped.wav")
        do {
            let file=try AVAudioFile(forWriting:clipped,settings:format.settings),buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:16)!;buffer.frameLength=16
            for c in 0..<2 { buffer.floatChannelData![c].initialize(repeating:1.2,count:16) };try file.write(from:buffer)
        }
        let normalized=root.appendingPathComponent("normalized.wav")
        let report=try ExperimentalUSBWriter.convertPCM24(clipped,to:normalized,title:"Valid floating headroom")
        precondition(report.peak>1.19 && report.gain<1 && report.repairedSamples==0 && report.reason.contains("attenuation"))
        let normalizedFile=try AVAudioFile(forReading:normalized),normalizedBuffer=AVAudioPCMBuffer(pcmFormat:normalizedFile.processingFormat,frameCapacity:16)!
        try normalizedFile.read(into:normalizedBuffer)
        precondition(abs(normalizedBuffer.floatChannelData![0][0]-1)<2/8_388_608)
        let latePeak=root.appendingPathComponent("late-peak.wav")
        do {
            let file=try AVAudioFile(forWriting:latePeak,settings:format.settings),buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:100000)!;buffer.frameLength=100000
            buffer.floatChannelData![0].initialize(repeating:0.5,count:100000);buffer.floatChannelData![1].initialize(repeating:0.25,count:100000)
            buffer.floatChannelData![0][90000]=2
            buffer.floatChannelData![1][50000] = .nan
            buffer.floatChannelData![0][50001] = .infinity
            try file.write(from:buffer)
        }
        let fixed=root.appendingPathComponent("late-peak-fixed.wav")
        let late=try ExperimentalUSBWriter.convertPCM24(latePeak,to:fixed,title:"Late stereo peak")
        precondition(late.peak==2 && abs(late.gain-0.5)<0.000001 && late.repairedSamples==2)
        let fixedFile=try AVAudioFile(forReading:fixed),fixedBuffer=AVAudioPCMBuffer(pcmFormat:fixedFile.processingFormat,frameCapacity:100000)!
        try fixedFile.read(into:fixedBuffer)
        precondition(abs(fixedBuffer.floatChannelData![0][0]-0.25)<2/8_388_608 && abs(fixedBuffer.floatChannelData![1][0]-0.125)<2/8_388_608,"A late peak must scale the entire track with one linked stereo gain")
        precondition(fixedBuffer.floatChannelData![1][50000]==0 && fixedBuffer.floatChannelData![0][50001]==0)
        let corrupt=root.appendingPathComponent("corrupt.wav")
        do {
            let file=try AVAudioFile(forWriting:corrupt,settings:format.settings),buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:1024)!;buffer.frameLength=1024
            for c in 0..<2 { buffer.floatChannelData![c].initialize(repeating:.nan,count:1024) };try file.write(from:buffer)
        }
        let rejected=root.appendingPathComponent("rejected.wav")
        do { try ExperimentalUSBWriter.convertPCM24(corrupt,to:rejected,title:"Corrupt source");fatalError("Accepted a wholly nonfinite signal") } catch {}
        precondition(!fm.fileExists(atPath:rejected.path))
        let protected=root.appendingPathComponent("protected.wav");try Data("sentinel".utf8).write(to:protected)
        do { try ExperimentalUSBWriter.convertPCM24(audio,to:protected,title:"Protected");fatalError("Overwrote target") } catch {}
        let sentinel=try Data(contentsOf:protected);precondition(sentinel==Data("sentinel".utf8))
        print("PASS uniform full-track/stereo headroom attenuation, sparse NaN/Inf reporting and repair, corrupt-source rejection, partial cleanup and existing-file protection")
    }
}
