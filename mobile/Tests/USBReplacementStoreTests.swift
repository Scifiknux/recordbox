import Foundation

@main struct USBReplacementStoreTests {
    @MainActor static func main() async throws {
        let fm=FileManager.default,base=fm.temporaryDirectory.appendingPathComponent("rb-usb-replacement-"+UUID().uuidString)
        try fm.createDirectory(at:base,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:base) }
        let phone=base.appendingPathComponent("phone"),audio=phone.appendingPathComponent("Audio")
        try fm.createDirectory(at:audio,withIntermediateDirectories:true)
        let fixture=CommandLine.arguments.count>1 ? CommandLine.arguments[1] : "mobile/Tests/Fixtures/writer-16bit.flac"
        try fm.copyItem(at:URL(fileURLWithPath:fixture),to:audio.appendingPathComponent("source.flac"))
        let store=LibraryStore(root:phone,usbRootInspector:{ .init(url:$0,name:"Fixture USB",identity:"fixture-identity",readOnly:false) })
        let cue=CuePoint(seconds:1,hotSlot:0,name:"Retain cue")
        let track=Track(title:"Confirmed USB replacement",bpm:120,localFile:"source.flac",cues:[cue])
        store.change { $0.tracks=[track] }
        var profile=USBSyncProfile();profile.entireLibrary=true
        await store.prepareExperimentalExport(profile)
        precondition(store.error==nil && store.experimentalStage != nil)
        let usb=base.appendingPathComponent("DJ USB")
        try fm.createDirectory(at:usb.appendingPathComponent("PIONEER/rekordbox"),withIntermediateDirectories:true)
        let old=Data("old legacy catalog".utf8)
        try old.write(to:usb.appendingPathComponent("PIONEER/rekordbox/export.pdb"))
        await store.publishExperimentalExport(to:usb,replaceExisting:true,confirmedIdentity:"different-drive")
        precondition(store.error != nil && !fm.fileExists(atPath:usb.appendingPathComponent("Contents").path))
        let unchanged=try Data(contentsOf:usb.appendingPathComponent("PIONEER/rekordbox/export.pdb"));precondition(unchanged==old)
        await store.publishExperimentalExport(to:usb,replaceExisting:true,confirmedIdentity:"fixture-identity")
        precondition(store.error==nil)
        let exported=try OneLibrary.read(Data(contentsOf:usb.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db")))
        precondition(exported.tracks.count==1 && store.library.tracks[0].cues==[cue])
        let archives=try fm.contentsOfDirectory(at:usb,includingPropertiesForKeys:nil).filter { $0.lastPathComponent.hasPrefix(".recordbox-reset-") }
        precondition(archives.isEmpty,"Confirmed replacement must not accumulate old USB archives")
        precondition(!fm.fileExists(atPath:phone.appendingPathComponent("USB Recovery Backups").path),"Full USB copies must not be stored on phone")
        let legacy=try DeviceLibrary.read(Data(contentsOf:usb.appendingPathComponent(LegacyDeviceLibrary.path)))
        precondition(legacy.tracks.count==1 && legacy.tracks[0].title==exported.tracks[0].title)
        let protectedStore=LibraryStore(root:base.appendingPathComponent("protected-phone"))
        await protectedStore.openUSB(usb)
        precondition(protectedStore.error != nil && protectedStore.usbName==nil,"Production inspector must reject a local folder")
        print("PASS: drive identity mismatch blocks replacement; confirmed replacement publishes a new catalog without retaining full USB copies; library cues retained; default connection rejects local storage")
    }
}
