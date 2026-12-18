import Foundation

@main struct USBRecoveryMigrationTests {
    static func main() async throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("usb-recovery-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true);defer { try? fm.removeItem(at:root) }
        let usb=root.appendingPathComponent("USB"),phone=root.appendingPathComponent("Phone")
        try fm.createDirectory(at:usb.appendingPathComponent("PIONEER"),withIntermediateDirectories:true)
        let one=Data(repeating:17,count:20000),two=Data(repeating:29,count:40000)
        try one.write(to:usb.appendingPathComponent("PIONEER/old.db"));try two.write(to:usb.appendingPathComponent("audio.wav"))
        let archive=try ExperimentalUSBWriter.archiveUSBContents(usb,testOnly:false)
        let worker=Task.detached {
            try ExperimentalUSBWriter.moveRecoveryToPhone(from:usb,to:phone,identity:"USB-ID",progress:{ i,_,_ in if i==1 { withUnsafeCurrentTask { $0?.cancel() } } })
        }
        do { try await worker.value;fatalError("Expected cancellation") } catch is CancellationError {}
        precondition(fm.fileExists(atPath:archive.appendingPathComponent("PIONEER/old.db").path),"Cancellation cannot delete originals before backup verifies")
        let backupPath=phone.appendingPathComponent(ExperimentalUSBWriter.sha(Data("USB-ID".utf8))).appendingPathComponent(archive.lastPathComponent)
        let firstSaved=backupPath.appendingPathComponent("Files/PIONEER/old.db")
        try Data("damaged".utf8).write(to:firstSaved)
        do { try ExperimentalUSBWriter.moveRecoveryToPhone(from:usb,to:phone,identity:"USB-ID");fatalError("Corrupt backup accepted") } catch {}
        precondition(fm.fileExists(atPath:archive.path),"Corrupt backup must not delete USB originals")
        try one.write(to:firstSaved)
        try ExperimentalUSBWriter.moveRecoveryToPhone(from:usb,to:phone,identity:"USB-ID|new-provider-path")
        precondition(!fm.fileExists(atPath:archive.path),"Verified phone recovery must reclaim USB capacity")
        let backup=phone.appendingPathComponent(ExperimentalUSBWriter.sha(Data("USB-ID".utf8))).appendingPathComponent(archive.lastPathComponent)
        let record=try JSONDecoder().decode(ExperimentalUSBWriter.USBRecoveryRecord.self,from:Data(contentsOf:backup.appendingPathComponent("RECOVERY.json")))
        precondition(record.verified)
        // Simulate interruption during deletion after the full phone backup verified.
        try fm.createDirectory(at:archive.appendingPathComponent("PIONEER"),withIntermediateDirectories:true)
        try one.write(to:archive.appendingPathComponent("PIONEER/old.db"))
        try ExperimentalUSBWriter.moveRecoveryToPhone(from:usb,to:phone,identity:"USB-ID")
        precondition(!fm.fileExists(atPath:archive.path))
        try ExperimentalUSBWriter.restorePhoneRecovery(backup,to:usb,identity:"USB-ID")
        let restoredOne=try Data(contentsOf:usb.appendingPathComponent("PIONEER/old.db")),restoredTwo=try Data(contentsOf:usb.appendingPathComponent("audio.wav"))
        precondition(restoredOne==one && restoredTwo==two)
        do { try ExperimentalUSBWriter.restorePhoneRecovery(backup,to:usb,identity:"different");fatalError("Wrong drive accepted") } catch {}
        do { try ExperimentalUSBWriter.restorePhoneRecovery(backup,to:usb,identity:"USB-ID");fatalError("Existing data overwritten") } catch {}
        print("PASS: interruption keeps originals, backup migration resumes and frees USB space, checksum-verified rollback, wrong-drive/existing-content protection")
    }
}
