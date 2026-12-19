import Foundation

@main struct PlaybackBeatHapticsTests {
    static func main() {
        var pulse=PlaybackBeatPulse()
        func tick(_ position:Double,_ beat:Double?,_ time:Double,_ enabled:Bool=true,_ playing:Bool=true) -> Bool {
            pulse.update(position:position,beat:beat,time:time,enabled:enabled,playing:playing)
        }
        precondition(!tick(0.49,0.98,0))
        precondition(tick(0.51,1.02,0.02))
        precondition(!tick(0.52,1.04,0.03))
        precondition(!tick(0.99,1.98,0.50),"Late frames must not replay beats")
        precondition(tick(1.01,2.02,0.52))
        precondition(!tick(1.49,2.98,1,false),"Minimized cards must be silent")
        precondition(!tick(1.51,3.02,1.02),"Reopening must not catch up")
        precondition(!tick(1.99,3.98,1.5,true,false),"Paused playback must be silent")
        precondition(!tick(2.01,4.02,1.52),"Resume establishes a new baseline")
        precondition(!tick(12,24,1.54),"Seek jumps must not pulse")
        precondition(tick(12.51,25.02,2.05)==false)
        precondition(!tick(3,6,2.07),"Backward seeks must not pulse")
        pulse.reset()
        precondition(!tick(3.49,6.98,2.1))
        precondition(tick(3.51,7.02,2.12))
        precondition(!tick(3.52,nil,2.13),"BPM without a grid must not pulse")
        precondition(!tick(.nan,8,2.14))
        let grid=BeatGrid(bpm:120,downbeat:0.2)
        pulse.reset()
        precondition(!tick(0.19,grid.beat(at:0.19),3))
        precondition(tick(0.21,grid.beat(at:0.21),3.02),"Beat-one offset must be respected")
        print("PASS: clock-aligned beat crossings; one pulse; minimize/pause/no-grid silence; reopen/resume/seek/late-frame suppression; downbeat offset")
    }
}
