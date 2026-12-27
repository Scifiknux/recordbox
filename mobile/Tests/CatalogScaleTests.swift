import Foundation

/// In-memory catalog comparison only. Fixture setup and file I/O are untimed.
@main struct CatalogScaleTests {
    static func main() throws {
        for size in [1000, 5000, 10000, 25000] {
            var legacy = [Track](), plus = [Track]()
            for i in 0..<size {
                var track = Track(title: "Track \(i)")
                track.usbRelativePath = "/Contents/\(i).flac"
                legacy.append(track)
                track.id = UUID()
                track.usbRelativePath = "Contents/\(i).flac"
                plus.append(track)
            }
            func lists(_ tracks: [Track]) -> [Playlist] {
                (0..<(size / 50)).map { i in
                    let members = (0..<100).map { tracks[(i * 50 + $0) % size].id }
                    return Playlist(name: "Set \(i % 10)", trackIDs: members + [members[0]])
                }
            }
            let a = lists(legacy), b = lists(plus)
            plus.reverse()
            var times = [Double]()
            for _ in 0..<5 {
                let start = DispatchTime.now().uptimeNanoseconds
                let matches = try LegacyDeviceLibrary.matchTracks(legacy, plus)
                precondition(matches.count == size)
                try LegacyDeviceLibrary.comparePlaylists(b, a, mapping: matches.mapValues { $0.id })
                times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            }
            let median = times.sorted()[2]
            print("tracks=\(size) playlists=\(a.count) median_ms=\(String(format: "%.2f", median))")
            if let limit = ProcessInfo.processInfo.environment["RB_CATALOG_25K_MS"], size == 25000 {
                guard let budget = Double(limit), median <= budget else { fatalError("Catalog budget exceeded or invalid") }
            }
        }
    }
}
