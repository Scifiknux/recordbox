import Foundation

@main struct ManualBPMTests {
    static func main() throws {
        var original=Track(title:"Manual tempo",bpm:127.8)
        original.suggestedBeatGrid=BeatGrid(bpm:127.8,downbeat:0.23)
        let changed=TrackEditPersistence.merging(original:original,edited:original,current:original,originalTempo:"127.8",tempo:"128")
        let grid=changed.preparationGrid!
        precondition(grid.bpm==128 && grid.manualBPM==128 && grid.downbeat==0.23)
        let aligned=grid.settingFirstBeat(at:1.125)!
        precondition(aligned.bpm==128 && aligned.time(for:0)==1.125)
        let tapped=aligned.adding(beat:64,seconds:31.2)!.fittingSteadyTempo()
        precondition(tapped.bpm==128 && tapped.downbeat==1.125)
        precondition(abs(aligned.time(for:256)-(1.125+120))<0.000001)
        let decoded=try JSONDecoder().decode(Track.self,from:JSONEncoder().encode(changed))
        precondition(decoded.preparationGrid?.manualBPM==128)
        precondition(changed.confirmedAnalysis==nil,"Local overrides are not hardware-confirmed")
        let invalid=TrackEditPersistence.merging(original:original,edited:original,current:original,originalTempo:"127.8",tempo:"NaN")
        precondition(invalid==original)
        print("PASS: manual BPM overrides suggested grid, first beat retains exact tempo, persistence and invalid input")
    }
}
