import Foundation
import CryptoKit
import CommonCrypto
import SQLite3
import Security

/// Shared USB My Settings format. Offsets/defaults follow the existing Rust
/// writer in app/src/export/settings.rs and rekordcrate's MIT setting schema.
struct DJPreferences:Codable,Equatable,Sendable {
    enum Failure:LocalizedError { case invalid
        var errorDescription:String? { "A DJ preferences file is damaged or unsupported. Existing settings were kept; load or save My Settings on a player and try again." }
    }
    struct Field:Identifiable,Sendable {
        var id:String;var name:String;var file:String;var offset:Int;var options:[Option]
    }
    struct Option:Identifiable,Sendable { var name:String;var value:Int;var id:Int { value } }
    var values:[String:Int]=[:]
    static let fields:[Field] = [
        .init(id:"key",name:"Key format",file:"DEVSETTING.DAT",offset:12,options:[.init(name:"Classic (Am, C)",value:1),.init(name:"Camelot (8A, 8B)",value:2)]),
        .init(id:"wave",name:"Waveform color",file:"DEVSETTING.DAT",offset:10,options:[.init(name:"Blue",value:1),.init(name:"RGB",value:3),.init(name:"3Band",value:4)]),
        .init(id:"overview",name:"Overview waveform",file:"DEVSETTING.DAT",offset:9,options:[.init(name:"Half",value:1),.init(name:"Full",value:2)]),
        .init(id:"position",name:"Waveform position",file:"DEVSETTING.DAT",offset:13,options:[.init(name:"Center",value:1),.init(name:"Left",value:2)]),
        .init(id:"brightness",name:"Screen brightness",file:"MYSETTING.DAT",offset:9,options:(1...5).map { .init(name:String($0),value:128+$0) }),
        .init(id:"jogBrightness",name:"Jog screen brightness",file:"MYSETTING2.DAT",offset:3,options:(1...5).map { .init(name:String($0),value:128+$0) }),
        .init(id:"hotColor",name:"Hot cue colors",file:"MYSETTING.DAT",offset:26,options:[.init(name:"Off",value:128),.init(name:"On",value:129)]),
        .init(id:"hotLoad",name:"Hot cue auto load",file:"MYSETTING.DAT",offset:25,options:[.init(name:"Off",value:128),.init(name:"On",value:129),.init(name:"Track setting",value:130)]),
        .init(id:"quantize",name:"Quantize",file:"MYSETTING.DAT",offset:10,options:[.init(name:"Off",value:128),.init(name:"On",value:129)]),
        .init(id:"autoCue",name:"Auto cue",file:"MYSETTING.DAT",offset:34,options:[.init(name:"Off",value:128),.init(name:"On",value:129)]),
        .init(id:"jog",name:"Jog mode",file:"MYSETTING.DAT",offset:33,options:[.init(name:"CDJ",value:128),.init(name:"Vinyl",value:129)]),
        .init(id:"masterTempo",name:"Master tempo",file:"MYSETTING.DAT",offset:35,options:[.init(name:"Off",value:128),.init(name:"On",value:129)]),
        .init(id:"range",name:"Tempo range",file:"MYSETTING.DAT",offset:36,options:[.init(name:"±6%",value:128),.init(name:"±10%",value:129),.init(name:"±16%",value:130),.init(name:"Wide",value:131)]),
        .init(id:"jump",name:"Beat jump size",file:"MYSETTING2.DAT",offset:12,options:["½ beat","1 beat","2 beats","4 beats","8 beats","16 beats","32 beats","64 beats"].enumerated().map { .init(name:$0.element,value:128+$0.offset) })
    ]
    static let defaults:[String:String] = [
        "MYSETTING.DAT":"78563412020000008183818881018281810101018280808180818000008100008181818081800000",
        "MYSETTING2.DAT":"81808383818080000000808185000000000000000000000000000000000000000000000000000000",
        "DEVSETTING.DAT":"7856341201000000010101010101010101000000000000000000000000000000"
    ]
    static func crc(_ bytes:Data)->UInt16 {
        var result:UInt16=0
        for byte in bytes { result ^= UInt16(byte)<<8;for _ in 0..<8 { result=result & 0x8000 != 0 ? (result &<< 1)^0x1021 : result &<< 1 } }
        return result
    }
    static func word(_ value:Int)->Data { Data((0..<4).map { UInt8(truncatingIfNeeded:value>>($0*8)) }) }
    static func number(_ data:Data,_ offset:Int)->Int { (0..<4).reduce(0) { $0 | Int(data[offset+$1])<<($1*8) } }
    static func defaultFile(_ file:String)throws->Data {
        guard let hex=defaults[file] else { throw Failure.invalid }
        var payload=Data();var position=hex.startIndex
        while position<hex.endIndex { let end=hex.index(position,offsetBy:2);guard let byte=UInt8(hex[position..<end],radix:16) else { throw Failure.invalid };payload.append(byte);position=end }
        var data=word(96)
        for text in [file=="DEVSETTING.DAT" ? "PIONEER DJ" : "PIONEER","rekordbox",file=="DEVSETTING.DAT" ? "7.2.19" : "0.001"] {
            var string=Data(text.utf8);string.append(Data(repeating:0,count:32-string.count));data.append(string)
        }
        data.append(word(payload.count));data.append(payload);data.append(word(Int(crc(payload))));return data
    }
    static func validated(_ data:Data,file:String)throws->Data {
        guard let hex=defaults[file],data.count==108+hex.count/2,number(data,0)==96,number(data,100)==hex.count/2,
              number(data,data.count-4)==Int(crc(data.subdata(in:104..<(data.count-4)))) else { throw Failure.invalid }
        return data
    }
    func merging(_ original:Data?,file:String)throws->Data {
        var data=try original.map { try Self.validated($0,file:file) } ?? Self.defaultFile(file)
        for field in Self.fields where field.file==file {
            guard let value=values[field.id],value != 0 else { continue }
            guard field.options.contains(where: { $0.value==value }) else { throw Failure.invalid }
            data[104+field.offset]=UInt8(value)
        }
        data.replaceSubrange((data.count-4)..<data.count,with:Self.word(Int(Self.crc(data.subdata(in:104..<(data.count-4))))))
        return try Self.validated(data,file:file)
    }
    func apply(under root:URL)throws->Set<String> {
        var updates=[(URL,Data,String)]()
        for name in Set(Self.fields.filter { (values[$0.id] ?? 0) != 0 }.map(\.file)) {
            let path="PIONEER/"+name,url=try DeviceLibrary.resolve(path,under:root)
            let exists=FileManager.default.fileExists(atPath:url.path)
            if exists {
                let info=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                guard info.isRegularFile==true,info.isSymbolicLink != true,(info.fileSize ?? Int.max)<=4096 else { throw Failure.invalid }
            }
            let old=exists ? try Data(contentsOf:url) : nil,new=try merging(old,file:name)
            if old != new { updates.append((url,new,path)) }
        }
        // Validate every existing file before changing any. Each file is atomically
        // replaced; an interrupted multi-file update is safely idempotent on retry.
        for (url,data,_) in updates {
            try Task.checkCancellation();try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try data.write(to:url,options:.atomic)
        }
        return Set(updates.map { $0.2 })
    }
}

