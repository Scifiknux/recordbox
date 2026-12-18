import Foundation
import UniformTypeIdentifiers

@main struct FolderImportTests {
    static func main() async throws {
        for ext in ["MP3", "wav", "WAVE", "aif", "AIFF", "m4a", "aac", "FLAC", "caf", "opus"] {
            precondition(FolderImport.isAudio(pathExtension: ext, reportedType: nil), "Missing extension fallback: \(ext)")
        }
        precondition(FolderImport.isAudio(pathExtension: "", reportedType: .audio))
        precondition(!FolderImport.isAudio(pathExtension: "txt", reportedType: .plainText))
        precondition(FolderImport.contains(URL(fileURLWithPath: "/Music/track.mp3"), under: URL(fileURLWithPath: "/Music/", isDirectory: true)))
        precondition(!FolderImport.contains(URL(fileURLWithPath: "/Music-other/track.mp3"), under: URL(fileURLWithPath: "/Music/", isDirectory: true)))
        precondition(FolderImport.contains(URL(fileURLWithPath: "/Music/"), under: URL(fileURLWithPath: "/Music"), allowRoot: true))
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: base) }
        let root = base.appendingPathComponent("Music")
        let folders = ["", "House", "Other/House", "Empty", ".Hidden", "Ignored.bundle"]
        for folder in folders { try manager.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true) }
        for path in ["root.MP3", "House/track10.wav", "House/track2.wav", "Other/House/track.aiff", "notes.txt", ".secret.mp3", ".Hidden/track.mp3", "Ignored.bundle/track.mp3"] {
            try Data().write(to: root.appendingPathComponent(path))
        }
        let outside = base.appendingPathComponent("outside.mp3")
        try Data().write(to: outside)
        try manager.createSymbolicLink(at: root.appendingPathComponent("linked.mp3"), withDestinationURL: outside)
        try manager.createSymbolicLink(at: root.appendingPathComponent("Loop"), withDestinationURL: root)

        let recursive = try FolderImport.scan(root, recursive: true, separatePlaylists: true)
        precondition(recursive.count == 4, "Unexpected files: \(recursive.map { $0.url.path })")
        precondition(recursive.map(\.playlistName).sorted() == ["House", "House", "House", "Music"])
        precondition(recursive.filter { $0.playlistName == "House" }.map { $0.url.deletingLastPathComponent() }.reduce(into: Set<URL>()) { $0.insert($1) }.count == 2)
        let house = recursive.filter { $0.url.deletingLastPathComponent().resolvingSymlinksInPath().path == root.appendingPathComponent("House").resolvingSymlinksInPath().path }
        precondition(house.map { $0.url.lastPathComponent } == ["track2.wav", "track10.wav"])
        let flat = try FolderImport.scan(root, recursive: false, separatePlaylists: true)
        precondition(flat.count == 1 && flat[0].playlistName == "Music")
        let combined = try FolderImport.scan(root, recursive: true, separatePlaylists: false)
        precondition(combined.map(\.url) == recursive.map(\.url))
        precondition(combined.allSatisfy { $0.playlistName == "Music" })
        let empty = try FolderImport.scan(root.appendingPathComponent("Empty"), recursive: true, separatePlaylists: true)
        precondition(empty.isEmpty)
        let report = try FolderImport.scanReport(root, recursive: false, separatePlaylists: true)
        precondition(report.filesSeen == 2 && report.foldersSeen >= 3)
        precondition(report.extensions == ["mp3", "txt"])
        precondition(report.entriesSeen > report.filesSeen + report.foldersSeen)
        precondition(report.skippedHidden == 2 && report.skippedSymlinks == 2)
        precondition(report.skippedOutsideRoot == 0)
        let posixNames = try FolderImport.posixChildren(root).map(\.lastPathComponent).sorted()
        let foundationNames = try manager.contentsOfDirectory(atPath: root.path).sorted()
        precondition(posixNames == foundationNames)
        do { _ = try FolderImport.posixChildren(base.appendingPathComponent("Missing")); fatalError("Suppressed directory-read failure") }
        catch is POSIXError {}
        // Reproduce a provider remapping the selected URL to its cache root.
        // Valid children of the coordinator-supplied alias must not be dropped.
        let selectedAlias = base.appendingPathComponent("ProviderSelection")
        let remapped = try FolderImport.scanReport(selectedAlias, recursive: true, separatePlaylists: false) { directory in
            try FolderImport.listDirectory(directory == selectedAlias ? root : directory)
        }
        precondition(Set(remapped.items.map(\.relativePath)) == Set(recursive.map(\.relativePath)), "Provider URL aliases must preserve catalog-relative paths")
        precondition(Set(remapped.items.map(\.relativePath)) == Set(["root.MP3", "House/track10.wav", "House/track2.wav", "Other/House/track.aiff"]))
        precondition(remapped.coordinatedRootChanged)
        precondition(remapped.items.count == recursive.count)
        precondition(remapped.items.allSatisfy { $0.playlistName == "ProviderSelection" })
        precondition(remapped.skippedOutsideRoot == 0)
        let canceled = Task.detached { () throws -> [FolderImport.Item] in
            while !Task.isCancelled { await Task.yield() }
            return try FolderImport.scan(root, recursive: true, separatePlaylists: true)
        }
        canceled.cancel()
        do { _ = try await canceled.value; fatalError("Ignored cancellation") }
        catch is CancellationError {}
        if CommandLine.arguments.count > 1 {
            let actual = try FolderImport.scanReport(URL(fileURLWithPath: CommandLine.arguments[1]), recursive: true, separatePlaylists: true)
            print("READ-ONLY SCAN: \(actual.items.count) audio candidates, \(actual.filesSeen) files, \(actual.foldersSeen) folders; extensions: \(actual.extensions.sorted().joined(separator: ", "))")
        }
        print("PASS: recursive and flat folder scans, combined names, same-name folder isolation, natural order, non-audio/hidden/package exclusions, symlink escape/loop rejection, empty folders and cancellation")
    }
}
