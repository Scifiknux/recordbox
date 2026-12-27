import Foundation
import AVFoundation

@main struct WaveformColorExportTests {
    static func main() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("rb-wave-colors-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let url=root.appendingPathComponent("bands.wav"),rate=44100.0
        let format=AVAudioFormat(standardFormatWithSampleRate:rate,channels:1)!
        do {
            let file=try AVAudioFile(forWriting:url,settings:format.settings)
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:132300)!
            buffer.frameLength=132300
            for i in 0..<132300 {
                let frequency=[100.0,1000.0,8000.0][min(2,i/44100)]
                buffer.floatChannelData![0][i]=Float(0.5*sin(2 * .pi * frequency*Double(i)/rate))
            }
            try file.write(from:buffer)
        }
        let display=try AudioWaveform.read(url)
        let bins=try AudioWaveform.read(url, forExport: true)
        precondition(display.count == 300 && bins.count == 450)
        let waves=try ExperimentalUSBWriter.generatedWaves(bins,duration:3,samples:0)
        let detail=waves.1[1],mono=waves.1[0],bands=waves.2[0]
        var colors=[[Int]](),intensities=[Int]()
        for (index,second) in [0.5,1.5,2.5].enumerated() {
            let at=24+Int(second*150)*2
            let word=(Int(detail[at])<<8)|Int(detail[at+1])
            let rgb=[(word>>13)&7,(word>>10)&7,(word>>7)&7]
            precondition(rgb[index]==7 && rgb[index]>rgb[(index+1)%3] && rgb[index]>rgb[(index+2)%3],"Tone frequency must determine exported RGB hue")
            precondition(word & 3 == 0 && (word>>2)&31>0)
            colors.append(rgb);intensities.append(Int(mono[24+Int(second*150)])>>5)
        }
        precondition(Set(intensities).count>1 && intensities[0]<intensities[2],"Blue waveform intensity must vary with spectral balance")
        let roundtrip=try AudioWaveform.hardware(ExperimentalUSBWriter.container([bands]))!
        for (i,bin) in roundtrip.enumerated() {
            let source=bins[min(bins.count-1,i*bins.count/roundtrip.count)]
            precondition(abs(bin.low-source.low)<0.02 && abs(bin.mid-source.mid)<0.02 && abs(bin.high-source.high)<0.02)
        }
        // External-format golden vector: native band order is MID, HIGH, LOW.
        var native=ExperimentalUSBWriter.section("PWV7",header:24,body:Data([32,16,96]))
        ExperimentalUSBWriter.put(3,at:12,in:&native);ExperimentalUSBWriter.put(1,at:16,in:&native)
        let decoded=try AudioWaveform.hardware(ExperimentalUSBWriter.container([native]))![0]
        precondition(abs(decoded.low-96/127.0)<0.001 && abs(decoded.mid-32/127.0)<0.001 && abs(decoded.high-16/127.0)<0.001)
        let legacy=WaveformBin(peak:1,low:0.25,mid:0.125,high:0.75)
        let data=WaveformCache.encode([legacy])
        let migrated=WaveformCache.decodeHardware(data,fileName:"old-revision.rbw")![0]
        precondition(migrated.low==0.75 && migrated.mid==0.25 && migrated.high==0.125)
        let current=WaveformCache.decodeHardware(data,fileName:"bands-v2-revision.rbw")![0]
        precondition(current.low==legacy.low && current.mid==legacy.mid && current.high==legacy.high)
        precondition(WaveformCache.decode(data)![0].low==legacy.low,"Audio-derived cache decoding must stay unchanged")
        let quiet=ExperimentalUSBWriter.colorDetailWord(WaveformBin())
        precondition(quiet==0 && ExperimentalUSBWriter.monochromeColumn(WaveformBin())==0)
        let a=ExperimentalUSBWriter.colorDetailWord(.init(peak:0.2,low:0.1,mid:0.02,high:0.005))
        let b=ExperimentalUSBWriter.colorDetailWord(.init(peak:0.8,low:0.4,mid:0.08,high:0.02))
        precondition(a>>7==b>>7 && (a>>2)&31<(b>>2)&31,"Hue must be independent of waveform height")
        print("PASS: real low/mid/high tones export distinct RGB hues",colors,"and varying blue intensity",intensities,"; native lane order, semantic roundtrip, safe legacy hardware-cache migration and amplitude-independent chroma")
    }
}