/// Independent, read-only implementation of the legacy DeviceSQL export format.
/// Format reference: https://djl-analysis.deepsymmetry.org/rekordbox-export-analysis/exports.html
enum DeviceLibrary {
    enum Failure: LocalizedError {
        case invalid, unsupported, missingExport, oneLibraryOnly, unsafePath
        var errorDescription: String? {
            switch self {
            case .invalid: return "The USB database is damaged or uses an unsupported layout. Nothing was changed."
            case .unsupported: return "This export database format is not supported."
            case .missingExport: return "No PIONEER/rekordbox/export.pdb found. Select the USB drive’s top-level folder in Files."
            case .oneLibraryOnly: return "This drive contains OneLibrary (Device Library Plus) only. This version needs a legacy Device Library export."
            case .unsafePath: return "The track path points outside the selected drive."
            }
        }
    }

    /// Resolve only drive-relative paths, rejecting traversal, absolute URL schemes,
    /// and symlinks that lead outside the selected directory.
    static func resolve(_ path: String, under root: URL) throws -> URL {
        let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !components.isEmpty, !path.contains("\\"), !path.contains("\0"),
              components.allSatisfy({ $0 != "." && $0 != ".." && !$0.contains(":") }) else { throw Failure.unsafePath }
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let url = components.reduce(canonicalRoot) { $0.appendingPathComponent($1) }.resolvingSymlinksInPath().standardizedFileURL
        guard url.path.hasPrefix(canonicalRoot.path + "/") else { throw Failure.unsafePath }
        return url
    }

    private struct Bytes {
        let data: Data
        func integer(_ at: Int, _ count: Int) throws -> Int {
            guard at >= 0, count >= 0, count <= 4, at <= data.count - count else { throw Failure.invalid }
            return (0..<count).reduce(0) { $0 | (Int(data[at + $1]) << ($1 * 8)) }
        }
        func string(_ at: Int, limit: Int) throws -> String {
            guard at >= 0, at < limit, limit <= data.count else { throw Failure.invalid }
            let flag = try integer(at, 1)
            let header: Int, length: Int, encoding: String.Encoding
            if flag & 1 != 0 {
                header = 1; length = flag >> 1; encoding = .utf8
            } else {
                guard at + 4 <= limit else { throw Failure.invalid }
                header = 4; length = try integer(at + 1, 2)
                switch flag {
                case 0x40: encoding = .utf8
                case 0x90: encoding = .utf16LittleEndian
                default: throw Failure.unsupported
                }
            }
            guard length >= header, length <= limit - at else { throw Failure.invalid }
            guard let decoded = String(data: data.subdata(in: (at + header)..<(at + length)), encoding: encoding) else {
                throw Failure.invalid
            }
            return decoded
        }
    }

    private struct Row {
        let bytes: Bytes
        let start: Int
        let end: Int
        func n(_ offset: Int, _ count: Int = 4) throws -> Int {
            guard offset >= 0, start + offset <= end - count else { throw Failure.invalid }
            return try bytes.integer(start + offset, count)
        }
        func s(_ offset: Int) throws -> String {
            guard offset >= 0, start + offset < end else { throw Failure.invalid }
            return try bytes.string(start + offset, limit: end)
        }
        func trackString(_ index: Int) throws -> String {
            let offset = try n(0x5e + 2 * index, 2)
            guard offset >= 0x88 else { throw Failure.invalid }
            return try s(offset)
        }
    }

