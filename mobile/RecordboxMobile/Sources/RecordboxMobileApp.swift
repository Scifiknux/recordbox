import SwiftUI
import Combine
import UniformTypeIdentifiers

@main struct RecordboxMobileApp: App {
    @StateObject private var store = LibraryStore()
    @StateObject private var player = PreviewPlayer()
    var body: some Scene {
        WindowGroup {
            WorkspaceView()
                .environmentObject(store)
                .environmentObject(player)
                .tint(Theme.accent)
                .preferredColorScheme(.dark)
        }
    }
}

enum Theme {
    static let accent = Color(red: 0.40, green: 0.90, blue: 0.75)
    static let surface = Color(red: 0.10, green: 0.13, blue: 0.17)
    static let bg = Color(red: 0.055, green: 0.075, blue: 0.10)
}

private enum Destination: Hashable {
    case library
    case playlist(UUID)
}

private struct XMLDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.xml] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

@MainActor private final class WorkspaceState: ObservableObject {
    @Published var destination: Destination? = .library
    @Published var columnVisibility: NavigationSplitViewVisibility = .automatic
    @Published var search = ""
    @Published var name = ""
    @Published var namePrompt = false
    @Published var renameID: UUID?
    @Published var deleteCandidate: Playlist?
    @Published var trackEditor: Track?
    @Published var addTracksID: UUID?
    @Published var importOpen = false
    @Published var syncOpen = false
    @Published var attachTrackID: UUID?
    @Published var exportOpen = false
    @Published var exportDocument = XMLDocument(data: Data())
    @Published var exportName = "Playlist"
    @Published var skippedTracks = 0
    @Published var confirmPartialExport = false
    @Published var sort: Sort = .original

    enum Sort: String, CaseIterable {
        case original = "Playlist order", title = "Title", artist = "Artist", bpm = "BPM", key = "Key"
    }
}

