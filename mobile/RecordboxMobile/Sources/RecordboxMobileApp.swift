import SwiftUI
import Combine
import UniformTypeIdentifiers

@main struct RecordboxMobileApp: App {
    @UIApplicationDelegateAdaptor(AppOrientationDelegate.self) private var appDelegate
    @StateObject private var store = LibraryStore()
    @StateObject private var player = PreviewPlayer()
    var body: some Scene {
        WindowGroup {
            WorkspaceView()
                .environmentObject(store)
                .environmentObject(player)
                .tint(Theme.accent)
                .preferredColorScheme(.dark)
                .background(ManualAnalysisPrompt(store:store).frame(width:0,height:0))
        }
    }
}

/// Present above the current Sync Manager sheet as well as the Library screen.
private struct ManualAnalysisPrompt:UIViewRepresentable {
    @ObservedObject var store:LibraryStore
    func makeCoordinator()->Coordinator { Coordinator() }
    func makeUIView(context:Context)->UIView { let view=UIView();view.isUserInteractionEnabled=false;return view }
    func updateUIView(_ view:UIView,context:Context) { context.coordinator.update(store,view:view) }
    @MainActor final class Coordinator {
        private weak var alert:UIAlertController?
        private var showing:UUID?
        func update(_ store:LibraryStore,view:UIView) {
            guard let decision=store.manualAnalysisDecision else { alert?.dismiss(animated:false);showing=nil;return }
            guard showing != decision.offer.id else { return }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.2) { [weak self,weak view] in
                guard let self,let view,store.manualAnalysisDecision?.offer.id==decision.offer.id,self.showing != decision.offer.id else { return }
                guard var top=view.window?.rootViewController else { self.update(store,view:view);return }
                while let presented=top.presentedViewController { top=presented }
                guard !(top is UIAlertController),!top.isBeingDismissed,!top.isBeingPresented else { self.update(store,view:view);return }
                let prompt=UIAlertController(title:"Replace manual BPM and beatgrids?",message:"USB analysis differs from your manual edits for \(decision.offer.manualAnalysisTitles.count) track(s): \(decision.offer.manualAnalysisTitles.prefix(3).joined(separator:", ")). Choose which BPM/grid to keep; other selected USB updates will still sync.",preferredStyle:.alert)
                prompt.addAction(UIAlertAction(title:"Use USB Analysis",style:.destructive) { _ in Task { await store.applyUSBUpdates(decision.offer,profile:decision.profile,replaceManual:true) } })
                prompt.addAction(UIAlertAction(title:"Keep My Manual Edits",style:.default) { _ in Task { await store.applyUSBUpdates(decision.offer,profile:decision.profile,replaceManual:false) } })
                prompt.addAction(UIAlertAction(title:"Later",style:.cancel) { _ in store.manualAnalysisDecision=nil })
                self.showing=decision.offer.id;self.alert=prompt;top.present(prompt,animated:true)
            }
        }
    }
}

@MainActor final class AppOrientationDelegate:NSObject,UIApplicationDelegate {
    func application(_ application:UIApplication,supportedInterfaceOrientationsFor window:UIWindow?)->UIInterfaceOrientationMask { AppOrientation.mask }
}
@MainActor private enum AppOrientation {
    static var mask:UIInterfaceOrientationMask = .portrait
    static func update(practice:Bool) {
        mask=practice ? .allButUpsideDown : .portrait
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                var controller=window.rootViewController
                while let current=controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller=current.presentedViewController
                }
            }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations:mask))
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
    case playlists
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
    @Published var destination: Destination? = .playlists
    @Published var columnVisibility: NavigationSplitViewVisibility = .automatic
    @Published var search = ""
    @Published var name = ""
    @Published var namePrompt = false
    @Published var renameID: UUID?
    @Published var deleteCandidate: Playlist?
    @Published var pendingRemovalIDs: Set<UUID> = []
    @Published var selectedTrackIDs: Set<UUID> = []
    @Published var selectionMode = false
    @Published var showSelectedPlaylistPicker = false
    @Published var removalPlaylistID: UUID?
    @Published var trackEditor: Track?
    @Published var addTracksID: UUID?
    @Published var importOpen = false
    @Published var importChoices = false
    @Published var openingUSB = false
    @Published var folderOptions = false
    @Published var musicFolderPicker = false
    @Published var openingMusicFolder = false
    @Published var includeSubfolders = true
    @Published var separateFolderPlaylists = true
    @Published var syncOpen = false
    @Published var usbTransferOpen = false
    @Published var attachTrackID: UUID?
    @Published var exportOpen = false
    @Published var exportDocument = XMLDocument(data: Data())
    @Published var exportName = "Playlist"
    @Published var skippedTracks = 0
    @Published var confirmPartialExport = false
    @Published var sort = TrackSort()

}