    static func read(_ data: Data) throws -> Library {
        let bytes = Bytes(data: data)
        let pageSize = try bytes.integer(4, 4)
        let tableCount = try bytes.integer(8, 4)
        guard try bytes.integer(0, 4) == 0,
              pageSize >= 512, pageSize <= 65536, pageSize.nonzeroBitCount == 1,
              data.count >= pageSize, data.count % pageSize == 0,
              tableCount > 0, tableCount <= (pageSize - 28) / 16 else { throw Failure.invalid }
        let pageCount = data.count / pageSize
        let supported: Set<Int> = [0, 1, 2, 3, 5, 7, 8, 11, 12]
        var tables: [Int: [Row]] = [:]
        for table in 0..<tableCount {
            let pointer = 28 + table * 16
            let type = try bytes.integer(pointer, 4)
            guard supported.contains(type) else { continue }
            guard tables[type] == nil else { throw Failure.invalid }
            var page = try bytes.integer(pointer + 8, 4)
            let last = try bytes.integer(pointer + 12, 4)
            var visited = Set<Int>()
            var rows = [Row]()
            while true {
                guard page > 0, page < pageCount, visited.insert(page).inserted else { throw Failure.invalid }
                let base = page * pageSize
                guard try bytes.integer(base + 4, 4) == page,
                      try bytes.integer(base + 8, 4) == type else { throw Failure.invalid }
                let flags = try bytes.integer(base + 27, 1)
                if flags & 0x40 == 0 {
                    let count = try bytes.integer(base + 24, 3) & 0x1fff
                    let groups = (count + 15) / 16
                    let footerSize = count * 2 + groups * 4
                    guard footerSize <= pageSize - 40 else { throw Failure.invalid }
                    let heapEnd = base + pageSize - footerSize
                    var offsets: [Int] = []
                    for index in 0..<count {
                        let tail = base + pageSize - (index / 16) * 36
                        let present = try bytes.integer(tail - 4, 2)
                        if present & (1 << (index % 16)) != 0 {
                            let row = base + 40 + (try bytes.integer(tail - 6 - 2 * (index % 16), 2))
                            guard row < heapEnd else { throw Failure.invalid }
                            offsets.append(row)
                        }
                    }
                    // A row's strings may live elsewhere within the page heap, so
                    // enforce the heap boundary rather than the next row offset.
                    for offset in offsets { rows.append(Row(bytes: bytes, start: offset, end: heapEnd)) }
                }
                if page == last { break }
                page = try bytes.integer(base + 12, 4)
            }
            tables[type] = rows
        }
        guard let trackRows = tables[0] else { throw Failure.unsupported }
        func names(_ type: Int, id: Int, name: (Row) throws -> Int) throws -> [Int: String] {
            var map: [Int: String] = [:]
            for row in tables[type] ?? [] {
                map[try row.n(id)] = try row.s(name(row))
            }
            return map
        }
        let genres = try names(1, id: 0) { _ in 4 }
        let artists = try names(2, id: 4) { row in try row.n(0, 2) & 4 == 0 ? row.n(9, 1) : row.n(10, 2) }
        let albums = try names(3, id: 12) { row in try row.n(0, 2) & 4 == 0 ? row.n(21, 1) : row.n(22, 2) }
        let keys = try names(5, id: 0) { _ in 8 }
        var tracks = [Track]()
        var ids: [Int: UUID] = [:]
        for row in trackRows {
            let id = try row.n(0x48)
            guard ids[id] == nil else { throw Failure.invalid }
            let filename = try row.trackString(19)
            let title = try row.trackString(17)
            let path = try row.trackString(20)
            let bpm = Double(try row.n(0x38)) / 100
            let track = Track(title: title.isEmpty ? filename : title,
                              artist: artists[try row.n(0x44)] ?? "",
                              album: albums[try row.n(0x40)] ?? "",
                              genre: genres[try row.n(0x3c)] ?? "",
                              bpm: bpm > 0 ? bpm : nil,
                              key: keys[try row.n(0x20)] ?? "",
                              duration: Double(try row.n(0x54, 2)),
                              rating: min(5, try row.n(0x59, 1)),
                              notes: try row.trackString(16),
                              sourceTrackID: String(id), usbRelativePath: path,
                              analysisRelativePath: try row.trackString(14), playCount:try row.n(0x4e,2))
            tracks.append(track)
            ids[id] = track.id
        }
        struct Node {
            let id: Int; let parent: Int; let order: Int; let folder: Bool; let name: String
        }
        var nodes: [Int: Node] = [:]
        for row in tables[7] ?? [] {
            let node = Node(id: try row.n(12), parent: try row.n(0), order: try row.n(8),
                            folder: try row.n(16) != 0, name: try row.s(20))
            guard node.id != 0, nodes[node.id] == nil else { throw Failure.invalid }
            nodes[node.id] = node
        }
        var entries: [Int: [(Int, UUID)]] = [:]
        for row in tables[8] ?? [] {
            if let trackID = ids[try row.n(4)] {
                entries[try row.n(8), default: []].append((try row.n(0), trackID))
            }
        }
        let playlists = try nodes.values.filter { !$0.folder }.sorted {
            ($0.order, $0.id) < ($1.order, $1.id)
        }.map { node -> Playlist in
            var path = [node.name], parent = node.parent
            var seen: Set<Int> = [node.id]
            while parent != 0 {
                guard seen.insert(parent).inserted, let folder = nodes[parent], folder.folder else { throw Failure.invalid }
                path.insert(folder.name, at: 0); parent = folder.parent
            }
            let order = (entries[node.id] ?? []).sorted { $0.0 < $1.0 }.map(\.1)
            return Playlist(name: path.joined(separator: " / "), trackIDs: order)
        }
        var library = Library(tracks: tracks, playlists: playlists)
        if let lists = tables[11], !lists.isEmpty {
            let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, PlayerSession.Play($0)) })
            var history = [Int:[(Int,PlayerSession.Play)]]()
            for row in tables[12] ?? [] {
                if let id = ids[try row.n(0)], let play = byID[id] {
                    history[try row.n(4), default: []].append((try row.n(8), play))
                }
            }
            library.playerSessions = try lists.map { row in
                let plays = (history[try row.n(0)] ?? []).sorted { $0.0 < $1.0 }.map(\.1)
                return PlayerSession(name: try row.s(4), plays: plays)
            }
        }
        return library
    }
}


