import Foundation
import SQLite3

@main struct USBPlayerActivityTests {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let phone = root.appendingPathComponent("Phone"), usb = root.appendingPathComponent("USB")
        let audio = phone.appendingPathComponent("Audio/test.flac")
        try fm.createDirectory(at: audio.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: usb, withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[1]), to: audio)
        let id = "player-test|" + usb.path
        let store = LibraryStore(root: phone, usbRootInspector: { .init(url: $0, name: "Test", identity: id, readOnly: false) })
        let track = Track(title: "Set opener", duration: 16, rating: 2, localFile: "test.flac", transferHash: try LibraryTransfer.hash(audio))
        store.change { $0.tracks = [track] }
        await store.openUSB(usb, automaticOutbound: false)
        try store.pairUSB(expectedIdentity: id)
        var profile = USBSyncProfile()
        profile.entireLibrary = true
        store.saveSyncProfile(profile)
        await store.syncPairedUSB()
        precondition(store.error == nil, store.error ?? "")
        let db = usb.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db")
        let pdb = usb.appendingPathComponent(LegacyDeviceLibrary.path)
        func edit(_ sql: String, legacy: Bool = false) throws {
            let plain = root.appendingPathComponent("test.sqlite")
            try OneLibrary.decode(Data(contentsOf: db)).write(to: plain)
            var handle: OpaquePointer?
            precondition(sqlite3_open(plain.path, &handle) == SQLITE_OK)
            precondition(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
            sqlite3_close(handle)
            if legacy {
                try LegacyDeviceLibrary.build(catalog: plain, library: store.library, assetsRoot: usb).write(to: pdb)
            } else {
                try OneLibrary.encode(Data(contentsOf: plain)).write(to: db)
            }
        }
        try edit("INSERT INTO history VALUES(1,1,'Friday',0,0); INSERT INTO history_content VALUES(1,1,1),(1,1,2);")
        try edit("UPDATE content SET rating=5", legacy: true)
        await store.openUSB(usb, automaticOutbound: false)
        precondition(store.playerHistory.count == 1 && store.playerHistory[0].plays.count == 2)
        precondition(store.usbSyncOffer?.ratingOnly.count == 1, store.error ?? "Missing rating update")
        await store.syncPairedUSB()
        precondition(store.library.tracks[0].rating == 5 && store.error == nil, store.error ?? "Missing legacy rating")
        let published = try OneLibrary.read(Data(contentsOf: db))
        precondition(published.tracks[0].rating == 5)
        try edit("UPDATE content SET rating=0; INSERT OR REPLACE INTO history VALUES(2,1,'Friday',0,0); INSERT INTO history_content VALUES(2,1,1),(2,1,2),(2,1,3);")
        store.change { $0.tracks[0].rating = 4 }
        await store.openUSB(usb, automaticOutbound: false)
        precondition(store.ratingConflicts.count == 1 && store.library.tracks[0].rating == 4)
        precondition(store.playerHistory.count == 1 && store.playerHistory[0].plays.count == 3)
        await store.chooseRating(0, conflict: store.ratingConflicts[0])
        await store.syncPairedUSB()
        precondition(store.error == nil && store.library.tracks[0].rating == 0, store.error ?? "Cleared rating not imported")
        let result = try DeviceLibrary.read(Data(contentsOf: pdb))
        precondition(result.tracks[0].rating == 0)
        store.disconnectUSB()
        await store.openUSB(usb, automaticOutbound: false)
        precondition(store.playerHistory.count == 1 && store.playerHistory[0].plays.count == 3)

        // Minimal DeviceSQL history with repeated track IDs and nonsequential ordinals.
        typealias PDB = LegacyDeviceLibrary
        var tables = (0..<20).map { PDB.Table(type: $0) }
        tables[0].shift = true
        tables[0].index = true
        var fixed = Data(count: 0x5c)
        PDB.put(0x24, 0, 2, &fixed)
        PDB.put(7, 72, 4, &fixed)
        var strings = [String](repeating: "", count: 21)
        strings[17] = "Opener"
        strings[20] = "/Contents/set.flac"
        tables[0].rows = [try PDB.row(fixed, strings, wide: true)]
        tables[11].rows = [PDB.word(3) + (try PDB.string("Friday"))]
        tables[12].rows = [PDB.word(7) + PDB.word(3) + PDB.word(20), PDB.word(7) + PDB.word(3) + PDB.word(10)]
        let history = try DeviceLibrary.read(PDB.database(tables)).playerSessions
        precondition(history?.first?.plays.map(\.path) == ["Contents/set.flac", "Contents/set.flac"])

        var entry = ExperimentalUSBWriter.Entry(path: "Contents/large.wav", bytes: Int(UInt32.max), sha256: "")
        try USBPreflight.checkFiles([entry], format: "msdos")
        entry.bytes += 1
        do { try USBPreflight.checkFiles([entry], format: "FAT32"); fatalError("Accepted oversized file") } catch {}
        try USBPreflight.checkFiles([entry], format: "exfat")
        print("PASS: legacy rating, clear stars, concurrent edits, cross-catalog publication, repeated and extended history, FAT boundary")
    }
}