struct WorkspaceView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var player: PreviewPlayer
    @StateObject private var ui = WorkspaceState()
    @FocusState private var searchFocused:Bool
    @State private var reordering = false
    @State private var lastHoldEnd: TimeInterval = 0
    @AppStorage("library.lastCollection") private var lastCollection=""
    @State private var practiceMode=false
    @State private var pendingReorder:UUID?

    private func openDrive() {
        if store.usbName != nil { ui.usbTransferOpen=true; return }
        ui.openingMusicFolder = false
        ui.attachTrackID = nil
        ui.openingUSB = true
        ui.importOpen = true
    }
    private func importTracks() { ui.importChoices = true }
    private func importFiles() {
        ui.openingMusicFolder = false
        ui.openingUSB = false
        ui.attachTrackID = nil
        ui.importOpen = true
    }
    private func disconnectDrive() {
        guard !store.importing else { return }
        player.stop()
        store.disconnectUSB()
        ui.destination = .library
    }
    private var usbSyncButton:some View {
        Button { ui.usbTransferOpen=true } label: {
            Image(systemName:"externaldrive.connected.to.line.below")
                .foregroundStyle(store.usbName == nil ? Color.gray : Theme.accent)
                .frame(width:44,height:44)
                .background(.regularMaterial,in:Circle())
                .contentShape(Circle())
        }.buttonStyle(.plain)
        .accessibilityLabel(store.usbName.map { "USB Sync Manager [\($0)]" } ?? "USB Sync Manager · No USB detected")
    }
    private var playlist: Playlist? {
        guard case let .playlist(id) = ui.destination else { return nil }
        return store.library.playlists.first { $0.id == id }
    }
    private var collection: [Track] {
        playlist.map { store.library.tracks(in: $0) } ?? store.library.tracks
    }
    private var browserPlace:BrowserPlace {
        BrowserPlace(owner:"export",collection:playlist?.id.uuidString ?? "all")
    }
    private var visible: [Track] {
        let tracks = collection.filter { $0.matches(ui.search) }
        return ui.sort.apply(tracks)
    }

    var body: some View {
        NavigationStack {
                VStack(spacing: 0) {
                    header
                    if practiceMode { PracticeView { practiceMode = false } }
                    else if !ui.search.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && playlist == nil { librarySearchResults }
                    else if ui.destination == .playlists || ui.destination == nil { playlistBrowser }
                    else if visible.isEmpty {
                        ContentUnavailableView {
                            Label(ui.search.isEmpty ? "No Tracks" : "No Matches", systemImage: ui.search.isEmpty ? "music.note" : "magnifyingglass")
                        } description: {
                            Text(ui.search.isEmpty ? (playlist == nil ? "Import music to begin preparing your library." : "Choose tracks from your library or add new music to this playlist.") : "Try a different track, artist, key or BPM.")
                        } actions: {
                            if ui.search.isEmpty {
                                if let playlist {
                                    Button("Choose from Library") { ui.addTracksID=playlist.id }.buttonStyle(.borderedProminent)
                                    Button("Add new", action: importTracks).buttonStyle(.bordered).disabled(store.importing)
                                } else {
                                    Button("Import Music", action: importTracks).buttonStyle(.borderedProminent).disabled(store.importing)
                                }
                            }
                        }
                    } else { tracksList }
                }
                // Reserve list space without raising the overlay's own bottom safe area.
                .padding(.bottom, !practiceMode && player.track != nil ? 150 : 0)
                .simultaneousGesture(TapGesture().onEnded { searchFocused=false })
                .background(Theme.bg)
                .navigationTitle(ui.destination == .playlists ? "Library" : (playlist?.name ?? "All Tracks"))
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if !practiceMode {
                    LibrarySearchField(query:$ui.search,focused:$searchFocused)
                    }
                }
                .toolbar(!practiceMode && ui.trackEditor == nil ? .visible : .hidden, for: .navigationBar)
                .navigationBarBackButtonHidden(true)
                .toolbar {
                    ToolbarItem(placement:.topBarLeading) {
                        HStack(spacing:12) {
                            if playlist != nil || ui.destination == .library {
                                Button { ui.destination = .playlists } label: { Image(systemName:"chevron.left") }.accessibilityLabel("Back to Library")
                            }
                            if playlist == nil && ui.destination != .library {
                            Menu {
                                Button("Export",systemImage:"externaldrive") { practiceMode=false }
                                Button("Practice",systemImage:"headphones") { player.stop(); practiceMode=true }
                            } label: { HStack(spacing:4) { Text(practiceMode ? "Practice" : "Export");Image(systemName:"chevron.down").font(.caption2) }.font(.subheadline) }
                            }
                        }
                    }
                    if !practiceMode {
                        if #available(iOS 26.0, *) {
                            ToolbarSpacer(.fixed,placement:.topBarLeading)
                            ToolbarItem(placement:.topBarLeading) { usbSyncButton }.sharedBackgroundVisibility(.hidden)
                        } else {
                            ToolbarItem(placement:.topBarLeading) { usbSyncButton }
                        }
                    }
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 2) {
                            Text(ui.destination == .playlists ? "Library" : (playlist?.name ?? "All Tracks")).font(.headline).lineLimit(1)
                            Text(ui.destination == .playlists ? "\(store.library.playlists.count) playlists" : "\(collection.count) tracks · \(durationText)")
                                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    ToolbarItem(placement:.topBarTrailing) {
                        Menu {
                            Button("New Playlist",systemImage:"music.note.list") { ui.renameID=nil;ui.name="";ui.namePrompt=true }
                            Button("Import Music",systemImage:"square.and.arrow.down",action:importTracks).disabled(store.importing)
                        } label: { Image(systemName:"plus") }.accessibilityLabel("Add playlist or music")
                    }
                }
        }
        .overlay {
            GeometryReader { geometry in
                if !practiceMode, let current=ui.trackEditor ?? player.track {
                    let track=store.library.tracks.first { $0.id==current.id } ?? current
                    ExpandingTrackCard(track:track,availableHeight:geometry.size.height,topEdge:geometry.frame(in:.global).minY,expanded:Binding(
                        get:{ ui.trackEditor != nil },
                        set:{ value in searchFocused=false;ui.trackEditor=value ? track : nil }
                    ))
                    .id(track.id)
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottom)
                }
            }
        }
        .onChange(of: store.library.tracks) { _, tracks in
            if let current = player.track, let track = tracks.first(where: { $0.id == current.id }) {
                player.refreshWaveform(track, url: store.audioURL(track))
            }
        }
        .confirmationDialog("Import music",isPresented: $ui.importChoices,titleVisibility: .visible) {
            Button("Choose files") { importFiles() }
            Button("Choose folder") { ui.folderOptions = true }
            Button("Cancel",role: .cancel) {}
        }
        .onChange(of:practiceMode,initial:true) { _,practice in
            AppOrientation.update(practice:practice)
            if !practice {
                if lastCollection=="all" { ui.destination = .library }
                else if let id=UUID(uuidString:lastCollection), store.library.playlists.contains(where:{ $0.id==id }) {
                    ui.destination = .playlist(id)
                }
            }
        }
        .onChange(of: ui.destination) { _, destination in
            if case .playlist(let id) = destination { lastCollection=id.uuidString }
            if destination == .library { lastCollection="all" }
            ui.search = ""
            ui.sort = pendingReorder == nil ? browserPlace.sort() : TrackSort()
            reordering = pendingReorder != nil && playlist?.id == pendingReorder
            pendingReorder=nil; clearSelection()
        }
        .onChange(of:ui.sort) { _, sort in
            if !reordering { browserPlace.save(sort) }
        }
        .fileImporter(isPresented: $ui.importOpen, allowedContentTypes: ui.openingUSB || ui.openingMusicFolder ? [.folder] : (ui.attachTrackID == nil && store.usbName == nil && playlist == nil ? [.audio, .xml] : [.audio]), allowsMultipleSelection: !ui.openingUSB && !ui.openingMusicFolder && ui.attachTrackID == nil) { result in
            switch result {
            case .success(let urls):
                let destinationPlaylistID = playlist?.id
                let attachID = ui.attachTrackID
                let isUSB = ui.openingUSB
                let isMusicFolder = ui.openingMusicFolder
                let recursive = ui.includeSubfolders
                let separate = ui.separateFolderPlaylists
                let scopedURLs = urls.filter { $0.startAccessingSecurityScopedResource() }
                ui.openingMusicFolder = false
                ui.openingUSB = false
                ui.attachTrackID = nil
                Task {
                    defer { scopedURLs.forEach { $0.stopAccessingSecurityScopedResource() } }
                    if isUSB, let folder = urls.first {
                        await store.openUSB(folder)
                        if store.usbName != nil { ui.usbTransferOpen = true }
                        ui.destination = .library
                    } else if isMusicFolder, let folder = urls.first {
                        await store.importFolder(folder, recursive: recursive, separatePlaylists: separate, destinationPlaylistID: destinationPlaylistID)
                    } else if let attachID, let url = urls.first { await store.attachAudio(url, to: attachID) }
                    else { await store.importFiles(urls, destinationPlaylistID: destinationPlaylistID) }
                }
            case .failure(let error):
                ui.openingMusicFolder = false
                ui.openingUSB = false
                ui.attachTrackID = nil
                if (error as NSError).code != CocoaError.userCancelled.rawValue { store.error = error.localizedDescription }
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
                    // Clear presentation/navigation before publishing the smaller list.
                    ui.deleteCandidate = nil
                    if ui.destination == .playlist(item.id) { ui.destination = .playlists }
                    store.change { $0.playlists.removeAll { $0.id == item.id } }
                }
                ui.deleteCandidate = nil
            }
        } message: { Text("Tracks and audio files remain in your library.") }
        .alert("PrepDecks", isPresented: Binding(get: { !ui.usbTransferOpen && store.usbOutboundOffer == nil && (store.error != nil || player.error != nil) }, set: { if !$0 { store.error = nil; player.error = nil } })) {
            Button("OK") { store.error = nil; player.error = nil }
        } message: { Text(store.error ?? player.error ?? "") }
        .alert("PrepDecks", isPresented: Binding(get: { !ui.usbTransferOpen && store.usbOutboundOffer == nil && store.notice != nil }, set: { if !$0 { store.notice = nil } })) {
            Button("OK") { store.notice = nil }
        } message: { Text(store.notice ?? "") }
        .confirmationDialog("Remove selected tracks?", isPresented: Binding(get: { !ui.pendingRemovalIDs.isEmpty }, set: { if !$0 { ui.pendingRemovalIDs = [] } }), titleVisibility: .visible) {
            let ids = ui.pendingRemovalIDs
            if let playlistID = ui.removalPlaylistID {
                Button("Remove from this playlist", role: .destructive) {
                    store.change { $0.removeTracks(ids, from: playlistID) }
                    if !(store.library.playlists.first(where: { $0.id == playlistID })?.trackIDs.contains(where: { ids.contains($0) }) ?? false) { clearSelection() }
                    ui.pendingRemovalIDs = []
                }
            }
            Button("Remove from library", role: .destructive) {
                if let current = player.track, ids.contains(current.id) { player.stop() }
                store.change { $0.removeTracks(ids) }
                if !store.library.tracks.contains(where: { ids.contains($0.id) }) { clearSelection() }
                ui.pendingRemovalIDs = []
            }
            Button("Cancel", role: .cancel) { ui.pendingRemovalIDs = [] }
        } message: {
            Text("\(ui.pendingRemovalIDs.count) track(s). " + (store.usbName == nil
                 ? "Playlist removal keeps them in your library. Library removal also removes them from every playlist. Audio files are kept."
                 : "Changes affect the iPhone library. Existing USB audio and hardware databases are kept."))
        }
        .sheet(isPresented: $ui.folderOptions, onDismiss: {
            if ui.openingMusicFolder { ui.musicFolderPicker = true }
        }) {
            NavigationStack {
                Form {
                    Toggle("Include subfolders", isOn: $ui.includeSubfolders)
                    Picker("Playlists", selection: $ui.separateFolderPlaylists) {
                        Text("Each music folder").tag(true)
                        Text("One combined playlist").tag(false)
                    }
                    Text(ui.separateFolderPlaylists
                         ? "Each folder containing audio gets a playlist with that folder’s name. Tracks belong to their immediate folder’s playlist."
                         : "All imported tracks go into one playlist named after the selected folder.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text(store.usbName == nil
                         ? "Audio is copied into the app. Source files are kept."
                         : "Audio is copied into Recordbox Prep/Audio. Playlists are local preparation drafts; the CDJ database stays unchanged.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .navigationTitle("Import Music Folder")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { ui.openingMusicFolder = false; ui.folderOptions = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Choose Folder") {
                            ui.openingUSB = false
                            ui.attachTrackID = nil
                            ui.openingMusicFolder = true
                            ui.folderOptions = false
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $ui.musicFolderPicker) {
            MusicFolderPicker { folder in
                let recursive = ui.includeSubfolders
                let separate = ui.separateFolderPlaylists
                let destinationPlaylistID = playlist?.id
                let scoped = folder?.startAccessingSecurityScopedResource() == true
                // Start the import before releasing the picker presentation.
                Task { @MainActor in
                    defer { if scoped { folder?.stopAccessingSecurityScopedResource() } }
                    ui.musicFolderPicker = false
                    ui.openingMusicFolder = false
                    if let folder { await store.importFolder(folder, recursive: recursive, separatePlaylists: separate, destinationPlaylistID: destinationPlaylistID) }
                }
            }
        }
        .sheet(isPresented: $ui.syncOpen) { DesktopSyncView() }
        .onChange(of:store.usbOperationActive,initial:true) { _,active in SyncIdleTimer.update(active) }
        .task {
            while !Task.isCancelled {
                await store.reconnectKnownUSB()
                try? await Task.sleep(for:.seconds(5))
            }
        }
        .sheet(isPresented: $ui.usbTransferOpen) { USBSyncManagerView() }

        .sheet(isPresented: $ui.showSelectedPlaylistPicker) {
            PlaylistDestinationPicker(tracks: selectedTracks) { clearSelection() }
        }
        .fullScreenCover(isPresented: Binding(get: { ui.addTracksID != nil }, set: { if !$0 { ui.addTracksID = nil } })) {
            if let id = ui.addTracksID { TrackPicker(playlistID: id) }
        }
    }

    private var librarySearchResults:some View {
        let query=ui.search.trimmingCharacters(in:.whitespacesAndNewlines)
        let playlists=store.library.playlists.filter { $0.name.localizedStandardContains(query) }
        let tracks=ui.sort.apply(store.library.tracks.filter { $0.matches(query) })
        return List {
            if !playlists.isEmpty {
                Section("Playlists") {
                    ForEach(playlists) { item in
                        Button { searchFocused=false;ui.destination = .playlist(item.id) } label: {
                            HStack {
                                Image(systemName:"music.note.list").foregroundStyle(Theme.accent)
                                Text(item.name).foregroundStyle(.primary)
                                Spacer()
                                Text("\(item.trackIDs.count)").font(.caption).foregroundStyle(.secondary)
                                Image(systemName:"chevron.right").font(.caption)
                            }.frame(minHeight:48).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            if !tracks.isEmpty {
                Section {
                    ForEach(tracks) { track in
                        Button { searchFocused=false;ui.trackEditor=track } label: {
                            HStack(spacing:8) {
                                TrackArtwork(url:store.audioURL(track),size:44).frame(width:50,height:52)
                                LibraryTrackDetails(track:track)
                            }.contentShape(Rectangle()).foregroundStyle(.primary)
                        }.buttonStyle(.plain).contextMenu { trackActions(track) }
                    }
                } header: { TrackSortHeader(sort:$ui.sort) }
            }
            if playlists.isEmpty && tracks.isEmpty { Text("No matching playlists or tracks").foregroundStyle(.secondary) }
        }.listStyle(.plain).scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
    }

    private var playlistBrowser: some View {
        let playlists=store.library.playlists.filter { ui.search.isEmpty || $0.name.localizedStandardContains(ui.search) }
        return List {
            Section {
                Button { ui.destination = .library } label: {
                    HStack { Label("All Tracks",systemImage:"waveform");Spacer();Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary) }
                        .frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Section {
                ForEach(playlists) { item in
                    Button { ui.destination = .playlist(item.id) } label: {
                        LibraryPlaylistRow(item:item)
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing,allowsFullSwipe: false) { Button("Delete",systemImage: "trash",role: .destructive) { ui.deleteCandidate = item } }
                    .contextMenu {
                        Button("Add tracks",systemImage:"plus") { ui.addTracksID=item.id }
                        Button("Reorder tracks",systemImage:"arrow.up.arrow.down") { pendingReorder=item.id;ui.destination = .playlist(item.id) }
                        Button("Rename",systemImage: "pencil") { ui.renameID = item.id; ui.name = item.name; ui.namePrompt = true }
                        Button("Delete playlist",systemImage: "trash",role: .destructive) { ui.deleteCandidate = item }
                    }
                }
            }
        }
        // iOS collection-backed Lists can retain an outstanding swipe update
        // across an alert-driven deletion. Give each membership snapshot its own
        // host, so UIKit never applies an old row-count transaction to new data.
        // Renames/count/analysis changes keep this identity and scroll position.
        .id(playlists.map(\.id))
        .listStyle(.plain).scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)

    }

    private var header: some View {
        Group {
            if store.importing { USBOperationProgress(text:store.transferProgress.isEmpty ? "Working…" : store.transferProgress,fraction:store.transferFraction).padding(6) }
        }
    }
    private var durationText: String {
        let seconds = collection.reduce(0.0) { $0 + $1.duration }
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "—" }
        let minutes = Int(seconds) / 60
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
    private var tracksList: some View {
        let rows=visible
        return List {
            Section {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, track in
                trackRow(index: index, track: track).rememberRow(track.id)
            }
            .onMove { offsets, destination in
                guard canReorderTracks, let id = playlist?.id else { return }
                store.change { $0.move(in: id, from: offsets, to: destination) }
            }
            .moveDisabled(!canReorderTracks || !reordering)
            } header: {
                TrackSortHeader(sort:$ui.sort).disabled(reordering)
            }
        }
        .listStyle(.plain)
        .rememberList(ui.search.isEmpty && !reordering ? browserPlace:nil,tracks:rows)
        .environment(\.editMode, .constant(reordering ? .active : .inactive))
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) { if ui.selectionMode { Color.clear.frame(height: 58) } }
        .overlay(alignment: .top) { if ui.selectionMode { selectionBar.padding(.horizontal, 14).padding(.top, 7) } }
    }

    private func trackRow(index: Int, track: Track) -> some View {
                HStack(spacing: 8) {
                    if ui.selectionMode {
                        Button { handleTrackTap(track, thumbnail: false) } label: {
                        Image(systemName: ui.selectedTrackIDs.contains(track.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(ui.selectedTrackIDs.contains(track.id) ? Theme.accent : Color.secondary)
                            .font(.title3).frame(width: 24)
                            .accessibilityLabel(ui.selectedTrackIDs.contains(track.id) ? "Selected" : "Not selected")
                        }.buttonStyle(.borderless).frame(width: 32, height: 52)

                    }
                    Button { handleTrackTap(track, thumbnail: true) } label: {
                        TrackArtwork(url: store.audioURL(track), size: 44)
                            .overlay {
                                if player.track?.id == track.id {
                                    RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.65))
                                    Image(systemName: player.playing ? "pause.fill" : "play.fill")
                                        .font(.title3.bold()).foregroundStyle(.white)
                                }
                            }.frame(width: 50, height: 52).contentShape(Rectangle())
                    }.buttonStyle(.borderless)
                        .accessibilityLabel(player.track?.id == track.id && player.playing ? "Pause " + track.title : "Play " + track.title)
                    Button { handleTrackTap(track, thumbnail: false) } label: {
                    LibraryTrackDetails(track:track)
                    }.buttonStyle(.borderless).foregroundStyle(.primary)

                }
                .contentShape(Rectangle())
                .contextMenu { trackActions(track) }
                .accessibilityAction(named: "Open editor") { ui.trackEditor = track }
                .accessibilityAction(named: "Select track") { selectTrack(track) }
                .accessibilityAction(named: "Add to playlist") { selectTrack(track); ui.showSelectedPlaylistPicker = true }
                .accessibilityAction(named: "Remove track") { requestTrackRemoval(track) }
                .accessibilityAction(named: "Move up") { moveTrack(index, by: -1) }
                .accessibilityAction(named: "Move down") { moveTrack(index, by: 1) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if !ui.selectionMode {
                        Button(role: .destructive) { requestTrackRemoval(track) } label: { Image(systemName: "trash.fill") }
                            .tint(.red).accessibilityLabel("Remove " + track.title)
                    }
                }
                .listRowBackground(Group {
                    if player.track?.id == track.id {
                        TrackArtworkBackdrop(url: store.audioURL(track))
                            .overlay(Theme.accent.opacity(0.16)).allowsHitTesting(false)
                    } else { Theme.bg }
                })
                .overlay(alignment: .leading) {
                    if player.track?.id == track.id { Rectangle().fill(Theme.accent).frame(width: 3).padding(.vertical, 2).allowsHitTesting(false) }
                }
                .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 5, trailing: 12))
    }

    @ViewBuilder private func trackActions(_ track:Track) -> some View {
        if let playlist {
            Button("Remove from playlist",systemImage:"music.note.list",role:.destructive) { store.change { $0.removeTrack(track.id,from:playlist.id) } }
        }
        Button("Remove from library",systemImage:"trash",role:.destructive) {
            if player.track?.id == track.id { player.stop() }
            store.change { $0.removeTrack(track.id) }
        }
        Button("Add to playlist",systemImage:"text.badge.plus") { selectTrack(track);ui.showSelectedPlaylistPicker=true }
        Button("Select tracks",systemImage:"checkmark.circle") { selectTrack(track) }
    }

    private func handleTrackTap(_ track: Track, thumbnail: Bool) {
        guard ProcessInfo.processInfo.systemUptime - lastHoldEnd > 0.15 else { return }
        if ui.selectionMode {
            if ui.selectedTrackIDs.contains(track.id) { ui.selectedTrackIDs.remove(track.id) }
            else { ui.selectedTrackIDs.insert(track.id) }
        } else if store.audioURL(track) == nil { ui.trackEditor = track }
        else if thumbnail { player.toggle(track, url: store.audioURL(track)) }
        else if player.track?.id == track.id && player.playing { ui.trackEditor = track }
        else { player.play(track, url: store.audioURL(track)) }
    }

    private var selectedTracks: [Track] {
        var seen = Set<UUID>()
        return collection.filter { ui.selectedTrackIDs.contains($0.id) && seen.insert($0.id).inserted }
    }

    private var selectionBar: some View {
        HStack(spacing: 8) {
            Button(role: .destructive) { requestRemoval(ui.selectedTrackIDs) } label: {
                Image(systemName: "trash.fill").frame(width: 36, height: 36)
            }.disabled(ui.selectedTrackIDs.isEmpty).accessibilityLabel("Remove selected tracks")
            Text("\(ui.selectedTrackIDs.count) selected").font(.caption.monospacedDigit())
            Button(ui.selectedTrackIDs.isSuperset(of:Set(visible.map(\.id))) ? "Deselect All" : "Select All") {
                let ids=Set(visible.map(\.id))
                if ui.selectedTrackIDs.isSuperset(of:ids) { ui.selectedTrackIDs.subtract(ids) }
                else { ui.selectedTrackIDs.formUnion(ids) }
            }.font(.caption.weight(.semibold)).frame(minHeight:44).disabled(visible.isEmpty)
            Spacer(minLength: 0)
            Button { ui.showSelectedPlaylistPicker = true } label: {
                Image(systemName: "plus").font(.headline).frame(width: 36, height: 36)
            }.disabled(ui.selectedTrackIDs.isEmpty).accessibilityLabel("Add selected tracks to playlist")
            Button("Done") { clearSelection() }.font(.subheadline.weight(.semibold))
        }
        .buttonStyle(.plain).tint(Theme.accent)
        .padding(.horizontal, 12).padding(.vertical, 3)
        .background(.regularMaterial, in: Capsule()).shadow(color: .black.opacity(0.35), radius: 8, y: 3)
    }

    private func clearSelection() { ui.selectionMode = false; ui.selectedTrackIDs = [] }
    private func selectTrack(_ track: Track) { ui.selectionMode = true; ui.selectedTrackIDs.insert(track.id) }

    private var canReorderTracks: Bool { playlist != nil && ui.search.isEmpty && ui.sort == TrackSort() && !ui.selectionMode }

    private func moveTrack(_ index: Int, by step: Int) {
        guard canReorderTracks, let playlistID = playlist?.id,
              (0..<collection.count).contains(index + step) else { return }
        store.change { $0.move(in: playlistID, from: IndexSet(integer: index), to: step > 0 ? index + 2 : index - 1) }
    }

    private func requestTrackRemoval(_ track: Track) {
        requestRemoval([track.id])
    }

    private func requestRemoval(_ ids: Set<UUID>) {
        ui.removalPlaylistID = playlist?.id
        ui.pendingRemovalIDs = ids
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

struct PlaylistDestinationPicker: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let tracks: [Track]
    var onAdded: () -> Void = {}
    @State private var name = ""
    private var ids: Set<UUID> { Set(tracks.map(\.id)) }
    var body: some View {
        NavigationStack {
            Form {
                Section("Add \(tracks.count) selected track(s) to") {
                    ForEach(store.library.playlists) { playlist in
                        Button {
                            store.change { library in
                                for track in tracks { library.add(track.id, to: playlist.id) }
                            }
                            if let saved = store.library.playlists.first(where: { $0.id == playlist.id }), ids.isSubset(of: Set(saved.trackIDs)) { onAdded() }
                            dismiss()
                        } label: {
                            HStack {
                                Text(playlist.name).foregroundStyle(.primary)
                                Spacer()
                                if ids.isSubset(of: Set(playlist.trackIDs)) { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                            }
                        }.disabled(ids.isSubset(of: Set(playlist.trackIDs)))
                    }
                    if store.library.playlists.isEmpty { Text("Create your first playlist below.").foregroundStyle(.secondary) }
                }
                Section("New playlist") {
                    TextField("Playlist name", text: $name)
                    Button("Create playlist with selected tracks", systemImage: "plus") {
                        let playlist = Playlist(name: name.trimmingCharacters(in: .whitespacesAndNewlines), trackIDs: tracks.map(\.id))
                        store.change { library in
                            let valid = Set(library.tracks.map(\.id))
                            guard ids.isSubset(of: valid) else { return }
                            library.playlists.append(playlist)
                        }
                        if store.library.playlists.contains(where: { $0.id == playlist.id }) { onAdded() }
                        dismiss()
                    }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || tracks.isEmpty)
                }
            }
            .navigationTitle("Add to Playlist")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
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
    private var existing: Set<UUID> {
        Set(store.library.playlists.first(where: { $0.id == playlistID })?.trackIDs ?? [])
    }
    private var candidates: [Track] { store.library.tracks.filter { $0.matches(ui.search) } }
    private var availableIDs: Set<UUID> { Set(candidates.map(\.id)).subtracting(existing) }

    var body: some View {
        NavigationStack {
            List(candidates) { track in
                let added=existing.contains(track.id)
                Button {
                    if ui.selected.contains(track.id) { ui.selected.remove(track.id) }
                    else { ui.selected.insert(track.id) }
                } label: {
                    HStack(spacing:10) {
                        Image(systemName: added || ui.selected.contains(track.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(added ? Color.secondary : Theme.accent).font(.title3)
                        TrackArtwork(url:store.audioURL(track),size:44)
                        VStack(alignment:.leading,spacing:3) {
                            Text(track.title).font(.subheadline.weight(.medium)).lineLimit(1).foregroundStyle(.primary)
                            Text(added ? "Already in playlist" : (track.artist.isEmpty ? "Unknown artist" : track.artist))
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                        VStack(alignment:.trailing,spacing:3) {
                            Text(track.bpmLabel).font(.caption.monospacedDigit())
                            Text(track.durationLabel).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Text(track.preparationKey.isEmpty ? "—" : track.preparationKey)
                            .font(.caption.weight(.semibold)).frame(width:38)
                    }.frame(minHeight:52).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(added)
                .accessibilityLabel(track.title + (added ? ", already in playlist" : ui.selected.contains(track.id) ? ", selected" : ", not selected"))
            }
            .listStyle(.plain)
            .searchable(text:$ui.search,prompt:"Tracks, artists, BPM, key")
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("All Tracks")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge:.bottom) {
                HStack {
                    Text("\(ui.selected.subtracting(existing).count) selected").font(.subheadline.monospacedDigit())
                    Spacer()
                    Button(ui.selected.isSuperset(of:availableIDs) && !availableIDs.isEmpty ? "Deselect All" : "Select All") {
                        if ui.selected.isSuperset(of:availableIDs) { ui.selected.subtract(availableIDs) }
                        else { ui.selected.formUnion(availableIDs) }
                    }.disabled(availableIDs.isEmpty)
                }.padding().background(.regularMaterial)
            }
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Done") {
                        let ordered=store.library.tracks.filter { ui.selected.contains($0.id) }
                        store.change { library in for track in ordered { library.add(track.id,to:playlistID) } }
                        dismiss()
                    }.disabled(ui.selected.isEmpty || !store.library.playlists.contains(where:{ $0.id==playlistID }))
                }
            }
        }.tint(Theme.accent)
    }
}

private struct USBOperationProgress: View {
    let text: String
    let fraction: Double
    private var value: Double { fraction.isFinite ? min(1,max(0,fraction)) : 0 }
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            Text(text).font(.subheadline).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth:.infinity,alignment:.leading)
            ProgressView(value:value,total:1).progressViewStyle(.linear)
        }
        .accessibilityElement(children:.ignore).accessibilityLabel(text)
        .accessibilityValue("\(Int(value*100)) percent")
    }
}

struct USBSyncManagerView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var reviewingCue: HardwareCueConflict?
    @State private var choosingUSB = false
    @State private var desktopImport=false
    @State private var confirmPairing=false
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(store.usbName ?? "No USB connected", systemImage: "externaldrive")
                    if store.usbName == nil { Button("Connect USB") { choosingUSB = true } }
                    if store.usbName != nil && !store.isUSBPaired {
                        Text("Connected for copying. Automatic sync is off.").font(.caption).foregroundStyle(.secondary)
                        Button("Set up automatic sync") { confirmPairing=true }.disabled(store.usbOperationActive)
                    }
                    if store.canForgetUSB {
                        NavigationLink("Forget USB…") { ForgetUSBSelectionView() }
                    }
                    Text(store.usbName == nil ? "Select the USB drive itself under Locations. Local, cloud and network storage are not accepted." : (store.usbUsesOneLibrary ? "OneLibrary catalog" : (store.usbAudioOnly ? "Audio/preparation USB" : "Legacy DeviceSQL catalog")))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if store.recoveryPending {
                    Section("Interrupted sync") {
                        NavigationLink("Review recovery") { LibraryToUSBSyncView() }
                        Text("Review the outstanding files before resuming. The original prepared export is required.").font(.caption)
                    }
                }
                if !store.ratingConflicts.isEmpty {
                    Section("Choose ratings to keep") {
                        ForEach(store.ratingConflicts) { conflict in
                            VStack(alignment: .leading) {
                                Text(conflict.title).font(.headline)
                                Text("Phone \(conflict.phone) · OneLibrary \(conflict.plus)" + (conflict.legacy.map { " · Legacy " + String($0) } ?? "")).font(.caption)
                                HStack {
                                    ForEach(conflict.choices, id: \.self) { rating in
                                        Button(rating == 0 ? "Clear stars" : "Keep \(rating) ★") {
                                            Task { await store.chooseRating(rating, conflict: conflict) }
                                        }.buttonStyle(.bordered)
                                    }
                                }
                            }
                        }
                    }.disabled(store.usbOperationActive)
                }
                if !store.playerHistory.isEmpty {
                    Section("Player activity") {
                        NavigationLink("Play history (\(store.playerHistory.count))") {
                            List(store.playerHistory.reversed()) { session in
                                NavigationLink {
                                    List(session.plays.indices, id: \.self) { i in
                                        Text("\(i + 1). " + session.plays[i].title)
                                    }.navigationTitle(session.name)
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text(session.name)
                                        Text("\(session.plays.count) plays · First seen " + session.observed.formatted()).font(.caption)
                                    }
                                }
                            }.navigationTitle("Play history")
                        }
                    }
                }
                Section("Sync direction") {
                    NavigationLink { USBToLibrarySyncView() } label: {
                        Label { VStack(alignment: .leading,spacing: 4) {
                            Text("USB → Library").font(.headline)
                            Text("Choose audio, cues, hot cues and analysis to bring back.").font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical,6) } icon: { Image(systemName: "internaldrive") }
                    }
                    NavigationLink { LibraryToUSBSyncView() } label: {
                        Label { VStack(alignment: .leading,spacing: 4) {
                            Text("Library → USB").font(.headline)
                            Text("Choose music and data to sync to the USB.").font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical,6) } icon: { Image(systemName: "externaldrive") }
                    }
                }
                Section {
                    NavigationLink { DJPreferencesView() } label: { Label("DJ Preferences",systemImage:"slider.horizontal.3") }
                }
                Section("Optional import") {
                    Button("Desktop / collection XML import") { desktopImport=true }
                    Text("Optional migration only. USB sync works entirely on this device.").font(.caption).foregroundStyle(.secondary)
                }
                if store.notice != nil || store.error != nil {
                    Section("Sync status") {
                        if let notice = store.notice { Text(notice).font(.caption) }
                        if let error = store.error { Text(error).font(.caption).foregroundStyle(.orange) }
                    }
                }
            }
            .alert("Pair USB \(store.usbName ?? "drive")?",isPresented:$confirmPairing) {
                Button("Pair & Sync",role:.destructive) {
                    if let identity=store.connectedUSBIdentity { Task { await store.pairAndSyncUSB(expectedIdentity:identity) } }
                }
                Button("Cancel",role:.cancel) {}
            } message: { Text("Enable automatic two-way sync for this drive. Saved selections may replace its library and remove unselected music. Copying music into the Library does not require pairing.") }
            .sheet(isPresented:$desktopImport) { DesktopSyncView() }
            .sheet(item: $reviewingCue) { conflict in
                CueConflictReview(conflict: conflict)
            }
            .fileImporter(isPresented: $choosingUSB,allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let folder): Task { await store.openUSB(folder) }
                case .failure(let error): if (error as NSError).code != CocoaError.userCancelled.rawValue { store.error = error.localizedDescription }
                }
            }
            .navigationTitle(store.usbName.map { "USB Sync Manager [\($0)]" } ?? "USB Sync Manager")
            .safeAreaInset(edge: .bottom) {
                if store.importing {
                    USBOperationProgress(text:store.transferProgress.isEmpty ? "Working…" : store.transferProgress,fraction:store.transferFraction)
                        .font(.caption).padding().frame(maxWidth: .infinity).background(.regularMaterial)
                }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
    }
}

