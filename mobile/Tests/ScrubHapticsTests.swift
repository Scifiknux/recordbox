import Foundation

@main struct ScrubHapticsTests {
    static func main() {
        var detector=ScrubBeatCrossings()
        let grid=BeatGrid(bpm:120,downbeat:0.25)
        detector.reset(to:0.3)
        precondition(detector.update(0.74,grid:grid,bpm:999)==0)
        precondition(detector.update(0.75,grid:grid,bpm:999)==1,"Tick at the grid boundary, not raw BPM origin")
        precondition(detector.update(0.76,grid:grid,bpm:999)==0)
        precondition(detector.update(0.25,grid:grid,bpm:999)==2,"Reverse crossings include arrival and exclude departure")
        precondition(detector.update(0.24,grid:grid,bpm:999)==0,"No repeated pulse when leaving an exact boundary")
        detector.reset(to:0)
        precondition(detector.update(0.5,grid:nil,bpm:120)==1)
        precondition(detector.update(1.5,grid:nil,bpm:120)==2)
        precondition(detector.update(0.5,grid:nil,bpm:120)==2)
        precondition(detector.update(0.5,grid:nil,bpm:120)==0)
        var variable=BeatGrid(bpm:120,downbeat:0)
        variable.steadyTempo=false
        variable.anchors=[.init(beat:0,seconds:0),.init(beat:4,seconds:2),.init(beat:8,seconds:6)]
        precondition(variable.valid)
        detector.reset(to:1.75)
        precondition(detector.update(3,grid:variable,bpm:120)==2)
        precondition(detector.update(1.75,grid:variable,bpm:120)==1)
        detector.reset()
        precondition(detector.update(100,grid:grid,bpm:120)==0,"Starting a new gesture must not replay old beat ticks")
        precondition(detector.update(101,grid:nil,bpm:nil)==0)
        precondition(detector.update(102,grid:nil,bpm:.nan)==0)
        precondition(detector.update(103,grid:nil,bpm:0)==0)
        precondition(detector.update(.greatestFiniteMagnitude,grid:nil,bpm:120)==0)
        detector.reset(to:.infinity)
        precondition(detector.update(0,grid:grid,bpm:120)==0)
        print("PASS: phase-aligned, forward/reverse and variable-grid beat crossings; BPM fallback; exact-boundary deduplication; new gesture reset; missing/invalid timing protection")
    }
}
