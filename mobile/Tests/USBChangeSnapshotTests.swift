import Foundation

@main struct USBChangeSnapshotTests {
    static func main() throws {
        let fm=FileManager.default,base=fm.temporaryDirectory.appendingPathComponent("usb-diff-"+UUID().uuidString),root=base.appendingPathComponent("USB")
        try fm.createDirectory(at:root.appendingPathComponent("Contents"),withIntermediateDirectories:true)
        try fm.createDirectory(at:root.appendingPathComponent("PIONEER"),withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:base) }
        let audio=root.appendingPathComponent("Contents/music.mp3"),cue=root.appendingPathComponent("PIONEER/ANLZ0000.DAT"),catalog=root.appendingPathComponent("PIONEER/exportLibrary.db")
        let original=Data(repeating:0x22,count:128)
        for file in [audio,cue,catalog] {
            try original.write(to:file)
            try fm.setAttributes([.modificationDate:Date(timeIntervalSince1970:1_700_000_000)],ofItemAtPath:file.path)
        }
        let initial=try USBChangeSnapshot.capture(under:root)
        let again=try USBChangeSnapshot.capture(under:root);precondition(initial==again)
        precondition(initial.files["Contents/music.mp3"]?.digest==nil,"Quick comparison must not read audio payloads")
        precondition(initial.files["PIONEER/ANLZ0000.DAT"]?.digest != nil)
        let originalDate=initial.files["PIONEER/ANLZ0000.DAT"]!.modified
        var changed=original;changed[64] ^= 0xff
        try changed.write(to:cue);try fm.setAttributes([.modificationDate:originalDate],ofItemAtPath:cue.path)
        let relative = try USBChangeSnapshot.relativePath(URL(fileURLWithPath: "/private/var/provider/Contents/music.mp3"), depth: 2)
        precondition(relative == "Contents/music.mp3")
        var legacy = initial; legacy.version = 1
        legacy.files = Dictionary(uniqueKeysWithValues: initial.files.map { ("providerAlias/" + $0.key, $0.value) })
        precondition(initial.matches(legacy))
        legacy.files["providerAlias/Contents/music.mp3"]?.bytes += 1
        precondition(!initial.matches(legacy))
        let changedCue=try USBChangeSnapshot.capture(under:root)
        precondition(changedCue != initial && changedCue.files["PIONEER/ANLZ0000.DAT"]?.bytes==128,"Timestamp-preserved cue changes must be content-detected")
        try original.write(to:cue);try fm.setAttributes([.modificationDate:originalDate],ofItemAtPath:cue.path)
        let restored=try USBChangeSnapshot.capture(under:root);precondition(restored==initial)
        let oldAudioDate=initial.files["Contents/music.mp3"]!.modified
        try changed.write(to:audio);try fm.setAttributes([.modificationDate:oldAudioDate.addingTimeInterval(60)],ofItemAtPath:audio.path)
        let changedAudio=try USBChangeSnapshot.capture(under:root);precondition(changedAudio != initial)
        try original.write(to:audio);try fm.setAttributes([.modificationDate:oldAudioDate],ofItemAtPath:audio.path)
        let added=root.appendingPathComponent("Contents/new.mp3");try original.write(to:added)
        let withNew=try USBChangeSnapshot.capture(under:root);precondition(withNew != initial)
        try fm.removeItem(at:added)
        let alias=base.appendingPathComponent("RemountedAlias");try fm.createSymbolicLink(at:alias,withDestinationURL:root)
        let viaAlias=try USBChangeSnapshot.capture(under:alias);precondition(viaAlias==initial,"Comparison must not depend on mount path")
        try Data().write(to:root.appendingPathComponent("PIONEER/exportLibrary.db-shm"))
        let shmOnly=try USBChangeSnapshot.capture(under:root);precondition(shmOnly==initial)
        try Data().write(to:root.appendingPathComponent(".recordbox-export-transaction.json"))
        do { _=try USBChangeSnapshot.capture(under:root);fatalError("Interrupted writes must not become clean receipts") } catch {}
        print("PASS: stable read-only USB snapshots; no audio hashing; cue content changes despite preserved timestamps; audio/new-file diffs; remount alias; ephemeral SHM ignored; interrupted write rejected")
    }
}