private struct ForgetUSBSelectionView:View {
    @EnvironmentObject private var store:LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var selected=Set<String>()
    @State private var confirming=false
    @State private var working=false
    var body:some View {
        List {
            ForEach(store.associatedUSBs) { drive in
                Button {
                    if selected.contains(drive.id) { selected.remove(drive.id) } else { selected.insert(drive.id) }
                } label: {
                    HStack {
                        Image(systemName:selected.contains(drive.id) ? "checkmark.circle.fill" : "circle")
                        VStack(alignment:.leading) {
                            Text(drive.name).foregroundStyle(.primary)
                            Text((drive.connected ? "Connected" : "Disconnected")+" · "+String(drive.id.prefix(8))).font(.caption).foregroundStyle(.secondary)
                        }
                    }.frame(minHeight:44)
                }
            }
            Text("Forgetting removes pairing and saved sync choices. Music stays in the Library and on each USB.").font(.caption).foregroundStyle(.secondary)
        }.navigationTitle("Forget USBs")
        .toolbar { ToolbarItem(placement:.topBarTrailing) {
            Button("Forget",role:.destructive) { confirming=true }.disabled(selected.isEmpty || working)
        } }
        .disabled(working)
        .alert("Forget \(selected.count) USB drive(s)?",isPresented:$confirming) {
            Button("Forget Selected USBs",role:.destructive) {
                working=true
                Task {
                    await store.forgetUSB(ids:selected);working=false
                    if store.error==nil { dismiss() }
                }
            }
            Button("Cancel",role:.cancel) {}
        } message: {
            Text(store.associatedUSBs.filter { selected.contains($0.id) }.map(\.name).joined(separator:"\n")+"\nAutomatic sync will stop for these drives. Music will be kept.")
        }
        .overlay(alignment:.bottom) { if let error=store.error { Text(error).font(.caption).foregroundStyle(.orange).padding() } }
    }
}

