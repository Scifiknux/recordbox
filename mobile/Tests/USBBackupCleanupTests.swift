import Foundation

@main struct USBBackupCleanupTests {
    @MainActor static func main() async throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("usb-backup-cleanup-"+UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let store=LibraryStore(root:root),track=Track(title:"Keep library",cues:[CuePoint(seconds:2,hotSlot:0)])
        store.change { $0.tracks=[track] }
        let audio=root.appendingPathComponent("Audio/keep.wav"),stage=root.appendingPathComponent("Experimental Exports/keep.stage/file.bin"),meta=root.appendingPathComponent("Transfer Backups/keep.json")
        for url in [audio,stage,meta] { try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true);try Data("keep".utf8).write(to:url) }
        let recovery=root.appendingPathComponent("USB Recovery Backups/partial"),quarantine=root.appendingPathComponent(".USB Backup Cleanup")
        try fm.createDirectory(at:recovery,withIntermediateDirectories:true);try fm.createDirectory(at:quarantine,withIntermediateDirectories:true)
        try Data(repeating:1,count:2000).write(to:recovery.appendingPathComponent("old.bin"));try Data(repeating:2,count:4000).write(to:quarantine.appendingPathComponent("older.bin"))
        let size=try await store.usbBackupStorageBytes();precondition(size==6000)
        try JSONSerialization.data(withJSONObject:["approved":true]).write(to:root.appendingPathComponent("cleanup-usb-backups-request.json"))
        await store.reconnectKnownUSB()
        precondition(store.error==nil && store.library.tracks==[track])
        let after=try await store.usbBackupStorageBytes();precondition(after==0)
        for url in [audio,stage,meta] { let data=try Data(contentsOf:url);precondition(data==Data("keep".utf8)) }
        let receipt=try JSONSerialization.jsonObject(with:Data(contentsOf:root.appendingPathComponent("usb-backup-cleanup-result.json"))) as! [String:Any]
        precondition(receipt["removed"] as? Bool==true && receipt["bytes"] as? Int==6000)
        let repeated=try USBBackupStorage.clear(under:root);precondition(repeated==0)
        try fm.createDirectory(at:recovery,withIntermediateDirectories:true)
        try fm.createSymbolicLink(at:recovery.appendingPathComponent("outside-link"),withDestinationURL:audio)
        do { _=try USBBackupStorage.clear(under:root);fatalError("Unsafe backup tree accepted") } catch {}
        precondition(fm.fileExists(atPath:audio.path))
        print("PASS: measured full/partial USB copies reclaimed, interrupted quarantine resumes, one-shot cleanup receipt, library/audio/stages/metadata preserved, idempotence and symlink protection")
    }
}
