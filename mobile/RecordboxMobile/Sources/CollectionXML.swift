import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

enum CollectionError: LocalizedError {
    case invalidXML, unsupported
    var errorDescription: String? {
        switch self {
        case .invalidXML: return "The collection XML could not be read."
        case .unsupported: return "This is not a supported DJ collection XML file."
        }
    }
}

/// A read-only adapter for the public DJ_PLAYLISTS XML interchange format.
/// Imported paths are preserved for desktop export, never opened automatically.
final class CollectionXML: NSObject, XMLParserDelegate {
    private var tracks: [Track] = []
    private var playlists: [(String, [String])] = []
    private var nodes: [(name: String, isPlaylist: Bool, keys: [String])] = []
    private var ids: [String: UUID] = [:]
    private var insideCollection = false
    private var recognized = false

    static func read(_ data: Data) throws -> Library {
        let adapter = CollectionXML()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = adapter
        guard parser.parse() else { throw CollectionError.invalidXML }
        guard adapter.recognized else { throw CollectionError.unsupported }
        return Library(tracks: adapter.tracks, playlists: adapter.playlists.map { name, keys in
            Playlist(name: name, trackIDs: keys.compactMap { adapter.ids[$0] })
        })
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes a: [String: String]) {
        switch elementName {
        case "DJ_PLAYLISTS": recognized = true
        case "COLLECTION": insideCollection = true
        case "NODE":
            nodes.append((a["Name"] ?? "", a["Type"] == "1", []))
        case "TRACK":
            if insideCollection, let id = a["TrackID"], ids[id] == nil {
                let bpm = a["AverageBpm"].flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                let duration = a["TotalTime"].flatMap(Double.init) ?? 0
                let track = Track(title: a["Name"] ?? "Untitled", artist: a["Artist"] ?? "",
                                  album: a["Album"] ?? "", genre: a["Genre"] ?? "",
                                  bpm: bpm, key: a["Tonality"] ?? "", duration: duration.isFinite ? max(0, duration) : 0,
                                  rating: max(0, min(5, (Int(a["Rating"] ?? "") ?? 0) / 51)), notes: a["Comments"] ?? "",
                                  sourceLocation: a["Location"], sourceTrackID: id)
                ids[id] = track.id
                tracks.append(track)
            } else if let key = a["Key"], nodes.last?.isPlaylist == true {
                nodes[nodes.count - 1].keys.append(key)
            }
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "COLLECTION" { insideCollection = false }
        if elementName == "NODE", let node = nodes.popLast(), node.isPlaylist {
            let name = (nodes.map(\.name) + [node.name]).filter { !$0.isEmpty && $0 != "ROOT" }.joined(separator: " / ")
            playlists.append((name, node.keys))
        }
    }

    /// Export the playlist with original desktop file locations; local-only tracks
    /// without a desktop path are excluded and reported by the calling UI.
    static func write(playlist: Playlist, library: Library) -> (Data, Int) {
        let all = library.tracks(in: playlist)
        let tracks = all.filter { $0.sourceLocation?.isEmpty == false }
        func esc(_ string: String) -> String {
            string.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&apos;")
        }
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<DJ_PLAYLISTS Version=\"1.0.0\">\n"
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.3.0"
        xml += "<PRODUCT Name=\"PrepDecks\" Version=\"\(appVersion)\" Company=\"CJ Pollock LLC\"/>\n"
        xml += "<COLLECTION Entries=\"\(tracks.count)\">\n"
        // Unique collection entries even if an imported playlist has repeats.
        var ids: [UUID: Int] = [:]
        for t in tracks where ids[t.id] == nil {
            let id = ids.count + 1
            ids[t.id] = id
            let duration = t.duration.isFinite && t.duration >= 0 && t.duration < Double(Int.max) ? Int(t.duration) : 0
            xml += "<TRACK TrackID=\"\(id)\" Name=\"\(esc(t.title))\" Artist=\"\(esc(t.artist))\" Album=\"\(esc(t.album))\" Genre=\"\(esc(t.genre))\" TotalTime=\"\(duration)\" AverageBpm=\"\(t.bpm ?? 0)\" Tonality=\"\(esc(t.key))\" Rating=\"\(max(0, min(5, t.rating)) * 51)\" Comments=\"\(esc(t.notes))\" Location=\"\(esc(t.sourceLocation ?? ""))\"/>\n"
        }
        xml = xml.replacingOccurrences(of: "<COLLECTION Entries=\"\(tracks.count)\">", with: "<COLLECTION Entries=\"\(ids.count)\">")
        xml += "</COLLECTION>\n<PLAYLISTS><NODE Type=\"0\" Name=\"ROOT\" Count=\"1\"><NODE Type=\"1\" Name=\"\(esc(playlist.name))\" KeyType=\"0\" Entries=\"\(tracks.count)\">\n"
        for t in tracks { if let id = ids[t.id] { xml += "<TRACK Key=\"\(id)\"/>\n" } }
        xml += "</NODE></NODE></PLAYLISTS>\n</DJ_PLAYLISTS>\n"
        return (Data(xml.utf8), all.count - tracks.count)
    }
}