private struct CueConflictReview: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let conflict: HardwareCueConflict
    private var local: [CuePoint] { store.library.tracks.first { $0.id == conflict.trackID }?.cues ?? [] }
    private func selected(_ cues: [CuePoint]) -> [CuePoint] {
        cues.filter { $0.hotSlot == nil ? (conflict.memoryCues ?? true) : (conflict.hotCues ?? true) }
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(conflict.title).font(.headline)
                    Text("USB replaces the selected cue types in your local library, including deletions. Unselected cue types stay as they are.")
                    Text("Memory cues: \((conflict.memoryCues ?? true) ? "replace" : "keep") · Hot cues: \((conflict.hotCues ?? true) ? "replace" : "keep")").font(.caption)
                }
                cueSection("Library", cues: selected(local))
                cueSection("USB", cues: selected(conflict.usbCues))
                Section {
                    Button("Replace library cues with USB", role: .destructive) {
                        store.resolveCueConflict(conflict, useUSB: true)
                        if !store.cueConflicts.contains(where: { $0.id == conflict.id }) { dismiss() }
                    }
                    Button("Keep library cues") {
                        store.resolveCueConflict(conflict, useUSB: false)
                        if !store.cueConflicts.contains(where: { $0.id == conflict.id }) { dismiss() }
                    }
                    if let error = store.error { Text(error).foregroundStyle(.orange) }
                }.disabled(store.importing)
            }
            .navigationTitle("Review cues").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Review later") { dismiss() } } }
        }
    }
    private func cueSection(_ title: String, cues: [CuePoint]) -> some View {
        Section("\(title) · \(cues.count)") {
            if cues.isEmpty { Text("No cues").foregroundStyle(.secondary) }
            ForEach(cues) { cue in
                HStack {
                    Text(cue.hotSlot.flatMap { UnicodeScalar(65 + $0).map(String.init) } ?? "Memory")
                    Text(TrackTime.label(cue.seconds)).monospacedDigit()
                    if cue.loopEnd != nil { Image(systemName: "repeat") }
                    Text(cue.name).font(.caption)
                }
            }
        }
    }
}

private struct DJPreferencesView:View {
    @EnvironmentObject private var store:LibraryStore
    private func picker(_ field:DJPreferences.Field)->some View {
        Picker(field.name,selection:Binding(get:{ store.djPreferences.values[field.id] ?? 0 },set:{ store.setDJPreference(field.id,value:$0) })) {
            Text("Use USB/default").tag(0)
            ForEach(field.options) { option in Text(option.name).tag(option.value) }
        }
    }
    var body:some View {
        Form {
            Section("Display") { ForEach(Array(DJPreferences.fields.prefix(6))) { picker($0) } }
            Section("Playback") { ForEach(Array(DJPreferences.fields.dropFirst(6))) { picker($0) } }
            Section {
                Text("Choices save automatically and apply during paired USB sync. Existing unmanaged settings are preserved. Missing files start from standard defaults. Hardware verification is pending.").font(.caption).foregroundStyle(.secondary)
                if let notice=store.notice { Text(notice).font(.caption) }
                if let error=store.error { Text(error).foregroundStyle(.orange).font(.caption) }
            }
        }.navigationTitle("DJ Preferences").navigationBarTitleDisplayMode(.inline)
    }
}

private struct SyncFieldToggles: View {
    @Binding var fields: USBSyncFields
    var body: some View {
        Toggle("Metadata & BPM",isOn: $fields.metadata)
        Toggle("Memory cues & loops",isOn: $fields.memoryCues)
        Toggle("Hot cues",isOn: $fields.hotCues)
        Toggle("Beatgrid",isOn: $fields.beatgrid)
        Toggle("Waveforms",isOn: $fields.waveforms)
        Toggle("Key",isOn: $fields.key)
        Toggle("Play count",isOn: $fields.playCount)
        Toggle("Tags & notes",isOn: $fields.tags)
    }
}

private struct USBToLibrarySyncView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var profile=USBImportProfile()
    @State private var choosingTracks=false
    var body: some View {
        List {
            Section("Copy music") {
                Text("Copy music into your Library without pairing or changing the USB. Existing tracks and edits are kept.").font(.caption).foregroundStyle(.secondary)
                Button { profile.allTracks=true } label: { Label("All USB tracks",systemImage:profile.allTracks ? "checkmark.circle.fill" : "circle") }
                Button {
                    if profile.allTracks { profile.trackIDs=Set(store.usbLibrary.tracks.map(\.id)) }
                    profile.allTracks=false;choosingTracks=true
                } label: { Label("Selected tracks (\(profile.trackIDs.count))",systemImage:profile.allTracks ? "circle" : "checkmark.circle.fill") }
                Button("Copy to Library") {
                    let ids=profile.allTracks ? nil : profile.trackIDs
                    Task { await store.copyUSBMusicToLibrary(trackIDs:ids) }
                }.disabled(store.usbName==nil || store.usbOperationActive || store.usbLibrary.tracks.isEmpty || !profile.allTracks && profile.trackIDs.isEmpty)
            }
            if store.isUSBPaired {
                Section("Sync data") {
                    Button("Check for updates") { Task { await store.checkUSBForUpdates() } }.disabled(store.usbOperationActive)
                }
            }
            if store.importing || store.notice != nil || store.error != nil {
                Section {
                    if store.importing { USBOperationProgress(text:store.transferProgress,fraction:store.transferFraction) }
                    if let notice=store.notice { Text(notice).font(.caption) }
                    if let error=store.error { Text(error).foregroundStyle(.orange) }
                }
            }
        }.navigationTitle("USB → Library")
        .navigationDestination(isPresented:$choosingTracks) { USBImportTrackSelection(profile:$profile) }
    }
}
private struct USBExclusionsView:View {
    @EnvironmentObject private var store:LibraryStore
    @Environment(\.dismiss) private var dismiss
    let offer:USBInboundOffer
    @State private var profile=USBImportProfile()
    var body:some View {
        NavigationStack {
            Form {
                Section("Include in sync") {
                    Text("Everything is included by default. Turn off anything to exclude.").font(.caption)
                    Toggle("Audio for new tracks",isOn:$profile.audio)
                    Toggle("Playlists",isOn:$profile.playlists)
                    SyncFieldToggles(fields:$profile.fields)
                    Toggle("All tracks",isOn:$profile.allTracks)
                    if !profile.allTracks { NavigationLink("Choose tracks") { USBImportTrackSelection(profile:$profile) } }
                }
            }.navigationTitle("Sync exclusions")
            .onAppear { profile=store.usbImportProfile() }
            .onChange(of:profile.allTracks) { _,all in if !all && profile.trackIDs.isEmpty { profile.trackIDs=Set(store.usbLibrary.tracks.map(\.id)) } }
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) { Button("Sync") { store.saveUSBImportProfile(profile);dismiss();Task { await store.applyUSBUpdates(offer,profile:profile) } } }
            }
        }
    }
}

