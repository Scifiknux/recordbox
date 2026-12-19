import Foundation

@main struct ManualAnalysisExportTests {
    static func main() throws {
        let profile=USBSyncProfile()
        var local=Track(title:"Manual",bpm:127.8,beatGrid:BeatGrid(bpm:127.8,downbeat:0.2))
        precondition(profile.preparationTrack(local,forUSB:true).beatGrid==nil,"Unconfirmed automatic grids stay local")
        local=TrackEditPersistence.merging(original:local,edited:local,current:local,originalTempo:"127.8",tempo:"128")
        local.beatGrid=local.beatGrid!.settingFirstBeat(at:0.35)
        let exported=profile.preparationTrack(local,forUSB:true)
        precondition(exported.bpm==128 && exported.beatGrid?.downbeat==0.35)
        precondition(local.confirmedAnalysis==nil,"Manual edits never become hardware confirmation")
        var hardware=Track(title:"Manual",bpm:126,beatGrid:BeatGrid(bpm:126,downbeat:0.4))
        hardware.confirmedAnalysis=ConfirmedAnalysis(bpm:126,key:"",grid:hardware.beatGrid)
        let safe=USBSyncFields().applying(hardware,to:local)
        precondition(safe.beatGrid==local.beatGrid && safe.bpm==128 && safe.hasManualBeatGrid)
        let accepted=USBSyncFields().applying(hardware,to:local,allowManualAnalysis:true)
        precondition(accepted.beatGrid==hardware.beatGrid && accepted.bpm==126 && !accepted.hasManualBeatGrid)
        let background=HardwareMerge.applying(hardware,revision:"new",to:local)
        precondition(background.beatGrid==local.beatGrid && background.hasManualBeatGrid)
        var edited=accepted;edited.beatGrid=BeatGrid(bpm:126,downbeat:0.8)
        let tapped=TrackEditPersistence.merging(original:accepted,edited:edited,current:accepted,originalTempo:"126",tempo:"126")
        precondition(tapped.hasManualBeatGrid && profile.preparationTrack(tapped,forUSB:true).beatGrid?.downbeat==0.8)
        let restored=try JSONDecoder().decode(Track.self,from:JSONEncoder().encode(tapped))
        precondition(restored.hasManualBeatGrid)
        print("PASS: estimates excluded; explicit BPM/grid exported; manual edits protected until approved; background merge safe; provenance persists")
    }
}