/// Read only the cue-list tags from legacy and extended PMAI analysis files.
/// Unknown tags are skipped by their declared lengths; truncated tags fail closed.
enum DeviceAnalysis {
    struct CueLists {
        var memory: [CuePoint]?
        var hot: [CuePoint]?
    }
    static func read(_ data: Data) throws -> CueLists {
        func number(_ at: Int, _ count: Int = 4) throws -> Int {
            guard at >= 0, count <= 4, at <= data.count - count else { throw DeviceLibrary.Failure.invalid }
            return (0..<count).reduce(0) { ($0 << 8) | Int(data[at + $1]) }
        }
        func code(_ at: Int) -> String? {
            guard at >= 0, at <= data.count - 4 else { return nil }
            return String(data: data.subdata(in: at..<(at + 4)), encoding: .ascii)
        }
        guard code(0) == "PMAI" else { throw DeviceLibrary.Failure.invalid }
        let header = try number(4), size = try number(8)
        guard header >= 12, size >= header, size <= data.count else { throw DeviceLibrary.Failure.invalid }
        var normal = CueLists(), extended = CueLists(), at = header
        while at < size {
            guard at <= size - 12 else { throw DeviceLibrary.Failure.invalid }
            let tagHeader = try number(at + 4), tagSize = try number(at + 8)
            guard tagHeader >= 12, tagSize >= tagHeader, tagSize <= size - at else { throw DeviceLibrary.Failure.invalid }
            let tag = code(at)
            if tag == "PCOB" || tag == "PCO2" {
                let modern = tag == "PCO2", minimum = modern ? 20 : 24
                guard tagHeader >= minimum, tagSize >= minimum else { throw DeviceLibrary.Failure.invalid }
                let type = try number(at + 12)
                let count = try number(at + (modern ? 16 : 18), 2)
                var pos = at + tagHeader, cues = [CuePoint]()
                let end = at + tagSize
                for _ in 0..<count {
                    let minimumEntry = modern ? 28 : 40
                    guard pos <= end - minimumEntry, code(pos) == (modern ? "PCP2" : "PCPT") else {
                        throw DeviceLibrary.Failure.invalid
                    }
                    let length = try number(pos + 8)
                    guard length >= minimumEntry, length <= end - pos else { throw DeviceLibrary.Failure.invalid }
                    let hot = try number(pos + 12)
                    let cueType = try number(pos + (modern ? 16 : 28), 1)
                    let seconds = Double(try number(pos + (modern ? 20 : 32))) / 1000
                    let endTime = Double(try number(pos + (modern ? 24 : 36))) / 1000
                    var name = ""
                    if modern, length >= 44 {
                        let textLength = try number(pos + 40)
                        if textLength > 0, textLength % 2 == 0, textLength <= length - 44,
                           let decoded = String(data: data.subdata(in: (pos + 44)..<(pos + 44 + textLength)), encoding: .utf16BigEndian) {
                            name = decoded.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                        }
                    }
                    if (hot == 0 || (1...8).contains(hot)), cueType == 1 || cueType == 2 {
                        cues.append(CuePoint(seconds: seconds, hotSlot: hot == 0 ? nil : hot - 1,
                                             name: name, loopEnd: cueType == 2 && endTime > seconds ? endTime : nil))
                    }
                    pos += length
                }
                if type == 0 {
                    if modern { extended.memory = cues } else { normal.memory = cues }
                } else if type == 1 {
                    if modern { extended.hot = cues } else { normal.hot = cues }
                }
            }
            at += tagSize
        }
        return CueLists(memory: extended.memory ?? normal.memory, hot: extended.hot ?? normal.hot)
    }
}

/// Copies into caller-validated app-owned directories, never into PIONEER.
/// A partial file is never published as a finished audio file.
enum LibraryTransfer {
    struct Copied { var url: URL; var hash: String }
    static func copy(_ source: URL, into directory: URL) throws -> Copied {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let expected = directory.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(directory.lastPathComponent).standardizedFileURL
        guard expected.path == directory.resolvingSymlinksInPath().standardizedFileURL.path else { throw DeviceLibrary.Failure.unsafePath }
        let token = UUID().uuidString
        let ext = source.pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        let final = directory.appendingPathComponent(token + (ext.isEmpty ? "" : "." + String(ext.prefix(10))))
        let staging = directory.appendingPathComponent(".rb-transfer-" + token + ".partial")
        try Data().write(to: staging, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: staging) }
        let input = try FileHandle(forReadingFrom: source), output = try FileHandle(forWritingTo: staging)
        defer { try? input.close(); try? output.close() }
        let before = try FileManager.default.attributesOfItem(atPath: source.path)
        var digest = SHA256(), size = 0
        while let chunk = try input.read(upToCount: 524288), !chunk.isEmpty {
            try Task.checkCancellation(); digest.update(data: chunk); try output.write(contentsOf: chunk); size += chunk.count
        }
        let after = try FileManager.default.attributesOfItem(atPath: source.path)
        guard size > 0, before[.size] as? NSNumber == after[.size] as? NSNumber,
              before[.modificationDate] as? Date == after[.modificationDate] as? Date,
              size == (after[.size] as? NSNumber)?.intValue else { throw CocoaError(.fileReadCorruptFile) }
        try output.synchronize(); try output.close(); try input.close()
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: staging, to: final)
        return Copied(url: final, hash: digest.finalize().map { String(format: "%02x", $0) }.joined())
    }

    static func hash(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
        var digest = SHA256()
        while try autoreleasepool(invoking: { () throws -> Bool in
            try Task.checkCancellation()
            guard let chunk = try file.read(upToCount: 524288), !chunk.isEmpty else { return false }
            digest.update(data: chunk); return true
        }) {}
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func mergeTrack(_ source: Track, hash: String, localFile: String?, usbPath: String?, into library: inout Library) -> UUID {
        if let existing = library.tracks.first(where: { $0.transferHash == hash }) { return existing.id }
        var track = source
        if library.tracks.contains(where: { $0.id == track.id }) { track.id = UUID() }
        track.transferHash = hash; track.localFile = localFile; track.usbRelativePath = usbPath
        track.analysisRelativePath = nil; track.sourceLocation = nil
        library.tracks.append(track); return track.id
    }
    static func mergePlaylists(_ source: Library, mapping: [UUID: UUID], into target: inout Library) {
        for playlist in source.playlists {
            let ids = playlist.trackIDs.compactMap { mapping[$0] }
            guard !ids.isEmpty else { continue }
            let identity = playlist.transferIdentity ?? playlist.id.uuidString
            if let i = target.playlists.firstIndex(where: { ($0.transferIdentity ?? $0.id.uuidString) == identity }) {
                // Keep target edits/order; append only newly selected memberships.
                var existing = Set(target.playlists[i].trackIDs)
                for id in ids where existing.insert(id).inserted { target.playlists[i].trackIDs.append(id) }
            } else {
                var copied = playlist
                if target.playlists.contains(where: { $0.id == copied.id }) { copied.id = UUID() }
                copied.transferIdentity = identity; copied.trackIDs = ids; target.playlists.append(copied)
            }
        }
    }
}