private struct USBImportTrackSelection: View {
    @EnvironmentObject private var store: LibraryStore
    @Binding var profile: USBImportProfile
    @State private var search = ""
    var body: some View {
        List(store.usbLibrary.tracks.filter { $0.matches(search) }) { track in
            Button {
                if profile.trackIDs.contains(track.id) { profile.trackIDs.remove(track.id) }
                else { profile.trackIDs.insert(track.id) }
            } label: {
                HStack {
                    Image(systemName: profile.trackIDs.contains(track.id) ? "checkmark.circle.fill" : "circle")
                    VStack(alignment: .leading) {
                        Text(track.title).foregroundStyle(.primary).lineLimit(2)
                        if !track.artist.isEmpty { Text(track.artist).font(.caption).foregroundStyle(.secondary) }
                    }
                }.frame(minHeight: 40)
            }
        }
        .navigationTitle("Choose tracks").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement:.topBarTrailing) {
            Button("Select All") { profile.trackIDs.formUnion(store.usbLibrary.tracks.filter { $0.matches(search) }.map(\.id)) }
        } }
        .searchable(text: $search, prompt: "Search USB tracks")
        .disabled(store.importing)
    }
}

private struct ExportStorageView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var attempts=[ExperimentalUSBWriter.FailedExport]()
    @State private var measuring=false
    @State private var confirm=false
    @State private var problem: String?
    @State private var usbBackupBytes:Int64=0
    @State private var confirmUSBBackupCleanup=false
    private var bytes: Int64 { attempts.reduce(0) { $0+$1.bytes } }
    private var size: String { ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file) }
    private func refresh() async {
        measuring=true;defer { measuring=false };problem=nil
        do { attempts=try await store.failedExportStorage();usbBackupBytes=try await store.usbBackupStorageBytes() } catch { problem=error.localizedDescription }
    }
    var body: some View {
        List {
            Section("USB backup copies") {
                LabeledContent("Automatic full USB backups",value:"Off")
                LabeledContent("Old backup copies",value:ByteCountFormatter.string(fromByteCount:usbBackupBytes,countStyle:.file))
                Button("Remove old USB backups",role:.destructive) { confirmUSBBackupCleanup=true }.disabled(usbBackupBytes==0 || measuring || store.importing)
                Text("Library audio and edits are kept. Only small sync records and the export needed for interruption recovery remain.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Failed export attempts") {
                LabeledContent("Temporary copies",value:"\(attempts.count)")
                LabeledContent("Recoverable space",value:size)
                Text("Remove temporary copies left by failed export builds. Library music, cues and validated exports are kept.").font(.caption).foregroundStyle(.secondary)
                Button("Clear failed export attempts",role:.destructive) { confirm=true }.disabled(attempts.isEmpty || measuring || store.importing)
                Button("Refresh storage") { Task { await refresh() } }.disabled(measuring || store.importing)
                if measuring { USBOperationProgress(text:"Measuring export storage…",fraction:0) }
                if store.importing { USBOperationProgress(text:store.transferProgress,fraction:store.transferFraction) }
                if let problem { Text(problem).foregroundStyle(.orange) }
                if let error=store.error { Text(error).foregroundStyle(.orange) }
                if let notice=store.notice { Text(notice).font(.caption) }
            }
        }
        .navigationTitle("Export storage").navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .confirmationDialog("Remove old USB backup copies?",isPresented:$confirmUSBBackupCleanup,titleVisibility:.visible) {
            Button("Remove backup copies",role:.destructive) { Task { _=await store.discardUSBRecoveryBackups();await refresh() } }
            Button("Cancel",role:.cancel) {}
        } message: { Text("These old recovery copies will be deleted. Your music library, cues, playlists and staged export are kept.") }
        .confirmationDialog("Clear failed export attempts?",isPresented:$confirm,titleVisibility:.visible) {
            Button("Clear \(size)",role:.destructive) {
                let names=Set(attempts.map(\.id))
                Task { await store.clearFailedExportStorage(names);await refresh() }
            }
            Button("Cancel",role:.cancel) {}
        } message: { Text("Delete \(attempts.count) failed-build copies, approximately \(size). Library music, cues, active builds and validated exports are kept.") }
    }
}

private struct LibraryToUSBSyncView: View {
    @EnvironmentObject private var store:LibraryStore
    var automaticOffer:USBOutboundOffer? = nil
    var onCompleted:(()->Void)? = nil
    @State private var profile=USBSyncProfile()
    @State private var loaded=false
    @State private var selectingPlaylists=false
    @State private var selectingData=false
    @State private var choosingUSB=false
    @State private var working=false
    @State private var preview: USBReview?
    private var count:Int { profile.selectedTrackIDs(in:store.library).count }
    private var busy:Bool { working || store.usbOperationActive }
    private var dataCount:Int {
        var selected=profile;selected.useSelectedData=true
        let f=selected.usbExportFields
        return [f.metadata,f.memoryCues,f.hotCues,f.beatgrid,f.waveforms,f.key,f.playCount,f.tags].filter { $0 }.count
    }
    private func option(_ title:String,selected:Bool,count:Int?=nil,disclosure:Bool=false) -> some View {
        HStack(spacing:12) {
            Image(systemName:selected ? "checkmark.circle.fill" : "circle").foregroundStyle(selected ? Theme.accent : Color.secondary)
            Text(title).foregroundStyle(.primary)
            Spacer()
            if let count { Text("\(count)").font(.caption.monospacedDigit().weight(.semibold)).padding(.horizontal,8).padding(.vertical,4).background(Theme.accent.opacity(0.15),in:Capsule()).foregroundStyle(Theme.accent) }
            if disclosure { Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary) }
        }.frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
    }
    var body:some View {
        List {
            Section {
                Button { profile.selectAllMusic() } label: { option("All",selected:profile.entireLibrary) }
                Button {
                    profile.selectPlaylists(available:Set(store.library.playlists.map(\.id)))
                    selectingPlaylists=true
                } label: { option("Selected Playlists",selected:!profile.entireLibrary,count:profile.selectedPlaylistCount(in:store.library),disclosure:true) }
            } header: { Text("Music") } footer: { Text("\(count) tracks") }
            Section("Data") {
                Button { profile.selectAllData() } label: { option("All",selected:!profile.selectsData) }
                Button { profile.selectData();selectingData=true } label: { option("Selected Data",selected:profile.selectsData,count:dataCount,disclosure:true) }
            }
            if busy || store.error != nil || store.notice != nil {
                Section {
                    if busy { USBOperationProgress(text:store.transferProgress.isEmpty ? "Preparing sync…" : store.transferProgress,fraction:store.transferFraction) }
                    if let error=store.error { Text(error).font(.callout).foregroundStyle(.orange) }
                    if !busy,let notice=store.notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
                }
            }
        }
        .buttonStyle(.plain)
        .navigationTitle("Library → USB").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement:.topBarTrailing) {
            Button(store.recoveryPending ? "Review recovery" : "Preview") { Task { await sync() } }
                .fontWeight(.semibold).disabled(busy || (!store.recoveryPending && count==0))
        } }
        .disabled(busy)
        .sheet(item: $preview) { review in
            USBReviewSheet(review: review) {
                preview = nil
                working = true
                Task {
                    defer { working = false }
                    await store.confirmUSB(review, profile: profile)
                    if store.error == nil { store.notice = "USB sync complete."; onCompleted?() }
                }
            }
        }
        .navigationDestination(isPresented:$selectingPlaylists) { USBSyncPlaylistSelection(profile:$profile) }
        .navigationDestination(isPresented:$selectingData) { USBSyncDataSelection(profile:$profile) }
        .task {
            guard !loaded else { return }
            profile=store.syncProfile();loaded=true
            if automaticOffer != nil { await sync() }
        }
        .onChange(of:profile) { _,value in if loaded { store.saveSyncProfile(value) } }
        .fileImporter(isPresented:$choosingUSB,allowedContentTypes:[.folder]) { result in
            switch result {
            case .success(let folder):
                Task {
                    await store.openUSB(folder,automaticOutbound:false)
                    if store.error==nil { store.saveSyncProfile(profile);await sync() }
                }
            case .failure(let error): if (error as NSError).code != CocoaError.userCancelled.rawValue { store.error=error.localizedDescription }
            }
        }
    }
    private func sync() async {
        guard !busy else { return }
        if let automaticOffer,!store.matchesUSBConnection(automaticOffer) { store.error="The USB connection changed. Open Sync Manager again.";return }
        guard store.isUSBPaired else { store.error="Pair this USB in Sync Manager before syncing.";return }
        guard let usb=store.connectedUSBRoot else { choosingUSB=true;return }
        working=true;defer { working=false }
        store.error=nil;store.notice=nil
        do {
            let original=try await store.inspectUSBRoot(usb)
            guard !original.readOnly else { store.error="The USB is read-only.";return }
            if USBReview.hasJournal(usb) {
                preview = try await store.reviewUSB(profile, identity: original.identity)
                return
            }
            if await store.refreshUSBForOutboundSync(profile,expectedIdentity:original.identity) {
                store.notice = "Already up to date. No files to write."; onCompleted?();return
            }
            guard store.isUSBPaired,store.connectedUSBIdentity==original.identity,store.error==nil,store.usbSyncOffer==nil else { return }
            guard await store.prepareCurrentExport(profile) else { return }
            preview = try await store.reviewUSB(profile, identity: original.identity)
        } catch { store.error="Could not sync USB: "+error.localizedDescription }
    }
}

