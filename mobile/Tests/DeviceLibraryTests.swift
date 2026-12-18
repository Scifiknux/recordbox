import Foundation

@main struct DeviceLibraryTests {
    static func main() throws {
        let transferRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: transferRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: transferRoot) }
        let sourceAudio = transferRoot.appendingPathComponent("original.wav")
        try Data("abc".utf8).write(to: sourceAudio)
        let usb = transferRoot.appendingPathComponent("USB")
        let pioneer = usb.appendingPathComponent("PIONEER")
        try FileManager.default.createDirectory(at: pioneer, withIntermediateDirectories: true)
        let database = pioneer.appendingPathComponent("export.pdb")
        try Data("production sentinel".utf8).write(to: database)
        let copied = try LibraryTransfer.copy(sourceAudio, into: usb.appendingPathComponent("Recordbox Prep/Audio"))
        precondition(copied.hash == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let copiedData = try Data(contentsOf: copied.url), untouchedSource = try Data(contentsOf: sourceAudio), untouchedDB = try Data(contentsOf: database)
        precondition(copiedData == untouchedSource && untouchedDB == Data("production sentinel".utf8))
        let staged = try FileManager.default.contentsOfDirectory(atPath: copied.url.deletingLastPathComponent().path)
        precondition(!staged.contains(where: { $0.hasSuffix(".partial") }))
        var sourceLibrary = Library()
        let original = Track(title: "Transfer", notes: "source", localFile: "original.wav")
        sourceLibrary.tracks = [original]
        sourceLibrary.playlists = [Playlist(name: "Source set", trackIDs: [original.id, original.id])]
        var targetLibrary = Library()
        let targetID = LibraryTransfer.mergeTrack(original, hash: copied.hash, localFile: nil, usbPath: "Recordbox Prep/Audio/" + copied.url.lastPathComponent, into: &targetLibrary)
        LibraryTransfer.mergePlaylists(sourceLibrary, mapping: [original.id: targetID], into: &targetLibrary)
        targetLibrary.tracks[0].notes = "target edit"
        let retryID = LibraryTransfer.mergeTrack(original, hash: copied.hash, localFile: nil, usbPath: "unused.wav", into: &targetLibrary)
        LibraryTransfer.mergePlaylists(sourceLibrary, mapping: [original.id: retryID], into: &targetLibrary)
        precondition(targetID == retryID && targetLibrary.tracks.count == 1 && targetLibrary.tracks[0].notes == "target edit")
        precondition(targetLibrary.playlists.count == 1 && targetLibrary.playlists[0].trackIDs == [targetID, targetID])
        let escaped = transferRoot.appendingPathComponent("linked-audio")
        try FileManager.default.createSymbolicLink(at: escaped, withDestinationURL: pioneer)
        do { _ = try LibraryTransfer.copy(sourceAudio, into: escaped); fatalError("Followed write symlink") } catch {}
        print("PASS: USB prep copy, independent known SHA-256, preserved production/source files, staging cleanup, retry deduplication and playlist membership")
        func big(_ value: Int, _ count: Int = 4) -> Data { Data((0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }
        var beatSection = Data("PQTZ".utf8) + big(24) + big(56) + big(0) + big(0x80000) + big(4)
        for i in 0..<4 { beatSection += big(i + 1, 2) + big(12000, 2) + big(i * 500) }
        var gridFile = Data("PMAI".utf8) + big(28) + big(84) + Data(repeating: 0, count: 16) + beatSection
        let importedGrid = try DeviceAnalysis.grid(gridFile)
        precondition(importedGrid?.bpm == 120 && importedGrid?.time(for: 2) == 1)
        gridFile[gridFile.count - 1] = 0
        gridFile[gridFile.count - 2] = 0
        do { _ = try DeviceAnalysis.grid(gridFile); fatalError("Accepted reversed grid") } catch {}
        let pageSize = 4096
        // Synthetic DeviceSQL fixture, deliberately includes padding, an index
        // page, sparse/deleted records, Unicode, duplicate entries, and multiple groups.
        func put(_ value: Int, _ at: Int, _ n: Int = 4, _ buffer: inout Data) {
            for i in 0..<n { buffer[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
        }
        func short(_ value: String) -> Data {
            let bytes = Data(value.utf8)
            return Data([UInt8((bytes.count + 1) * 2 + 1)]) + bytes
        }
        func wide(_ value: String) -> Data {
            let bytes = value.data(using: .utf16LittleEndian)!
            var data = Data([0x90, 0, 0, 0])
            put(bytes.count + 4, 1, 2, &data)
            data.append(bytes)
            return data
        }
        func track(_ id: Int, _ title: String, _ path: String) -> Data {
            var data = Data(repeating: 0, count: 136)
            put(0x24, 0, 2, &data)
            put(id, 0x48, 4, &data)
            put(12550, 0x38, 4, &data)
            put(1, 0x44, 4, &data)
            put(2, 0x40, 4, &data)
            put(3, 0x3c, 4, &data)
            put(4, 0x20, 4, &data)
            put(360, 0x54, 2, &data)
            put(4, 0x59, 1, &data)
            for i in 0..<21 {
                put(data.count, 0x5e + 2*i, 2, &data)
                switch i {
                case 16: data.append(short("Opening tune"))
                case 17: data.append(wide(title))
                case 19: data.append(short("track.mp3"))
                case 20: data.append(short(path))
                default: data.append(short(""))
                }
            }
            return data
        }
        func named(_ id: Int, _ header: Int, _ name: String) -> Data {
            var data = Data(repeating: 0, count: header)
            put(id, 0, 4, &data); data.append(short(name)); return data
        }
        var artist = Data(repeating: 0, count: 10)
        put(0x60, 0, 2, &artist); put(1, 4, 4, &artist)
        put(10, 9, 1, &artist); artist.append(wide("Björk"))
        var album = Data(repeating: 0, count: 24)
        put(0x84, 0, 2, &album); put(2, 12, 4, &album)
        put(24, 22, 2, &album); album.append(short("Album"))
        func node(_ id: Int, _ parent: Int, _ order: Int, _ folder: Bool, _ name: String) -> Data {
            var data = Data(repeating: 0, count: 20)
            put(parent, 0, 4, &data); put(order, 8, 4, &data)
            put(id, 12, 4, &data); put(folder ? 1 : 0, 16, 4, &data)
            data.append(short(name)); return data
        }
        func entry(_ index: Int, _ track: Int) -> Data {
            var data = Data(repeating: 0, count: 12)
            put(index, 0, 4, &data); put(track, 4, 4, &data); put(20, 8, 4, &data)
            return data
        }
        let tables: [(Int, [Data?])] = [
            (0, [track(10, "Étoile", "/Contents/Björk/track.mp3"), nil, track(11, "Second", "/Contents/Second.mp3")]),
            (1, [named(3, 4, "House")]),
            (2, [artist]), (3, [album]), (5, [named(4, 8, "8A")]),
            (7, [node(10, 0, 0, true, "Gig"), node(20, 10, 1, false, "Opening")]),
            (8, [entry(2, 10), nil, entry(1, 11)] + Array(repeating: nil, count: 13) + [entry(3, 10)])
        ]
        var fixture = Data(repeating: 0, count: pageSize * (1 + tables.count * 2))
        put(pageSize, 4, 4, &fixture); put(tables.count, 8, 4, &fixture)
        for (t, table) in tables.enumerated() {
            let index = t * 2 + 1, page = index + 1
            let ptr = 28 + t * 16
            put(table.0, ptr, 4, &fixture); put(index, ptr + 8, 4, &fixture); put(page, ptr + 12, 4, &fixture)
            let b = index * pageSize
            put(index, b + 4, 4, &fixture); put(table.0, b + 8, 4, &fixture)
            put(page, b + 12, 4, &fixture); put(0x64, b + 27, 1, &fixture)
            let base = page * pageSize
            put(page, base + 4, 4, &fixture); put(table.0, base + 8, 4, &fixture)
            let count = table.1.count, live = table.1.compactMap { $0 }.count
            put(count | (live << 13), base + 24, 3, &fixture); put(0x34, base + 27, 1, &fixture)
            var heap = 40
            for (i, row) in table.1.enumerated() {
                guard let row else { continue }
                let tail = base + pageSize - (i / 16) * 36
                let flag = tail - 4 + ((i % 16) / 8)
                fixture[flag] |= UInt8(1 << (i % 8))
                put(heap - 40, tail - 6 - 2 * (i % 16), 2, &fixture)
                fixture.replaceSubrange((base + heap)..<(base + heap + row.count), with: row)
                heap += row.count
            }
        }
        let parsed = try DeviceLibrary.read(fixture)
        precondition(parsed.tracks.count == 2)
        let first = parsed.tracks[0]
        precondition(first.title == "Étoile" && first.artist == "Björk" && first.album == "Album")
        precondition(first.genre == "House" && first.key == "8A" && first.bpm == 125.5 && first.rating == 4)
        precondition(first.usbRelativePath == "/Contents/Björk/track.mp3")
        precondition(parsed.playlists[0].name == "Gig / Opening")
        precondition(parsed.tracks(in: parsed.playlists[0]).map(\.title) == ["Second", "Étoile", "Étoile"])
        let roundtrip = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(parsed))
        precondition(roundtrip == parsed)
        let root = URL(fileURLWithPath: "/tmp/recordbox-test-drive", isDirectory: true)
        let resolved = try DeviceLibrary.resolve(first.usbRelativePath!, under: root)
        precondition(resolved.lastPathComponent == "track.mp3")
        for path in ["../escape.mp3", "/Contents/../escape.mp3", "file:///secret", "x\\..\\escape", ""] {
            do { _ = try DeviceLibrary.resolve(path, under: root); fatalError("accepted unsafe path") }
            catch DeviceLibrary.Failure.unsafePath {}
        }
        var cycle = fixture
        put(1, pageSize + 12, 4, &cycle)
        let corrupt = [Data(fixture.prefix(100)), cycle]
        for item in corrupt {
            do { _ = try DeviceLibrary.read(item); fatalError("accepted corrupted database") }
            catch DeviceLibrary.Failure.invalid {}
        }
        var cues = first
        cues.cues = [CuePoint(seconds: 12.3, hotSlot: 0), CuePoint(seconds: 60)]
        let restored = try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(cues))
        precondition(restored == cues)
        try verifyAnalysis()
        print("PASS: DeviceSQL pages, deleted rows, multi-group index, Unicode, metadata, nested playlist, duplicate order, path safety, corruption rejection, cue persistence, legacy and extended analysis cues")
        if CommandLine.arguments.count > 1 {
            let real = try DeviceLibrary.read(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
            print("Real export parsed: \(real.tracks.count) tracks, \(real.playlists.count) playlists")
        }
        if CommandLine.arguments.count > 2 {
            let real = try DeviceAnalysis.read(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
            print("Real analysis parsed: \(real.memory?.count ?? 0) memory cues, \(real.hot?.count ?? 0) hot cues")
        }
    }
    static func verifyAnalysis() throws {
        func set(_ value: Int, _ pos: Int, _ n: Int = 4, _ b: inout Data) {
            for i in 0..<n { b[pos + i] = UInt8(truncatingIfNeeded: value >> (8 * (n - i - 1))) }
        }
        func tag(_ code: String, _ length: Int, _ header: Int) -> Data {
            var data = Data(repeating: 0, count: length)
            data.replaceSubrange(0..<4, with: Data(code.utf8))
            set(header, 4, 4, &data); set(length, 8, 4, &data)
            return data
        }
        var legacy = tag("PCOB", 24, 24)
        set(1, 12, 4, &legacy); set(1, 18, 2, &legacy)
        var old = tag("PCPT", 56, 28)
        set(1, 12, 4, &old); set(1, 28, 1, &old)
        set(12345, 32, 4, &old)
        legacy.append(old); set(legacy.count, 8, 4, &legacy)

        var ext = tag("PCO2", 20, 20)
        set(1, 12, 4, &ext); set(1, 16, 2, &ext)
        var modern = tag("PCP2", 52, 16)
        set(8, 12, 4, &modern); set(2, 16, 1, &modern)
        set(20000, 20, 4, &modern); set(24000, 24, 4, &modern)
        let comment = "Go!\0".data(using: .utf16BigEndian)!
        set(comment.count, 40, 4, &modern); modern.replaceSubrange(44..<52, with: comment)
        ext.append(modern); set(ext.count, 8, 4, &ext)

        var main = tag("PMAI", 28, 28)
        main.append(legacy); set(main.count, 8, 4, &main)
        let oldOnly = try DeviceAnalysis.read(main)
        precondition(oldOnly.hot?.first?.seconds == 12.345)
        precondition(oldOnly.hot?.first?.hotSlot == 0)
        main.append(ext); set(main.count, 8, 4, &main)
        let both = try DeviceAnalysis.read(main)
        precondition(both.hot?.count == 1 && both.hot?.first?.hotSlot == 7)
        precondition(both.hot?.first?.seconds == 20 && both.hot?.first?.loopEnd == 24)
        precondition(both.hot?.first?.name == "Go!")
        do { _ = try DeviceAnalysis.read(Data(main.dropLast())); fatalError("accepted truncated analysis") }
        catch DeviceLibrary.Failure.invalid {}
    }
}
