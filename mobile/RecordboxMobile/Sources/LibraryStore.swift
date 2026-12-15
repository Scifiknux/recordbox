import SwiftUI
import Combine
import AVFoundation
import UniformTypeIdentifiers

@MainActor final class LibraryStore: ObservableObject {
    @Published private(set) var library = Library()
    @Published var error: String?
    @Published private(set) var importing = false
    private let root: URL
    private var file: URL { root.appendingPathComponent("library.json") }
    private var audioFolder: URL { root.appendingPathComponent("Audio", isDirectory: true) }
    private var ready = false

    init() {
        let manager = FileManager.default
        root = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RecordboxMobile", isDirectory: true)
        do {
            try manager.createDirectory(at: audioFolder, withIntermediateDirectories: true)
            if manager.fileExists(atPath: file.path) {
                library = try JSONDecoder().decode(Library.self, from: Data(contentsOf: file))
            }
            ready = true
        } catch { self.error = "Unable to open library: \(error.localizedDescription). Existing data will not be overwritten." }
    }

    func change(_ update: (inout Library) -> Void) {
        guard ready else { error = "Library is unavailable. Existing data is protected."; return }
        var next = library
        update(&next)
        do {
            try JSONEncoder().encode(next).write(to: file, options: .atomic)
            library = next
        } catch { self.error = "Could not save: \(error.localizedDescription)" }
    }

    func applyDesktopSnapshot(_ snapshot: SyncManifest) throws -> SyncReport {
        guard ready, !importing else { throw CocoaError(.fileWriteUnknown) }
        var next = library
        let report = try next.pull(snapshot)
        // Persist data and merge baseline in one atomic replacement.
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        library = next
        return report
    }

    func addExamples() { change { $0.merge(.example) } }
    func audioURL(_ track: Track) -> URL? {
        guard let name = track.localFile, name == URL(fileURLWithPath: name).lastPathComponent else { return nil }
        let url = audioFolder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Attach a user-selected audio file to an existing metadata-only track.
    func attachAudio(_ url: URL, to trackID: UUID) async {
        guard ready, !importing, library.tracks.contains(where: { $0.id == trackID }) else { return }
        importing = true
        defer { importing = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let filename = UUID().uuidString + "." + url.pathExtension.lowercased()
        let destination = audioFolder.appendingPathComponent(filename)
        do {
            try FileManager.default.copyItem(at: url, to: destination)
            let asset = AVURLAsset(url: destination)
            let duration = try await asset.load(.duration).seconds
            guard try await asset.load(.isPlayable) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            change { library in
                guard let i = library.tracks.firstIndex(where: { $0.id == trackID }) else { return }
                library.tracks[i].localFile = filename
                if duration.isFinite && duration > 0 { library.tracks[i].duration = duration }
            }
            if !library.tracks.contains(where: { $0.id == trackID && $0.localFile == filename }) {
                try? FileManager.default.removeItem(at: destination)
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            self.error = "Could not attach audio: \(error.localizedDescription)"
        }
    }

    func importFiles(_ urls: [URL]) async {
        guard !importing, ready else { return }
        importing = true
        defer { importing = false }
        var failures: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                if url.pathExtension.lowercased() == "xml" {
                    let imported = try CollectionXML.read(Data(contentsOf: url))
                    change { $0.merge(imported) }
                } else {
                    let filename = UUID().uuidString + "." + url.pathExtension.lowercased()
                    let destination = audioFolder.appendingPathComponent(filename)
                    try FileManager.default.copyItem(at: url, to: destination)
                    do {
                        let asset = AVURLAsset(url: destination)
                        let metadata = try await asset.load(.commonMetadata)
                        let duration = try await asset.load(.duration).seconds
                        func value(_ identifier: AVMetadataIdentifier) async -> String {
                            guard let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier).first else { return "" }
                            return (try? await item.load(.stringValue)) ?? ""
                        }
                        let title = await value(.commonIdentifierTitle)
                        let artist = await value(.commonIdentifierArtist)
                        let album = await value(.commonIdentifierAlbumName)
                        let track = Track(title: title.isEmpty ? url.deletingPathExtension().lastPathComponent : title,
                                          artist: artist, album: album, duration: duration.isFinite ? max(duration, 0) : 0,
                                          localFile: filename)
                        change { $0.tracks.append(track) }
                        if !library.tracks.contains(where: { $0.id == track.id }) {
                            try? FileManager.default.removeItem(at: destination)
                            failures.append(url.lastPathComponent)
                        }
                    } catch {
                        try? FileManager.default.removeItem(at: destination)
                        throw error
                    }
                }
            } catch { failures.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        if !failures.isEmpty { error = failures.joined(separator: "\n") }
    }
}

@MainActor final class PreviewPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var playing = false
    @Published private(set) var track: Track?
    @Published var error: String?
    private var player: AVAudioPlayer?

    func toggle(_ candidate: Track, url: URL?) {
        guard let url else { error = "Import a local audio file to preview this track."; return }
        do {
            if track?.id == candidate.id, let player {
                if player.isPlaying { player.pause(); playing = false }
                else {
                    try AVAudioSession.sharedInstance().setCategory(.playback)
                    try AVAudioSession.sharedInstance().setActive(true)
                    playing = player.play()
                }
                return
            }
            player?.stop()
            playing = false
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            let next = try AVAudioPlayer(contentsOf: url)
            next.delegate = self
            player = next
            track = candidate
            playing = next.play()
        } catch { playing = false; self.error = error.localizedDescription }
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            if self.player?.isPlaying != true { self.playing = false }
        }
    }
}
