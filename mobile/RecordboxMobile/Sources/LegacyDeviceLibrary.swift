import Foundation
import CryptoKit
import SQLite3

/// Native DeviceSQL serializer, ported from app/src/export/{pdb,usb}.rs
/// (write_database / try_build_export_pdb). Consumes the SAME staged catalogue;
/// it never copies audio, creates analysis, or translates OneLibrary numeric IDs.
enum LegacyDeviceLibrary {
    static let path = "PIONEER/rekordbox/export.pdb"
    static let page = 4096
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw ExperimentalUSBWriter.Failure.invalid("Legacy export: "+message) }
    }
    static func put(_ value: Int, _ offset: Int, _ width: Int = 4, _ data: inout Data) {
        for i in 0..<width { data[offset+i] = UInt8(truncatingIfNeeded:value >> (i*8)) }
    }
    static func word(_ value: Int, _ width: Int = 4) -> Data {
        var data=Data(repeating:0,count:width);put(value,0,width,&data);return data
    }
    /// Identity depends on the model UUID (folders use their full path), never
    /// export selection/order or OneLibrary IDs. Fail closed on a hash collision
    /// rather than silently reassigning an existing identity on incremental sync.
    static func identity(_ namespace: String, _ key: String) -> Int {
        let bytes=Array(SHA256.hash(data:Data((namespace+":"+key).utf8)))
        let value=(0..<4).reduce(0) { $0 | Int(bytes[$1]) << (8*$1) } & 0x7fffffff
        return value == 0 ? 0x7fffffff : value
    }
    static func string(_ text: String) throws -> Data {
        try require(!text.contains("\0"),"Text contains NUL")
        // Unlike the desktop's clipping policy, reject overflow instead of
        // silently truncating metadata or a path that must resolve exactly.
        if text.utf8.allSatisfy({ $0<128 }) {
            let bytes=Data(text.utf8)
            if bytes.count<=126 { return Data([UInt8((bytes.count+1)*2+1)])+bytes }
            try require(bytes.count<=65531,"String too long")
            return Data([0x40])+word(bytes.count+4,2)+Data([0])+bytes
        }
        let bytes=text.data(using:.utf16LittleEndian)!
        try require(bytes.count<=65531,"Unicode string too long")
        return Data([0x90])+word(bytes.count+4,2)+Data([0])+bytes
    }
    static func row(_ fixed: Data, _ texts: [String], wide: Bool) throws -> Data {
        var result=fixed
        let table=result.count,width=wide ? 2 : 1
        result.append(Data(repeating:0,count:width*(texts.count+1)))
        put(3,table,width,&result)
        for (i,text) in texts.enumerated() {
            let bytes=try string(text)
            if bytes.first==0x40 || bytes.first==0x90 { while result.count%4 != 0 { result.append(0) } }
            try require(result.count <= (wide ? 65535 : 255),"String offset overflow")
            put(result.count,table+width*(i+1),width,&result);result.append(bytes)
        }
        return result
    }
    struct Table { var type:Int;var rows:[Data]=[];var shift=false;var index=false }
    static func footer(_ n:Int)->Int { n==0 ? 0 : ((n-1)/16)*36+4+2*((n-1)%16+1) }
    static func database(_ tables:[Table]) throws -> Data {
        struct Plan { var index:Int;var groups:[[Data]];var empty:Int }
        var plans=[Plan](),next=1
        for table in tables {
            var groups=[[Data]](),current=[Data](),used=0
            for row in table.rows {
                let size=(row.count+3) & ~3
                try require(40+size+footer(1)<=page,"Table \(table.type) row exceeds a page")
                if !current.isEmpty && 40+used+size+footer(current.count+1)>page { groups.append(current);current=[];used=0 }
                current.append(row);used+=size
            }
            if !current.isEmpty { groups.append(current) }
            try require(!table.index || groups.count <= (page-20-60)/4,"Track index exceeds one page")
            plans.append(.init(index:next,groups:groups,empty:next+1+groups.count));next+=groups.count+2
        }
        var result=Data(repeating:0,count:next*page)
        put(page,4,4,&result);put(tables.count,8,4,&result);put(next,12,4,&result);put(5,16,4,&result);put(20,20,4,&result)
        var sequence=2
        for (i,table) in tables.enumerated() {
            let plan=plans[i],at=28+i*16
            for (offset,value) in [(0,table.type),(4,plan.empty),(8,plan.index),(12,plan.index+plan.groups.count)] { put(value,at+offset,4,&result) }
            var index=Data(repeating:0,count:page)
            put(plan.index,4,4,&index);put(table.type,8,4,&index);put(plan.index+1,12,4,&index);put(1,16,4,&index);index[27]=0x64
            let count=table.index ? plan.groups.count : 0
            for (offset,value) in [(32,0x1fff),(34,0x1fff),(36,0x03ec),(38,count),(56,count),(58,0x1fff)] { put(value,offset,2,&index) }
            put(plan.index,40,4,&index);put(plan.groups.isEmpty ? 0x03ffffff : plan.index+1,44,4,&index);put(0x03ffffff,48,4,&index)
            for offset in stride(from:60,to:page-20,by:4) { put(0x1ffffff8,offset,4,&index) }
            if count>0 { for k in 0..<count { put((plan.index+1+k)<<3,60+k*4,4,&index) } }
            result.replaceSubrange((plan.index*page)..<((plan.index+1)*page),with:index)
            for (k,rows) in plan.groups.enumerated() {
                let number=plan.index+1+k,n=rows.count
                var data=Data(repeating:0,count:page)
                put(number,4,4,&data);put(table.type,8,4,&data);put(number+1,12,4,&data);put(sequence,16,4,&data);sequence+=1
                put(n | (n<<13),24,3,&data);data[27]=0x24
                var used=0
                for (r,original) in rows.enumerated() {
                    var row=original
                    if table.shift { put(r*0x20,2,2,&row) }
                    let size=(row.count+3) & ~3
                    data.replaceSubrange((40+used)..<(40+used+row.count),with:row)
                    let tail=page-(r/16)*36
                    put(used,tail-6-(r%16)*2,2,&data);used+=size
                }
                for g in 0..<((n+15)/16) {
                    let flags=(1<<min(16,n-g*16))-1,tail=page-g*36
                    put(flags,tail-4,2,&data);put(flags,tail-2,2,&data)
                }
                put(page-40-used-footer(n),28,2,&data);put(used,30,2,&data);put(n,32,2,&data)
                result.replaceSubrange((number*page)..<((number+1)*page),with:data)
            }
        }
        return result
    }
    /// SQLite is the writer's local unencrypted work file, never a USB source.
    static func build(catalog:URL,library:Library,assetsRoot:URL) throws -> Data {
        var db:OpaquePointer?
        try require(sqlite3_open_v2(catalog.path,&db,SQLITE_OPEN_READONLY,nil)==SQLITE_OK,"Cannot read staged catalogue")
        defer { sqlite3_close(db) }
        func query(_ sql:String) throws -> [[String:String]] {
            var statement:OpaquePointer?
            try require(sqlite3_prepare_v2(db,sql,-1,&statement,nil)==SQLITE_OK,"Catalogue query failed")
            defer { sqlite3_finalize(statement) }
            var result=[[String:String]]()
            while true {
                let status=sqlite3_step(statement)
                if status==SQLITE_DONE { break }
                try require(status==SQLITE_ROW,"Catalogue read failed")
                var row=[String:String]()
                for i in 0..<sqlite3_column_count(statement) {
                    if let value=sqlite3_column_text(statement,i) { row[String(cString:sqlite3_column_name(statement,i))]=String(cString:value) }
                }
                result.append(row)
            }
            return result
        }
        var tables=(0..<20).map { Table(type:$0) }
        tables[0].shift=true;tables[0].index=true;tables[2].shift=true;tables[3].shift=true
        var names=[String:[Int:Int]]()
        for (name,type) in [("genre",1),("artist",2),("album",3),("label",4),("key",5),("image",13)] {
            for values in try query("SELECT * FROM \(name) ORDER BY \(name)_id") {
                let old=Int(values[name+"_id"]!)!
                let text=values[name=="image" ? "path" : "name"] ?? ""
                if name=="image" {
                    let file=try DeviceLibrary.resolve(text,under:assetsRoot)
                    try require(FileManager.default.fileExists(atPath:file.path),"Referenced artwork missing: "+text)
                }
                let artist=names["artist"]?[Int(values["artist_id"] ?? "0") ?? 0] ?? 0
                let id=identity(name,(name=="album" ? String(artist)+":" : "")+text)
                try require(!(names[name]?.values.contains(id) ?? false),"Lookup ID collision")
                names[name,default:[:]][old]=id
                var data=word(id)
                if name=="artist" || name=="album" {
                    var fixed=Data(repeating:0,count:name=="artist" ? 8 : 20)
                    put(name=="artist" ? 0x60 : 0x80,0,2,&fixed)
                    put(id,name=="artist" ? 4 : 12,4,&fixed)
                    if name=="album" { put(artist,8,4,&fixed) }
                    data=try row(fixed,[text],wide:false)
                } else {
                    if name=="key" { data.append(word(id)) }
                    data.append(try string(text))
                }
                tables[type].rows.append(data)
            }
        }
        var trackIDs=[UUID:Int](),seen=Set<Int>()
        for values in try query("SELECT * FROM content ORDER BY path") {
            func n(_ name:String)->Int { Int(values[name] ?? "0") ?? 0 }
            func s(_ name:String)->String { values[name] ?? "" }
            func ref(_ table:String,_ column:String)->Int { names[table]?[n(column)] ?? 0 }
            guard let uuid=UUID(uuidString:String(URL(fileURLWithPath:s("path")).deletingPathExtension().lastPathComponent.prefix(36))) else { throw DeviceLibrary.Failure.invalid }
            let id=identity("track",uuid.uuidString.lowercased())
            try require(seen.insert(id).inserted && trackIDs[uuid]==nil,"Track ID collision")
            trackIDs[uuid]=id
            var fixed=Data(repeating:0,count:0x5c)
            put(0x24,0,2,&fixed);put(0x000c0700,4,4,&fixed)
            for (offset,value) in [(8,n("samplingRate")),(12,ref("artist","artist_id_composer")),(16,n("fileSize")),(20,identity("path",s("path"))),(28,ref("image","image_id")),(32,ref("key","key_id")),(36,ref("artist","artist_id_originalArtist")),(40,ref("label","label_id")),(44,ref("artist","artist_id_remixer")),(48,n("bitrate")),(52,n("trackNo")),(56,n("bpmx100")),(60,ref("genre","genre_id")),(64,ref("album","album_id")),(68,ref("artist","artist_id_artist")),(72,id)] {
                try require(value>=0 && value<=Int(UInt32.max),"32-bit metadata overflow");put(value,offset,4,&fixed)
            }
            put(0xfa80,24,2,&fixed);put(0x05e7,26,2,&fixed)
            for (offset,value) in [(76,n("discNo")),(78,n("djPlayCount")),(80,n("releaseYear")),(82,n("bitDepth")),(84,n("length")),(86,0x29),(90,n("fileType"))] {
                try require(value>=0 && value<=65535,"16-bit metadata overflow");put(value,offset,2,&fixed)
            }
            fixed[88]=UInt8(clamping:n("color_id"));fixed[89]=UInt8(clamping:n("rating"))
            let texts=[s("isrc"),"","1","1","",s("kuvoDeliveryComment"),"ON",n("isHotCueAutoLoadOn")==0 ? "" : "ON","","",s("dateAdded"),s("releaseDate"),s("subtitle"),"",s("analysisDataFilePath"),"",s("djComment"),s("title"),"",s("fileName"),s("path")]
            tables[0].rows.append(try row(fixed,texts,wide:true))
        }
        var folderIDs=[String:Int](),nodeIDs=Set<Int>(),sequences=[Int:Int]()
        func node(_ id:Int,parent:Int,folder:Bool,name:String) throws {
            try require(nodeIDs.insert(id).inserted,"Playlist/folder ID collision")
            let sequence=sequences[parent,default:0];sequences[parent]=sequence+1
            var data=word(parent)+word(0)+word(sequence)+word(id)+word(folder ? 1 : 0)
            data.append(try string(name));tables[7].rows.append(data)
        }
        for list in library.playlists {
            let parts=list.name.components(separatedBy:" / ")
            var parent=0,path=[String]()
            for name in parts.dropLast() {
                path.append(name)
                let key=path.joined(separator:" / ")
                if let id=folderIDs[key] { parent=id;continue }
                let id=identity("folder",key);try node(id,parent:parent,folder:true,name:name);folderIDs[key]=id;parent=id
            }
            let id=identity("playlist",list.id.uuidString.lowercased())
            try node(id,parent:parent,folder:false,name:parts.last ?? list.name)
            // Filter first, so sequence numbers remain contiguous for a subset.
            for (offset,track) in list.trackIDs.compactMap({ trackIDs[$0] }).enumerated() {
                tables[8].rows.append(word(offset+1)+word(track)+word(id))
            }
        }
        return try database(tables)
    }
    // Same-name playlists can coexist. Count identical lists, preserving member
    // order and repetitions without depending on the readers' folder traversal.
    private struct Membership: Hashable {
        let name: String
        let tracks: [UUID]
    }

    static func comparePlaylists(_ expected: [Playlist], _ actual: [Playlist],
                                 mapping: [UUID: UUID], selectedOnly: Bool = false) throws {
        var counts = [Membership: Int]()
        for list in actual {
            counts[Membership(name: list.name, tracks: list.trackIDs), default: 0] += 1
        }
        for list in expected {
            let tracks = list.trackIDs.compactMap { mapping[$0] }
            try require(selectedOnly || tracks.count == list.trackIDs.count, "Unknown playlist track")
            let key = Membership(name: list.name, tracks: tracks)
            guard let count = counts[key] else {
                throw ExperimentalUSBWriter.Failure.invalid("Catalogue playlist membership/order differs: " + list.name)
            }
            if count == 1 { counts.removeValue(forKey: key) }
            else { counts[key] = count - 1 }
        }
        try require(counts.isEmpty, "Legacy catalogue has extra playlists")
    }

    static func validate(_ data:Data,library:Library,under root:URL,checkFiles:Bool=true) throws {
        let parsed=try DeviceLibrary.read(data)
        try require(parsed.tracks.count==library.tracks.count && parsed.playlists.count==library.playlists.count,"Catalogue counts differ")
        var bySource = [String: Track]()
        for track in parsed.tracks {
            guard let id = track.sourceTrackID, bySource.updateValue(track, forKey: id) == nil else {
                throw DeviceLibrary.Failure.invalid
            }
        }
        var modelToParsed = [UUID: UUID]()
        for expected in library.tracks {
            let id = String(identity("track", expected.id.uuidString.lowercased()))
            guard let actual = bySource.removeValue(forKey: id) else { throw DeviceLibrary.Failure.invalid }
            try require(actual.title==expected.title && actual.artist==expected.artist && actual.album==expected.album && actual.genre==expected.genre && actual.notes==expected.notes && actual.key==expected.key && actual.rating==expected.rating && abs((actual.bpm ?? 0)-(expected.bpm ?? 0))<0.02,"Metadata differs")
            modelToParsed[expected.id]=actual.id
            if checkFiles {
                for path in [actual.usbRelativePath,actual.analysisRelativePath].compactMap({ $0 }) {
                    let url=try DeviceLibrary.resolve(path,under:root)
                    try require(FileManager.default.fileExists(atPath:url.path),"Referenced file missing: "+path)
                }
            }
        }
        // The source library may include tracks outside the export selection.
        try comparePlaylists(library.playlists, parsed.playlists, mapping: modelToParsed, selectedOnly: true)
    }

    static func matchTracks(_ legacy: [Track], _ plus: [Track]) throws -> [UUID: Track] {
        var unmatched = [String: Track]()
        var ids = Set<UUID>()
        for track in legacy {
            guard let path = track.usbRelativePath, !normalized(path).isEmpty,
                  ids.insert(track.id).inserted,
                  unmatched.updateValue(track, forKey: normalized(path)) == nil else {
                throw DeviceLibrary.Failure.invalid
            }
        }
        var matches = [UUID: Track]()
        for track in plus {
            guard let path = track.usbRelativePath,
                  let other = unmatched.removeValue(forKey: normalized(path)),
                  matches.updateValue(other, forKey: track.id) == nil else {
                throw DeviceLibrary.Failure.invalid
            }
        }
        try require(unmatched.isEmpty, "OneLibrary is missing legacy tracks")
        return matches
    }

    private static func normalized(_ path: String) -> String {
        String(path.drop(while: { $0 == "/" }))
    }

    /// Compare the independent format readers by file identity, never numeric IDs.
    static func validatePair(legacy:Data,plus:Data,root:URL,overrides:URL?=nil) throws {
        let a=try DeviceLibrary.read(legacy),b=try OneLibrary.read(plus)
        func url(_ path:String) throws -> URL {
            let relative=normalized(path)
            if let overrides {
                let candidate=try DeviceLibrary.resolve(relative,under:overrides)
                if FileManager.default.fileExists(atPath:candidate.path) { return candidate }
            }
            return try DeviceLibrary.resolve(relative,under:root)
        }
        let matches = try matchTracks(a.tracks, b.tracks)
        for track in b.tracks {
            guard let path=track.usbRelativePath,let other=matches[track.id] else { throw DeviceLibrary.Failure.invalid }
            try require(other.title==track.title && other.artist==track.artist && other.album==track.album && other.genre==track.genre && other.key==track.key && other.notes==track.notes && other.rating==track.rating && other.playCount==track.playCount && abs((other.bpm ?? 0)-(track.bpm ?? 0))<0.02 && other.duration==track.duration,"Catalogues disagree on metadata")
            try require(normalized(other.analysisRelativePath ?? "")==normalized(track.analysisRelativePath ?? ""),"Catalogues disagree on analysis path")
            let audio=try url(path)
            try require(FileManager.default.fileExists(atPath:audio.path),"Audio file missing: "+path)
            guard let analysis=track.analysisRelativePath,!analysis.isEmpty else { throw DeviceLibrary.Failure.invalid }
            let dat=try url(analysis)
            for ext in ["DAT","EXT","2EX"] {
                let relative=(analysis as NSString).deletingPathExtension+"."+ext
                let file=try url(relative)
                try require(FileManager.default.fileExists(atPath:file.path),"Analysis file missing: "+relative)
            }
            let references=try DeviceAnalysis.sections(Data(contentsOf:dat)).filter { $0.0=="PPTH" }
            guard references.count==1,references[0].1.count>=18,let decoded=String(data:references[0].1.dropFirst(16),encoding:.utf16BigEndian) else { throw DeviceLibrary.Failure.invalid }
            try require(decoded.trimmingCharacters(in:CharacterSet(charactersIn:"\0/"))==normalized(path),"Analysis points at different audio")
        }
        try comparePlaylists(b.playlists, a.playlists, mapping: matches.mapValues { $0.id })
    }
}
