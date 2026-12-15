import SwiftUI
import Combine
import UniformTypeIdentifiers

@MainActor private final class DesktopSyncScreenState: ObservableObject {
    @Published var pairingCode = ""
    @Published var status: String?
    @Published var busy = false
    @Published var openSnapshot = false
    @Published var report: SyncReport?
}

struct DesktopSyncView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var ui = DesktopSyncScreenState()

    private var report: SyncReport? { ui.report ?? store.library.syncStates?.compactMap(\.lastReport).max(by: { $0.at < $1.at }) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14).fill(Theme.accent.opacity(0.12)).frame(width: 50, height: 50)
                            Image(systemName: "laptopcomputer.and.iphone").font(.system(size: 24)).foregroundStyle(Theme.accent)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Connect your desktop").font(.headline)
                            Text("Pull tracks and playlists from Recordbox on your private network.").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    SecureField("Paste RB1 pairing code", text: $ui.pairingCode)
                        .textInputAutocapitalization(.never).autocorrectionDisabled(true)
                        .font(.system(.caption, design: .monospaced))
                        .privacySensitive()
                    Button {
                        Task { await pullFromDesktop() }
                    } label: {
                        HStack {
                            Label("Pull from desktop", systemImage: "arrow.down.circle")
                            Spacer()
                            if ui.busy { ProgressView() }
                        }.font(.headline)
                    }.disabled(ui.pairingCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || ui.busy || store.importing)
                } header: { Text("Wi-Fi sync") } footer: {
                    Text("Start the desktop companion and paste its private pairing code. Both devices must be on the same network. The code is not saved when you close this screen.")
                }
                Section {
                    Button("Import snapshot file", systemImage: "doc.badge.arrow.down") { ui.openSnapshot = true }
                        .disabled(ui.busy || store.importing)
                } footer: {
                    Text("Use a JSON snapshot from the desktop companion if you're away from your computer.")
                }
                if let status = ui.status {
                    Section("Sync status") { Text(status).foregroundStyle(.secondary).textSelection(.enabled) }
                }
                if let report {
                    Section("Last pull · \(report.at.formatted(date: .abbreviated, time: .shortened))") {
                        resultRow("Tracks added", report.addedTracks)
                        resultRow("Track metadata updated", report.updatedTracks)
                        resultRow("Existing tracks linked", report.matchedTracks)
                        resultRow("Playlists added", report.addedPlaylists)
                        resultRow("Playlists updated", report.updatedPlaylists)
                        if report.retainedDesktopDeletions > 0 { resultRow("Desktop deletions retained locally", report.retainedDesktopDeletions) }
                        if report.locallyDeletedPlaylists > 0 { resultRow("Local deletions respected", report.locallyDeletedPlaylists) }
                        if report.skippedSmartPlaylists > 0 { resultRow("Unsupported/smart playlists skipped", report.skippedSmartPlaylists) }
                        if report.skippedUnsupportedTracks > 0 { resultRow("Unsupported tracks skipped", report.skippedUnsupportedTracks) }
                        if !report.conflicts.isEmpty {
                            DisclosureGroup {
                                ForEach(Array(report.conflicts.enumerated()), id: \.offset) { _, conflict in
                                    Text(conflict).font(.caption).foregroundStyle(.secondary)
                                }
                            } label: { Label("\(report.conflicts.count) conflicts · mobile changes kept", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                        }
                    }
                }
                Section("Privacy") {
                    Label("Read-only desktop connection", systemImage: "lock.shield")
                    Label("Existing audio and mobile edits are preserved", systemImage: "checkmark.shield")
                    Text("Mobile changes are not uploaded automatically. Export edited playlists as XML from the playlist menu. Audio files are not part of a sync snapshot.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Desktop Sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(ui.busy) } }
            .interactiveDismissDisabled(ui.busy)
            .fileImporter(isPresented: $ui.openSnapshot, allowedContentTypes: [.json]) { result in
                switch result {
                case .success(let url):
                    ui.busy = true
                    Task {
                        defer { ui.busy = false }
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        do {
                            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                            guard size <= SyncManifest.maxBytes else { throw SyncError.tooLarge }
                            let data = try Data(contentsOf: url)
                            try apply(try SyncManifest.decode(data))
                        } catch { ui.status = error.localizedDescription }
                    }
                case .failure(let error): ui.status = error.localizedDescription
                }
            }
        }
    }

    private func resultRow(_ label: String, _ count: Int) -> some View {
        LabeledContent(label, value: String(count)).monospacedDigit()
    }
    private func apply(_ manifest: SyncManifest) throws {
        ui.report = try store.applyDesktopSnapshot(manifest)
        ui.status = "Library updated. Your changes are saved on this device."
    }
    private func pullFromDesktop() async {
        guard !ui.busy, !store.importing else { return }
        ui.busy = true
        ui.status = "Connecting to desktop…"
        defer { ui.busy = false }
        do {
            let pairing = try DesktopPairing.parse(ui.pairingCode)
            let manifest = try await DesktopSyncClient.fetch(pairing)
            try apply(manifest)
        } catch { ui.status = error.localizedDescription }
    }
}
