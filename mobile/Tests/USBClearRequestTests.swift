import Foundation

@main struct USBClearRequestTests {
    @MainActor static func main() async throws {
        let fm=FileManager.default,base=fm.temporaryDirectory.appendingPathComponent("clear-request-"+UUID().uuidString)
        defer { try? fm.removeItem(at:base) }
        let phone=base.appendingPathComponent("Phone"),usb=base.appendingPathComponent("USB")
        try fm.createDirectory(at:usb.appendingPathComponent("Contents"),withIntermediateDirectories:true)
        let old=Data("Disposable DJ file".utf8);try old.write(to:usb.appendingPathComponent("Contents/old.bin"))
        let store=LibraryStore(root:phone,usbRootInspector:{ .init(url:$0,name:"5859028099",identity:"TEST-UUID|"+$0.path,readOnly:false) })
        let track=Track(title:"Phone song"),playlist=Playlist(name:"Phone playlist",trackIDs:[])
        store.change { $0.tracks=[track];$0.playlists=[playlist] }
        let request=LibraryStore.ClearUSBRequest(id:UUID(),name:"5859028099",volumeID:"wrong",discardWithoutBackup:true)
        try JSONEncoder().encode(request).write(to:phone.appendingPathComponent("clear-usb-request.json"))
        _=await store.clearUSBFromRequest(usb)
        precondition(store.error != nil && fm.fileExists(atPath:usb.appendingPathComponent("Contents/old.bin").path))
        let approved=LibraryStore.ClearUSBRequest(id:UUID(),name:"5859028099",volumeID:"TEST-UUID",discardWithoutBackup:true)
        try JSONEncoder().encode(approved).write(to:phone.appendingPathComponent("clear-usb-request.json"))
        _=await store.clearUSBFromRequest(usb)
        precondition(store.error==nil)
        let remaining=try fm.contentsOfDirectory(atPath:usb.path)
        precondition(remaining.isEmpty && store.library.tracks==[track] && store.library.playlists==[playlist])
        let backups=try store.recoveryBackups();precondition(backups.isEmpty,"Full USB backups are disabled")
        let receipt=try JSONSerialization.jsonObject(with:Data(contentsOf:phone.appendingPathComponent("usb-clear-result.json"))) as! [String:Any]
        precondition(receipt["cleared"] as? Bool==true)
        precondition(!fm.fileExists(atPath:phone.appendingPathComponent("clear-usb-request.json").path))
        precondition(store.usbName=="5859028099" && store.usbLibrary.tracks.isEmpty && store.usbOutboundOffer==nil)
        let outside=phone.appendingPathComponent("keep.bin");try old.write(to:outside)
        try fm.createDirectory(at:usb.appendingPathComponent(".recordbox-reset-old"),withIntermediateDirectories:true)
        try old.write(to:usb.appendingPathComponent(".recordbox-reset-old/old.bin"))
        try fm.createDirectory(at:usb.appendingPathComponent(".Spotlight-V100"),withIntermediateDirectories:true)
        try fm.createSymbolicLink(at:usb.appendingPathComponent("external-link"),withDestinationURL:outside)
        let force=LibraryStore.ClearUSBRequest(id:UUID(),name:"5859028099",volumeID:"TEST-UUID",discardWithoutBackup:true)
        try JSONEncoder().encode(force).write(to:phone.appendingPathComponent("clear-usb-request.json"))
        _=await store.clearUSBFromRequest(usb)
        precondition(store.error==nil && store.library.tracks==[track] && store.library.playlists==[playlist])
        let forceRemaining=try fm.contentsOfDirectory(atPath:usb.path)
        precondition(forceRemaining==[".Spotlight-V100"] && fm.fileExists(atPath:outside.path))
        let afterBackups=try store.recoveryBackups();precondition(afterBackups.isEmpty,"Explicit disposable erase must not create another space-consuming backup")
        print("PASS: explicit one-shot clear checks drive identity, does not retain full USB copies, leaves USB empty, preserves phone library and clears stale sync selection")
    }
}
