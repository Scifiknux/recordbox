import Foundation
import AVFoundation

@main struct VinylScratchTests {
    @MainActor static func main() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("scratch-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let url=root.appendingPathComponent("tone.wav"),rate=44100.0
        let format=AVAudioFormat(standardFormatWithSampleRate:rate,channels:2)!
        do {
            let writer=try AVAudioFile(forWriting:url,settings:format.settings)
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:88200)!
            buffer.frameLength=88200
            for frame in 0..<88200 {
                buffer.floatChannelData![0][frame]=Float(0.4*sin(Double(frame)*0.02))
                buffer.floatChannelData![1][frame]=Float(0.3*cos(Double(frame)*0.013))
            }
            try writer.write(from:buffer)
        }
        let file=try AVAudioFile(forReading:url,commonFormat:.pcmFormatFloat32,interleaved:false)
        let cache=PCMPreviewCache(file:file)
        for speed in [-2.0,-1,-0.5,0.5,1,2] {
            var state=VinylScratchState(position:44100,velocity:speed)
            let output=try cache.scratch(state:&state,targetVelocity:speed,frames:512)
            precondition(abs(state.position-(44100+512*speed))<0.0001)
            for i in 0..<512 {
                let position=44100+Double(i)*speed,lower=position.rounded(.down),f=position-lower
                let a=0.4*sin(lower*0.02),b=0.4*sin((lower+1)*0.02)
                precondition(abs(Double(output.floatChannelData![0][i])-(a+(b-a)*f))<0.00001,"Signed interpolation must change pitch/direction, not repeat seek snippets")
            }
        }
        var turn=VinylScratchState(position:44100,velocity:2)
        _=try cache.scratch(state:&turn,targetVelocity:-2,frames:512)
        precondition(turn.velocity<0 && turn.velocity > -2,"Direction changes must be smoothed")
        var stationary=VinylScratchState(position:44100)
        let silence=try cache.scratch(state:&stationary,targetVelocity:0,frames:512)
        precondition((0..<512).allSatisfy { silence.floatChannelData![0][$0]==0 })
        var edge=VinylScratchState(position:1,velocity:-24)
        _=try cache.scratch(state:&edge,targetVelocity:-24,frames:512)
        precondition(edge.position==0 && cache.cachedChunkCount<=cache.maximumChunks)
        let player=PreviewPlayer(),track=Track(title:"Scratch integration",duration:2,localFile:"tone.wav")
        player.prepare(track,url:url)
        for _ in 0..<50 { if !player.preparing { break };try await Task.sleep(for:.milliseconds(20)) }
        precondition(player.error==nil && !player.preparing)
        player.play(track,url:url)
        try await Task.sleep(for:.milliseconds(100))
        for i in 0..<12 { player.scrub(1-Double(i)*0.025,finished:false);try await Task.sleep(for:.milliseconds(16)) }
        player.scrub(0.7,finished:true)
        try await Task.sleep(for:.milliseconds(100))
        precondition(player.error==nil && player.clockPlaying && player.position>=0.7,"Release resumes prior playback")
        player.toggle(track,url:url)
        try await Task.sleep(for:.milliseconds(60))
        for i in 0..<8 { player.scrub(0.5+Double(i)*0.02,finished:false);try await Task.sleep(for:.milliseconds(16)) }
        player.scrub(0.64,finished:true)
        try await Task.sleep(for:.milliseconds(60))
        precondition(player.error==nil && !player.clockPlaying && abs(player.position-0.64)<0.02,"Paused scratch stays paused after release")
        player.triggerCue(track,url:url,seconds:1.2)
        try await Task.sleep(for:.milliseconds(100))
        precondition(player.error==nil && player.clockPlaying && player.position>=1.2,"A hotcue starts a paused track at the saved position")
        player.triggerCue(track,url:url,seconds:0.25)
        try await Task.sleep(for:.milliseconds(60))
        precondition(player.error==nil && player.clockPlaying && player.position>=0.25 && player.position<0.5,"A playing hotcue jumps immediately")
        player.stop()
        print("PASS: reverse/forward signed PCM resampling, half/double pitch, smoothed reversals, stationary silence, bounds and cache limits")
    }
}
