import Foundation

@main struct TrackAutosaveTests {
    @MainActor static func main() throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("autosave-"+UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let store=LibraryStore(root:root)
        var initial=Track(title:"Original",artist:"Artist",bpm:120,key:"8A",duration:200,localFile:"original.wav",transferHash:"original-hash")
        store.change { $0.tracks=[initial] }
        var draft=initial;draft.cues=[CuePoint(seconds:12,hotSlot:0)];draft.beatGrid=BeatGrid(bpm:124,downbeat:0.2)
        precondition(store.persistTrackEdits(original:initial,edited:draft,originalTempo:"120",tempo:"124"))
        let reopened=LibraryStore(root:root)
        precondition(reopened.library.tracks[0].cues==draft.cues && reopened.library.tracks[0].beatGrid==draft.beatGrid && reopened.library.tracks[0].bpm==124)
        initial=draft;draft.title="";draft.notes="Saved automatically";draft.cues=[]
        precondition(store.persistTrackEdits(original:initial,edited:draft,originalTempo:"124",tempo:"bad BPM"))
        precondition(store.library.tracks[0].title=="Original" && store.library.tracks[0].bpm==124 && store.library.tracks[0].cues?.isEmpty==true && store.library.tracks[0].notes=="Saved automatically")
        initial=draft;draft.title="Renamed";draft.tags="warmup";draft.playCount=7
        store.change { $0.tracks[0].artist="USB artist";$0.tracks[0].localFile="new.wav";$0.tracks[0].transferHash="new-hash" }
        precondition(store.persistTrackEdits(original:initial,edited:draft,originalTempo:"bad BPM",tempo:"126"))
        let saved=LibraryStore(root:root).library.tracks[0]
        precondition(saved.title=="Renamed" && saved.tags=="warmup" && saved.playCount==7 && saved.bpm==126)
        precondition(saved.artist=="USB artist" && saved.localFile=="new.wav" && saved.transferHash=="new-hash","Editor must not overwrite unrelated background updates")
        let file=root.appendingPathComponent("library.json"),backup=root.appendingPathComponent("saved.json")
        try fm.moveItem(at:file,to:backup);try fm.createDirectory(at:file,withIntermediateDirectories:false)
        var retry=draft;retry.notes="Retry after write failure"
        precondition(!store.persistTrackEdits(original:draft,edited:retry,originalTempo:"126",tempo:"126"))
        precondition(store.library.tracks[0].notes==saved.notes && store.error != nil)
        try fm.removeItem(at:file);try fm.moveItem(at:backup,to:file)
        precondition(store.persistTrackEdits(original:draft,edited:retry,originalTempo:"126",tempo:"126"))
        precondition(LibraryStore(root:root).library.tracks[0].notes==retry.notes)
        print("PASS: durable automatic cue/grid/metadata changes and deletions, partial-input validation, concurrent-field preservation, failed-write retention/retry")
    }
}
