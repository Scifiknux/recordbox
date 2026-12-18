import Foundation

@main struct SimpleUSBSyncTests {
    @MainActor static func main() async throws {
        let a=Track(title:"A"),b=Track(title:"B"),outside=Track(title:"Outside playlists")
        let one=Playlist(name:"One",trackIDs:[a.id]),two=Playlist(name:"Two",trackIDs:[b.id])
        let library=Library(tracks:[a,b,outside],playlists:[one,two])
        var profile=USBSyncProfile();profile.playlistIDs=[one.id,UUID()]
        profile.selectPlaylists(available:Set(library.playlists.map(\.id)))
        precondition(!profile.entireLibrary && profile.playlistIDs==[one.id] && profile.selectedPlaylistCount(in:library)==1)
        precondition(profile.selectedTrackIDs(in:library)==[a.id])
        profile.selectAllMusic();precondition(profile.selectedTrackIDs(in:library)==Set([a.id,b.id,outside.id]) && profile.playlistIDs==[one.id])
        profile.selectPlaylists(available:Set(library.playlists.map(\.id)));precondition(profile.selectedTrackIDs(in:library)==[a.id])
        profile.selectData();profile.fields.hotCues=false;profile.fields.key=false
        precondition(profile.selectsData && !profile.usbExportFields.hotCues && !profile.usbExportFields.key)
        profile.selectAllData();precondition(!profile.selectsData && profile.usbExportFields==USBSyncFields() && !profile.fields.key)
        let restored=try JSONDecoder().decode(USBSyncProfile.self,from:JSONEncoder().encode(profile))
        precondition(!restored.selectsData && !restored.fields.key)
        profile.selectData();precondition(profile.selectsData && !profile.usbExportFields.key)
        var generic=USBSyncProfile();generic.fields.metadata=false;generic.fields.beatgrid=false
        let metadataSource=Track(title:"Keep title",artist:"Artist",bpm:124,beatGrid:BeatGrid(bpm:124,downbeat:0))
        let filtered=generic.preparationTrack(metadataSource)
        precondition(filtered.artist.isEmpty && filtered.bpm==nil && filtered.beatGrid==nil,"Generic inbound masks must retain their original semantics")
        let export=generic.usbExportProfile.preparationTrack(metadataSource)
        precondition(export.artist=="Artist" && export.bpm==124 && export.beatGrid != nil,"Hardware sync retains mandatory playback data")
        let legacy=Data("{\"entireLibrary\":false,\"playlistIDs\":[],\"fields\":{\"metadata\":true,\"memoryCues\":true,\"hotCues\":true,\"beatgrid\":true,\"waveforms\":true,\"key\":false,\"playCount\":true,\"tags\":true}}".utf8)
        let migrated=try JSONDecoder().decode(USBSyncProfile.self,from:legacy);precondition(migrated.selectsData && !migrated.usbExportFields.key)
        profile.fields.metadata=false;profile.fields.beatgrid=false;profile.fields.waveforms=false
        precondition(profile.usbExportFields.metadata && profile.usbExportFields.beatgrid && profile.usbExportFields.waveforms)

        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("simple-sync-"+UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let phone=root.appendingPathComponent("Phone"),usb=root.appendingPathComponent("USB"),audio=phone.appendingPathComponent("Audio")
        try fm.createDirectory(at:audio,withIntermediateDirectories:true);try fm.createDirectory(at:usb,withIntermediateDirectories:true)
        try fm.copyItem(at:URL(fileURLWithPath:CommandLine.arguments[1]),to:audio.appendingPathComponent("tone.flac"))
        let store=LibraryStore(root:phone,usbRootInspector:{.init(url:$0,name:"Fixture USB",identity:"fixture|"+$0.path,readOnly:false)})
        store.change { $0.tracks=[Track(title:"Sync",bpm:120,localFile:"tone.flac")] }
        var outbound=USBSyncProfile();outbound.entireLibrary=true
        let prepared=await store.prepareCurrentExport(outbound);precondition(prepared && store.error==nil)
        let stage=store.experimentalStage
        let allFingerprint=try store.outboundFingerprint(outbound)
        outbound.selectData();outbound.fields.hotCues=false
        let selectedFingerprint=try store.outboundFingerprint(outbound)
        precondition(selectedFingerprint != allFingerprint)
        outbound.selectAllData()
        let restoredFingerprint=try store.outboundFingerprint(outbound);precondition(restoredFingerprint==allFingerprint)
        let reused=await store.prepareCurrentExport(outbound);precondition(reused && store.experimentalStage==stage,"Equivalent All Data selection must reuse a current export")
        do { _=try await store.syncDestination(usb,expectedIdentity:"wrong-volume");fatalError("A changed USB was accepted") } catch {}
        let (_,empty)=try await store.syncDestination(usb)
        if case .writeEmpty=empty {} else { fatalError("An empty USB should write directly") }
        let marker=usb.appendingPathComponent(".recordbox-export-transaction.json")
        let manifest=store.experimentalStage!.appendingPathComponent("Recordbox-Experimental-Export.json")
        try fm.copyItem(at:manifest,to:marker)
        let (_,resume)=try await store.syncDestination(usb)
        if case .resume=resume {} else { fatalError("Matching interrupted sync must resume") }
        try fm.removeItem(at:marker);try Data("Existing DJ files".utf8).write(to:usb.appendingPathComponent("keep.bin"))
        let (_,replace)=try await store.syncDestination(usb)
        if case .replace=replace {} else { fatalError("Existing contents require replacement confirmation") }
        let kept=try Data(contentsOf:usb.appendingPathComponent("keep.bin"));precondition(kept==Data("Existing DJ files".utf8),"Routing must not mutate USB")
        print("PASS: All/Selected music and data, retained choices and legacy decoding, mandatory playback data, and empty/resume/replace sync routing without USB mutation")
    }
}
