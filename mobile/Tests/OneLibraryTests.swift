import Foundation
@main struct OneLibraryTests {
    static func main() throws {
        let fixture = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "mobile/Tests/Fixtures/one-library-synthetic.db"
        let encrypted = try Data(contentsOf: URL(fileURLWithPath: fixture))
        let library = try OneLibrary.read(encrypted)
        precondition(library.tracks.count == 1 && library.playlists.count == 1)
        let track = library.tracks[0]
        precondition(track.title == "Independent SQLCipher fixture" && track.artist == "Fixture artist")
        precondition(track.bpm == 128.5 && track.key == "8A" && track.playCount == 17 && track.rating == 4)
        precondition(track.usbRelativePath == "Contents/fixture.wav")
        precondition(library.playlists[0].name == "Fixture folder / Ordered set")
        precondition(library.playlists[0].trackIDs == [track.id, track.id])
        let plain = try OneLibrary.decode(encrypted)
        let rewritten = try OneLibrary.encode(plain)
        precondition(rewritten != encrypted)
        let decodedAgain = try OneLibrary.decode(rewritten)
        precondition(decodedAgain == plain)
        let reread = try OneLibrary.read(rewritten)
        precondition(reread.tracks[0].title == track.title && reread.tracks[0].playCount == 17)
        if CommandLine.arguments.count > 2 { try rewritten.write(to: URL(fileURLWithPath: CommandLine.arguments[2]), options: .atomic) }
        for offset in [0, 80, 4016, 4032, 8192] {
            var corrupted = encrypted; corrupted[offset] ^= 1
            do { _ = try OneLibrary.read(corrupted); fatalError("Accepted unauthenticated page") } catch {}
        }
        do { _ = try OneLibrary.read(Data(encrypted.dropLast())); fatalError("Accepted partial page") } catch {}
        let base = URL(fileURLWithPath: fixture).deletingLastPathComponent()
        let walDatabase = try Data(contentsOf: base.appendingPathComponent("one-library-wal-synthetic.db"))
        let walData = try Data(contentsOf: base.appendingPathComponent("one-library-wal-synthetic.db-wal"))
        let committed = try OneLibrary.read(walDatabase, wal: walData)
        precondition(committed.tracks[0].playCount == 23)
        let partialTail = try OneLibrary.read(walDatabase, wal: walData + Data(repeating: 0, count: 10))
        precondition(partialTail.tracks[0].playCount == 23)
        var badWal = walData; badWal[100] ^= 1
        do { _ = try OneLibrary.read(walDatabase, wal: badWal); fatalError("Accepted corrupt WAL") } catch {}
        print("PASS: independent SQLCipher fixture, page/salt/IV/MAC authentication, partial-page rejection, OneLibrary tracks, ordered duplicate playlists, key/play counts, committed WAL replay and corrupt-WAL rejection")
    }
}
