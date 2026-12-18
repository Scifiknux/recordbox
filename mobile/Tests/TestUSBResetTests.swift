import Foundation

@main struct TestUSBResetTests {
    static func main() async throws {
        let fm=FileManager.default,base=fm.temporaryDirectory.appendingPathComponent("rb-usb-reset-"+UUID().uuidString)
        try fm.createDirectory(at:base,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:base) }
        func fixture(_ group: String,name: String="5859028099",marked: Bool=true) throws -> URL {
            let root=base.appendingPathComponent(group).appendingPathComponent(name)
            try fm.createDirectory(at:root.appendingPathComponent("Contents"),withIntermediateDirectories:true)
            try fm.createDirectory(at:root.appendingPathComponent("PIONEER/rekordbox"),withIntermediateDirectories:true)
            try Data("original audio".utf8).write(to:root.appendingPathComponent("Contents/track.wav"))
            try Data("original catalog".utf8).write(to:root.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db"))
            try fm.createDirectory(at:root.appendingPathComponent("ALPHATHETA REC"),withIntermediateDirectories:true)
            try Data("retain recording".utf8).write(to:root.appendingPathComponent("ALPHATHETA REC/test.wav"))
            try fm.createDirectory(at:root.appendingPathComponent(".system-folder"),withIntermediateDirectories:true)
            if marked {
                let object:[String:Any] = ["state":"hardware-crash-diagnostic-unverified","files":[["path":"Contents/track.wav","bytes":14,"sha256":"fixture"]]]
                try JSONSerialization.data(withJSONObject:object).write(to:root.appendingPathComponent("Recordbox-Experimental-Export.json"))
            }
            return root
        }
        let root=try fixture("complete"),before=try Data(contentsOf:root.appendingPathComponent("Contents/track.wav"))
        let archive=try ExperimentalUSBWriter.prepareDisposableTestUSB(root)
        precondition(tryVisible(root).isEmpty)
        let after=try Data(contentsOf:archive.appendingPathComponent("Contents/track.wav"));precondition(before==after)
        precondition(fm.fileExists(atPath:archive.appendingPathComponent("ALPHATHETA REC/test.wav").path))
        precondition(fm.fileExists(atPath:archive.appendingPathComponent("RESET.json").path))
        precondition(fm.fileExists(atPath:root.appendingPathComponent(".system-folder").path))
        let track=Track(title:"Reset publication fixture",bpm:120,cues:[])
        let stage=base.appendingPathComponent("new-stage")
        let manifest=try await ExperimentalUSBWriter.stage([.init(track:track,audio:URL(fileURLWithPath:"mobile/Tests/Fixtures/writer-16bit.flac"))],library:Library(tracks:[track]),at:stage)
        try ExperimentalUSBWriter.publish(stage:stage,to:root)
        try ExperimentalUSBWriter.validate(manifest,under:root)
        precondition(fm.fileExists(atPath:archive.appendingPathComponent("Contents/track.wav").path),"Writing a new export must retain recovery audio")
        let production=try fixture("protected",name:"NEVERMORE")
        do { _=try ExperimentalUSBWriter.prepareDisposableTestUSB(production);fatalError("Reset other drive") } catch {}
        precondition(fm.fileExists(atPath:production.appendingPathComponent("Contents/track.wav").path))
        let unmarked=try fixture("unmarked",marked:false)
        do { _=try ExperimentalUSBWriter.prepareDisposableTestUSB(unmarked);fatalError("Reset unmarked destination") } catch {}
        let legacy=try fixture("legacy")
        try Data("production PDB".utf8).write(to:legacy.appendingPathComponent("PIONEER/rekordbox/export.pdb"))
        do { _=try ExperimentalUSBWriter.prepareDisposableTestUSB(legacy);fatalError("Reset legacy library") } catch {}
        // The general confirmed-replacement engine preserves arbitrary DJ files and legacy catalogs.
        try Data("old transaction".utf8).write(to:legacy.appendingPathComponent(".recordbox-export-transaction.json"))
        try fm.createDirectory(at:legacy.appendingPathComponent(".Recordbox-Export-old"),withIntermediateDirectories:false)
        let genericArchive=try ExperimentalUSBWriter.archiveUSBContents(legacy,testOnly:false)
        precondition(tryVisible(legacy).isEmpty)
        precondition(fm.fileExists(atPath:genericArchive.appendingPathComponent("PIONEER/rekordbox/export.pdb").path))
        precondition(fm.fileExists(atPath:genericArchive.appendingPathComponent(".recordbox-export-transaction.json").path))
        precondition(fm.fileExists(atPath:genericArchive.appendingPathComponent(".Recordbox-Export-old").path))
        let plain=try fixture("generic-unmarked",name:"DJ USB",marked:false)
        let unmarkedArchive=try ExperimentalUSBWriter.archiveUSBContents(plain,testOnly:false)
        precondition(tryVisible(plain).isEmpty && fm.fileExists(atPath:unmarkedArchive.appendingPathComponent("Contents/track.wav").path))
        let interrupted=try fixture("interrupted")
        let entries=tryVisible(interrupted).map(\.lastPathComponent).sorted()
        let marker=interrupted.appendingPathComponent("Recordbox-Experimental-Export.json")
        let plan=ExperimentalUSBWriter.TestUSBReset(id:UUID().uuidString,entries:entries,manifestSHA256:ExperimentalUSBWriter.sha(try Data(contentsOf:marker)))
        let partial=interrupted.appendingPathComponent(plan.archiveName)
        try fm.createDirectory(at:partial,withIntermediateDirectories:false)
        try JSONEncoder().encode(plan).write(to:interrupted.appendingPathComponent(".recordbox-test-reset.json"))
        try fm.moveItem(at:interrupted.appendingPathComponent("Contents"),to:partial.appendingPathComponent("Contents"))
        let recovered=try ExperimentalUSBWriter.prepareDisposableTestUSB(interrupted)
        precondition(recovered.standardizedFileURL.path==partial.standardizedFileURL.path && tryVisible(interrupted).isEmpty)
        let conflict=try fixture("conflict")
        let conflictPlan=ExperimentalUSBWriter.TestUSBReset(id:UUID().uuidString,entries:tryVisible(conflict).map(\.lastPathComponent),manifestSHA256:ExperimentalUSBWriter.sha(try Data(contentsOf:conflict.appendingPathComponent("Recordbox-Experimental-Export.json"))))
        let conflictArchive=conflict.appendingPathComponent(conflictPlan.archiveName)
        try fm.createDirectory(at:conflictArchive,withIntermediateDirectories:false)
        try fm.copyItem(at:conflict.appendingPathComponent("Contents"),to:conflictArchive.appendingPathComponent("Contents"))
        try JSONEncoder().encode(conflictPlan).write(to:conflict.appendingPathComponent(".recordbox-test-reset.json"))
        do { _=try ExperimentalUSBWriter.prepareDisposableTestUSB(conflict);fatalError("Accepted conflicting recovery files") } catch {}
        precondition(fm.fileExists(atPath:conflict.appendingPathComponent("Contents/track.wav").path))
        print("PASS: named marked disposable reset; new export published and verified; original audio/catalog/recordings retained; hidden system folders kept; interrupted moves resumed; other drives, unmarked/legacy libraries and recovery conflicts protected")
    }
    static func tryVisible(_ url: URL) -> [URL] {
        (try! FileManager.default.contentsOfDirectory(at:url,includingPropertiesForKeys:nil)).filter { !$0.lastPathComponent.hasPrefix(".") }
    }
}