struct WorkspaceView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var player: PreviewPlayer
    @StateObject private var ui = WorkspaceState()

    private var playlist: Playlist? {
        guard case let .playlist(id) = ui.destination else { return nil }
        return store.library.playlists.first { $0.id == id }
    }
    private var collection: [Track] {
        playlist.map { store.library.tracks(in: $0) } ?? store.library.tracks
    }
    private var visible: [Track] {
        let tracks = collection.filter { $0.matches(ui.search) }
        switch ui.sort {
        case .original: return tracks
        case .title: return tracks.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .artist: return tracks.sorted { $0.artist.localizedStandardCompare($1.artist) == .orderedAscending }
        case .bpm: return tracks.sorted { ($0.bpm ?? .infinity) < ($1.bpm ?? .infinity) }
        case .key: return tracks.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $ui.columnVisibility) {
            List(selection: $ui.destination) {
                Section("Library") {
                    Label("All Tracks", systemImage: "waveform").tag(Destination.library)
                }
                Section {
                    ForEach(store.library.playlists) { item in
                        HStack {
                            Image(systemName: "music.note.list").foregroundStyle(Theme.accent)
                            Text(item.name).lineLimit(1)
                            Spacer()
                            Text("\(item.trackIDs.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .tag(Destination.playlist(item.id))
                        .contextMenu {
                            Button("Rename", systemImage: "pencil") { ui.renameID = item.id; ui.name = item.name; ui.namePrompt = true }
                            Button("Delete playlist", systemImage: "trash", role: .destructive) { ui.deleteCandidate = item }
                        }
                    }
                    Button {
                        ui.renameID = nil; ui.name = ""; ui.namePrompt = true
                    } label: { Label("New Playlist", systemImage: "plus.circle") }
                } header: { Text("Playlists") }
                Section {
                    Button { ui.syncOpen = true } label: { Label("Desktop Sync", systemImage: "arrow.triangle.2.circlepath") }
                    Button { ui.attachTrackID = nil; ui.importOpen = true } label: { Label("Import files", systemImage: "square.and.arrow.down") }
                    if store.library.tracks.isEmpty { Button("Load example tracks", systemImage: "sparkles") { store.addExamples() } }
                }
            }
            .navigationTitle("Recordbox")
            .toolbar { ToolbarItem(placement: .topBarTrailing) {
                Button { ui.attachTrackID = nil; ui.importOpen = true } label: { Image(systemName: "square.and.arrow.down") }.accessibilityLabel("Import audio or XML")
            } }
            .navigationSplitViewColumnWidth(min: 245, ideal: 280)
        } detail: {
            NavigationStack {
                VStack(spacing: 0) {
                    header
                    if visible.isEmpty {
                        ContentUnavailableView {
                            Label(ui.search.isEmpty ? "No Tracks" : "No Matches", systemImage: ui.search.isEmpty ? "music.note" : "magnifyingglass")
                        } description: {
                            Text(ui.search.isEmpty ? "Import your collection or audio files to start preparing a set." : "Try a different track, artist, key or BPM.")
                        } actions: {
                            if ui.search.isEmpty {
                                Button("Sync Desktop") { ui.syncOpen = true }.buttonStyle(.borderedProminent)
                                Button("Import Files") { ui.attachTrackID = nil; ui.importOpen = true }.buttonStyle(.bordered)
                            }
                        }
                    } else { tracksList }
                    if let current = player.track {
                        HStack {
                            Image(systemName: "waveform.circle.fill").font(.title2).foregroundStyle(Theme.accent)
                            VStack(alignment: .leading) {
                                Text(current.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(current.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button { player.toggle(current, url: store.audioURL(current)) } label: {
                                Image(systemName: player.playing ? "pause.fill" : "play.fill").padding(10)
                            }.accessibilityLabel(player.playing ? "Pause" : "Play")
                        }
                        .padding(.horizontal, 18).padding(.vertical, 10).background(.ultraThinMaterial)
                    }
                }
                .background(Theme.bg)
                .navigationTitle(playlist?.name ?? "Collection")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $ui.search, prompt: "Tracks, artists, BPM, key")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Picker("Sort", selection: $ui.sort) { ForEach(WorkspaceState.Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                            Button("Desktop Sync", systemImage: "arrow.triangle.2.circlepath") { ui.syncOpen = true }
                            Button("Import files", systemImage: "square.and.arrow.down") { ui.attachTrackID = nil; ui.importOpen = true }
                            if let playlist {
                                Button("Add tracks", systemImage: "plus") { ui.addTracksID = playlist.id }
                                Button("Rename playlist", systemImage: "pencil") { ui.renameID = playlist.id; ui.name = playlist.name; ui.namePrompt = true }
                                Button("Export playlist XML", systemImage: "square.and.arrow.up") { prepareExport(playlist) }
                                Button("Delete playlist", systemImage: "trash", role: .destructive) { ui.deleteCandidate = playlist }
                            } else {
                                Button("New playlist", systemImage: "music.note.list") { ui.renameID = nil; ui.name = ""; ui.namePrompt = true }
                            }
                            if store.library.tracks.isEmpty { Button("Load example tracks", systemImage: "sparkles") { store.addExamples() } }
                        } label: { Image(systemName: "ellipsis.circle").font(.title3) }.accessibilityLabel("Library actions")
                    }
                    if playlist != nil && ui.sort == .original && ui.search.isEmpty { ToolbarItem(placement: .topBarLeading) { EditButton() } }
                }
            }
        }
        .onChange(of: ui.destination) { _, _ in ui.search = ""; ui.sort = .original }
        .fileImporter(isPresented: $ui.importOpen, allowedContentTypes: ui.attachTrackID == nil ? [.audio, .xml] : [.audio], allowsMultipleSelection: ui.attachTrackID == nil) { result in
            switch result {
            case .success(let urls):
                let attachID = ui.attachTrackID
                ui.attachTrackID = nil
                Task {
                    if let attachID, let url = urls.first { await store.attachAudio(url, to: attachID) }
                    else { await store.importFiles(urls) }
                }
            case .failure(let error): store.error = error.localizedDescription
            }
        }
        .fileExporter(isPresented: $ui.exportOpen, document: ui.exportDocument, contentType: .xml, defaultFilename: ui.exportName) { result in
            if case .failure(let error) = result { store.error = error.localizedDescription }
        }
        .confirmationDialog("Export available tracks?", isPresented: $ui.confirmPartialExport, titleVisibility: .visible) {
            Button("Export XML") { ui.exportOpen = true }
        } message: { Text("\(ui.skippedTracks) track(s) have no desktop file location and will be omitted. Cues and beat grids are not included in this version.") }
        .alert(ui.renameID == nil ? "New Playlist" : "Rename Playlist", isPresented: $ui.namePrompt) {
            TextField("Playlist name", text: $ui.name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { saveName() }.disabled(ui.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("Delete playlist?", isPresented: Binding(get: { ui.deleteCandidate != nil }, set: { if !$0 { ui.deleteCandidate = nil } })) {
            Button("Cancel", role: .cancel) { ui.deleteCandidate = nil }
            Button("Delete", role: .destructive) {
                if let item = ui.deleteCandidate {
                    store.change { $0.playlists.removeAll { $0.id == item.id } }
                    if ui.destination == .playlist(item.id) { ui.destination = .library }
                }
                ui.deleteCandidate = nil
            }
        } message: { Text("Tracks and audio files remain in your library.") }
        .alert("Recordbox", isPresented: Binding(get: { store.error != nil || player.error != nil }, set: { if !$0 { store.error = nil; player.error = nil } })) {
            Button("OK") { store.error = nil; player.error = nil }
        } message: { Text(store.error ?? player.error ?? "") }
        .sheet(isPresented: $ui.syncOpen) { DesktopSyncView() }
        .sheet(item: $ui.trackEditor) { track in TrackEditor(track: track) }
        .sheet(isPresented: Binding(get: { ui.addTracksID != nil }, set: { if !$0 { ui.addTracksID = nil } })) {
            if let id = ui.addTracksID { TrackPicker(playlistID: id) }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(playlist?.name ?? "All Tracks").font(.system(size: 30, weight: .bold, design: .rounded)).lineLimit(2)
                    Text("\(collection.count) tracks  •  \(durationText)")
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                if let id = playlist?.id {
                    Button { ui.addTracksID = id } label: {
                        Image(systemName: "plus").font(.headline).padding(9)
                    }.buttonStyle(.borderedProminent).accessibilityLabel("Add tracks")
                } else {
                    Button { ui.attachTrackID = nil; ui.importOpen = true } label: {
                        Image(systemName: "square.and.arrow.down").font(.headline).padding(9)
                    }.buttonStyle(.borderedProminent).accessibilityLabel("Import files")
                }
            }
            if store.importing { ProgressView("Importing…").font(.caption) }
            HStack(spacing: 8) {
                Label("Local library", systemImage: "internaldrive").font(.caption.weight(.medium))
                Spacer()
                Text(ui.sort.rawValue).font(.caption).foregroundStyle(.secondary)
            }.foregroundStyle(Theme.accent)
        }
        .padding(18)
        .background(Theme.surface)
    }
    private var durationText: String {
        let seconds = collection.reduce(0.0) { $0 + $1.duration }
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "—" }
        let minutes = Int(seconds) / 60
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
    private var tracksList: some View {
        List {
            ForEach(Array(visible.enumerated()), id: \.offset) { _, track in
                HStack(spacing: 12) {
                    Button {
                        player.toggle(track, url: store.audioURL(track))
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12).fill(Theme.surface).frame(width: 46, height: 46)
                            Image(systemName: player.track?.id == track.id && player.playing ? "pause.fill" :
                                    (store.audioURL(track) == nil ? "music.note" : "play.fill"))
                                .foregroundStyle(store.audioURL(track) == nil ? Color.secondary : Theme.accent)
                        }
                    }.buttonStyle(.plain).accessibilityLabel("Preview \(track.title)")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title).font(.headline).lineLimit(1)
                        Text(track.artist.isEmpty ? "Unknown artist" : track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if !track.genre.isEmpty { Text(track.genre).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(track.bpmLabel).font(.subheadline.weight(.semibold).monospacedDigit())
                        Text(track.durationLabel).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Text(track.key.isEmpty ? "—" : track.key).font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(Theme.accent).frame(minWidth: 34).padding(6)
                        .background(Theme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                    Menu {
                        Button("Edit details", systemImage: "slider.horizontal.3") { ui.trackEditor = track }
                        if store.audioURL(track) == nil {
                            Button("Attach audio file", systemImage: "link") { ui.attachTrackID = track.id; ui.importOpen = true }
                        }
                        Menu("Add to playlist", systemImage: "text.badge.plus") {
                            if store.library.playlists.isEmpty { Button("Create a playlist first") { ui.renameID = nil; ui.name = ""; ui.namePrompt = true } }
                            ForEach(store.library.playlists) { item in
                                Button(item.name) { store.change { $0.add(track.id, to: item.id) } }
                            }
                        }
                        if let playlist {
                            Button("Remove from playlist", systemImage: "minus.circle", role: .destructive) {
                                store.change { library in
                                    if let i = library.playlists.firstIndex(where: { $0.id == playlist.id }) {
                                        library.playlists[i].trackIDs.removeAll { $0 == track.id }
                                    }
                                }
                            }
                        }
                    } label: { Image(systemName: "ellipsis").padding(.vertical, 8) }
                    .accessibilityLabel("Actions for \(track.title)")
                }
                .contentShape(Rectangle()).onTapGesture { ui.trackEditor = track }
                .listRowBackground(Theme.bg)
            }
            .onMove { offsets, target in
                if let id = playlist?.id, ui.search.isEmpty, ui.sort == .original {
                    store.change { $0.move(in: id, from: offsets, to: target) }
                }
            }
            .moveDisabled(playlist == nil || !ui.search.isEmpty || ui.sort != .original)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func saveName() {
        let clean = ui.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if let id = ui.renameID {
            store.change { library in if let index = library.playlists.firstIndex(where: { $0.id == id }) { library.playlists[index].name = clean } }
        } else {
            var created: UUID?
            store.change { created = $0.addPlaylist(clean) }
            if let created, store.library.playlists.contains(where: { $0.id == created }) { ui.destination = .playlist(created) }
        }
    }

    private func prepareExport(_ playlist: Playlist) {
        let (data, omitted) = CollectionXML.write(playlist: playlist, library: store.library)
        ui.exportName = playlist.name.replacingOccurrences(of: "/", with: "-")
        ui.exportDocument = XMLDocument(data: data)
        ui.skippedTracks = omitted
        // Always confirm the limits so metadata-only XML is not mistaken for a full backup.
        ui.confirmPartialExport = true
    }
}

@MainActor private final class PickerState: ObservableObject {
    @Published var search = ""
    @Published var selected: Set<UUID> = []
}

struct TrackPicker: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let playlistID: UUID
    @StateObject private var ui = PickerState()
    private var candidates: [Track] {
        let existing = Set(store.library.playlists.first(where: { $0.id == playlistID })?.trackIDs ?? [])
        return store.library.tracks.filter { !existing.contains($0.id) && $0.matches(ui.search) }
    }

    var body: some View {
        NavigationStack {
            List(candidates) { track in
                Button { if ui.selected.contains(track.id) { ui.selected.remove(track.id) } else { ui.selected.insert(track.id) } } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(track.title).foregroundStyle(.primary)
                            Text(track.artist).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: ui.selected.contains(track.id) ? "checkmark.circle.fill" : "circle")
                    }
                }.buttonStyle(.plain)
            }
            .searchable(text: $ui.search)
            .navigationTitle("Add Tracks")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add (\(ui.selected.count))") {
                        let ordered = store.library.tracks.filter { ui.selected.contains($0.id) }
                        store.change { library in for track in ordered { library.add(track.id, to: playlistID) } }
                        dismiss()
                    }.disabled(ui.selected.isEmpty)
                }
            }
        }
    }
}

