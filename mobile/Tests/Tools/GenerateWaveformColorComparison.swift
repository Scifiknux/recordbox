import Foundation
import AVFoundation
@main struct Main {
    static func main() throws {
        let a=CommandLine.arguments,audio=URL(fileURLWithPath:a[1]),native=URL(fileURLWithPath:a[2]),output=URL(fileURLWithPath:a[3])
        let file=try AVAudioFile(forReading:audio),format=file.fileFormat
        let duration=Double(file.length)/file.processingFormat.sampleRate
        let samples=try ExperimentalUSBWriter.mp3SeekSamples(audio,format:format.streamDescription.pointee)
        for mode in ["pcm","hardware"] {
            let bins=mode=="pcm" ? try AudioWaveform.read(audio) : try AudioWaveform.hardware(Data(contentsOf:native))!
            let waves=try ExperimentalUSBWriter.generatedWaves(bins,duration:duration,samples:samples)
            let folder=output.appendingPathComponent(mode)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            for part in waves.0+waves.1+waves.2 {
                let tag=String(data:part.prefix(4),encoding:.ascii)!
                try part.write(to:folder.appendingPathComponent(tag+".tag"))
            }
            print("Generated native",mode,"waveform sections from",bins.count,"semantic frequency bins")
        }
    }
}