/// SQLCipher-4 page decoding using system CommonCrypto; SQLite only ever opens
/// a verified temporary copy. No proprietary desktop process is used by iOS.
enum OneLibrary {
    enum Failure: LocalizedError {
        case invalid, authentication, unsupportedWAL, schema
        var errorDescription: String? {
            switch self {
            case .invalid: return "Invalid or oversized OneLibrary file."
            case .authentication: return "OneLibrary page authentication failed; the file or encryption settings differ."
            case .unsupportedWAL: return "OneLibrary has pending WAL data. This snapshot cannot yet be read safely."
            case .schema: return "Unsupported OneLibrary schema."
            }
        }
    }
    // Public format-compatibility passphrase, not a user credential.
    static let compatibilityPassphrase = "r8gddnr4k847830ar6cqzbkk0el6qytmb3trbbx805jm74vez64i5o8fnrqryqls"
    static func derive(password: Data, salt: Data, rounds: UInt32) throws -> Data {
        var output = [UInt8](repeating: 0, count: 32)
        let status = password.withUnsafeBytes { key in
            salt.withUnsafeBytes { salt in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), key.baseAddress!.assumingMemoryBound(to: Int8.self), password.count,
                                    salt.baseAddress!.assumingMemoryBound(to: UInt8.self), salt.count,
                                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512), rounds, &output, 32)
            }
        }
        guard status == kCCSuccess else { throw Failure.authentication }; return Data(output)
    }
    static func mac(_ data: Data, key: Data) -> Data {
        var result = [UInt8](repeating: 0, count: 64)
        key.withUnsafeBytes { k in data.withUnsafeBytes { d in
            CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA512), k.baseAddress, key.count, d.baseAddress, data.count, &result)
        } }
        return Data(result)
    }
    static func crypt(_ data: Data, key: Data, iv: Data, encrypt: Bool) throws -> Data {
        var result = [UInt8](repeating: 0, count: data.count + 16), length = 0
        let status = key.withUnsafeBytes { k in iv.withUnsafeBytes { iv in data.withUnsafeBytes { d in
            CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0,
                    k.baseAddress, key.count, iv.baseAddress, d.baseAddress, data.count, &result, result.count, &length)
        } } }
        guard status == kCCSuccess && length == data.count else { throw Failure.authentication }
        return Data(result.prefix(length))
    }
    static func decode(_ encrypted: Data) throws -> Data {
        guard encrypted.count >= 4096, encrypted.count <= 128 * 1024 * 1024, encrypted.count % 4096 == 0 else { throw Failure.invalid }
        let salt = Data(encrypted.prefix(16)), key = try derive(password: Data(compatibilityPassphrase.utf8), salt: salt, rounds: 256000)
        let auth = try derive(password: key, salt: Data(salt.map { $0 ^ 0x3a }), rounds: 2)
        var plain = Data(); plain.reserveCapacity(encrypted.count)
        for index in 0..<(encrypted.count / 4096) {
            try Task.checkCancellation()
            let page = Data(encrypted[(index * 4096)..<((index + 1) * 4096)])
            let offset = index == 0 ? 16 : 0
            let cipher = Data(page[offset..<4016]), iv = Data(page[4016..<4032])
            var authenticated = cipher + iv, number = UInt32(index + 1).littleEndian
            withUnsafeBytes(of: &number) { authenticated.append(contentsOf: $0) }
            let expected = mac(authenticated, key: auth)
            guard zip(expected, page[4032..<4096]).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0 else { throw Failure.authentication }
            if index == 0 { plain.append(Data("SQLite format 3\0".utf8)) }
            plain.append(try crypt(cipher, key: key, iv: iv, encrypt: false)); plain.append(Data(repeating: 0, count: 80))
        }
        guard plain[16] == 0x10 && plain[17] == 0 && plain[20] == 80 else { throw Failure.invalid }
        return plain
    }
    /// Encoding is a tested codec building block, not a hardware export writer.
    /// Input must already be a valid SQLite file prepared with 80 reserve bytes.
    static func encode(_ plain: Data) throws -> Data {
        guard plain.count >= 4096, plain.count <= 128 * 1024 * 1024, plain.count % 4096 == 0,
              plain.prefix(16) == Data("SQLite format 3\0".utf8), plain[20] == 80 else { throw Failure.invalid }
        func random(_ count: Int) throws -> Data {
            var bytes = [UInt8](repeating: 0, count: count)
            guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { throw Failure.authentication }
            return Data(bytes)
        }
        let salt = try random(16), key = try derive(password: Data(compatibilityPassphrase.utf8), salt: salt, rounds: 256000)
        let auth = try derive(password: key, salt: Data(salt.map { $0 ^ 0x3a }), rounds: 2)
        var encrypted = Data(); encrypted.reserveCapacity(plain.count)
        for index in 0..<(plain.count / 4096) {
            try Task.checkCancellation()
            let page = Data(plain[(index * 4096)..<((index + 1) * 4096)]), offset = index == 0 ? 16 : 0
            let iv = try random(16), cipher = try crypt(Data(page[offset..<4016]), key: key, iv: iv, encrypt: true)
            var authenticated = cipher + iv, number = UInt32(index + 1).littleEndian
            withUnsafeBytes(of: &number) { authenticated.append(contentsOf: $0) }
            if index == 0 { encrypted.append(salt) }
            encrypted.append(cipher); encrypted.append(iv); encrypted.append(mac(authenticated, key: auth))
        }
        return encrypted
    }
    static func checkpoint(_ encrypted: Data, wal: Data) throws -> Data {
        var plain = try decode(encrypted)
        guard !wal.isEmpty else { return plain }
        guard wal.count >= 32, wal.count <= 128 * 1024 * 1024 else { throw Failure.invalid }
        func be(_ at: Int) -> UInt32 { wal[at..<(at + 4)].reduce(0) { ($0 << 8) | UInt32($1) } }
        let magic = be(0)
        guard magic == 0x377f0682 || magic == 0x377f0683, be(4) == 3007000, be(8) == 4096 else { throw Failure.invalid }
        func checksum(_ bytes: Data, initial: (UInt32, UInt32)) -> (UInt32, UInt32) {
            var (a, b) = initial
            func word(_ index: Int) -> UInt32 {
                let slice = bytes[index..<(index + 4)]
                return (magic == 0x377f0683 ? Array(slice) : Array(slice.reversed())).reduce(0) { ($0 << 8) | UInt32($1) }
            }
            for i in stride(from: 0, to: bytes.count, by: 8) { a = a &+ word(i) &+ b; b = b &+ word(i + 4) &+ a }
            return (a, b)
        }
        var sum = checksum(Data(wal.prefix(24)), initial: (0, 0))
        guard sum.0 == be(24), sum.1 == be(28) else { throw Failure.invalid }
        var frames = [(offset: Int, page: Int)](), committed = 0, pages = 0, at = 32
        while at <= wal.count - 4120 {
            try Task.checkCancellation()
            if be(at + 8) != be(16) || be(at + 12) != be(20) { break } // stale frames after a WAL reset
            let page = Int(be(at)), databaseSize = Int(be(at + 4))
            guard page > 0, page <= 32768, databaseSize <= 32768 else { throw Failure.invalid }
            sum = checksum(Data(wal[at..<(at + 8)]) + Data(wal[(at + 24)..<(at + 4120)]), initial: sum)
            guard sum.0 == be(at + 16), sum.1 == be(at + 20) else { throw Failure.invalid }
            frames.append((at + 24, page))
            if databaseSize > 0 { committed = frames.count; pages = databaseSize }
            at += 4120
        }
        guard committed > 0 else { return plain }
        if plain.count < pages * 4096 { plain.append(Data(repeating: 0, count: pages * 4096 - plain.count)) }
        let salt = Data(encrypted.prefix(16)), key = try derive(password: Data(compatibilityPassphrase.utf8), salt: salt, rounds: 256000)
        let auth = try derive(password: key, salt: Data(salt.map { $0 ^ 0x3a }), rounds: 2)
        for frame in frames.prefix(committed) where frame.page <= pages {
            try Task.checkCancellation()
            let page = Data(wal[frame.offset..<(frame.offset + 4096)]), offset = frame.page == 1 ? 16 : 0
            let cipher = Data(page[offset..<4016]), iv = Data(page[4016..<4032])
            var payload = cipher + iv, number = UInt32(frame.page).littleEndian
            withUnsafeBytes(of: &number) { payload.append(contentsOf: $0) }
            guard zip(mac(payload, key: auth), page[4032..<4096]).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0 else { throw Failure.authentication }
            var decoded = frame.page == 1 ? Data("SQLite format 3\0".utf8) : Data()
            decoded.append(try crypt(cipher, key: key, iv: iv, encrypt: false)); decoded.append(Data(repeating: 0, count: 80))
            plain.replaceSubrange(((frame.page - 1) * 4096)..<(frame.page * 4096), with: decoded)
        }
        plain = Data(plain.prefix(pages * 4096)); plain[18] = 1; plain[19] = 1
        return plain
    }

    static func read(_ encrypted: Data, wal: Data = Data()) throws -> Library {
        let plain = try checkpoint(encrypted, wal: wal)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Recordbox-OneLibrary-" + UUID().uuidString + ".sqlite")
        try plain.write(to: url, options: .atomic)
        defer { try? FileManager.default.removeItem(at: url) }
        return try readPlain(url)
    }
    static func readPlain(_ url: URL) throws -> Library {
        var database: OpaquePointer?
        guard sqlite3_open_v2("file:" + url.path + "?immutable=1", &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let database else { throw Failure.schema }
        defer { sqlite3_close(database) }
        func rows(_ sql: String, body: (OpaquePointer) throws -> Void) throws {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw Failure.schema }
            defer { sqlite3_finalize(statement) }
            var step = sqlite3_step(statement), count = 0
            while step == SQLITE_ROW {
                try Task.checkCancellation(); count += 1; guard count <= 100000 else { throw Failure.invalid }
                try body(statement); step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else { throw Failure.schema }
        }
        func text(_ row: OpaquePointer, _ index: Int32) -> String {
            sqlite3_column_text(row, index).map { String(cString: $0) } ?? ""
        }
        var integrity = false
        try rows("PRAGMA integrity_check") { row in integrity = text(row, 0) == "ok" }
        guard integrity else { throw Failure.invalid }
        var origin = "snapshot-" + SHA256.hash(data: try Data(contentsOf: url)).prefix(12).map { String(format: "%02x", $0) }.joined()
        try? rows("SELECT masterDbId FROM content WHERE masterDbId IS NOT NULL AND masterDbId <> 0 LIMIT 1") { row in origin = String(sqlite3_column_int64(row, 0)) }
        var library = Library(), ids = [Int64: UUID]()
        try rows("SELECT c.content_id,c.title,COALESCE(a.name,''),COALESCE(al.name,''),COALESCE(g.name,''),c.bpmx100,c.length,COALESCE(k.name,''),c.rating,c.djComment,c.path,c.analysisDataFilePath,c.djPlayCount FROM content c LEFT JOIN artist a ON a.artist_id=c.artist_id_artist LEFT JOIN album al ON al.album_id=c.album_id LEFT JOIN genre g ON g.genre_id=c.genre_id LEFT JOIN key k ON k.key_id=c.key_id ORDER BY c.content_id") { row in
            let id = sqlite3_column_int64(row, 0), bpm = sqlite3_column_double(row, 5) / 100
            let duration = sqlite3_column_double(row, 6)
            guard duration.isFinite, (0...172800).contains(duration), bpm.isFinite else { throw Failure.invalid }
            let path = text(row, 10).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !path.isEmpty, !path.split(separator: "/").contains(".."), !path.contains("\\") else { throw Failure.invalid }
            var track = Track(title: text(row, 1), artist: text(row, 2), album: text(row, 3), genre: text(row, 4),
                              bpm: bpm > 0 ? bpm : nil, key: text(row, 7), duration: duration,
                              rating: min(5, max(0, Int(sqlite3_column_int(row, 8)))), notes: text(row, 9), sourceTrackID: String(id), usbRelativePath: path,
                              analysisRelativePath: text(row, 11).trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            if sqlite3_column_type(row, 12) != SQLITE_NULL { track.playCount = max(0, Int(sqlite3_column_int(row, 12))) }
            ids[id] = track.id; library.tracks.append(track)
        }
        var playlistIDs = [Int64: UUID](), parents = [Int64: Int64](), names = [Int64: String](), order = [Int64]()
        try rows("SELECT playlist_id,name,playlist_id_parent,attribute FROM playlist ORDER BY sequenceNo,playlist_id") { row in
            let id = sqlite3_column_int64(row, 0)
            names[id] = text(row, 1); parents[id] = sqlite3_column_int64(row, 2)
            if sqlite3_column_int(row, 3) == 0 { playlistIDs[id] = UUID(); order.append(id) }
        }
        var memberships = [Int64: [UUID]]()
        try rows("SELECT playlist_id,content_id FROM playlist_content ORDER BY playlist_id,sequenceNo") { row in
            guard let track = ids[sqlite3_column_int64(row, 1)] else { throw Failure.invalid }
            memberships[sqlite3_column_int64(row, 0), default: []].append(track)
        }
        for id in order {
            var parts = [names[id] ?? "Playlist"], parent = parents[id] ?? 0, visited: Set<Int64> = [id]
            while parent != 0, let name = names[parent], visited.insert(parent).inserted {
                guard parts.count < 64 else { throw Failure.invalid }; parts.insert(name, at: 0); parent = parents[parent] ?? 0
            }
            library.playlists.append(Playlist(id: playlistIDs[id]!, transferIdentity: "onelibrary:" + origin + ":" + String(id), name: parts.joined(separator: " / "), trackIDs: memberships[id] ?? []))
        }
        var historyTables = 0
        try rows("SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('history','history_content')") {
            historyTables = Int(sqlite3_column_int($0, 0))
        }
        if historyTables == 2 {
            var sessions = [PlayerSession]()
            var lastID: Int64?
            let byID = Dictionary(uniqueKeysWithValues: library.tracks.map { ($0.id, PlayerSession.Play($0)) })
            try rows("SELECT h.history_id,h.name,p.content_id FROM history h JOIN history_content p ON p.history_id=h.history_id ORDER BY h.history_id,p.sequenceNo") { row in
                guard let uuid = ids[sqlite3_column_int64(row, 2)], let play = byID[uuid] else { return }
                let id = sqlite3_column_int64(row, 0)
                if lastID != id {
                    sessions.append(PlayerSession(name: text(row, 1), plays: []))
                    lastID = id
                }
                sessions[sessions.count - 1].plays.append(play)
            }
            if !sessions.isEmpty { library.playerSessions = sessions }
        }
        return library
    }
}

extension DeviceAnalysis {
    /// Reads the hardware's PQTZ timing, preserving bar numbering. No writes.
    static func grid(_ data: Data, extended: Data = Data()) throws -> BeatGrid? {
        func n(_ at: Int, _ count: Int = 4) throws -> Int {
            guard at >= 0, count > 0, at <= data.count - count else { throw DeviceLibrary.Failure.invalid }
            return data[at..<(at + count)].reduce(0) { ($0 << 8) | Int($1) }
        }
        guard data.count >= 28, data.prefix(4) == Data("PMAI".utf8), try n(8) == data.count else { throw DeviceLibrary.Failure.invalid }
        var offset = try n(4)
        while offset <= data.count - 12 {
            let header = try n(offset + 4), length = try n(offset + 8)
            guard header >= 12, length >= header, length <= data.count - offset else { throw DeviceLibrary.Failure.invalid }
            if data[offset..<(offset + 4)] == Data("PQTZ".utf8) {
                guard header >= 24 else { throw DeviceLibrary.Failure.invalid }
                let count = try n(offset + 20)
                guard count > 0, count <= 1_000_000, count <= (length - header) / 8 else { return nil }
                var fractions = [Int]()
                if let section = try sections(extended).first(where: { $0.0 == "PQT2" }) {
                    let bytes = section.1
                    func e(_ at: Int, _ size: Int = 4) -> Int { bytes[at..<at+size].reduce(0) { ($0 << 8) | Int($1) } }
                    if section.2 == 56, bytes.count == 56 + count * 2,
                       [0x01000002, 0x02000002, 0x03000002].contains(e(16)), e(40) == count {
                        let first = offset + header, last = first + (count-1)*8
                        let endpoints = bytes[24..<32] == data[first..<first+8] && bytes[32..<40] == data[last..<last+8]
                        var sum: UInt32 = 0
                        for i in 0..<count { let at = first+i*8; sum = sum &+ UInt32(try n(at,2)) &+ UInt32(try n(at+2,2)) &+ UInt32(try n(at+4)) }
                        let candidates = (0..<count).map { e(56+$0*2,2) }
                        if endpoints && UInt32(e(44)) == sum && candidates.allSatisfy({ $0 < 1000 }) { fractions = candidates }
                    }
                }
                var rows = [(Int, Double, Double)](); rows.reserveCapacity(count)
                for i in 0..<count {
                    let at = offset + header + i * 8
                    let beat = try n(at, 2), bpm = Double(try n(at + 2, 2)) / 100, seconds = Double(try n(at + 4)) / 1000 + (fractions.isEmpty ? 0 : Double(fractions[i]) / 1_000_000)
                    guard (1...4).contains(beat), (30...300).contains(bpm), rows.last.map({ seconds > $0.2 }) ?? true else { throw DeviceLibrary.Failure.invalid }
                    rows.append((beat, bpm, seconds))
                }
                // Bar identity comes from PQTZ beat numbers; PQT2 offset 48 is not an origin index.
                let origin = rows.firstIndex(where: { $0.0 == 1 }) ?? 0
                let sorted = rows.map(\.1).sorted(), bpm = sorted[sorted.count / 2]
                var anchors = [BeatGrid.BeatAnchor]()
                for i in rows.indices where i == 0 || i == origin || i == count - 1 || i % 32 == 0 || (i > 0 && abs(rows[i].1 - rows[i - 1].1) > 4) {
                    anchors.append(.init(beat: i - origin, seconds: rows[i].2))
                }
                guard anchors.count <= 4096 else { return nil }
                let result = BeatGrid(bpm: bpm, downbeat: rows[origin].2, anchors: anchors,
                                      steadyTempo: (sorted.last ?? bpm) - (sorted.first ?? bpm) <= 4)
                return result.valid ? result : nil
            }
            offset += length
        }
        return nil
    }
}

extension DeviceAnalysis {
    struct HardwareFile {
        var audioPath: String
        var analysisPath: String
        var dat: Data
        var ext: Data
        var extra: Data
        var revision: String
    }
    struct HardwareReference:Codable,Sendable {
        var audioPath: String
        var analysisPath: String
        var revision: String
        func load(under root: URL) throws -> HardwareFile {
            let file = try DeviceAnalysis.hardwareFile(analysisPath, under: root)
            guard file.revision == revision, file.audioPath == audioPath else { throw DeviceLibrary.Failure.invalid }
            return file
        }
    }
    static func hardwareIndex(under root: URL, progress: @Sendable (Int) -> Void = { _ in }) throws -> [HardwareReference] {
        var result = [HardwareReference]()
        try scanHardware(under: root) { file in
            result.append(HardwareReference(audioPath:file.audioPath, analysisPath:file.analysisPath, revision:file.revision))
            if result.count == 1 || result.count % 16 == 0 { progress(result.count) }
        }
        let groups=Dictionary(grouping:result,by: \.audioPath)
        return groups.values.compactMap { $0.count == 1 ? $0.first : nil }.sorted { $0.audioPath < $1.audioPath }
    }
    static func hardwareFile(_ relative: String, under root: URL) throws -> HardwareFile {
        func read(_ path: String) throws -> Data {
            let url=try DeviceLibrary.resolve(path,under:root)
            guard FileManager.default.fileExists(atPath:url.path) else { return Data() }
            let attributes=try url.resourceValues(forKeys:[.fileSizeKey,.isSymbolicLinkKey])
            guard attributes.isSymbolicLink != true, let size=attributes.fileSize, size>0, size<=64*1024*1024 else { throw DeviceLibrary.Failure.invalid }
            return try Data(contentsOf:url)
        }
        let base=(relative as NSString).deletingPathExtension
        let dat=try read(relative),ext=try read(base+".EXT"),extra=try read(base+".2EX")
        guard dat.count+ext.count+extra.count<=128*1024*1024,
              let pathTag=try sections(dat).first(where: { $0.0=="PPTH" }),pathTag.1.count>=18,
              let decoded=String(data:pathTag.1.dropFirst(16),encoding:.utf16BigEndian) else { throw DeviceLibrary.Failure.invalid }
        let audio=decoded.trimmingCharacters(in:CharacterSet(charactersIn:"\0/") )
        _=try DeviceLibrary.resolve(audio,under:root);_=try sections(ext);_=try sections(extra)
        var digest=SHA256();digest.update(data:dat);digest.update(data:ext);digest.update(data:extra)
        return HardwareFile(audioPath:audio,analysisPath:relative,dat:dat,ext:ext,extra:extra,revision:digest.finalize().map { String(format:"%02x",$0) }.joined())
    }
    /// Bounds-checked PMAI sections. Unknown tags are retained in source files.
    static func sections(_ data: Data) throws -> [(String, Data, Int)] {
        if data.isEmpty { return [] }
        func n(_ at: Int) -> Int { data[at..<at+4].reduce(0) { ($0 << 8) | Int($1) } }
        guard data.count >= 28, data.prefix(4) == Data("PMAI".utf8), n(8) == data.count else { throw DeviceLibrary.Failure.invalid }
        var at = n(4), result = [(String, Data, Int)]()
        guard at >= 28, at <= data.count else { throw DeviceLibrary.Failure.invalid }
        while at < data.count {
            guard at <= data.count - 12 else { throw DeviceLibrary.Failure.invalid }
            let header = n(at+4), size = n(at+8)
            guard header >= 12, size >= header, size <= data.count-at else { throw DeviceLibrary.Failure.invalid }
            result.append((String(decoding: data[at..<at+4], as: UTF8.self), data.subdata(in: at..<at+size), header)); at += size
        }
        return result
    }
    static func hardwareFiles(under root: URL) throws -> [HardwareFile] {
        var result=[HardwareFile](),total=0
        try scanHardware(under:root) { file in
            total += file.dat.count+file.ext.count+file.extra.count
            guard total<=128*1024*1024 else { throw DeviceLibrary.Failure.invalid }
            result.append(file)
        }
        let groups=Dictionary(grouping:result,by: \.audioPath)
        return groups.values.compactMap { $0.count == 1 ? $0.first : nil }.sorted { $0.audioPath < $1.audioPath }
    }
    private static func scanHardware(under root: URL, consume: (HardwareFile) throws -> Void) throws {
        let folder=try DeviceLibrary.resolve("PIONEER/USBANLZ",under:root)
        guard FileManager.default.fileExists(atPath:folder.path) else { return }
        guard let enumerator=FileManager.default.enumerator(at:folder,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey],options:[.skipsHiddenFiles]) else { return }
        var visited=0
        for case let url as URL in enumerator {
            try Task.checkCancellation();visited += 1
            guard visited<=100_000 else { throw DeviceLibrary.Failure.invalid }
            guard url.pathExtension.uppercased()=="DAT" else { continue }
            let relative=String(url.resolvingSymlinksInPath().standardizedFileURL.path.dropFirst(root.resolvingSymlinksInPath().standardizedFileURL.path.count+1))
            try autoreleasepool { try consume(hardwareFile(relative,under:root)) }
        }
    }
}