@MainActor private final class EditorState: ObservableObject {
    @Published var track: Track
    @Published var tempo: String
    init(track: Track) { self.track = track; self.tempo = track.bpm.map { String($0) } ?? "" }
}

struct TrackEditor: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var ui: EditorState
    init(track: Track) { _ui = StateObject(wrappedValue: EditorState(track: track)) }
    var body: some View {
        NavigationStack {
            Form {
                Section("Track") {
                    TextField("Title", text: $ui.track.title)
                    TextField("Artist", text: $ui.track.artist)
                    TextField("Album", text: $ui.track.album)
                    TextField("Genre", text: $ui.track.genre)
                }
                Section("Preparation") {
                    TextField("BPM", text: $ui.tempo).keyboardType(.decimalPad)
                    TextField("Musical key", text: $ui.track.key).textInputAutocapitalization(.characters)
                    Stepper("Rating: \(ui.track.rating) / 5", value: $ui.track.rating, in: 0...5)
                    TextField("Mixing notes", text: $ui.track.notes, axis: .vertical).lineLimit(3...6)
                }
                Section("Media") {
                    LabeledContent("Duration", value: ui.track.durationLabel)
                    LabeledContent("Audio", value: store.audioURL(ui.track) == nil ? "Not downloaded" : "On device")
                    if ui.track.sourceLocation != nil { Text("Desktop file location retained for XML export.").font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Track Details")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        ui.track.bpm = Double(ui.tempo).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                        store.change { library in
                            if let index = library.tracks.firstIndex(where: { $0.id == ui.track.id }) { library.tracks[index] = ui.track }
                        }
                        dismiss()
                    }.disabled(ui.track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                               (!ui.tempo.isEmpty && !(Double(ui.tempo).map { $0.isFinite && $0 > 0 } ?? false)))
                }
            }
        }
    }
}