private struct USBSyncPlaylistSelection:View {
    @EnvironmentObject private var store:LibraryStore
    @Binding var profile:USBSyncProfile
    @State private var search=""
    var body:some View {
        List(store.library.playlists.filter { search.isEmpty || $0.name.localizedStandardContains(search) }) { playlist in
            Button {
                if profile.playlistIDs.contains(playlist.id) { profile.playlistIDs.remove(playlist.id) }
                else { profile.playlistIDs.insert(playlist.id) }
                store.saveSyncProfile(profile)
            } label: {
                HStack(spacing:12) {
                    Image(systemName:profile.playlistIDs.contains(playlist.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(Theme.accent)
                    Text(playlist.name).foregroundStyle(.primary)
                    Spacer()
                    Text("\(playlist.trackIDs.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.navigationTitle("Selected Playlists").navigationBarTitleDisplayMode(.inline)
        .searchable(text:$search,prompt:"Playlists").scrollDismissesKeyboard(.interactively)
    }
}

private struct USBSyncDataSelection:View {
    @EnvironmentObject private var store:LibraryStore
    @Binding var profile:USBSyncProfile
    var body:some View {
        List {
            Section {
                Toggle("Memory cues & loops",isOn:$profile.fields.memoryCues)
                Toggle("Hotcues",isOn:$profile.fields.hotCues)
                Toggle("Key",isOn:$profile.fields.key)
                Toggle("Play count",isOn:$profile.fields.playCount)
                Toggle("Tags & notes",isOn:$profile.fields.tags)
            } footer: { Text("Unselected optional data will not be included on this USB library.") }
            Section("Always included for playback") {
                Label("Track information & BPM",systemImage:"checkmark")
                Label("Beatgrid",systemImage:"checkmark")
                Label("Waveforms",systemImage:"checkmark")
            }.foregroundStyle(.secondary)
        }.navigationTitle("Selected Data").navigationBarTitleDisplayMode(.inline)
        .onChange(of:profile) { _,value in store.saveSyncProfile(value) }
    }
}

private enum TrackTab: String, CaseIterable {
    case player = "Player", cues = "Cues", meta = "Meta", tags = "Tags"
}

@MainActor private final class EditorState: ObservableObject {
    @Published var tab: TrackTab = .player
    @Published var track: Track
    @Published var tempo: String
    @Published var loadingCues = false
    @Published var cueError: String?
    @Published var cueToDelete: CuePoint?
    @Published var analyzing = false
    @Published var analysisError: String?
    @Published var preliminary = false
    @Published var beatTaps: [Double] = []
    @Published var previousGridTap: BeatGrid.BeatAnchor?
    @Published var gridInfo = false
    @Published var firstBeatPending = false
    @Published var snapping = false
    @Published var gridMessage: String?
    @Published var gridBeforeSnap: BeatGrid?
    @Published var showingInformation=false
    @Published var closeRequests=0
    init(track: Track) { self.track = track; self.tempo = track.bpm.map { String($0) } ?? "" }
}

struct TrackEditor: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var player: PreviewPlayer
    @Environment(\.dismiss) private var dismiss
    @StateObject private var ui: EditorState
    @State private var attachAudio = false
    @State private var addToPlaylist=false
    @State private var editingGrid=false
    @State private var originalDraft:Track
    @State private var originalTempo:String
    @State private var saveFailed=false
    @Environment(\.scenePhase) private var scenePhase
    private var onClose: (() -> Void)?
    private var isActive:Bool
    private var beatHapticsEnabled:Bool
    fileprivate init(track: Track, state: EditorState? = nil, onClose: (() -> Void)? = nil,isActive:Bool=true,beatHapticsEnabled:Bool=true) {
        let editor=state ?? EditorState(track:track)
        _ui=StateObject(wrappedValue:editor);self.onClose=onClose;self.isActive=isActive;self.beatHapticsEnabled=beatHapticsEnabled
        _originalDraft=State(initialValue:editor.track);_originalTempo=State(initialValue:editor.tempo)
    }
    private func persistEdits() -> Bool {
        let saved=store.persistTrackEdits(original:originalDraft,edited:ui.track,originalTempo:originalTempo,tempo:ui.tempo)
        saveFailed = !saved
        if saved { originalDraft=ui.track;originalTempo=ui.tempo }
        return saved
    }
    private func close() {
        guard persistEdits() else { return }
        if let onClose { onClose() } else { dismiss() }
    }
    private var effectiveBPM: Double? { ui.track.preparationGrid?.bpm ?? Double(ui.tempo) ?? ui.track.audioAnalysis?.bpm }
    private func hotCueColor(_ slot:Int)->Color { CuePalette.color(slot) }
    private func returnToCue() {
        guard canRecordCue else { return }
        TransportHaptics.button()
        if player.playing, let cue=CuePoint.primary(in:ui.track.cues ?? []) {
            player.pause();player.seek(cue.seconds)
        } else {
            ui.track.cues=CuePoint.settingPrimary(ui.track.cues ?? [],seconds:player.position)
        }
    }
    private var canRecordCue: Bool { player.track?.id == ui.track.id && player.duration > 0 && !ui.loadingCues && ui.cueError == nil }

    private func recordCue(slot: Int?) {
        guard canRecordCue else { return }
        TransportHaptics.button()
        let timestamp = player.position
        ui.track.cues = slot==nil ? CuePoint.settingPrimary(ui.track.cues ?? [],seconds:timestamp) : CuePoint.recording(ui.track.cues ?? [], seconds: timestamp, hotSlot: slot)
    }

    private var latestAnalysis: TrackAnalysis? {
        let saved = store.library.tracks.first(where: { $0.id == ui.track.id })?.audioAnalysis
        if (saved?.version ?? 0) > (ui.track.audioAnalysis?.version ?? 0) { return saved }
        return ui.track.audioAnalysis ?? saved
    }
    private func fittedGrid(_ grid: BeatGrid) -> BeatGrid {
        if let manual=grid.manualBPM { return grid.overridingBPM(manual) }
        if (latestAnalysis?.tempoSpread(reference: grid.bpm) ?? 0) > 4 {
            var variable = grid; variable.steadyTempo = false; return variable
        }
        return grid.fittingSteadyTempo()
    }
    private func setFirstBeat() {
        let time = player.position
        let previous = ui.track.preparationGrid
        if previous == nil && effectiveBPM == nil {
            ui.beatTaps = [time]; ui.firstBeatPending = true; ui.previousGridTap = nil
            ui.gridMessage = "First beat set · tap next beat"; return
        }
        let base = previous ?? BeatGrid(bpm: effectiveBPM ?? 120, downbeat: time)
        if let grid = base.settingFirstBeat(at: time) {
            ui.track.beatGrid = fittedGrid(grid); ui.gridBeforeSnap = previous
            ui.previousGridTap = nil; ui.gridMessage = "First beat set"
        }
    }

    private var gridEditor: some View {
        VStack(spacing: 12) {
            HStack {
                Text(effectiveBPM.map { String(format: "%.2f BPM", $0) } ?? "Beatgrid").font(.headline.monospacedDigit())
                Spacer()
                Button { ui.gridInfo = true } label: { Image(systemName: "info.circle") }
                    .accessibilityLabel("Beatgrid help")
            }
            Button { tapGrid() } label: {
                VStack(spacing: 10) {
                    Image(systemName: "hand.tap.fill").font(.largeTitle)
                    Text(ui.track.beatGrid == nil ? "TAP DOWNBEAT" : "TAP BEAT").font(.headline)
                }.frame(width: 140, height: 140).foregroundStyle(.black)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 16))
            }.buttonStyle(.plain).disabled(!canRecordCue || ui.snapping)
            HStack(spacing: 20) {
                Button("First beat") { setFirstBeat() }.disabled(!canRecordCue || ui.snapping)
                Button("Snap") { ui.snapping = true }.disabled(ui.track.preparationGrid == nil || ui.snapping)
                if ui.gridBeforeSnap != nil {
                    Button("Undo") { ui.track.beatGrid = ui.gridBeforeSnap; ui.gridBeforeSnap = nil }
                }
                Button("Reset", role: .destructive) {
                    ui.track.beatGrid = nil; ui.track.suggestedBeatGrid = nil; ui.beatTaps = []
                    ui.previousGridTap = nil; ui.gridBeforeSnap = nil; ui.gridMessage = nil
                }.disabled(ui.snapping)
            }.buttonStyle(.borderless)
            if ui.snapping { ProgressView() }
            if let message = ui.gridMessage { Text(message).font(.caption).foregroundStyle(.secondary) }
        }.padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
        .popover(isPresented: $ui.gridInfo) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Beatgrid").font(.title2.bold())
                Text("First beat marks beat one at the playhead. Tap along to refine one steady tempo across the whole track. Later taps, even after a long gap, improve the shared BPM and phase. Robust fitting reduces mis-taps. Variable timing is used only if three high-confidence audio samples indicate a tempo spread greater than 4 BPM; estimates can still be wrong.")
                Text("Snap proposes an audio-aligned tap near the playhead, then refits the grid. Undo restores the previous draft. Half/double-tempo and beat-count mistakes across long gaps still need review by ear. Pinch to zoom. These are local drafts, not XDJ-compatible exports.")
                Button("Done") { ui.gridInfo = false }
            }.padding(24).presentationCompactAdaptation(.sheet)
        }
    }

    private func tapGrid() {
        let timestamp = player.position
        if let grid = ui.track.beatGrid {
            if let result = grid.addingTap(seconds: timestamp, previous: player.playing ? ui.previousGridTap : nil) {
                ui.track.beatGrid = fittedGrid(result.0); ui.previousGridTap = result.1
                ui.gridMessage = nil
            } else { ui.gridMessage = "Tap ignored" }
        } else {
            // Explicit first tap defines bar one, even when an automatic suggestion exists.
            ui.beatTaps.append(timestamp)
            if var grid = BeatGrid.tapped(ui.beatTaps, fallbackBPM: effectiveBPM) {
                if ui.firstBeatPending { grid.firstBeatSeconds = ui.beatTaps.first; ui.firstBeatPending = false }
                ui.track.beatGrid = fittedGrid(grid)
                ui.previousGridTap = BeatGrid.BeatAnchor(beat: ui.beatTaps.count - 1, seconds: timestamp)
                if ui.beatTaps.count > 1 {
                    ui.track.beatGrid = grid.adding(beat: 1, seconds: timestamp).map(fittedGrid)
                }
                ui.gridMessage = nil
            } else if ui.beatTaps.count == 1 { ui.gridMessage = "Tap next beat" }
            else { ui.beatTaps = [timestamp]; ui.gridMessage = "Tap next beat" }
        }
        ui.gridBeforeSnap = nil
    }

    private var cuePads:some View {
        VStack(spacing:12) {
            if ui.loadingCues { ProgressView("Reading cues…") }
            if let error=ui.cueError { Text(error).font(.caption).foregroundStyle(.orange) }
            LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:4),spacing:10) {
                ForEach(0..<8,id:\.self) { slot in
                    let cue=ui.track.cues?.first { $0.hotSlot==slot }
                    let letter=String(UnicodeScalar(65+slot)!)
                    Button { if let cue { player.triggerCue(ui.track,url:store.audioURL(ui.track),seconds:cue.seconds) } else { recordCue(slot:slot) } } label: {
                        VStack(spacing:4) {
                            Text(letter).font(.headline)
                            Text(cue.map { TrackTime.label($0.seconds) } ?? "Set").font(.caption2.monospacedDigit())
                        }.frame(maxWidth:.infinity).frame(height:56)
                    }.buttonStyle(.borderedProminent)
                    .tint(cue == nil ? Color.white.opacity(0.08) : hotCueColor(slot))
                    .foregroundStyle(cue == nil ? Color.secondary : Color.black)
                    .disabled(!canRecordCue)
                    .highPriorityGesture(LongPressGesture(minimumDuration:0.5).onEnded { _ in if let cue { ui.cueToDelete=cue } })
                    .popover(isPresented:Binding(get:{ cue != nil && ui.cueToDelete?.id == cue?.id },set:{ if !$0 { ui.cueToDelete=nil } }),attachmentAnchor:.rect(.bounds),arrowEdge:.bottom) {
                        Button("Clear hot cue " + letter,systemImage:"trash",role:.destructive) {
                            if let cue { TransportHaptics.button();ui.track.cues?.removeAll { $0.id==cue.id } }
                            ui.cueToDelete=nil
                        }.buttonStyle(.borderless).padding(18).presentationCompactAdaptation(.popover)
                    }
                    .accessibilityAction(named:"Clear hot cue") { if let cue { ui.cueToDelete=cue } }
                    .accessibilityLabel((cue == nil ? "Set hot cue " : "Jump to hot cue ")+letter)
                }
            }

        }
    }
    private var metadata:some View {
        Form {
            Section("Track") {
                TextField("Title",text:$ui.track.title)
                if ui.track.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { Text("A title is required.").font(.caption).foregroundStyle(.orange) }
                TextField("Artist",text:$ui.track.artist)
                TextField("Album",text:$ui.track.album)
                TextField("Genre",text:$ui.track.genre)
            }
            Section("Preparation") {
                TextField("BPM",text:$ui.tempo).keyboardType(.decimalPad)
                    .onChange(of:ui.tempo) { old,value in
                        guard old != value,value != originalTempo,let bpm=Double(value.trimmingCharacters(in:.whitespacesAndNewlines)),bpm.isFinite,(30...300).contains(bpm) else { return }
                        ui.track.bpm=bpm
                        ui.track.beatGrid=(ui.track.preparationGrid ?? BeatGrid(bpm:bpm,downbeat:0)).overridingBPM(bpm)
                        ui.previousGridTap=nil;ui.gridBeforeSnap=nil
                    }
                if !ui.tempo.isEmpty && !(Double(ui.tempo).map { $0.isFinite && $0>0 } ?? false) { Text("Enter a positive BPM. Your last valid BPM is retained.").font(.caption).foregroundStyle(.orange) }
                TextField("Musical key",text:$ui.track.key).textInputAutocapitalization(.characters)
                Stepper("Play count: \(ui.track.playCount.map(String.init) ?? "unknown")",value:Binding(get:{ui.track.playCount ?? 0},set:{ui.track.playCount=$0}),in:0...1_000_000)
                Stepper("Rating: \(ui.track.rating) / 5",value:$ui.track.rating,in:0...5)
            }
            Section("Tags & notes") {
                TextField("Tags, separated by commas",text:Binding(get:{ui.track.tags ?? ""},set:{ui.track.tags=$0}))
                TextField("Mixing notes",text:$ui.track.notes,axis:.vertical).lineLimit(3...8)
            }
        }.scrollDismissesKeyboard(.interactively)
    }
    var body: some View {
        NavigationStack {
            VStack(spacing:0) {
                HStack(spacing:12) {
                    Button(action:close) { Image(systemName:"chevron.down").frame(width:36,height:40) }.accessibilityLabel("Close track editor")
                    TrackArtwork(url:store.audioURL(ui.track),size:68)
                    VStack(alignment:.leading,spacing:5) {
                        Text(ui.track.title).font(.headline).lineLimit(1)
                        Text(ui.track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        HStack(spacing:12) {
                            Text((ui.track.estimatedBPM ? "~ " : "")+(effectiveBPM.map { String(format:"%.2f BPM",$0) } ?? "— BPM"))
                            Text(ui.track.preparationKey.isEmpty ? "—" : ui.track.preparationKey)
                        }.font(.caption.monospacedDigit())
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    Button { ui.showingInformation.toggle() } label: { Image(systemName:ui.showingInformation ? "info.circle.fill" : "info.circle").frame(width:36,height:40) }.accessibilityLabel("Metadata and tags")
                }.padding(.horizontal,12).padding(.vertical,6).background(Theme.surface)
                if saveFailed { Text(store.error ?? "Changes could not be saved.").font(.caption).foregroundStyle(.orange).padding(8) }
                if ui.showingInformation { metadata }
                else {
                    ScrollView {
                        VStack(spacing:14) {
                            Group {
                                if isActive { TrackWaveformPanel(track:ui.track,bpm:effectiveBPM) }
                                else { Color.clear.frame(height:320) }
                            }
                            HStack {
                                Spacer()
                                Button(editingGrid ? "Done editing beatgrid" : "Edit beatgrid",systemImage:"slider.horizontal.3") { editingGrid.toggle() }.font(.caption)
                            }
                            if editingGrid { gridEditor } else { cuePads }
                        }.padding(16)
                    }.background { TrackArtworkBackdrop(url:store.audioURL(ui.track)) }
                }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
            .safeAreaInset(edge:.bottom,spacing:0) {
                TrackTransport(track:ui.track,bpm:effectiveBPM,onCue:{ returnToCue() },onClearCue:{ TransportHaptics.button();ui.track.cues=CuePoint.clearingPrimary(ui.track.cues ?? []) },onAddToPlaylist:{ addToPlaylist=true },hasCue:CuePoint.primary(in:ui.track.cues ?? []) != nil,canRecordCue:canRecordCue)
            }
            .contentShape(Rectangle())
            .toolbar(.hidden,for:.navigationBar)
            .sheet(isPresented:$addToPlaylist) { PlaylistDestinationPicker(tracks:[ui.track]) }
            .fileImporter(isPresented: $attachAudio, allowedContentTypes: [.audio]) { result in
                if case .success(let url) = result {
                    Task {
                        await store.attachAudio(url, to: ui.track.id)
                        if let updated = store.library.tracks.first(where: { $0.id == ui.track.id }) {
                            ui.track.localFile = updated.localFile
                            ui.track.duration = updated.duration
                            ui.track.audioAnalysis = updated.audioAnalysis
                            ui.track.transferHash = updated.transferHash; ui.track.hardwareRevision = nil
                            ui.track.hardwareWaveformFile = nil; ui.track.useLocalWaveform = nil
                            ui.track.beatGrid = nil; ui.track.suggestedBeatGrid = nil; ui.beatTaps = []; ui.previousGridTap = nil; ui.gridBeforeSnap = nil
                            player.stop()
                            player.prepare(ui.track, url: store.audioURL(ui.track))
                        }
                    }
                }
            }
            .background {
                PlaybackBeatHaptics(player:player,trackID:ui.track.id,grid:ui.track.preparationGrid,
                    enabled:isActive && beatHapticsEnabled && scenePhase == .active)
                    .frame(width:0,height:0).accessibilityHidden(true)
            }
            .onChange(of:ui.closeRequests) { _,_ in close() }
            .onChange(of:isActive,initial:true) { _,active in
                guard active else { ui.analyzing=false;ui.snapping=false;_=persistEdits();return }
                guard persistEdits() else { return }
                if let latest=store.library.tracks.first(where:{ $0.id==ui.track.id }) {
                    ui.track=latest;ui.tempo=latest.bpm.map { String($0) } ?? ""
                    originalDraft=latest;originalTempo=ui.tempo
                }
                player.prepare(ui.track, url: store.audioURL(ui.track))
                if ui.track.audioAnalysis == nil, (ui.track.bpm == nil || ui.track.key.isEmpty), store.audioURL(ui.track) != nil {
                    ui.preliminary = true; ui.analyzing = true
                }
            }
            .task(id:TrackEditPersistence.Draft(track:ui.track,tempo:ui.tempo)) {
                do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
                guard isActive,!Task.isCancelled else { return }
                _=persistEdits()
            }
            .onChange(of:scenePhase) { _,phase in if isActive,phase != .active { _=persistEdits() } }
            .onReceive(player.motionChanged) { _ in
                guard isActive else { return }
                ui.previousGridTap = nil
                if ui.track.beatGrid == nil { ui.beatTaps = [] }
            }
            .task(id: ui.snapping) {
                guard ui.snapping, let grid = ui.track.preparationGrid, let url = store.audioURL(ui.track) else { return }
                defer { ui.snapping = false }
                let beat = Int(grid.beat(at: player.position).rounded())
                let local = BeatGrid(bpm: grid.bpm(at: player.position), downbeat: max(0, grid.time(for: Double(beat))))
                let worker = Task.detached(priority: .utility) { try GridAlignment.align(url: url, grid: local) }
                do {
                    let aligned = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                    guard !Task.isCancelled else { return }
                    if let aligned {
                        if var merged = grid.adding(beat: beat, seconds: aligned.downbeat, average: false) {
                            ui.gridBeforeSnap = grid; merged.machineAligned = true; merged.alignmentScore = aligned.alignmentScore
                            ui.track.beatGrid = fittedGrid(merged); ui.gridMessage = nil
                        } else { ui.gridMessage = "Alignment rejected" }
                    } else { ui.gridMessage = "No reliable nearby alignment found. Your grid is unchanged." }
                } catch {
                    if !Task.isCancelled { ui.gridMessage = "Alignment could not finish. Your grid is unchanged: " + error.localizedDescription }
                }
            }
            .task(id: ui.analyzing) {
                guard ui.analyzing else { return }
                defer { ui.analyzing = false }
                guard let url = store.audioURL(ui.track) else {
                    ui.analysisError = "Connect or attach audio first."
                    return
                }
                let preliminary = ui.preliminary, priorBPM = ui.track.preparationBPM
                let worker = Task.detached(priority: .utility) { try AudioAnalysis.analyze(url, preliminary: preliminary, expectedBPM: priorBPM) }
                do {
                    let result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                    guard !Task.isCancelled else { return }
                    ui.track.audioAnalysis = result
                    store.change { library in
                        if let index = library.tracks.firstIndex(where: { $0.id == ui.track.id }), store.audioURL(library.tracks[index]) == url {
                            library.tracks[index].audioAnalysis = result
                        }
                    }
                } catch is CancellationError {
                    // Keep prior results when canceled or dismissed.
                } catch {
                    if !Task.isCancelled { ui.analysisError = error.localizedDescription }
                }
            }
            .task(id:isActive) {
                guard isActive,ui.track.cues == nil, ui.track.analysisRelativePath?.isEmpty == false else { return }
                ui.loadingCues = true
                defer { ui.loadingCues = false }
                do {
                    let cues = try await store.originalCues(ui.track)
                    if !Task.isCancelled {
                        // Loading a track is not an edit. Keep the read-only
                        // baseline aligned so autosave cannot dirty the library.
                        ui.track.cues=cues;originalDraft.cues=cues
                    }
                } catch { ui.cueError = "Could not read existing USB cues. Original analysis is unchanged." }
            }
            .onDisappear {
                if isActive { _=persistEdits() }
                if let saved = store.library.tracks.first(where: { $0.id == ui.track.id }) { player.refreshWaveform(saved, url: store.audioURL(saved)) }
            }

        }
    }
}


enum TrackTime {
    static func precise(_ seconds:Double) -> String {
        guard seconds.isFinite, seconds>=0, seconds<1e9 else { return "—" }
        let ms=Int((seconds*1000).rounded())
        return String(format:"%d:%02d.%03d",ms/60000,(ms/1000)%60,ms%1000)
    }
    static func label(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "—" }
        return String(format: "%d:%02d",Int(seconds)/60,Int(seconds)%60)
    }
}

/// One persistent host and editor expand continuously; no release-time view swap.
struct ExpandingTrackCard:View {
    @EnvironmentObject private var store:LibraryStore
    @EnvironmentObject private var player:PreviewPlayer
    let track:Track
    let availableHeight:CGFloat
    let topEdge:CGFloat
    @Binding var expanded:Bool
    @GestureState(resetTransaction:Transaction(animation:.spring(response:0.34,dampingFraction:0.88))) private var dragY:CGFloat=0
    @StateObject private var editor:EditorState
    init(track:Track,availableHeight:CGFloat,topEdge:CGFloat,expanded:Binding<Bool>) {
        self.track=track;self.availableHeight=availableHeight;self.topEdge=topEdge;self._expanded=expanded
        self._editor=StateObject(wrappedValue:EditorState(track:track))
    }
    private var progress:Double { TrackCardMotion.expansion(expanded:expanded,translation:dragY,available:availableHeight) }
    private var height:CGFloat { 142+CGFloat(progress)*max(0,availableHeight-142) }
    private func setExpanded(_ value:Bool) {
        withAnimation(.spring(response:0.34,dampingFraction:0.88)) { expanded=value }
    }
    private var cardDrag:some Gesture {
        DragGesture(minimumDistance:12,coordinateSpace:.global)
            .updating($dragY) { value,state,transaction in
                // Form scrolling remains available; its header still drags the card.
                guard !expanded || !editor.showingInformation || value.startLocation.y<topEdge+90 else { return }
                transaction.animation=nil;transaction.disablesAnimations=true
                state=CGFloat(TrackCardMotion.dragOffset(expanded:expanded,horizontal:value.translation.width,vertical:value.translation.height,limit:max(0,availableHeight-142)))
            }
            .onEnded { value in
                guard !expanded || !editor.showingInformation || value.startLocation.y<topEdge+90 else { return }
                guard let destination=TrackCardMotion.destination(horizontal:value.translation.width,vertical:value.translation.height,predictedVertical:value.predictedEndTranslation.height) else { return }
                if destination { setExpanded(true) }
                else if expanded { editor.closeRequests &+= 1 }
            }
    }
    private var preview:some View {
        VStack(spacing:0) {
            VStack(spacing:6) {
                Capsule().fill(.white.opacity(0.4)).frame(width:34,height:4)
                HStack(spacing:10) {
                    Button { player.toggle(track,url:store.audioURL(track)) } label: {
                        TrackArtwork(url:store.audioURL(track),size:34)
                            .overlay {
                                RoundedRectangle(cornerRadius:10).fill(.black.opacity(0.55))
                                Image(systemName:player.playing ? "pause.fill" : "play.fill").font(.subheadline.bold()).foregroundStyle(.white)
                            }.frame(width:44,height:38).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(player.playing ? "Pause current track" : "Resume current track")
                    Button { setExpanded(true) } label: {
                        HStack {
                            VStack(alignment:.leading,spacing:2) {
                                Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(track.artist.isEmpty ? "Track editor" : track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }.frame(maxWidth:.infinity,alignment:.leading)
                            Image(systemName:"chevron.up").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Expand track editor")
                }
            }.padding(.horizontal,12).padding(.top,8).padding(.bottom,7)
            WaveformSurface(player:player,trackID:track.id,duration:player.duration,window:player.duration,overview:true,cues:CuePoint.singlePrimary(track.cues ?? []),bpm:track.preparationBPM,grid:track.preparationGrid,onTap:{ setExpanded(true) },accessibilityTitle:"Current track: "+track.title)
                .frame(maxHeight:.infinity)
        }.frame(height:142)
    }
    var body:some View {
        ZStack(alignment:.top) {
            TrackEditor(track:track,state:editor,onClose:{ setExpanded(false) },isActive:expanded || progress>0.02,beatHapticsEnabled:expanded)
                .frame(height:availableHeight)
                .opacity(min(1,progress*5))
                .allowsHitTesting(expanded)
                .accessibilityHidden(!expanded)
            preview
                .opacity(max(0,1-progress*5))
                .allowsHitTesting(!expanded)
                .accessibilityHidden(expanded)
        }
        // Full editor layout stays fixed; only the opaque card's reveal changes.
        .frame(height:height,alignment:.top)
        .clipped()
        .background { TrackArtworkBackdrop(url:store.audioURL(track)) }
        .background(Theme.bg)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius:18*(1-progress),topTrailingRadius:18*(1-progress)))
        .contentShape(Rectangle())
        .simultaneousGesture(cardDrag)
        .padding(.bottom,8*(1-progress))
        .animation(.spring(response:0.34,dampingFraction:0.88),value:expanded)
    }
}


private struct USBOutboundSyncReview:View {
    @EnvironmentObject private var store:LibraryStore
    @Environment(\.dismiss) private var dismiss
    let offer:USBOutboundOffer
    var body:some View {
        NavigationStack {
            LibraryToUSBSyncView(automaticOffer:offer,onCompleted:{dismiss()})
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Later") { dismiss() }.disabled(store.importing) } }
        }.interactiveDismissDisabled(store.importing)
    }
}


private struct LibraryStorageView:View {
    @EnvironmentObject private var store:LibraryStore
    @State private var usage:[(String,Int64)]=[]
    var body:some View {
        List {
            ForEach(usage.indices,id:\.self) { i in
                LabeledContent(usage[i].0,value:ByteCountFormatter.string(fromByteCount:usage[i].1,countStyle:.file))
            }
            Text("Compatible audio is shared with the library while an export is pending. Completed export candidates are removed automatically. Only the current pending or interrupted export is retained for resume.").font(.caption).foregroundStyle(.secondary)
            Button("Remove unused temporary data") {
                Task { await store.maintainLocalStorage();usage=await store.localStorageBreakdown() }
            }.disabled(store.importing)
            Text("Library songs and edits are kept.").font(.caption).foregroundStyle(.secondary)
            if !store.experimentalConversions.isEmpty {
                DisclosureGroup("Last export audio adjustments (\(store.experimentalConversions.count))") {
                    ForEach(store.experimentalConversions,id:\.trackID) { item in
                        VStack(alignment:.leading,spacing:4) {
                            Text(item.title).font(.caption)
                            Text(item.reason).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if store.importing { USBOperationProgress(text:store.transferProgress,fraction:store.transferFraction) }
        }.navigationTitle("iPhone Storage")
        .task { usage=await store.localStorageBreakdown() }
    }
}


/// Keep a foreground USB job from being suspended by automatic screen lock.
/// A single app-wide lease also handles multiple iPad workspace views.
@MainActor private enum SyncIdleTimer {
    private static var previous:Bool?
    static func update(_ active:Bool) {
        if active {
            if previous==nil { previous=UIApplication.shared.isIdleTimerDisabled }
            UIApplication.shared.isIdleTimerDisabled=true
        } else if let restore=previous {
            UIApplication.shared.isIdleTimerDisabled=restore;previous=nil
        }
    }
}

private struct USBReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let review: USBReview
    let confirm: () -> Void
    private func size(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
    private var insufficient: Bool {
        guard let free = review.available, let required = review.required else { return false }
        return free < required
    }
    @ViewBuilder private func details(_ title: String, _ lines: [String]) -> some View {
        if lines.isEmpty { LabeledContent(title, value: "0") }
        else {
            NavigationLink {
                List(lines.indices, id: \.self) { index in Text(lines[index]).font(.callout) }.navigationTitle(title)
            } label: { LabeledContent(title, value: String(lines.count)) }
        }
    }
    var body: some View {
        NavigationStack {
            List {
                Section(review.drive) {
                    Text(review.message)
                    if review.mode != .recovery {
                        details("New tracks", review.added)
                        details("Updated tracks", review.updated)
                        LabeledContent("Unchanged tracks", value: String(review.unchanged))
                        details("Playlist changes", review.playlists)
                    }
                }
                Section("Files") {
                    details("To write", review.writes)
                    details("To remove", review.removals)
                    LabeledContent("Reused", value: String(review.reused))
                    LabeledContent("Write payload", value: size(review.payload))
                }
                Section("USB storage") {
                    LabeledContent("Format", value: review.format?.uppercased() ?? "Unknown")
                    LabeledContent("Free", value: review.available.map(size) ?? "Unknown")
                    if let required = review.required { LabeledContent("Estimated peak space", value: size(required)) }
                    if insufficient { Text("Not enough free space for this sync and its recovery copies.").foregroundStyle(.red) }
                    if review.format == nil { Text("The provider did not report a recognized format. The FAT file limit could not be checked.").font(.caption) }
                    if !review.warnings.isEmpty { details("Export warnings", review.warnings) }
                }
            }
            .navigationTitle(review.mode == .recovery ? "Recovery preview" : "Sync preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(review.mode == .recovery ? "Resume" : "Sync", action: confirm).disabled(insufficient)
                }
            }
        }
    }
}


struct LibrarySearchField:View {
    @Binding var query:String
    let focused:FocusState<Bool>.Binding
    var body:some View {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Playlists, tracks, artists, BPM, key", text: $query)
                            .focused(focused)
                            .onSubmit { focused.wrappedValue=false }
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .submitLabel(.search).accessibilityLabel("Search tracks, artists, BPM, key")
                        if !query.isEmpty {
                            Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                                .accessibilityLabel("Clear search")
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.horizontal, 14).padding(.vertical, 8)
    }
}

struct LibraryTrackDetails:View {
    let track:Track
    var compatible:Bool?=nil
    var played=false
    private var badge:Color {
        if track.preparationKey.isEmpty { return .gray.opacity(0.15) }
        guard let compatible else { return Theme.accent }
        return compatible ? .green : Color(white:0.72)
    }
    var body:some View {
                    HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title).font(.subheadline.weight(.medium)).lineLimit(1)
                        Text(track.artist.isEmpty ? "Unknown artist" : track.artist).font(.caption2).foregroundStyle(played ? Color.green : Color.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 4) {
                        Text((track.estimatedBPM ? "≈" : "") + track.bpmLabel).font(.caption.weight(.semibold).monospacedDigit())
                        Text(track.durationLabel).font(.caption2.monospacedDigit()).foregroundStyle(played ? Color.green : Color.secondary)
                    }.frame(width: 48, alignment: .trailing)
                    Text(track.preparationKey.isEmpty ? "—" : track.preparationKey.replacingOccurrences(of: " major", with: "").replacingOccurrences(of: " minor", with: "m"))
                        .font(.caption.weight(.bold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
                        .foregroundStyle(track.preparationKey.isEmpty ? Color.secondary : Color.black)
                        .frame(width: 36, height: 24)
                        .background(track.preparationKey.isEmpty ? Color.gray.opacity(0.15) : badge, in: RoundedRectangle(cornerRadius: 4))
                    }.foregroundStyle(played ? Color.green : Color.primary)
                    .frame(maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
    }
}

struct LibraryPlaylistRow:View {
    let item:Playlist
    var body:some View {
                        HStack(spacing: 12) {
                            Image(systemName: "music.note.list").foregroundStyle(Theme.accent)
                            Text(item.name).foregroundStyle(.primary)
                            Spacer()
                            Text("\(item.trackIDs.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }.frame(minHeight: 44).contentShape(Rectangle())
    }
}

struct TrackSort: Equatable, Codable {
    enum Column: String, CaseIterable, Codable { case order="Order", title="Title", bpm="BPM", key="Key" }
    var column:Column = .order
    var descending=false

    mutating func select(_ field:Column) {
        descending = column == field && !descending
        column=field
    }

    func apply(_ tracks:[Track]) -> [Track] {
        if column == .order { return descending ? Array(tracks.reversed()) : tracks }
        let direction:ComparisonResult = descending ? .orderedDescending : .orderedAscending
        return tracks.sorted { a,b in
            switch column {
            case .order: return false
            case .title: return a.title.localizedStandardCompare(b.title)==direction
            case .bpm:
                guard let x=a.preparationBPM else { return false }
                guard let y=b.preparationBPM else { return true }
                return descending ? x>y : x<y
            case .key:
                let x=a.preparationKey, y=b.preparationKey
                if x.isEmpty || y.isEmpty { return !x.isEmpty }
                return x.localizedStandardCompare(y)==direction
            }
        }
    }
}

struct TrackSortHeader:View {
    @Binding var sort:TrackSort
    var ranked=false
    var body:some View {
        HStack(spacing:8) {
            column(.order).frame(width:50)
            column(.title).frame(maxWidth:.infinity,alignment:.leading)
            column(.bpm).frame(width:48,alignment:.trailing)
            column(.key).frame(width:36)
        }.font(.system(size:10,weight:.semibold)).textCase(.uppercase)
    }
    private func column(_ field:TrackSort.Column) -> some View {
        let active = !ranked && sort.column == field
        return Button {
            if ranked { sort = TrackSort(column:field) }
            else { sort.select(field) }
        } label: {
            HStack(spacing:2) {
                Text(field.rawValue)
                if active { Image(systemName:sort.descending ? "chevron.down":"chevron.up").font(.system(size:8,weight:.bold)) }
            }.lineLimit(1).minimumScaleFactor(0.75).frame(minHeight:30).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(active ? Theme.accent : Color.secondary)
        .accessibilityValue(active ? (sort.descending ? "Descending":"Ascending") : "Unsorted")
    }
}

struct BrowserPlace:Equatable {
    let owner:String
    let collection:String
    private var key:String { "browser.\(owner).\(collection)" }
    static func deck(_ i:Int,collection:String) -> Self { Self(owner:"deck\(i)",collection:collection) }

    func sort(in defaults:UserDefaults = .standard) -> TrackSort {
        guard let data=defaults.data(forKey:key+".sort") else { return TrackSort() }
        return (try? JSONDecoder().decode(TrackSort.self,from:data)) ?? TrackSort()
    }
    func save(_ sort:TrackSort,in defaults:UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(sort),forKey:key+".sort")
    }
    func position(in defaults:UserDefaults = .standard) -> UUID? {
        defaults.string(forKey:key+".top").flatMap(UUID.init(uuidString:))
    }
    func saveTop(_ id:UUID?,in defaults:UserDefaults = .standard) {
        defaults.set(id?.uuidString,forKey:key+".top")
    }
}

// Keep a track identity so inserts and removals above it don't move the bookmark.
private struct TopTrack:PreferenceKey {
    static let defaultValue:UUID?=nil
    static func reduce(value:inout UUID?,nextValue:()->UUID?) {
        if value==nil { value=nextValue() }
    }
}

extension View {
    func rememberRow(_ id:UUID) -> some View {
        background {
            GeometryReader { geometry in
                let frame=geometry.frame(in:.named("trackViewport"))
                // First row with its center below the pinned column header.
                Color.clear.preference(key:TopTrack.self,value:frame.midY>50 ? id:nil)
            }
        }
    }

    func rememberList(_ place:BrowserPlace?,tracks:[Track]) -> some View {
        modifier(TrackPosition(place:place,tracks:tracks))
    }
}

private struct TrackPosition:ViewModifier {
    let place:BrowserPlace?
    let tracks:[Track]
    @State private var ready:BrowserPlace?
    func body(content:Content) -> some View {
        ScrollViewReader { reader in
            content.coordinateSpace(name:"trackViewport")
                .task(id:place) {
                    ready=nil
                    guard let place else { return }
                    if let id=place.position(), let index=tracks.firstIndex(where:{ $0.id==id }) {
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        reader.scrollTo(index,anchor:.top)
                    }
                    await Task.yield()
                    if !Task.isCancelled { ready=place }
                }
                .onPreferenceChange(TopTrack.self) { top in
                    if let top, let place, ready==place { place.saveTop(top) }
                }
        }
    }
}
