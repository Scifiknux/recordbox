import Foundation

@main struct USBOutboundSyncTests {
    @MainActor static func main() async throws {
        let fm=FileManager.default,base=fm.temporaryDirectory.appendingPathComponent("outbound-"+UUID().uuidString)
        defer { try? fm.removeItem(at:base) }
        let phone=base.appendingPathComponent("Phone"),audio=phone.appendingPathComponent("Audio"),usb=base.appendingPathComponent("USB")
        try fm.createDirectory(at:audio,withIntermediateDirectories:true);try fm.createDirectory(at:usb,withIntermediateDirectories:true)
        try fm.copyItem(at:URL(fileURLWithPath:CommandLine.arguments[1]),to:audio.appendingPathComponent("tone.flac"))
        let store=LibraryStore(root:phone,usbRootInspector:{ .init(url:$0,name:"Fixture USB",identity:"fixture|"+$0.path,readOnly:false) })
        let track=Track(title:"Current song",bpm:120,localFile:"tone.flac")
        store.change { $0.tracks=[track] }
        await store.openUSB(usb)
        precondition(store.usbOutboundOffer==nil,"Unknown drives must not inherit auto-sync from another drive")
        var profile=USBSyncProfile();profile.entireLibrary=true;store.saveSyncProfile(profile)
        store.disconnectUSB();await store.openUSB(usb)
        try await Task.sleep(for:.milliseconds(60))
        guard let offer=store.usbOutboundOffer else { fatalError("Saved drive configuration must offer outbound sync") }
        precondition(!fm.fileExists(atPath:usb.appendingPathComponent("PIONEER").path),"Reconnect must not wipe without named confirmation")
        await store.prepareOutboundSync(offer)
        precondition(store.error==nil && store.currentExportMatches(profile))
        store.change { $0.tracks[0].cues=[CuePoint(seconds:1,hotSlot:0)] }
        precondition(!store.currentExportMatches(profile))
        await store.publishOutboundSync(offer)
        precondition(store.error != nil && !fm.fileExists(atPath:usb.appendingPathComponent("PIONEER").path),"Stale export cannot replace USB")
        await store.prepareOutboundSync(offer)
        precondition(store.error==nil && store.currentExportMatches(profile))
        await store.publishOutboundSync(offer)
        precondition(store.error==nil && fm.fileExists(atPath:usb.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db").path))
        store.usbOutboundOffer=nil;store.offerOutboundSyncIfNeeded();try await Task.sleep(for:.milliseconds(30))
        precondition(store.usbOutboundOffer==nil,"Unchanged published configuration must not offer repeatedly")
        store.change { $0.tracks[0].notes="New change" }
        store.offerOutboundSyncIfNeeded();try await Task.sleep(for:.milliseconds(30))
        precondition(store.usbOutboundOffer != nil)
        profile.entireLibrary=false;profile.playlistIDs=[UUID()];store.saveSyncProfile(profile)
        store.usbOutboundOffer=nil;store.offerOutboundSyncIfNeeded();try await Task.sleep(for:.milliseconds(30))
        guard let missing=store.usbOutboundOffer else { fatalError("Missing selections must surface instead of silently skipping") }
        await store.prepareOutboundSync(missing)
        precondition(store.error?.contains("no longer exist")==true)
        print("PASS: saved-drive outbound reconnect coordination, explicit write confirmation, current-candidate reuse, stale-candidate rejection/rebuild and unchanged-state suppression")
    }
}
