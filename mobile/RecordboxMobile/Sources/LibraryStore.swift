import SwiftUI
import UIKit
import Combine
import AVFoundation
import UniformTypeIdentifiers
import CryptoKit
import Darwin

@MainActor final class LibraryStore: ObservableObject {
    @Published private(set) var library = Library()
    @Published var error: String? { didSet { persistOperationStatus(force:true) } }
    @Published private(set) var importing = false
    @Published private(set) var playerHistory = [PlayerSession]()
    @Published private(set) var ratingConflicts = [PlayerRatingConflict]()
    @Published private(set) var recoveryPending = false
    private var ratingDecisions = [String:Int]()
    @Published private(set) var usbName: String?
    @Published private(set) var usbHasOneLibrary = false
    @Published private(set) var usbAudioOnly = false
    @Published private(set) var usbUsesOneLibrary = false
    @Published private(set) var transferProgress = "" {
        didSet {
            if transferProgress.isEmpty { transferFraction=0 }
            persistOperationStatus(force:transferProgress.isEmpty)
        }
    }
    private var lastProgressWrite = Date.distantPast
    var usbOperationActive:Bool { importing || pairedSyncRunning }
    private func persistOperationStatus(force:Bool) {
        guard ready,force || Date().timeIntervalSince(lastProgressWrite)>=1 else { return }
        lastProgressWrite=Date()
        struct Status:Encodable { var date:Date;var phase:String;var busy:Bool;var progress:Double;var error:String?;var peakResidentBytes:Int64;var deepUSBChecks:Int }
        var usage=rusage();getrusage(RUSAGE_SELF,&usage)
        let status=Status(date:Date(),phase:transferProgress,busy:usbOperationActive,progress:transferFraction,error:error,peakResidentBytes:Int64(usage.ru_maxrss),deepUSBChecks:usbDeepCheckCount)
        if let data=try? JSONEncoder().encode(status) { try? data.write(to:root.appendingPathComponent("usb-operation-status.json"),options:.atomic) }
    }
    var phoneTracks: [Track] { library.tracks }
    @Published var notice: String?
    @Published private(set) var experimentalStage: URL?
    @Published private(set) var experimentalSummary = ""
    @Published private(set) var experimentalWarnings = [String]()
    @Published private(set) var experimentalConversions = [ExperimentalUSBWriter.AudioConversion]()
    @Published private(set) var transferFraction = 0.0
    private var usbRoot: URL?
    private var hardwareCatalog = Library()
    @Published var usbSyncOffer: USBInboundOffer?
    @Published private(set) var djPreferences=DJPreferences()
    struct ManualAnalysisDecision { var offer:USBInboundOffer;var profile:USBImportProfile }
    @Published var manualAnalysisDecision:ManualAnalysisDecision?
    @Published var usbOutboundOffer:USBOutboundOffer?
    private var usbConnection=UUID()
    private var usbDriveIdentity: String?
    private var disconnectRequested=false
    private var usbWorkers:[UUID:()->Void]=[:]
    private var manuallyDisconnected=false
    private var pairedSyncTask:Task<Void,Never>?
    @Published private var pairedSyncRunning=false { didSet { persistOperationStatus(force:true) } }
    private var localStorageMaintained=false
    var connectedUSBIdentity:String? { usbDriveIdentity }
    var canForgetUSB:Bool { !associatedUSBs.isEmpty }
    struct AssociatedUSB:Identifiable,Hashable { var id:String;var name:String;var connected:Bool }
    private func preferenceID(_ identity:String)->String {
        ExperimentalUSBWriter.sha(Data(String(identity.split(separator:"|").first ?? Substring(identity)).utf8))
    }
    var associatedUSBs:[AssociatedUSB] {
        let fm=FileManager.default,folder=root.appendingPathComponent("USB Preferences")
        let current=usbDriveIdentity.map(preferenceID)
        let directories=(try? fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.isSymbolicLinkKey])) ?? []
        return directories.compactMap { directory -> AssociatedUSB? in
            let id=directory.lastPathComponent
            guard id.count==64,id.allSatisfy({ $0.isHexDigit }),
                  (try? directory.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) != true,
                  fm.fileExists(atPath:directory.appendingPathComponent("paired.json").path) || fm.fileExists(atPath:directory.appendingPathComponent("last-outbound-fingerprint.txt").path) else { return nil }
            let record=(try? Data(contentsOf:directory.appendingPathComponent("paired.json"))).flatMap { try? JSONDecoder().decode([String:String].self,from:$0) }
            let info=(try? Data(contentsOf:directory.appendingPathComponent("volume-info.json"))).flatMap { try? JSONDecoder().decode([String:String].self,from:$0) }
            let name=(current==id ? usbName : nil) ?? record?["name"] ?? info?["name"] ?? "USB " + String(id.prefix(8))
            return AssociatedUSB(id:id,name:name,connected:current==id)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    var isUSBPaired:Bool {
        guard let preferences=usbPreferencesFolder else { return false }
        // A previous successful publication already required drive authorization.
        return FileManager.default.fileExists(atPath:preferences.appendingPathComponent("paired.json").path) || FileManager.default.fileExists(atPath:preferences.appendingPathComponent("last-outbound-fingerprint.txt").path)
    }
    private var clearAttemptedID:UUID?
    private var suppressAutomaticOutbound=false
    private var usbCatalogDigest="audio"
    private var checkedUSBRevision:USBChangeSnapshot?
    private(set) var usbDeepCheckCount=0
    private var lastInboundSuccessfulIDs=Set<UUID>()
    private var lastInboundPlaylistsSucceeded=false
    var cueConflicts: [HardwareCueConflict] { library.hardwareCueConflicts ?? [] }
    private var usbScoped = false
    private var usbFile: URL?
    @Published private(set) var usbLibrary = Library()
    private let root: URL
    private let usbRootInspector: @Sendable (URL) throws -> USBDriveRoot
    var connectedUSBRoot: URL? { usbRoot }
    private var file: URL { root.appendingPathComponent("library.json") }

    private var audioFolder: URL { root.appendingPathComponent("Audio", isDirectory: true) }
    private var ready = false
    private var preloadTask: Task<Void, Never>?
    private var preloadIdentity = ""
    @Published private(set) var preloadedTracks = 0
    @Published private(set) var preloadTotal = 0

    init(root overrideRoot: URL? = nil,usbRootInspector: @escaping @Sendable (URL) throws -> USBDriveRoot = { try USBDriveRoot.inspect($0) }) {
        self.usbRootInspector=usbRootInspector
        let manager = FileManager.default
        root = overrideRoot ?? manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RecordboxMobile", isDirectory: true)
        do {
            try manager.createDirectory(at: audioFolder, withIntermediateDirectories: true)
            if manager.fileExists(atPath: file.path) {
                library = try JSONDecoder().decode(Library.self, from: Data(contentsOf: file))
            }
            ready = true
            if let data=try? Data(contentsOf:root.appendingPathComponent("dj-preferences.json")),let preferences=try? JSONDecoder().decode(DJPreferences.self,from:data) { djPreferences=preferences }
            if let data=try? Data(contentsOf:root.appendingPathComponent("last-export-audio-adjustments.json")),let adjustments=try? JSONDecoder().decode([ExperimentalUSBWriter.AudioConversion].self,from:data) { experimentalConversions=adjustments }
            applyRequestedPlaylistRepair()
            let pointer=root.appendingPathComponent("last-experimental-export.txt")
            if let name=try? String(contentsOf:pointer,encoding:.utf8),name==URL(fileURLWithPath:name).lastPathComponent {
                let stage=root.appendingPathComponent("Experimental Exports").appendingPathComponent(name)
                if let data=try? Data(contentsOf:stage.appendingPathComponent("Recordbox-Experimental-Export.json")),let manifest=try? JSONDecoder().decode(ExperimentalUSBWriter.Manifest.self,from:data) {
                    experimentalStage=stage;experimentalSummary=manifest.summary
                    experimentalWarnings=manifest.warnings ?? []
                    experimentalConversions=manifest.conversions ?? []
                }
            }
            schedulePreload()
        } catch { self.error = "Unable to open library: \(error.localizedDescription). Existing data will not be overwritten." }
    }

    private func schedulePreload() {
        guard !importing else { return }
        let items = library.tracks.compactMap { track -> (Track, URL)? in
            guard let url = audioURL(track) else { return nil }; return (track, url)
        }
        let identity = items.map { $0.0.id.uuidString + "|" + $0.1.path }.joined(separator: "\n")
        guard identity != preloadIdentity else { return }
        preloadIdentity = identity; preloadTask?.cancel()
        preloadTotal = items.count; preloadedTracks = 0
        preloadTask = Task { [weak self] in
            for (track, url) in items {
                guard !Task.isCancelled else { return }
                do {
                    let levels = try await WaveformCache.shared.levels(for: url, hardwareFile: track.useLocalWaveform == true ? nil : track.hardwareWaveformFile)
                    guard !Task.isCancelled else { return }
                    if (track.hardwareRevision == nil || track.preparationKey.isEmpty) && (track.audioAnalysis?.version != 3 || track.suggestedBeatGrid == nil && track.beatGrid == nil) {
                        let worker = Task.detached(priority: .background) { () throws -> (TrackAnalysis?, BeatGrid?) in
                            let analysis = try (track.audioAnalysis?.version == 3 ? track.audioAnalysis : nil) ?? AudioAnalysis.analyze(url, preliminary: true, expectedBPM: track.preparationBPM)
                            guard let bpm = track.bpm ?? analysis.bpm, let bins = levels.first, bins.count > 1 else { return (analysis, nil) }
                            let end = min(bins.count - 1, Int(Double(bins.count) / max(1, track.duration) * 32))
                            let index = (1...max(1, end)).max { a, b in
                                max(0, bins[a].low - bins[a - 1].low) < max(0, bins[b].low - bins[b - 1].low)
                            } ?? 0
                            let candidate = BeatGrid(bpm: bpm, downbeat: analysis.beatPhase.map { $0 + (analysis.sampleStart ?? 0) } ?? (Double(index) / Double(bins.count) * track.duration))
                            return (analysis, try? GridAlignment.align(url: url, grid: candidate))
                        }
                        let result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                        guard !Task.isCancelled, let self, let current = self.library.tracks.first(where: { $0.id == track.id }), self.audioURL(current) == url, current.confirmedAnalysis == track.confirmedAnalysis, current.hardwareRevision == track.hardwareRevision else { continue }
                        self.change { library in
                            guard let i = library.tracks.firstIndex(where: { $0.id == track.id }) else { return }
                            if library.tracks[i].audioAnalysis?.version != 3 { library.tracks[i].audioAnalysis = result.0 }
                            if library.tracks[i].beatGrid == nil && library.tracks[i].suggestedBeatGrid == nil { library.tracks[i].suggestedBeatGrid = result.1 }
                        }
                    }
                } catch { /* Missing/disconnected media never blocks browsing. Retry at next launch. */ }
                if !Task.isCancelled { self?.preloadedTracks += 1 }
                await Task.yield()
            }
        }
    }

    func change(_ update: (inout Library) -> Void) {
        guard ready else { error = "Library is unavailable. Existing data is protected."; return }
        var next = library
        update(&next)
        let removedIDs=Set(library.tracks.map(\.id)).subtracting(next.tracks.map(\.id))
        let referenced=Set(next.tracks.compactMap(\.localFile))
        let discarded=Set(library.tracks.filter { removedIDs.contains($0.id) }.compactMap(\.localFile)).subtracting(referenced)
        do {
            try JSONEncoder().encode(next).write(to: file, options: .atomic)
            library = next
            // An explicit library deletion must release its app-owned audio once
            // no surviving track references it. Playlist removal keeps the track.
            if (try? audioFolder.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) != true {
                for name in discarded where name==URL(fileURLWithPath:name).lastPathComponent {
                    let url=audioFolder.appendingPathComponent(name)
                    if FileManager.default.fileExists(atPath:url.path) { try? FileManager.default.removeItem(at:url) }
                }
            }
            schedulePreload()
        } catch { self.error = "Could not save: \(error.localizedDescription)" }
    }

    private var usbPreferencesFolder: URL? {
        guard let identity=usbDriveIdentity else { return nil }
        let volume=String(identity.split(separator:"|").first ?? Substring(identity))
        return root.appendingPathComponent("USB Preferences",isDirectory:true).appendingPathComponent(ExperimentalUSBWriter.sha(Data(volume.utf8)),isDirectory:true)
    }
    private var syncProfileFile: URL? { usbPreferencesFolder?.appendingPathComponent("sync-profile.json") ?? root.appendingPathComponent("last-sync-profile.json") }
    func syncProfile() -> USBSyncProfile {
        let candidates=[syncProfileFile,root.appendingPathComponent("last-sync-profile.json"),usbFile?.deletingLastPathComponent().appendingPathComponent("sync-profile.json")].compactMap { $0 }
        for file in candidates { if let data=try? Data(contentsOf:file),let profile=try? JSONDecoder().decode(USBSyncProfile.self,from:data) { return profile } }
        return USBSyncProfile()
    }
    func saveSyncProfile(_ profile: USBSyncProfile) {
        guard let file = syncProfileFile else { return }
        do {
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            let data=try JSONEncoder().encode(profile);try data.write(to:file,options:.atomic)
            try data.write(to:root.appendingPathComponent("last-sync-profile.json"),options:.atomic)
        } catch { self.error = "Could not save sync selection: " + error.localizedDescription }
    }
    func saveSyncPlan(_ profile: USBSyncProfile) {
        guard let usbFile else { return }
        var selected = profile.selectedLibrary(library)
        selected.tracks = selected.tracks.map { profile.preparationTrack($0, forUSB: true) }
        struct Plan: Encodable {
            var target = "XDJ-AZ / OneLibrary"
            var status = "BLOCKED: OneLibrary and ANLZ production serialization is not validated"
            var fields: USBSyncFields
            var library: Library
        }
        let path = usbFile.deletingLastPathComponent().appendingPathComponent("sync-plan.json")
        do {
            try JSONEncoder().encode(Plan(fields: profile.fields, library: selected)).write(to: path, options: .atomic)
            saveSyncProfile(profile)
            notice = "Saved sync plan for \(selected.playlists.count) playlist(s), \(selected.tracks.count) track(s). Hardware export is not yet enabled."
        } catch { self.error = error.localizedDescription }
    }

    func changeUSB(_ update: (inout Library) -> Void) {
        guard ready, let usbFile else { return }
        var next = usbLibrary; update(&next)
        do { try JSONEncoder().encode(next).write(to: usbFile, options: .atomic); usbLibrary = next }
        catch { self.error = "Could not save USB draft: " + error.localizedDescription }
    }

    func applyDesktopSnapshot(_ snapshot: SyncManifest) throws -> SyncReport {
        guard ready, !importing else { throw CocoaError(.fileWriteUnknown) }
        var next = library
        let report = try next.pull(snapshot)
        // Persist data and merge baseline in one atomic replacement.
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        library = next
        schedulePreload()
        return report
    }

    /// Each exact database revision has a separate preparation draft and a local
    /// copy of the original PDB. Connecting never modifies the selected drive.
    func openUSB(_ folder: URL,automaticOutbound:Bool=true,forceDeepCheck:Bool=false) async {
        guard ready, !importing else { return }
        let previousSuppression=suppressAutomaticOutbound
        suppressAutomaticOutbound = !automaticOutbound
        defer { suppressAutomaticOutbound=previousSuppression }
        if await clearUSBFromRequest(folder) { return }
        importing = true
        preloadTask?.cancel(); preloadIdentity = ""
        transferProgress = "Reading USB catalog…"
        defer {
            importing = false; transferProgress = ""; schedulePreload()
            if automaticOutbound && error==nil { schedulePairedUSBSync(reuseComparison:true) }
        }
        let scoped = folder.startAccessingSecurityScopedResource()
        var keepAccess = false
        defer { if scoped && !keepAccess { folder.stopAccessingSecurityScopedResource() } }
        do {
            let inspector=usbRootInspector
            let prepared = try await runUSBWorker(priority: .userInitiated) {
                let drive=try inspector(folder)
                let database = try DeviceLibrary.resolve("PIONEER/rekordbox/export.pdb", under: folder)
                let plus = try DeviceLibrary.resolve("PIONEER/rekordbox/exportLibrary.db", under: folder)
                let hasPlus = FileManager.default.fileExists(atPath: plus.path)
                let catalog = hasPlus ? plus : database
                guard FileManager.default.fileExists(atPath: catalog.path), !FileManager.default.fileExists(atPath:folder.appendingPathComponent(ExperimentalUSBWriter.replacementMarker).path), !FileManager.default.fileExists(atPath:folder.appendingPathComponent(USBIncrementalSync.marker).path) else {
                    let identity = SHA256.hash(data: Data(folder.standardizedFileURL.path.utf8)).map { String(format: "%02x", $0) }.joined()
                    return (Data(), Library(), "audio-" + identity, hasPlus, true, Data(),drive)
                }
                let size = try catalog.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0 && size <= (hasPlus ? 128 : 256) * 1024 * 1024 else { throw DeviceLibrary.Failure.invalid }
                // Coordinate access with the selected Files provider.
                var coordinatorError: NSError?
                var readResult: Result<Data, Error>?
                var walData = Data()
                NSFileCoordinator().coordinate(readingItemAt: catalog, options: [], error: &coordinatorError) { url in
                    readResult = Result {
                        let before = try FileManager.default.attributesOfItem(atPath: url.path)
                        let data = try Data(contentsOf: url)
                        let originalWal = URL(fileURLWithPath: catalog.path + "-wal")
                        let wal = FileManager.default.fileExists(atPath: originalWal.path) ? originalWal : URL(fileURLWithPath: url.path + "-wal")
                        if hasPlus && FileManager.default.fileExists(atPath: wal.path) {
                            let walBefore = try FileManager.default.attributesOfItem(atPath: wal.path)
                            guard (walBefore[.size] as? NSNumber)?.intValue ?? 0 <= 128 * 1024 * 1024 else { throw OneLibrary.Failure.invalid }
                            walData = try Data(contentsOf: wal)
                            let walAfter = try FileManager.default.attributesOfItem(atPath: wal.path)
                            guard walBefore[.size] as? NSNumber == walAfter[.size] as? NSNumber, walBefore[.modificationDate] as? Date == walAfter[.modificationDate] as? Date else { throw OneLibrary.Failure.invalid }
                        }
                        let after = try FileManager.default.attributesOfItem(atPath: url.path)
                        guard before[.size] as? NSNumber == after[.size] as? NSNumber, before[.modificationDate] as? Date == after[.modificationDate] as? Date else { throw OneLibrary.Failure.invalid }
                        return data
                    }
                }
                if let coordinatorError { throw coordinatorError }
                guard let readResult else { throw DeviceLibrary.Failure.invalid }
                let data = try readResult.get()
                var parsed = try hasPlus ? OneLibrary.read(data, wal: walData) : DeviceLibrary.read(data)
                if hasPlus, FileManager.default.fileExists(atPath: database.path) {
                    let size = try database.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size > 0, size <= 256 * 1024 * 1024 else { throw DeviceLibrary.Failure.invalid }
                    let legacy = try DeviceLibrary.read(Data(contentsOf: database))
                    var ratings = [String:Int]()
                    for track in legacy.tracks {
                        guard let raw = track.usbRelativePath else { continue }
                        let path = String(raw.drop(while: { $0 == "/" }))
                        guard ratings.updateValue(track.rating, forKey: path) == nil else { throw DeviceLibrary.Failure.invalid }
                    }
                    parsed.secondaryRatings = ratings
                    var sessions = parsed.playerSessions ?? []
                    PlayerSession.merge(legacy.playerSessions ?? [], into: &sessions)
                    if !sessions.isEmpty { parsed.playerSessions = sessions }
                }
                var digest = SHA256(); digest.update(data: data); digest.update(data: walData)
                let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
                // Also distinguish identical exports on differently named drives.
                let volumeHash = SHA256.hash(data: Data(folder.standardizedFileURL.path.utf8))
                    .map { String(format: "%02x", $0) }.joined()
                return (data, parsed, hash + "-" + volumeHash, hasPlus, false, walData,drive)
            }
            let drafts = root.appendingPathComponent("USB Drafts", isDirectory: true)
                .appendingPathComponent(prepared.2, isDirectory: true)
            try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
            let backup = drafts.appendingPathComponent(prepared.3 ? "original-exportLibrary.db" : "original-export.pdb")
            if !prepared.0.isEmpty && !FileManager.default.fileExists(atPath: backup.path) {
                try prepared.0.write(to: backup, options: .withoutOverwriting)
            }
            if !prepared.5.isEmpty {
                let walBackup = drafts.appendingPathComponent("original-exportLibrary.db-wal")
                if !FileManager.default.fileExists(atPath: walBackup.path) { try prepared.5.write(to: walBackup, options: .withoutOverwriting) }
            }
            let draft = drafts.appendingPathComponent("preparation.json")
            let library: Library
            if FileManager.default.fileExists(atPath: draft.path) {
                library = try JSONDecoder().decode(Library.self, from: Data(contentsOf: draft))
            } else {
                library = prepared.1
                try JSONEncoder().encode(library).write(to: draft, options: .atomic)
            }
            releaseUSBAccess()
            usbRoot = folder; usbScoped = scoped; usbFile = draft
            usbName = prepared.6.name
            usbDriveIdentity=prepared.6.identity;usbConnection=UUID();usbSyncOffer=nil;manualAnalysisDecision=nil;usbOutboundOffer=nil;checkedUSBRevision=nil
            if let preferences=usbPreferencesFolder {
                try? FileManager.default.createDirectory(at:preferences,withIntermediateDirectories:true)
                if let info=try? JSONEncoder().encode(["name":prepared.6.name,"identity":prepared.6.identity]) {
                    try? info.write(to:preferences.appendingPathComponent("volume-info.json"),options:.atomic)
                }
            }
            manuallyDisconnected=false
            if let bookmark=try? folder.bookmarkData(options:[],includingResourceValuesForKeys:nil,relativeTo:nil) {
                try? JSONEncoder().encode(RememberedUSB(bookmark:bookmark,identity:prepared.6.identity)).write(to:root.appendingPathComponent("remembered-usb.json"),options:.atomic)
            }
            usbCatalogDigest=prepared.4 ? "audio" : String(prepared.2.prefix(64))
            usbHasOneLibrary = prepared.3; usbAudioOnly = prepared.4; usbUsesOneLibrary = prepared.3 && !prepared.4
            self.usbLibrary = library
            schedulePreload()
            keepAccess = true
            hardwareCatalog = prepared.1
            ratingConflicts = []; ratingDecisions = [:]; playerHistory = []
            recoveryPending = USBReview.hasJournal(folder)
            do {
                if let file = usbPreferencesFolder?.appendingPathComponent("player-history.json") {
                    var archive = [PlayerSession]()
                    if FileManager.default.fileExists(atPath: file.path) {
                        archive = try JSONDecoder().decode([PlayerSession].self, from: Data(contentsOf: file))
                    }
                    let old = archive
                    PlayerSession.merge(prepared.1.playerSessions ?? [], into: &archive)
                    if archive != old { try JSONEncoder().encode(archive).write(to: file, options: .atomic) }
                    playerHistory = archive
                }
                let pendingReplacement=FileManager.default.fileExists(atPath:folder.appendingPathComponent(ExperimentalUSBWriter.replacementMarker).path)
                let pendingExport=FileManager.default.fileExists(atPath:folder.appendingPathComponent(".recordbox-export-transaction.json").path)
                if !pendingReplacement && !pendingExport && !FileManager.default.fileExists(atPath:folder.appendingPathComponent(USBIncrementalSync.marker).path) {
                    if automaticOutbound && isUSBPaired {
                        let tracks=self.library.tracks,audio=audioFolder,candidate=experimentalStage,identity=prepared.6.identity
                        let report:@Sendable(Int,Int,String)->Void={ [weak self] i,n,_ in Task { @MainActor in self?.transferProgress="Restoring USB audio \(i+1)/\(n)";self?.transferFraction=Double(i)/Double(max(1,n)) } }
                        let restored=try await runUSBWorker(priority:.utility) {
                            let current=try inspector(folder)
                            try ExperimentalUSBWriter.require(current.identity==identity && !current.readOnly,"USB changed before audio recovery")
                            return try ExperimentalUSBWriter.restoreMissingAudio(under:folder,tracks:tracks,audio:audio,candidate:candidate,progress:report)
                        }
                        if restored>0 {
                            let receipt:[String:Any]=["restored":restored,"date":Date().timeIntervalSince1970,"usb":prepared.6.name,"preservedCatalogAndAnalysis":true]
                            if let data=try? JSONSerialization.data(withJSONObject:receipt) { try? data.write(to:root.appendingPathComponent("usb-audio-recovery.json"),options:.atomic) }
                        }
                    }
                    try await detectUSBUpdates(forceDeep:forceDeepCheck)
                }
            }
            catch { self.error = "USB connected, but checking updates failed: \(error.localizedDescription)" }
        } catch {
            self.error = "Could not open USB catalog: \(error.localizedDescription)"
        }
    }

    private func releaseUSBAccess() {
        if usbScoped { usbRoot?.stopAccessingSecurityScopedResource() }
        usbScoped = false
        usbRoot = nil
    }

    func disconnectUSB() {
        guard !importing else { return }
        releaseUSBAccess()
        usbSyncOffer=nil;manualAnalysisDecision=nil;usbOutboundOffer=nil;usbDriveIdentity=nil;usbConnection=UUID()
        usbFile = nil; usbName = nil; usbHasOneLibrary = false; usbAudioOnly = false; usbUsesOneLibrary = false
        usbLibrary = Library()
        playerHistory = []; ratingConflicts = []; ratingDecisions = [:]; recoveryPending = false
        schedulePreload()
    }

    /// Both directions are copies. Every completed track is saved immediately;
    /// retry deduplicates by full audio SHA-256 and keeps target metadata edits.
    func transferTracks(_ ids: Set<UUID>, toUSB: Bool, includePlaylists: Bool, syncProfile: USBSyncProfile? = nil) async {
        guard ready, !importing, let usbRoot, let usbFile else { return }
        var phone = library
        importing = true; defer { importing = false; transferProgress = ""; schedulePreload() }
        var usb = usbLibrary
        let source = toUSB ? (syncProfile?.selectedLibrary(phone) ?? phone) : usb
        let selected = source.tracks.filter { ids.contains($0.id) }
        let backupFolder = root.appendingPathComponent("Transfer Backups")
        do {
            try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: true)
            let token = UUID().uuidString
            try JSONEncoder().encode(phone).write(to: backupFolder.appendingPathComponent(token + "-phone.json"), options: .withoutOverwriting)
            try JSONEncoder().encode(usb).write(to: backupFolder.appendingPathComponent(token + "-usb.json"), options: .withoutOverwriting)
        } catch { self.error = "Could not create transfer backup: " + error.localizedDescription; return }
        var mapping = [UUID: UUID](), failures = [String](), completed = 0
        for (number, original) in selected.enumerated() {
            transferFraction=Double(number)/Double(max(1,selected.count))
            transferProgress = "Copying \(number + 1)/\(selected.count)"
            var copiedFile: URL?
            do {
                var track = original
                if toUSB, let profile = syncProfile { track = profile.preparationTrack(original, forUSB: true) }
                let sourceURL: URL
                if toUSB {
                    guard let name = track.localFile, name == URL(fileURLWithPath: name).lastPathComponent else { throw CocoaError(.fileNoSuchFile) }
                    sourceURL = audioFolder.appendingPathComponent(name)
                } else {
                    guard let url = audioURL(track) else { throw CocoaError(.fileNoSuchFile) }; sourceURL = url
                    if track.cues == nil { track.cues = try await originalCues(track) }
                    if track.beatGrid == nil, let path = track.analysisRelativePath, !path.isEmpty {
                        let dat = try DeviceLibrary.resolve(path, under: usbRoot)
                        if FileManager.default.fileExists(atPath: dat.path) {
                            track.beatGrid = try await runUSBWorker(priority: .utility) {
                                guard (try dat.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 64 * 1024 * 1024 else { throw DeviceLibrary.Failure.invalid }
                                return try DeviceAnalysis.grid(Data(contentsOf: dat))
                            }
                        }
                    }
                }
                let directory = toUSB ? try preparationURL("Recordbox Prep/Audio", under: usbRoot) : audioFolder
                let copy = try await runUSBWorker(priority: .utility) { try LibraryTransfer.copy(sourceURL, into: directory) }
                copiedFile = copy.url
                var target = toUSB ? usb : phone
                // Backfill identity on an original track during a round trip.
                if let index = target.tracks.firstIndex(where: { $0.id == track.id && $0.transferHash == nil }),
                   let filename = target.tracks[index].localFile, !toUSB,
                   filename == URL(fileURLWithPath: filename).lastPathComponent,
                   (try? LibraryTransfer.hash(audioFolder.appendingPathComponent(filename))) == copy.hash { target.tracks[index].transferHash = copy.hash }
                let duplicate = target.tracks.contains { $0.transferHash == copy.hash }
                let destinationID = LibraryTransfer.mergeTrack(track, hash: copy.hash,
                    localFile: toUSB ? nil : copy.url.lastPathComponent,
                    usbPath: toUSB ? "Recordbox Prep/Audio/" + copy.url.lastPathComponent : nil, into: &target)
                if toUSB, let fields = syncProfile?.fields, let index = target.tracks.firstIndex(where: { $0.id == destinationID }) {
                    target.tracks[index] = fields.applying(original, to: target.tracks[index])
                }
                var proposedMapping = mapping; proposedMapping[track.id] = destinationID
                if includePlaylists && syncProfile == nil { LibraryTransfer.mergePlaylists(source, mapping: proposedMapping, into: &target) }
                // Destination commit happens before publishing UI state or deleting a duplicate copy.
                let destinationFile = toUSB ? usbFile : root.appendingPathComponent("library.json")
                try JSONEncoder().encode(target).write(to: destinationFile, options: .atomic)
                mapping = proposedMapping
                if toUSB { usb = target; usbLibrary = target } else { phone = target; library = target }
                if duplicate { try? FileManager.default.removeItem(at: copy.url) }
                copiedFile = nil; completed += 1
            } catch {
                if let copiedFile { try? FileManager.default.removeItem(at: copiedFile) }
                failures.append(original.title + ": " + error.localizedDescription)
            }
        }
        if toUSB && completed == selected.count && completed > 0 && syncProfile != nil {
            LibraryTransfer.mergePlaylists(source, mapping: mapping, into: &usb)
            for playlist in source.playlists {
                let identity = playlist.transferIdentity ?? playlist.id.uuidString
                if let index = usb.playlists.firstIndex(where: { ($0.transferIdentity ?? $0.id.uuidString) == identity }) {
                    usb.playlists[index].name = playlist.name
                    usb.playlists[index].trackIDs = playlist.trackIDs.compactMap { mapping[$0] }
                }
            }
            do { try JSONEncoder().encode(usb).write(to: usbFile, options: .atomic); usbLibrary = usb }
            catch { self.error = "Audio copied, but playlist draft sync failed: " + error.localizedDescription }
        }
        if toUSB && completed > 0 { saveTransferSnapshot(usb, under: usbRoot) }
        if !toUSB && completed > 0 { do { try await reconcileHardware() } catch { self.error = "Audio copied, but hardware analysis refresh failed: " + error.localizedDescription } }
        notice = "Copied \(completed) track(s). Both libraries and original audio were kept. " + (toUSB ? "USB copies are in Recordbox Prep; the XDJ database is unchanged." : "Copies are available under On iPhone after disconnecting USB.")
        if !failures.isEmpty { self.error = "\(failures.count) failed. Completed copies are saved; retry is safe.\n" + failures.prefix(6).joined(separator: "\n") }
    }

    func prepareExperimentalExport(_ profile: USBSyncProfile) async {
        guard ready,!importing else { return }
        saveSyncProfile(profile)
        let exportProfile=profile.usbExportProfile
        importing=true;error=nil;notice=nil;transferFraction=0;transferProgress="Preparing sync…"
        preloadTask?.cancel();preloadIdentity=""
        defer { importing=false;transferProgress="";schedulePreload() }
        let fingerprint=try? outboundFingerprint(profile)
        let selected=profile.selectedLibrary(library),audioFolder=audioFolder,usbRoot=usbRoot,usb=usbLibrary
        let identityFile=root.appendingPathComponent("audio-identities.json")
        let catalogBackup=usbFile?.deletingLastPathComponent().appendingPathComponent("original-exportLibrary.db")
        let stage=root.appendingPathComponent("Experimental Exports").appendingPathComponent(UUID().uuidString+".stage")
        let indexedPublication=usbPreferencesFolder.flatMap { try? Data(contentsOf:$0.appendingPathComponent("last-export-tracks.json")) }.flatMap { try? JSONDecoder().decode(PublishedTracks.self,from:$0) }
        let currentRevision=checkedUSBRevision
        let report: @Sendable (Int,Int,String)->Void = { [weak self] i,n,title in
            guard let owner=self else { return };Task { @MainActor in guard owner.importing else { return };owner.transferFraction=Double(i)/Double(max(1,n));owner.transferProgress="\(i)/\(n) · \(title)" }
        }
        let worker=Task.detached(priority:.utility) { () async throws -> ExperimentalUSBWriter.Manifest in
            var originals=[String:Track](),ambiguous=Set<String>(),analysisPaths=[String:String](),artworkPaths=[String:String]()
            if let usbRoot {
                let receipt=try? USBIncrementalSync.manifest(under:usbRoot)
                let indexed=USBVerifiedContentIndex.hashes(receipt:receipt,expectedManifestID:indexedPublication?.manifestID,verified:indexedPublication?.verified,current:currentRevision)
                let origins=try ExperimentalUSBWriter.conversionOrigins(under:usbRoot)
                for (index,track) in usb.tracks.enumerated() {
                    try Task.checkCancellation()
                    if index%64==0 { report(index,usb.tracks.count,"Comparing saved USB audio index…") }
                    guard let path=track.usbRelativePath,let url=try? DeviceLibrary.resolve(path,under:usbRoot),FileManager.default.fileExists(atPath:url.path) else { continue }
                    let hash=try indexed[path] ?? LibraryTransfer.hash(url)
                    var identities=[hash]
                    if let origin=origins[path],origin.exportSHA256==hash { identities.append(origin.sourceSHA256) }
                    for identity in Set(identities) { if originals[identity] != nil { ambiguous.insert(identity) } else { originals[identity]=track } }
                }
                for file in try DeviceAnalysis.hardwareIndex(under:usbRoot) { analysisPaths[file.audioPath]=file.analysisPath }
                if let catalogBackup,let data=try? Data(contentsOf:catalogBackup) {
                    let wal=(try? Data(contentsOf:URL(fileURLWithPath:catalogBackup.path+"-wal"))) ?? Data()
                    artworkPaths=try ExperimentalUSBWriter.artworkPaths(encrypted:data,wal:wal)
                }
            }
            var sources=[ExperimentalUSBWriter.Source]()
            for original in selected.tracks {
                guard let name=original.localFile,name==URL(fileURLWithPath:name).lastPathComponent else { throw ExperimentalUSBWriter.Failure.invalid("Attach/import local audio before export: "+original.title) }
                let url=audioFolder.appendingPathComponent(name),hash=try LibraryTransfer.hash(url)
                var track=original,analysis: URL?,artwork: URL?
                if let usbRoot,let source=originals[hash],!ambiguous.contains(hash),let path=source.usbRelativePath {
                    if let relative=analysisPaths[path] ?? source.analysisRelativePath,!relative.isEmpty {
                        analysis=try DeviceLibrary.resolve(relative,under:usbRoot)
                        if !FileManager.default.fileExists(atPath:analysis!.path) { analysis=nil }
                    }
                    if let relative=artworkPaths[path] { artwork=try DeviceLibrary.resolve(relative,under:usbRoot) }
                    if track.cues==nil,let analysis {
                        let dat=try DeviceAnalysis.read(ExperimentalUSBWriter.read(analysis)),extURL=analysis.deletingPathExtension().appendingPathExtension("EXT")
                        let ext=FileManager.default.fileExists(atPath:extURL.path) ? try DeviceAnalysis.read(ExperimentalUSBWriter.read(extURL)) : DeviceAnalysis.CueLists()
                        track.cues=(ext.memory ?? dat.memory ?? [])+(ext.hot ?? dat.hot ?? [])
                    }
                }
                track=exportProfile.preparationTrack(track, forUSB: true)
                if !exportProfile.fields.memoryCues && !exportProfile.fields.hotCues { track.cues=[] }
                sources.append(.init(track:track,audio:url,analysis:analysis,artwork:artwork,preserveGrid:false,includeKey:exportProfile.fields.key))
            }
            let manifest=try await ExperimentalUSBWriter.stage(sources,library:selected,at:stage,progress:report)
            var cache=AudioIdentityCache(file:identityFile);try cache.recordConversions(manifest,under:stage);try cache.save()
            return manifest
        }
        let workerID=UUID();usbWorkers[workerID]={ worker.cancel() }
        defer { usbWorkers.removeValue(forKey:workerID) }
        do {
            var manifest=try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
            manifest.sourceFingerprint=fingerprint
            try JSONEncoder().encode(manifest).write(to:stage.appendingPathComponent("Recordbox-Experimental-Export.json"),options:.atomic)
            let localRoot=root,retained=stage,names=Set(library.tracks.compactMap(\.hardwareWaveformFile))
            try await runUSBWorker(priority:.utility) {
                try MobileStorageMaintenance.prune(root:localRoot,keeping:retained,waveforms:names)
                try ExperimentalUSBWriter.require(FileManager.default.fileExists(atPath:retained.appendingPathComponent("Recordbox-Experimental-Export.json").path),"Active export disappeared during cache cleanup")
            }
            try stage.lastPathComponent.write(to:root.appendingPathComponent("last-experimental-export.txt"),atomically:true,encoding:.utf8)
            experimentalStage=stage;experimentalSummary=manifest.summary
            experimentalWarnings=manifest.warnings ?? []
            experimentalConversions=manifest.conversions ?? []
            try JSONEncoder().encode(experimentalConversions).write(to:root.appendingPathComponent("last-export-audio-adjustments.json"),options:.atomic)
            notice=isUSBPaired ? nil : "Ready to sync." + (experimentalWarnings.isEmpty ? "" : " \(experimentalWarnings.count) artwork item(s) skipped; review Artwork warnings in the export screen.") + (experimentalConversions.isEmpty ? "" : " \(experimentalConversions.count) track(s) converted to 24-bit WAV for export; library originals kept.")
        } catch {
            let message=error.localizedDescription,canceled=error is CancellationError || Task.isCancelled
            do {
                let parent=stage.deletingLastPathComponent(),name=stage.lastPathComponent
                _=try await Task.detached(priority:.utility) { try ExperimentalUSBWriter.clearFailedExports([name],under:parent) }.value
                self.error=canceled ? nil : "Sync preparation failed: "+message
                if canceled { notice="Export preparation canceled. Your library and USB are kept." }
            } catch { self.error="Sync preparation failed: "+message+". Temporary export storage could not be cleared; use Export storage to retry." }
        }
    }

    func failedExportStorage() async throws -> [ExperimentalUSBWriter.FailedExport] {
        guard !importing else { throw ExperimentalUSBWriter.Failure.invalid("Wait for the current operation to finish before measuring export storage") }
        let folder=root.appendingPathComponent("Experimental Exports"),keeping=Set([experimentalStage?.lastPathComponent].compactMap { $0 })
        return try await runUSBWorker(priority:.utility) { try ExperimentalUSBWriter.failedExports(under:folder,keeping:keeping) }
    }
    func clearFailedExportStorage(_ names: Set<String>) async {
        guard ready,!importing else { return }
        importing=true;error=nil;notice=nil;transferFraction=0;transferProgress="Clearing failed export attempts…"
        defer { importing=false;transferProgress="" }
        let folder=root.appendingPathComponent("Experimental Exports"),keeping=Set([experimentalStage?.lastPathComponent].compactMap { $0 })
        let report: @Sendable (Int,Int)->Void = { [weak self] i,n in
            Task { @MainActor [weak self] in guard self?.importing==true else { return };self?.transferFraction=Double(i)/Double(max(1,n));self?.transferProgress="Clearing failed exports \(i)/\(n)" }
        }
        do {
            let count=try await runUSBWorker(priority:.utility) { try ExperimentalUSBWriter.clearFailedExports(names,under:folder,keeping:keeping,progress:report) }
            notice="Cleared \(count) failed export attempt(s). Library music, cues and validated exports are kept."
        } catch { self.error="Export cleanup did not finish: "+error.localizedDescription+". Refresh storage to retry remaining attempts." }
    }

    func inspectUSBRoot(_ folder: URL) async throws -> USBDriveRoot {
        let scoped=folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let inspector=usbRootInspector
        return try await runUSBWorker(priority:.userInitiated) { try inspector(folder) }
    }
    func publishExperimentalExport(to folder: URL,rollback: Bool = false,replaceExisting: Bool = false,updateExisting: Bool = false,confirmedIdentity: String? = nil) async {
        guard ready,!importing,let stage=experimentalStage else { return }
        let scoped=folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        importing=true;error=nil;notice=nil
        defer { importing=false;transferProgress="" }
        do {
            if replaceExisting || updateExisting {
                guard let manifest=currentExportManifest(),manifest.sourceFingerprint==((try? outboundFingerprint(syncProfile())) ?? "") else {
                    throw ExperimentalUSBWriter.Failure.invalid("The library or sync selection changed after this export was staged. Build the current export before replacing the USB.")
                }
            }
            let report: @Sendable (Int,Int,String)->Void = { [weak self] i,n,path in
                guard let owner=self else { return };Task { @MainActor in guard owner.importing else { return };owner.transferFraction=Double(i)/Double(max(1,n));owner.transferProgress="\(i)/\(n) · \(path)" }
            }
            let identityFile=root.appendingPathComponent("audio-identities.json")
            let sparseCandidate=FileManager.default.fileExists(atPath:stage.appendingPathComponent(USBIncrementalSync.sparseFile).path)
            let publishedBaseline:USBInboundBaseline? = rollback ? nil : try await runUSBWorker(priority:.utility) {
                let manifest=try JSONDecoder().decode(ExperimentalUSBWriter.Manifest.self,from:Data(contentsOf:stage.appendingPathComponent("Recordbox-Experimental-Export.json")))
                if FileManager.default.fileExists(atPath:stage.appendingPathComponent(USBIncrementalSync.sparseFile).path) {
                    return try JSONDecoder().decode(USBInboundBaseline.self,from:Data(contentsOf:stage.appendingPathComponent("playlist-baseline.json")))
                }
                var cache=AudioIdentityCache(file:identityFile);try cache.recordConversions(manifest,under:stage);try cache.save()
                return try USBInboundFingerprint.exportedBaseline(under:stage)
            }
            let inspector=usbRootInspector
            let publicationState=usbPreferencesFolder.flatMap { try? Data(contentsOf:$0.appendingPathComponent("last-export-tracks.json")) }.flatMap { try? JSONDecoder().decode(PublishedTracks.self,from:$0) }
            let resultFile=root.appendingPathComponent("last-usb-diff.json")
            let deltaResult:USBIncrementalSync.Result? = try await runUSBWorker(priority:.utility) {
                let drive=try inspector(folder)
                try ExperimentalUSBWriter.require(!drive.readOnly,"This USB is read-only")
                if replaceExisting || updateExisting || confirmedIdentity != nil { try ExperimentalUSBWriter.require(confirmedIdentity==drive.identity,"The selected USB changed. Choose it again before syncing.") }
                if rollback { try ExperimentalUSBWriter.rollback(stage:stage,target:folder) }
                else if updateExisting || FileManager.default.fileExists(atPath:folder.appendingPathComponent(USBIncrementalSync.marker).path) {
                    let previous:ExperimentalUSBWriter.Manifest
                    if let pending=try USBIncrementalSync.pending(under:folder) { previous=pending.previous }
                    else { previous=try USBIncrementalSync.manifest(under:folder) }
                    let proof=publicationState?.manifestID==previous.id ? publicationState?.verified : nil
                    let result=try USBIncrementalSync.publish(stage:stage,to:folder,verified:proof,progress:report)
                    try JSONEncoder().encode(result).write(to:resultFile,options:.atomic)
                    let legacyMarker=folder.appendingPathComponent(ExperimentalUSBWriter.replacementMarker)
                    if FileManager.default.fileExists(atPath:legacyMarker.path) { try FileManager.default.removeItem(at:legacyMarker) }
                    return result
                } else {
                    if replaceExisting || FileManager.default.fileExists(atPath:folder.appendingPathComponent(ExperimentalUSBWriter.replacementMarker).path) {
                        report(0,1,"Checking staged export…")
                        let manifest=try JSONDecoder().decode(ExperimentalUSBWriter.Manifest.self,from:Data(contentsOf:stage.appendingPathComponent("Recordbox-Experimental-Export.json")))
                        try ExperimentalUSBWriter.validate(manifest,under:stage)
                        let required=try ExperimentalUSBWriter.exportPayloadBytes(manifest)
                        if let capacity=USBStorageCapacity.trusted(folder)?.total {
                            try ExperimentalUSBWriter.require(Int64(capacity)>=required+16*1024*1024,"This USB's total capacity is smaller than the staged export.")
                        }
                        report(0,1,"Publishing confirmed USB catalogues…")
                        let current=try inspector(folder)
                        try ExperimentalUSBWriter.require(current.identity==confirmedIdentity && !current.readOnly,"The USB changed before replacement. Nothing was reset.")
                        let result=try USBIncrementalSync.publish(stage:stage,to:folder,replaceExisting:true,progress:report)
                        try JSONEncoder().encode(result).write(to:resultFile,options:.atomic)
                        let legacyMarker=folder.appendingPathComponent(ExperimentalUSBWriter.replacementMarker)
                        if FileManager.default.fileExists(atPath:legacyMarker.path) { try FileManager.default.removeItem(at:legacyMarker) }
                        return result
                    }
                    try ExperimentalUSBWriter.publish(stage:stage,to:folder,progress:report)
                    let replacement=folder.appendingPathComponent(ExperimentalUSBWriter.replacementMarker)
                    if FileManager.default.fileExists(atPath:replacement.path) { try FileManager.default.removeItem(at:replacement) }
                }
                return nil
            }
            let completedFingerprint=currentExportManifest()?.sourceFingerprint
            if !rollback {
                let localRoot=root
                let refreshed=try await runUSBWorker(priority:.utility) {
                    let bytes=try Data(contentsOf:DeviceLibrary.resolve("PIONEER/rekordbox/exportLibrary.db",under:folder))
                    let hash=ExperimentalUSBWriter.sha(bytes),volumeHash=ExperimentalUSBWriter.sha(Data(folder.standardizedFileURL.path.utf8))
                    let directory=localRoot.appendingPathComponent("USB Drafts").appendingPathComponent(hash+"-"+volumeHash)
                    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                    let original=directory.appendingPathComponent("original-exportLibrary.db")
                    if !FileManager.default.fileExists(atPath:original.path) { try bytes.write(to:original,options:.withoutOverwriting) }
                    let parsed=try OneLibrary.read(bytes),draft=directory.appendingPathComponent("preparation.json")
                    try JSONEncoder().encode(parsed).write(to:draft,options:.atomic)
                    return (parsed,draft,hash)
                }
                hardwareCatalog=refreshed.0;usbLibrary=refreshed.0;usbFile=refreshed.1;usbCatalogDigest=refreshed.2
                usbHasOneLibrary=true;usbUsesOneLibrary=true;usbAudioOnly=false
                recoveryPending = false; ratingDecisions = [:]
            }
            notice=rollback ? "Interrupted sync rolled back." : nil
            if !rollback {
                // Reclaim completed scratch space before small local sync-state
                // writes, which can otherwise fail on an almost-full phone.
                do { try await runUSBWorker(priority:.utility) { try FileManager.default.removeItem(at:stage) } }
                catch { self.error="USB was written, but temporary export cleanup failed: "+error.localizedDescription }
                try? FileManager.default.removeItem(at:root.appendingPathComponent("last-experimental-export.txt"))
                experimentalStage=nil;experimentalSummary=""
            }
            if !rollback,let fingerprint=completedFingerprint,let preferences=usbPreferencesFolder,folder.standardizedFileURL==usbRoot?.standardizedFileURL {
                do {
                    try FileManager.default.createDirectory(at:preferences,withIntermediateDirectories:true)
                    if let publishedBaseline { try saveInboundBaseline(publishedBaseline) }
                    let pendingRatings = preferences.appendingPathComponent("ratings-pending")
                    if FileManager.default.fileExists(atPath: pendingRatings.path) { try FileManager.default.removeItem(at: pendingRatings) }
                    try fingerprint.write(to:preferences.appendingPathComponent("last-outbound-fingerprint.txt"),atomically:true,encoding:.utf8)
                    if let deltaResult,let reviewed=checkedUSBRevision {
                        let paths=Set(deltaResult.writtenPaths+["Recordbox-Experimental-Export.json"]),removed=Set(deltaResult.removedPaths)
                        let revision=try await runUSBWorker(priority:.utility) { try reviewed.refreshing(paths,removing:removed,under:folder) }
                        await rememberUSBRevision(revision)
                    } else { await rememberUSBRevision() }
                    if completedFingerprint == (try? outboundFingerprint(syncProfile())) {
                        if sparseCandidate {
                            // Untouched assets keep their original verification stamps;
                            // merely reviewing a new stamp never proves old manifest bytes.
                            var proof=publicationState?.verified
                            if proof != nil,let current=checkedUSBRevision {
                                for path in ["PIONEER/rekordbox/exportLibrary.db",LegacyDeviceLibrary.path,"Recordbox-Experimental-Export.json"] { proof?.files[path]=current.files[path] }
                            }
                            await savePublishedTracks(verified:proof != nil,inherited:proof)
                        } else { await savePublishedTracks(verified:true) }
                    }
                } catch { self.error="USB was written, but the iPhone could not save its sync history: "+error.localizedDescription }
            }
        } catch { self.error="USB sync did not complete: "+error.localizedDescription.trimmingCharacters(in:CharacterSet(charactersIn:". "))+". Your prepared export is retained. Tap Sync again to continue or restart after confirmation." }
    }

    private var importProfileFile: URL? { usbPreferencesFolder?.appendingPathComponent("simple-inbound-profile.json") }
    func usbImportProfile() -> USBImportProfile {
        guard let file = importProfileFile, let data = try? Data(contentsOf: file), let profile = try? JSONDecoder().decode(USBImportProfile.self, from: data) else { return USBImportProfile() }; return profile
    }
    func saveUSBImportProfile(_ profile: USBImportProfile) {
        guard let file = importProfileFile else { return }
        do {
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            try JSONEncoder().encode(profile).write(to: file, options: .atomic)
        } catch { self.error = error.localizedDescription }
    }

    /// One-way music import: no pairing, saved sync profile, or USB publication.
    func copyUSBMusicToLibrary(trackIDs:Set<UUID>?=nil) async {
        guard !usbOperationActive else { return }
        var profile=USBImportProfile();profile.playlists=false
        if let trackIDs { profile.allTracks=false;profile.trackIDs=trackIDs }
        await syncUSBToLibrary(profile,copyOnly:true)
    }

    /// Explicit inbound sync honors selected fields and never invokes an all-fields refresh afterward.
    func syncUSBToLibrary(_ profile: USBImportProfile,approval: USBInboundOffer? = nil,copyOnly:Bool=false,allowManualAnalysis:Bool=false) async {
        guard ready, !importing, let usbRoot else { return }
        importing = true; defer { importing = false; transferProgress = ""; schedulePreload() }
        preloadTask?.cancel(); preloadIdentity = ""
        transferProgress = "Reading USB analysis…"
        error = nil; notice = nil
        if !copyOnly && !ratingConflicts.isEmpty && profile.fields.metadata {
            error = "Review conflicting ratings in USB Sync Manager first."
            return
        }
        if !copyOnly { saveUSBImportProfile(profile) }
        if let approval,approval.connection != usbConnection { error="This USB connection changed. Check for updates again.";return }
        lastInboundSuccessfulIDs=[];lastInboundPlaylistsSucceeded=false
        let source = usbLibrary, ids = profile.selectedIDs(in: source)
        var diagnosticFailures = [[String:String]]()
        var mapping = approval?.trackMapping ?? [:], updated = 0, copied = 0, skipped = 0, failures = [String]()
        let work=source.tracks.filter { ids.contains($0.id) && (approval==nil || approval!.changedIDs.contains($0.id) || mapping[$0.id]==nil) }
        var processed=0
        do {
            let backup = root.appendingPathComponent("Transfer Backups")
            try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
            try JSONEncoder().encode(library).write(to: backup.appendingPathComponent(UUID().uuidString + "-inbound.json"), options: .withoutOverwriting)
            let freshRevision=await usbRevision(),indexFile=usbPreferencesFolder?.appendingPathComponent("inbound-content-index.json")
            let files = try await runUSBWorker(priority: .utility) {
                var index=indexFile.flatMap { try? Data(contentsOf:$0) }.flatMap { try? JSONDecoder().decode(USBInboundContentIndex.self,from:$0) } ?? USBInboundContentIndex()
                let references=try freshRevision.map { try index.hardware(under:usbRoot,current:$0) } ?? DeviceAnalysis.hardwareIndex(under:usbRoot)
                if let indexFile { try JSONEncoder().encode(index).write(to:indexFile,options:.atomic) }
                return references
            }
            let origins = try await runUSBWorker(priority:.utility) { try ExperimentalUSBWriter.conversionOrigins(under:usbRoot) }
            if let approval {
                let digest=try await runUSBWorker(priority:.utility) { try USBInboundFingerprint.catalog(under:usbRoot) }
                let revisions=Dictionary(uniqueKeysWithValues:files.filter { approval.hashes[$0.audioPath] != nil }.map { ($0.audioPath,$0.revision) })
                guard digest==approval.catalogDigest && revisions==approval.revisions else { throw ExperimentalUSBWriter.Failure.invalid("USB data changed after the sync prompt. Check for updates again.") }
            }
            // Existing phone audio is matched by bytes, independently of track/database IDs.
            for index in library.tracks.indices where library.tracks[index].transferHash == nil {
                guard let name = library.tracks[index].localFile, name == URL(fileURLWithPath: name).lastPathComponent else { continue }
                let url = audioFolder.appendingPathComponent(name)
                let hash = try? await runUSBWorker(priority: .utility) { try LibraryTransfer.hash(url) }
                if let hash { change { $0.tracks[index].transferHash = hash } }
            }
            let identityFile=root.appendingPathComponent("audio-identities.json")
            let localTracks=library.tracks,localAudio=audioFolder
            var payloadLocals=try await runUSBWorker(priority:.utility) {
                var cache=AudioIdentityCache(file:identityFile)
                let index=try cache.index(localTracks,audio:localAudio);try cache.save();return index
            }
            for (number, original) in work.enumerated() {
                if disconnectRequested { throw CancellationError() }
                transferFraction=0.15+0.85*Double(number)/Double(max(1,work.count))
                transferProgress = "Updating \(number+1)/\(work.count) · \(original.title)"
                processed += 1
                var newCopy: URL?
                var readStage="resolve audio", resolvedAudio=""
                do {
                    guard let path = original.usbRelativePath else { skipped += 1; continue }
                    let url = try DeviceLibrary.resolve(path, under: usbRoot)
                    resolvedAudio=url.path;readStage="hash USB audio"
                    let priorStamp=checkedUSBRevision?.files[path],now=freshRevision?.files[path]
                    let approvedHash=(now != nil && now==priorStamp) ? approval?.hashes[path] : nil
                    let hash = try await runUSBWorker(priority: .utility) { try approvedHash ?? LibraryTransfer.hash(url) }
                    let origin = origins[path].flatMap { $0.exportSHA256 == hash ? $0.sourceSHA256 : nil }
                    var matches = library.tracks.filter { $0.transferHash == hash || (origin != nil && $0.transferHash == origin) }
                    var payload:String?
                    if matches.isEmpty {
                        let conversion=origins[path]
                        let identity=try await runUSBWorker(priority:.utility) {
                            var cache=AudioIdentityCache(file:identityFile);let value=try cache.identity(url,hash:hash)
                            let original=conversion.flatMap { cache.originalForConverted(hash:$0.exportSHA256,source:$0.sourceSHA256,payload:value) }
                            try cache.save();return (value,original)
                        }
                        payload=identity.0
                        if let original=identity.1 { matches=library.tracks.filter { $0.transferHash==original } }
                        if matches.isEmpty,let payload { matches=payloadLocals[payload] ?? [] }
                    }
                    // Existing duplicate records must not cause another import or
                    // block updates. Prefer the record with preparation edits.
                    matches=AudioIdentityCache.preferred(matches).map { [$0] } ?? []
                    if copyOnly,!matches.isEmpty { skipped+=1;continue }
                    if let expected=approval?.hashes[path],expected != hash { throw ExperimentalUSBWriter.Failure.invalid("USB audio changed after the sync prompt") }
                    let applyChanges=approval==nil || approval!.changedIDs.contains(original.id) || matches.isEmpty
                    if matches.isEmpty && (!profile.audio || (approval != nil && !approval!.changedIDs.contains(original.id))) { skipped+=1;continue }
                    readStage="read USB analysis"
                    var incoming = original
                    if applyChanges, let reference = files.first(where: { $0.audioPath == path }) {
                        let metadata = incoming, fields = profile.fields, waveformFolder = root.appendingPathComponent("Hardware Waveforms")
                        incoming = try await runUSBWorker(priority:.utility) {
                            try autoreleasepool {
                                var incoming = metadata
                                let file = try reference.load(under:usbRoot)
                                incoming.analysisRelativePath = file.analysisPath
                                if fields.beatgrid || fields.metadata {
                                    incoming.beatGrid = try DeviceAnalysis.grid(file.dat, extended: file.ext)
                                    if let grid = incoming.beatGrid { incoming.bpm = grid.bpm }
                                }
                                if fields.memoryCues || fields.hotCues {
                                    let a = try DeviceAnalysis.read(file.dat), b = file.ext.isEmpty ? DeviceAnalysis.CueLists() : try DeviceAnalysis.read(file.ext)
                                    if a.memory != nil || a.hot != nil || b.memory != nil || b.hot != nil { incoming.cues = (b.memory ?? a.memory ?? []) + (b.hot ?? a.hot ?? []) }
                                }
                                if fields.waveforms, let bins = try AudioWaveform.hardware(file.extra) {
                                    let folder = waveformFolder
                                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                                    let name = "bands-v2-" + file.revision + ".rbw"
                                    try WaveformCache.encode(bins).write(to: folder.appendingPathComponent(name), options: .atomic)
                                    incoming.hardwareWaveformFile = name; incoming.useLocalWaveform = false
                                }
                                return incoming
                            }
                        }
                    }
                    readStage="save library update"
                    incoming.confirmedAnalysis = ConfirmedAnalysis(bpm: incoming.bpm, key: incoming.key, grid: incoming.beatGrid)
                    var next = library
                    let destinationID: UUID
                    if let existing = matches.first {
                        destinationID = existing.id
                        let index = next.tracks.firstIndex(where: { $0.id == existing.id })!
                        if applyChanges {
                            let fields=USBInboundComparison.fields(for:&incoming,existing:existing,selected:profile.fields)
                            var result=fields.applying(incoming,to:existing,allowManualAnalysis:allowManualAnalysis)
                            if approval?.ratingOnly.contains(original.id) == true {
                                result = existing
                                if fields.metadata { result.rating = incoming.rating }
                            }
                            if approval != nil && approval?.ratingOnly.contains(original.id) != true {
                                next.hardwareCueConflicts=next.hardwareCueConflicts?.compactMap { conflict in
                                    guard conflict.trackID==existing.id else { return conflict }
                                    var kept=conflict
                                    kept.memoryCues=(conflict.memoryCues ?? true) && !fields.memoryCues
                                    kept.hotCues=(conflict.hotCues ?? true) && !fields.hotCues
                                    return kept.memoryCues==true || kept.hotCues==true ? kept : nil
                                }
                            } else if approval == nil, let cues=incoming.cues,!HardwareMerge.sameCues(result.cues ?? [],existing.cues ?? []) {
                                var conflicts=next.hardwareCueConflicts ?? []
                                conflicts.removeAll { $0.trackID==existing.id }
                                conflicts.append(HardwareCueConflict(id:UUID().uuidString,trackID:existing.id,title:existing.title,usbCues:cues,memoryCues:fields.memoryCues,hotCues:fields.hotCues))
                                next.hardwareCueConflicts=conflicts;result.cues=existing.cues
                            }
                            next.tracks[index]=result
                        }
                    } else {
                        guard profile.audio else { skipped += 1; continue }
                        transferProgress="Copying new audio \(number+1)/\(work.count) · \(original.title)"
                        let destination = audioFolder
                        let copy = try await runUSBWorker(priority: .utility) { try LibraryTransfer.copy(url, into: destination) }
                        newCopy = copy.url
                        var filter = USBSyncProfile(); filter.fields = profile.fields
                        let clean = filter.preparationTrack(incoming)
                        destinationID = LibraryTransfer.mergeTrack(clean, hash: hash, localFile: copy.url.lastPathComponent, usbPath: nil, into: &next)
                        if let payload,let added=next.tracks.first(where:{ $0.id==destinationID }) { payloadLocals[payload,default:[]].append(added) }
                    }
                    var proposed = mapping; proposed[original.id] = destinationID
                    if profile.playlists && approval==nil { LibraryTransfer.mergePlaylists(source, mapping: proposed, into: &next) }
                    try JSONEncoder().encode(next).write(to: file, options: .atomic)
                    library = next; mapping = proposed
                    lastInboundSuccessfulIDs.insert(original.id)
                    if newCopy != nil { copied += 1 } else { updated += 1 }; newCopy = nil
                } catch {
                    if let newCopy { try? FileManager.default.removeItem(at: newCopy) }
                    let ns=error as NSError
                    diagnosticFailures.append(["title":original.title,"relativePath":original.usbRelativePath ?? "", "resolvedAudio":resolvedAudio,"stage":readStage,"domain":ns.domain,"code":String(ns.code),"details":String(describing:ns.userInfo)])
                    failures.append(original.title + ": " + error.localizedDescription)
                }
            }
            if profile.playlists,let approval {
                var next=library
                var selected=source;selected.playlists=source.playlists.filter { approval.changedPlaylistIDs.contains($0.transferIdentity ?? $0.id.uuidString) }
                USBInboundComparison.mergePlaylists(selected,mapping:mapping,into:&next,origins:approval.playlistOrigins,ownExport:approval.ownExport,authoritative:profile.allTracks)
                try JSONEncoder().encode(next).write(to:file,options:.atomic);library=next;lastInboundPlaylistsSucceeded=selected.playlists.allSatisfy { $0.trackIDs.allSatisfy { mapping[$0] != nil } }
            }
            notice = copyOnly ? "Copied \(copied) track(s); \(skipped) already present or unavailable. USB files and existing library edits were kept." : isUSBPaired ? nil : "Updated \(updated), copied \(copied), skipped \(skipped). Both audio copies are kept." + (approval == nil ? " \(cueConflicts.count) cue difference(s) need review." : "")
            let fm=FileManager.default
            let contents=(try? fm.contentsOfDirectory(atPath:usbRoot.appendingPathComponent("Contents").path)) ?? []
            let diagnostics:[String:Any] = ["date":Date().timeIntervalSince1970,"root":usbRoot.path,"catalogTracks":source.tracks.count,"selectedTracks":ids.count,"processedTracks":processed,"copied":copied,"updated":updated,"skipped":skipped,"contentsNames":contents,"failures":diagnosticFailures]
            if let data=try? JSONSerialization.data(withJSONObject:diagnostics,options:[.sortedKeys]) { try? data.write(to:root.appendingPathComponent("usb-inbound-diagnostics.json"),options:.atomic) }
            if !failures.isEmpty { error = "\(failures.count) failed; completed updates are saved.\n" + failures.prefix(5).joined(separator: "\n") }
        } catch { self.error = "USB → Library sync failed: " + error.localizedDescription }
    }

    /// Reopening rereads the catalog and ANLZ; never writes to the selected USB.
    func refreshUSBAnalysis() async {
        guard !importing, let folder = usbRoot else { return }
        await openUSB(folder)
    }

    func resolveCueConflict(_ conflict: HardwareCueConflict, useUSB: Bool) {
        change { library in
            if useUSB, let i = library.tracks.firstIndex(where: { $0.id == conflict.trackID }) { library.tracks[i].cues = conflict.resolvedCues(current: library.tracks[i].cues ?? []) }
            library.hardwareCueConflicts?.removeAll { $0.id == conflict.id }
        }
    }

    func reconcileHardware() async throws {
        guard let usbRoot else { return }
        let catalog = hardwareCatalog, phone = library, destination = root.appendingPathComponent("Hardware Waveforms")
        let audio = audioFolder
        let progress: @Sendable (String,Double) -> Void = { [weak self] text,fraction in
            Task { @MainActor [weak self] in if self?.importing == true { self?.transferFraction=min(1,max(0,fraction));self?.transferProgress = text } }
        }
        let snapshots = try await runUSBWorker(priority: .utility) { () throws -> [(Track, String, String)] in
            // Establish local identities first. Nothing on USB can update an empty phone library.
            var localByHash = [String:[Track]](), sizes = Set<Int>(), unknownSizes = false
            for var local in phone.tracks {
                try Task.checkCancellation()
                let localURL = local.localFile.flatMap { $0 == URL(fileURLWithPath:$0).lastPathComponent ? audio.appendingPathComponent($0) : nil }
                let hash = local.transferHash ?? localURL.flatMap { try? LibraryTransfer.hash($0) }
                guard let hash else { continue }
                local.transferHash = hash; localByHash[hash,default:[]].append(local)
                if let localURL, let size = try? localURL.resourceValues(forKeys:[.fileSizeKey]).fileSize { sizes.insert(size) }
                else { unknownSizes = true }
            }
            guard !localByHash.isEmpty else { return [] }
            var sources = catalog.tracks, sourcePaths = Set(sources.compactMap(\.usbRelativePath))
            let files = try DeviceAnalysis.hardwareIndex(under:usbRoot) { progress("Reading USB analysis · \($0) tracks",0.05+0.4*Double($0)/Double(max(1,catalog.tracks.count))) }
            let byPath = Dictionary(uniqueKeysWithValues:files.map { ($0.audioPath,$0) })
            for file in files where sourcePaths.insert(file.audioPath).inserted {
                sources.append(Track(title:URL(fileURLWithPath:file.audioPath).deletingPathExtension().lastPathComponent,usbRelativePath:file.audioPath))
            }
            let origins=try ExperimentalUSBWriter.conversionOrigins(under:usbRoot)
            var result = [(Track,String,String)]()
            for (number, original) in sources.enumerated() {
                try Task.checkCancellation()
                if number % 16 == 0 { progress("Matching USB tracks · \(number+1)/\(sources.count)",0.45+0.5*Double(number)/Double(max(1,sources.count))) }
                try autoreleasepool {
                    guard let path = original.usbRelativePath else { return }
                    let url = try DeviceLibrary.resolve(path,under:usbRoot)
                    guard FileManager.default.fileExists(atPath:url.path) else { return }
                    let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? -1
                    guard unknownSizes || sizes.contains(size) || origins[path] != nil else { return }
                    let physicalHash = try LibraryTransfer.hash(url)
                    var candidates=Set([physicalHash])
                    if let origin=origins[path],origin.exportSHA256==physicalHash { candidates.insert(origin.sourceSHA256) }
                    let identities=candidates.filter { localByHash[$0] != nil }
                    guard identities.count==1,let hash=identities.first else { return }
                    // Decode/cache waveform and cues only for audio actually present in the phone library.
                    var source = original
                    let reference = byPath[path]
                    var revision = reference?.revision ?? "catalog"
                    if let reference {
                        let file = try reference.load(under:usbRoot)
                        source.analysisRelativePath = file.analysisPath
                        source.beatGrid = try DeviceAnalysis.grid(file.dat,extended:file.ext)
                        if let grid = source.beatGrid { source.bpm = grid.bpm }
                        let a = try DeviceAnalysis.read(file.dat), b = file.ext.isEmpty ? DeviceAnalysis.CueLists() : try DeviceAnalysis.read(file.ext)
                        if a.memory != nil || a.hot != nil || b.memory != nil || b.hot != nil { source.cues = (b.memory ?? a.memory ?? []) + (b.hot ?? a.hot ?? []) }
                        if let bins = try AudioWaveform.hardware(file.extra) {
                            try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true)
                            let name = "bands-v2-"+file.revision+".rbw"
                            try WaveformCache.encode(bins).write(to:destination.appendingPathComponent(name),options:.atomic)
                            source.hardwareWaveformFile = name
                        }
                    }
                    guard reference != nil || source.bpm != nil || !source.key.isEmpty || source.playCount != nil else { return }
                    revision += "|\(source.bpm ?? 0)|\(source.key)|\(source.playCount ?? -1)"
                    result.append((source,revision,hash))
                }
            }
            var matches = [(Track,String,String)]()
            let grouped = Dictionary(grouping:result,by: { $0.2 })
            for (hash, locals) in localByHash {
                guard let candidates = grouped[hash], candidates.count == 1, let candidate = candidates.first else { continue }
                for local in locals {
                    var hardware = candidate.0; hardware.id = local.id
                    matches.append((hardware,candidate.1,hash))
                }
            }
            return matches
        }
        guard !snapshots.isEmpty else { return }
        // Full pre-merge metadata restore point; source USB and cue drafts are untouched.
        let backups = root.appendingPathComponent("Hardware Merge Backups")
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        let changed = snapshots.contains { hardware,revision,_ in library.tracks.first(where: { $0.id == hardware.id })?.hardwareRevision != revision }
        guard changed else { return }
        try JSONEncoder().encode(library).write(to: backups.appendingPathComponent(UUID().uuidString + ".json"), options: .withoutOverwriting)
        change { next in
            for (hardware,revision,hash) in snapshots {
                guard let i = next.tracks.firstIndex(where: { $0.id == hardware.id }), next.tracks[i].hardwareRevision != revision else { continue }
                let before = next.tracks[i]
                next.tracks[i] = HardwareMerge.applying(hardware, revision: revision, to: before)
                next.tracks[i].transferHash = hash
                if let cues = hardware.cues, !HardwareMerge.sameCues(before.cues ?? [], cues) {
                    var conflicts = next.hardwareCueConflicts ?? []
                    conflicts.removeAll { $0.trackID == before.id }
                    conflicts.append(HardwareCueConflict(id: before.id.uuidString + revision, trackID: before.id, title: before.title, usbCues: cues))
                    next.hardwareCueConflicts = conflicts
                } else { next.hardwareCueConflicts?.removeAll { $0.trackID == before.id } }
            }
        }
        notice = "Updated library from hardware analysis. Cues were preserved. \(cueConflicts.count) cue difference(s) need review in USB Sync Manager."
    }

    private func saveTransferSnapshot(_ library: Library, under usbRoot: URL) {
        do {
            let destination = try preparationURL("Recordbox Prep/Transfer-" + UUID().uuidString + ".json", under: usbRoot)
            try JSONEncoder().encode(library).write(to: destination, options: .withoutOverwriting)
        } catch { self.error = "Audio copies are saved, but the USB preparation snapshot failed: " + error.localizedDescription }
    }

    func scanUSBAudio() async {
        guard let usbRoot, !importing, ready else { return }
        importing = true; defer { importing = false; transferProgress = "" }
        do {
            let scan = try await runUSBWorker(priority: .utility) { try FolderImport.scan(usbRoot, recursive: true, separatePlaylists: false) }
            guard !scan.isEmpty else { notice = "No audio files were visible on this USB. Confirm the folder in Files; no source files changed."; return }
            var added = 0, failed = 0
            for (index, item) in scan.enumerated() {
                transferFraction=Double(index)/Double(max(1,scan.count))
                transferProgress = "Reading audio \(index + 1)/\(scan.count)"
                let relative = item.relativePath
                guard let url = try? DeviceLibrary.resolve(relative, under: usbRoot) else { continue }
                if usbLibrary.tracks.contains(where: { $0.usbRelativePath == relative }) { continue }
                do {
                    let details = try await AudioImport.inspect(url)
                    let track = Track(title: details.title.isEmpty ? url.deletingPathExtension().lastPathComponent : details.title,
                                      artist: details.artist, album: details.album, duration: details.duration, usbRelativePath: relative)
                    changeUSB { $0.tracks.append(track) }; added += 1
                } catch { failed += 1 }
            }
            notice = "Found \(added) new track(s); \(failed) could not be read. This reads audio tags, not OneLibrary playlists or analysis. Select tracks here to copy them to iPhone."
        } catch { self.error = "USB audio scan failed: " + error.localizedDescription }
    }

    func originalCues(_ track: Track) async throws -> [CuePoint]? {
        if let cues = track.cues { return cues }
        guard let usbRoot, let relative = track.analysisRelativePath, !relative.isEmpty else { return nil }
        return try await runUSBWorker(priority: .utility) {
            let dat = try DeviceLibrary.resolve(relative, under: usbRoot)
            let extRelative = (relative as NSString).deletingPathExtension + ".EXT"
            let ext = try DeviceLibrary.resolve(extRelative, under: usbRoot)
            var legacy = DeviceAnalysis.CueLists(), modern = DeviceAnalysis.CueLists()
            func read(_ url: URL) throws -> DeviceAnalysis.CueLists {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0 && size <= 64 * 1024 * 1024 else { throw DeviceLibrary.Failure.invalid }
                return try DeviceAnalysis.read(Data(contentsOf: url))
            }
            if FileManager.default.fileExists(atPath: dat.path) { legacy = try read(dat) }
            if FileManager.default.fileExists(atPath: ext.path) { modern = try read(ext) }
            return ((modern.memory ?? legacy.memory ?? []) + (modern.hot ?? legacy.hot ?? []))
                .sorted { $0.seconds < $1.seconds }
        }
    }

    private func preparationURL(_ relative: String, under root: URL) throws -> URL {
        let url = try DeviceLibrary.resolve(relative, under: root)
        let expected = root.resolvingSymlinksInPath().standardizedFileURL
            .appendingPathComponent(relative).standardizedFileURL
        // Don't follow even in-volume symlinks for app-owned write destinations.
        guard url.path == expected.path else { throw DeviceLibrary.Failure.unsafePath }
        return url
    }

    func savePreparationSnapshot() {
        guard let usbRoot, !importing else { return }
        do {
            let folder = try preparationURL("Recordbox Prep", under: usbRoot)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let filename = "Preparation-" + UUID().uuidString + ".json"
            let target = try preparationURL("Recordbox Prep/" + filename, under: usbRoot)
            try JSONEncoder().encode(usbLibrary).write(to: target, options: .withoutOverwriting)
            notice = "Saved Recordbox Prep/\(filename). This is a preparation backup, not a CDJ database update."
        } catch { self.error = "Could not save preparation: \(error.localizedDescription)" }
    }

    func addExamples() { change { $0.merge(.example) } }
    func audioURL(_ track: Track) -> URL? {
        if let name = track.localFile, name == URL(fileURLWithPath: name).lastPathComponent {
            let url = audioFolder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        if let usbRoot, let path = track.usbRelativePath,
           let url = try? DeviceLibrary.resolve(path, under: usbRoot),
           FileManager.default.fileExists(atPath: url.path) { return url }
        return nil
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
                library.tracks[i].audioAnalysis = nil
                library.tracks[i].transferHash = nil
                library.tracks[i].hardwareRevision = nil
                library.tracks[i].hardwareWaveformFile = nil
                library.tracks[i].useLocalWaveform = nil
                library.hardwareCueConflicts?.removeAll { $0.trackID == trackID }
                library.tracks[i].beatGrid = nil
                library.tracks[i].suggestedBeatGrid = nil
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

    func importFolder(_ folder: URL, recursive: Bool, separatePlaylists: Bool, destinationPlaylistID: UUID? = nil) async {
        guard ready, !importing else { return }
        importing = true
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        do {
            let report = try await runUSBWorker(priority: .userInitiated) {
                try FolderImport.scanReport(folder, recursive: recursive, separatePlaylists: separatePlaylists)
            }
            // Local-only diagnostics let us inspect provider URL remapping and
            // rejection counts without repeatedly guessing from an empty result.
            let diagnostics: [String: Any] = [
                "entries": report.entriesSeen, "files": report.filesSeen, "folders": report.foldersSeen,
                "hidden": report.skippedHidden, "symlinks": report.skippedSymlinks,
                "outsideRoot": report.skippedOutsideRoot, "coordinatorRemapped": report.coordinatedRootChanged,
                "listingMethods": report.listingStrategies.sorted(),
                "paths": report.diagnosticPaths, "scoped": scoped
            ]
            if let data = try? JSONSerialization.data(withJSONObject: diagnostics, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: root.appendingPathComponent("folder-import-diagnostics.json"), options: .atomic)
            }
            let items = report.items
            importing = false
            guard !items.isEmpty else {
                let extensions = report.extensions.sorted().prefix(12).joined(separator: ", ")
                error = "No audio candidates found. Scanned \(report.filesSeen) files and saw \(report.foldersSeen) subfolders. "
                    + (recursive ? "Subfolders were included. " : "Subfolders were not included; enable Include subfolders to search them. ")
                    + "Received \(report.entriesSeen) directory entries; skipped \(report.skippedHidden) hidden, \(report.skippedSymlinks) symlinks, \(report.skippedOutsideRoot) outside the selected folder. "
                    + (extensions.isEmpty ? "Folder: ‘\(folder.lastPathComponent)’. Access: \(scoped ? "granted" : "not newly granted"). Listing: \(report.listingStrategies.sorted().joined(separator: ", ")). If this NAS folder is visible in Files, use Import files with multiple songs, or copy the folder to On My iPhone and import that copy." : "File extensions seen: \(extensions).")
                return
            }
            let names = Dictionary(uniqueKeysWithValues: items.map { ($0.url, $0.playlistName) })
            let groups = Dictionary(uniqueKeysWithValues: items.map {
                ($0.url, separatePlaylists ? $0.url.deletingLastPathComponent() : folder)
            })
            await importFiles(items.map(\.url), playlistNames: names, playlistGroups: groups, destinationPlaylistID: destinationPlaylistID)
        } catch {
            importing = false
            self.error = "Could not import folder: \(error.localizedDescription)"
        }
    }

    func importFiles(_ urls: [URL], playlistNames: [URL: String] = [:], playlistGroups: [URL: URL] = [:], destinationPlaylistID: UUID? = nil) async {
        guard !importing, ready else { return }
        importing = true
        defer { importing = false }
        var failures: [String] = []
        var importedCount = 0
        var playlistsByFolder: [URL: UUID] = [:]
        let identityFile=root.appendingPathComponent("audio-identities.json"),localTracks=library.tracks,localAudio=audioFolder
        var payloadLocals:[String:[Track]]=(try? await runUSBWorker(priority:.utility) {
            var cache=AudioIdentityCache(file:identityFile);let index=try cache.index(localTracks,audio:localAudio);try cache.save();return index
        }) ?? [:]
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                if url.pathExtension.lowercased() == "xml" {

                    let imported = try CollectionXML.read(Data(contentsOf: url))
                    change { $0.merge(imported) }
                } else {
                    var filename = UUID().uuidString + "." + url.pathExtension.lowercased()
                    let relativePath: String? = nil
                    var destination = audioFolder.appendingPathComponent(filename)
                    do {
                        let copyTarget=destination
                        try await runUSBWorker(priority: .userInitiated) {
                            var coordinationError: NSError?
                            var copyError: Error?
                            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { source in
                                do { try FileManager.default.copyItem(at: source, to: copyTarget) }
                                catch { copyError = error }
                            }
                            if let coordinationError { throw coordinationError }
                            if let copyError { throw copyError }
                        }
                        let prepared=try await AudioImport.prepare(destination)
                        if prepared.url != destination {
                            try FileManager.default.removeItem(at:destination)
                            destination=prepared.url;filename=prepared.url.lastPathComponent
                        }
                        let details=prepared.details
                        var track = Track(title: details.title.isEmpty ? url.deletingPathExtension().lastPathComponent : details.title,
                                          artist: details.artist, album: details.album, duration: details.duration,
                                          localFile: relativePath == nil ? filename : nil,
                                          usbRelativePath: relativePath)
                        let inspected=destination
                        let identity=try await runUSBWorker(priority:.utility) {
                            let hash=try LibraryTransfer.hash(inspected)
                            var cache=AudioIdentityCache(file:identityFile);let payload=try cache.identity(inspected,hash:hash);try cache.save();return (hash,payload)
                        }
                        track.transferHash=identity.0
                        let candidates=library.tracks.filter { $0.transferHash==identity.0 }+(identity.1.flatMap { payloadLocals[$0] } ?? [])
                        let existing=AudioIdentityCache.preferred(candidates),selected=existing ?? track
                        var createdPlaylist: UUID?
                        change { library in
                            if existing==nil { library.tracks.append(track) }
                            if let destinationPlaylistID { library.add(selected.id,to:destinationPlaylistID) }
                            if let name = playlistNames[url], let group = playlistGroups[url] {
                                let id = playlistsByFolder[group] ?? UUID()
                                if let index = library.playlists.firstIndex(where: { $0.id == id }) {
                                    if !library.playlists[index].trackIDs.contains(selected.id) { library.playlists[index].trackIDs.append(selected.id) }
                                } else {
                                    library.playlists.append(Playlist(id: id, name: name, trackIDs: [selected.id]))
                                }
                                createdPlaylist = id
                            }
                        }
                        if !library.tracks.contains(where: { $0.id == selected.id }) {
                            try? FileManager.default.removeItem(at: destination)
                            failures.append(url.lastPathComponent)
                        } else {
                            if existing != nil { try? FileManager.default.removeItem(at:destination) }
                            else if let payload=identity.1 { payloadLocals[payload,default:[]].append(track) }
                            importedCount += 1
                            if let id = createdPlaylist, let group = playlistGroups[url] { playlistsByFolder[group] = id }
                        }
                    } catch {
                        try? FileManager.default.removeItem(at: destination)
                        throw error
                    }
                }
            } catch {
                let failure = error as NSError
                let underlying = (failure.userInfo[NSUnderlyingErrorKey] as? NSError)?.localizedDescription
                failures.append("\(url.lastPathComponent): \(failure.localizedDescription) [\(failure.domain) \(failure.code)]" + (underlying.map { " · " + $0 } ?? ""))
            }
        }
        if let report = try? JSONSerialization.data(withJSONObject: ["imported": importedCount, "failed": failures.count, "errors": failures], options: [.prettyPrinted, .sortedKeys]) {
            try? report.write(to: root.appendingPathComponent("last-import-report.json"), options: .atomic)
        }
        if !failures.isEmpty {
            error = "Imported \(importedCount) track(s); \(failures.count) failed.\n" + failures.prefix(8).joined(separator: "\n")
                + (failures.count > 8 ? "\nFull details are saved in the app’s local import report." : "")
        }
        else if !playlistNames.isEmpty { notice = "Imported \(importedCount) tracks into \(playlistsByFolder.count) playlist(s)." }
    }
}

@MainActor final class PreviewPlayer: ObservableObject {
    @Published private(set) var playing = false
    @Published private(set) var track: Track?
    @Published var error: String?
    let motionChanged = PassthroughSubject<Void, Never>()
    var position: Double { displayPosition }
    @Published private(set) var duration = 0.0
    @Published private(set) var waveform: [Float] = []
    @Published private(set) var detailWaveform: [WaveformBin] = []
    @Published private(set) var waveformLevels: [[WaveformBin]] = []
    @Published private(set) var waveformRevision = UUID()
    @Published private(set) var waveformLoading = false
    @Published private(set) var preparing = false
    private var transport: PreviewAudioTransport?
    private var timer: Timer?
    private var waveformTask: Task<Void, Never>?

    /// Read by the native waveform display link, never by a decoder operation.
    var displayPosition: Double { transport?.clock.snapshot().position ?? 0 }
    var clockPlaying: Bool { transport?.clock.snapshot().playing ?? false }

    func stop(deactivate: Bool = true) {
        transport?.stop(deactivate: deactivate); transport = nil
        track = nil; playing = false; preparing = false
        duration = 0; waveform = []; detailWaveform = []; waveformLevels = []
        waveformRevision = UUID(); waveformLoading = false
        timer?.invalidate(); timer = nil
        waveformTask?.cancel(); waveformTask = nil
    }

    func seek(_ seconds: Double) {
        guard seconds.isFinite, let transport else { return }
        let target = min(max(0, seconds), duration)
        transport.seek(target)
        motionChanged.send()
    }

    func triggerCue(_ candidate:Track,url:URL?,seconds:Double) {
        guard seconds.isFinite else { return }
        prepare(candidate,url:url)
        guard let transport else { return }
        TransportHaptics.button()
        playing=true
        transport.playFrom(min(max(0,seconds),duration))
        motionChanged.send()
    }

    func scrub(_ seconds: Double, finished: Bool) {
        guard seconds.isFinite, let transport else { return }
        let target = min(max(0, seconds), duration)
        transport.scrub(target,finished:finished)
        motionChanged.send()
    }

    func prepare(_ candidate: Track, url: URL?) {
        guard track?.id != candidate.id || transport == nil else { return }
        stop(deactivate: false)
        guard let url else { return }
        track = candidate; duration = max(0, candidate.duration); preparing = true
        transport = PreviewAudioTransport(url: url, initialDuration: duration, onReady: { [weak self] duration in
            Task { @MainActor in
                guard self?.track?.id == candidate.id else { return }
                self?.duration = duration; self?.preparing = false
            }
        }, onError: { [weak self] message in
            Task { @MainActor in
                guard self?.track?.id == candidate.id else { return }
                self?.error = message; self?.playing = false; self?.preparing = false
            }
        })
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let transport = self.transport else { return }
                let state = transport.clock.snapshot()
                if !self.preparing && self.playing != state.playing { self.playing = state.playing }
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        waveformLoading = true
        waveformTask = Task { [weak self] in
            let levels = (try? await WaveformCache.shared.levels(for: url, hardwareFile: candidate.useLocalWaveform == true ? nil : candidate.hardwareWaveformFile)) ?? []
            guard !Task.isCancelled, self?.track?.id == candidate.id else { return }
            self?.waveformLevels = levels
            self?.detailWaveform = levels.first ?? []
            self?.waveform = AudioWaveform.overview(levels.first ?? [])
            self?.waveformRevision = UUID()
            self?.waveformLoading = false
        }
    }

    func refreshWaveform(_ candidate: Track, url: URL?) {
        guard track?.id == candidate.id else { return }
        let reload = track?.hardwareWaveformFile != candidate.hardwareWaveformFile || track?.useLocalWaveform != candidate.useLocalWaveform
        if track != candidate { track = candidate }
        guard reload, let url else { return }
        waveformTask?.cancel(); waveformLoading = true
        waveformTask = Task { [weak self] in
            let levels = (try? await WaveformCache.shared.levels(for: url, hardwareFile: candidate.useLocalWaveform == true ? nil : candidate.hardwareWaveformFile)) ?? []
            guard !Task.isCancelled, self?.track?.id == candidate.id else { return }
            self?.waveformLevels = levels; self?.detailWaveform = levels.first ?? []
            self?.waveform = AudioWaveform.overview(levels.first ?? [])
            self?.waveformRevision = UUID(); self?.waveformLoading = false
        }
    }

    func play(_ candidate: Track, url: URL?) {
        guard track?.id != candidate.id || !playing else { return }
        toggle(candidate, url: url)
    }

    func pause() {
        transport?.pause();playing=false;motionChanged.send()
    }

    func toggle(_ candidate: Track, url: URL?) {
        guard let url else { stop(); error = "Audio is unavailable. Reconnect the USB drive or attach a file."; return }
        TransportHaptics.button()
        prepare(candidate, url: url)
        guard let transport else { return }
        if playing { transport.pause(); playing = false }
        else {
            if duration > 0 && position >= duration { transport.seek(0) }
            transport.play(); playing = true
        }
    }
}

/// All AVAudioEngine and file operations are confined to this serial queue.
/// The main thread only updates a small clock and posts coalesced seek requests.
private final class PreviewAudioTransport: @unchecked Sendable {
    let clock = PlaybackClock()
    private let queue = DispatchQueue(label: "Recordbox.preview.audio", qos: .userInteractive)
    private let lock = NSLock()
    private var invalidated = false
    private var wantsPlay = false
    private var pendingSeek: Double?
    private var seekQueued = false
    private var scratchWanted=false
    private var scratchTarget=0.0
    private var scratchInputVelocity=0.0
    private var scratchLastInput=0.0
    private var scratchState=VinylScratchState(position:0)
    private var scratchFadingIn=false
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var cache: PCMPreviewCache?
    private var nextFrame: AVAudioFramePosition = 0
    private var generation: UInt64 = 0
    private var basePosition = 0.0
    private var clockTimer: DispatchSourceTimer?
    private let onError: @Sendable (String) -> Void

    init(url: URL, initialDuration: Double, onReady: @escaping @Sendable (Double) -> Void,
         onError: @escaping @Sendable (String) -> Void) {
        self.onError = onError
        clock.update(position: 0, duration: initialDuration, playing: false)
        queue.async { [self] in
            do {
                guard !isInvalidated else { return }
                let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
                let format = file.processingFormat
                guard file.length > 0, format.sampleRate >= 8000, format.sampleRate <= 192000,
                      format.channelCount > 0, format.channelCount <= 8 else { throw CocoaError(.fileReadCorruptFile) }
                let cache = PCMPreviewCache(file: file)
                self.cache = cache
                engine.attach(node)
                engine.connect(node, to: engine.mainMixerNode, format: format)
                engine.prepare()
                try cache.warm(around: 0, radius: 4, shouldContinue: { !self.isInvalidated })
                guard !isInvalidated else { return }
                let duration = Double(file.length) / format.sampleRate
                clock.update(duration: duration)
                onReady(duration)
            } catch { fail(error) }
        }
    }

    private var isInvalidated: Bool { lock.lock(); defer { lock.unlock() }; return invalidated }
    private var playRequested: Bool { lock.lock(); defer { lock.unlock() }; return wantsPlay && !invalidated }
    private var hasNewSeek: Bool { lock.lock(); defer { lock.unlock() }; return pendingSeek != nil || invalidated }

    func playFrom(_ seconds:Double) {
        lock.lock();wantsPlay=true;lock.unlock()
        seek(seconds)
    }

    func play() {
        lock.lock(); wantsPlay = true;scratchWanted=false; lock.unlock()
        queue.async { [self] in
            guard !isInvalidated, playRequested else { return }
            do { try start(at: clock.snapshot().position, playing: true) } catch { fail(error) }
        }
    }

    func pause() {
        lock.lock(); wantsPlay = false; scratchWanted=false; lock.unlock()
        clock.update(playing: false)
        queue.async { [self] in
            generation &+= 1
            node.stop()
            clockTimer?.cancel(); clockTimer = nil
        }
    }

    func seek(_ seconds: Double) {
        clock.update(position: seconds)
        lock.lock()
        scratchWanted=false
        pendingSeek = seconds
        let enqueue = !seekQueued && !invalidated
        if enqueue { seekQueued = true }
        lock.unlock()
        if enqueue { queue.async { [self] in drainSeek() } }
    }

    /// Changes tape speed without stopping/rescheduling the player at each gesture.
    func scrub(_ seconds:Double,finished:Bool) {
        if finished { seek(seconds);return }
        let now=ProcessInfo.processInfo.systemUptime
        lock.lock()
        let begin = !scratchWanted && !invalidated
        let dt=now-scratchLastInput
        if !begin && dt>0.001 { scratchInputVelocity=min(24,max(-24,(seconds-scratchTarget)/dt)) }
        else { scratchInputVelocity=0 }
        scratchTarget=seconds;scratchLastInput=now;scratchWanted=true
        lock.unlock()
        clock.update(position:seconds)
        if begin { queue.async { [self] in
            do { try beginScratch(at:seconds) } catch { fail(error) }
        } }
    }
    private var scratching:Bool { lock.lock();defer { lock.unlock() };return scratchWanted && !invalidated }
    private func beginScratch(at seconds:Double) throws {
        guard scratching else { return }
        guard let cache else { lock.lock();scratchWanted=false;lock.unlock();return }
        generation &+= 1;let token=generation
        node.stop();clockTimer?.cancel();clockTimer=nil
        scratchState=VinylScratchState(position:seconds*cache.file.processingFormat.sampleRate)
        scratchFadingIn=true
        if !engine.isRunning {
            let session=AVAudioSession.sharedInstance()
            try session.setCategory(.playback);try session.setPreferredIOBufferDuration(0.005);try session.setActive(true)
            try engine.start()
        }
        for _ in 0..<3 { try scheduleScratch(token:token) }
        if scratching { node.play() }
    }
    private func scheduleScratch(token:UInt64) throws {
        guard generation==token,scratching,let cache else { return }
        lock.lock()
        let target=scratchTarget,age=ProcessInfo.processInfo.systemUptime-scratchLastInput
        let speed=age<0.10 ? scratchInputVelocity : 0
        lock.unlock()
        let rate=cache.file.processingFormat.sampleRate
        // Gentle positional feedback follows the finger without discontinuous seeks.
        let correction=min(6,max(-6,(target-scratchState.position/rate)*12))
        let velocity=min(24,max(-24,speed+correction))
        let buffer=try cache.scratch(state:&scratchState,targetVelocity:velocity,frames:512,fadeIn:scratchFadingIn)
        scratchFadingIn=false
        node.scheduleBuffer(buffer,completionCallbackType:.dataConsumed) { [weak self] _ in
            guard let self else { return }
            self.queue.async { [self] in
                guard self.generation==token,self.scratching else { return }
                do { try self.scheduleScratch(token:token) } catch { self.fail(error) }
            }
        }
    }

    private func drainSeek() {
        lock.lock()
        let target = pendingSeek
        pendingSeek = nil
        let stopped = invalidated
        lock.unlock()
        if let target, !stopped {
            do { try start(at: target, playing: playRequested) } catch { fail(error) }
        }
        lock.lock()
        let again = pendingSeek != nil && !invalidated
        if !again { seekQueued = false }
        lock.unlock()
        if again { queue.async { [self] in drainSeek() } }
    }

    func stop(deactivate: Bool) {
        lock.lock(); invalidated = true; wantsPlay = false; scratchWanted=false; pendingSeek = nil; lock.unlock()
        clock.update(playing: false)
        queue.async { [self] in
            generation &+= 1
            clockTimer?.cancel(); clockTimer = nil
            node.stop(); engine.stop(); cache = nil
            if deactivate { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        }
    }

    private func start(at seconds: Double, playing: Bool) throws {
        guard !isInvalidated, let cache else { return }
        let rate = cache.file.processingFormat.sampleRate
        let frame = min(cache.file.length, max(0, AVAudioFramePosition(seconds * rate)))
        generation &+= 1
        let token = generation
        node.stop()
        clockTimer?.cancel(); clockTimer = nil
        if frame == cache.file.length {
            clock.update(position: Double(frame) / rate, playing: false)
            return
        }
        nextFrame = frame
        if !playing {
            _ = try cache.segment(at: frame)
            guard !hasNewSeek else { return }
            clock.update(position: Double(frame) / rate, playing: false)
            return
        }
        if !engine.isRunning {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback)
            try session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
            try engine.start()
        }
        // Schedule decoded buffers ahead. A warm seek only copies the leading
        // partial second; no compressed-file decoder seek is needed.
        for _ in 0..<4 { try scheduleNext(token: token) }
        guard !hasNewSeek, playRequested else { return }
        basePosition = Double(frame) / rate
        node.play()
        clock.update(position: basePosition, playing: true)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05)
        timer.setEventHandler { [weak self] in
            guard let self, self.generation == token, self.playRequested, !self.hasNewSeek,
                  let render = self.node.lastRenderTime,
                  let time = self.node.playerTime(forNodeTime: render) else { return }
            self.clock.update(position: self.basePosition + Double(time.sampleTime) / time.sampleRate,
                              playing: true, at: AVAudioTime.seconds(forHostTime: render.hostTime))
        }
        clockTimer = timer; timer.resume()
        queue.async { [weak self] in self?.prefetch() }
    }

    private func scheduleNext(token: UInt64) throws {
        guard generation == token, let cache, nextFrame < cache.file.length else { return }
        let segment = try cache.segment(at: nextFrame)
        nextFrame = segment.next
        let final = nextFrame >= cache.file.length
        node.scheduleBuffer(segment.buffer, completionCallbackType: final ? .dataPlayedBack : .dataConsumed) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                guard !self.isInvalidated, self.generation == token else { return }
                if final {
                    self.clock.update(position: Double(cache.file.length) / cache.file.processingFormat.sampleRate, playing: false)
                    self.clockTimer?.cancel(); self.clockTimer = nil
                    self.lock.lock(); self.wantsPlay = false; self.lock.unlock()
                } else {
                    do { try self.scheduleNext(token: token); self.prefetch() } catch { self.fail(error) }
                }
            }
        }
    }

    private func prefetch() {
        guard !isInvalidated, !hasNewSeek, let cache else { return }
        let frame = AVAudioFramePosition(clock.snapshot().position * cache.file.processingFormat.sampleRate)
        try? cache.warm(around: frame, shouldContinue: { !self.hasNewSeek && self.playRequested })
    }

    private func fail(_ error: Error) {
        guard !isInvalidated else { return }
        clock.update(playing: false)
        lock.lock(); wantsPlay = false;scratchWanted=false; lock.unlock()
        onError("Audio preview: " + error.localizedDescription)
    }
}

extension LibraryStore {
    func setDJPreference(_ id:String,value:Int) {
        var next=djPreferences
        if value==0 { next.values.removeValue(forKey:id) } else { next.values[id]=value }
        do { try JSONEncoder().encode(next).write(to:root.appendingPathComponent("dj-preferences.json"),options:.atomic);djPreferences=next }
        catch { self.error="Could not save DJ preferences: "+error.localizedDescription }
    }
    func applyDJPreferences() async {
        guard ready,!importing,!disconnectRequested,let folder=usbRoot,let identity=usbDriveIdentity,!djPreferences.values.isEmpty else { return }
        let preferences=djPreferences,inspector=usbRootInspector,previous=checkedUSBRevision
        importing=true;transferProgress="Updating DJ preferences…"
        defer { importing=false;transferProgress="" }
        do {
            let changed=try await runUSBWorker(priority:.utility) {
                let drive=try inspector(folder)
                try ExperimentalUSBWriter.require(drive.identity==identity && !drive.readOnly,"USB changed or is read-only")
                return try preferences.apply(under:folder)
            }
            if !changed.isEmpty {
                let revision=try await runUSBWorker(priority:.utility) { try previous?.refreshing(changed,removing:[],under:folder) ?? USBChangeSnapshot.capture(under:folder) }
                await rememberUSBRevision(revision)
            }
            notice="DJ preferences applied. Load My Settings on the player."
        } catch { self.error="DJ preferences were not fully applied: "+error.localizedDescription }
    }
    private var inboundBaselineFile: URL? { usbPreferencesFolder?.appendingPathComponent("inbound-baseline.json") }
    private func saveInboundBaseline(_ value: USBInboundBaseline) throws {
        guard let file=inboundBaselineFile else { return }
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(value).write(to:file,options:.atomic)
    }
    func checkUSBForUpdates(automaticSync:Bool=true) async {
        guard ready,!importing,let usbRoot else { return }
        await openUSB(usbRoot,automaticOutbound:automaticSync,forceDeepCheck:true)
    }
    private struct USBComparisonReceipt:Codable {
        var snapshot:USBChangeSnapshot
        var analysisPolicy:Int?
        var baselineSHA256:String
    }
    private var usbComparisonFile:URL? { usbPreferencesFolder?.appendingPathComponent("usb-comparison.json") }
    private func usbRevision() async -> USBChangeSnapshot? {
        guard let folder=usbRoot else { return nil }
        let previous=usbComparisonFile.flatMap { try? Data(contentsOf:$0) }.flatMap { try? JSONDecoder().decode(USBComparisonReceipt.self,from:$0) }?.snapshot
        return try? await runUSBWorker(priority:.utility) { try USBChangeSnapshot.capture(under:folder,previous:previous) }
    }
    private func rememberUSBRevision(_ captured:USBChangeSnapshot?=nil) async {
        guard let file=usbComparisonFile,let baselineFile=inboundBaselineFile,let baseline=try? Data(contentsOf:baselineFile) else { return }
        let connection=usbConnection
        let revision:USBChangeSnapshot?
        if let captured { revision=captured } else { revision=await usbRevision() }
        guard connection==usbConnection,let revision else { return }
        let receipt=USBComparisonReceipt(snapshot:revision,analysisPolicy:1,baselineSHA256:ExperimentalUSBWriter.sha(baseline))
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        guard let data=try? encoder.encode(receipt) else { return }
        if (try? Data(contentsOf:file)) != data { try? data.write(to:file,options:.atomic) }
        checkedUSBRevision=revision
    }
    private func detectUSBUpdates(forceDeep:Bool=false) async throws {
        guard let usbRoot else { return }
        transferProgress="Checking USB changes…"
        let revision=await usbRevision()
        if !forceDeep,let revision,let receiptFile=usbComparisonFile,
           let data=try? Data(contentsOf:receiptFile),let saved=try? JSONDecoder().decode(USBComparisonReceipt.self,from:data),
           let baselineFile=inboundBaselineFile,let baseline=try? Data(contentsOf:baselineFile),
           saved.analysisPolicy==1,revision.matches(saved.snapshot),saved.baselineSHA256==ExperimentalUSBWriter.sha(baseline) {
            if saved.snapshot.version != revision.version { await rememberUSBRevision(revision) }
            checkedUSBRevision=revision;usbSyncOffer=nil;notice=nil;return
        }
        usbDeepCheckCount += 1
        let decisions = ratingDecisions
        let sourceCatalog=hardwareCatalog,draft=usbLibrary,phone=library,audio=audioFolder,connection=usbConnection
        let identityFile=root.appendingPathComponent("audio-identities.json")
        let digest=try await runUSBWorker(priority:.utility) { try USBInboundFingerprint.catalog(under:usbRoot) }
        let indexFile=usbPreferencesFolder?.appendingPathComponent("inbound-content-index.json")
        let published=usbPreferencesFolder.flatMap { try? Data(contentsOf:$0.appendingPathComponent("last-export-tracks.json")) }.flatMap { try? JSONDecoder().decode(PublishedTracks.self,from:$0) }
        let baseline=inboundBaselineFile.flatMap { try? Data(contentsOf:$0) }.flatMap { try? JSONDecoder().decode(USBInboundBaseline.self,from:$0) } ?? USBInboundBaseline()
        let progress: @Sendable (String,Double)->Void = { [weak self] text,fraction in
            Task { @MainActor [weak self] in guard self?.importing==true else { return };self?.transferProgress=text;self?.transferFraction=fraction }
        }
        let result=try await runUSBWorker(priority:.utility) { () async throws -> (Library,USBInboundOffer,USBInboundBaseline) in
            var contentIndex=indexFile.flatMap { try? Data(contentsOf:$0) }.flatMap { try? JSONDecoder().decode(USBInboundContentIndex.self,from:$0) } ?? USBInboundContentIndex()
            let receipt=try? USBIncrementalSync.manifest(under:usbRoot)
            let verifiedHashes=USBVerifiedContentIndex.hashes(receipt:receipt,expectedManifestID:published?.manifestID,verified:published?.verified,current:revision)
            var source=sourceCatalog,remap=[UUID:UUID]()
            let draftPaths=Dictionary(grouping:draft.tracks.compactMap { track in track.usbRelativePath.map { ($0,track.id) } },by: { $0.0 })
            for i in source.tracks.indices {
                let old=source.tracks[i].id
                if let path=source.tracks[i].usbRelativePath,let matches=draftPaths[path],matches.count==1 { source.tracks[i].id=matches[0].1 }
                remap[old]=source.tracks[i].id
            }
            for i in source.playlists.indices { source.playlists[i].trackIDs=source.playlists[i].trackIDs.compactMap { remap[$0] } }
            var paths=Set(source.tracks.compactMap(\.usbRelativePath))
            progress("Finding USB music…",0)
            let scan=try FolderImport.scan(usbRoot,recursive:true,separatePlaylists:false)
            for item in scan {
                try Task.checkCancellation()
                let path=item.relativePath
                guard paths.insert(path).inserted else { continue }
                if let details=try? await AudioImport.inspect(item.url) {
                    let id=draftPaths[path]?.first?.1 ?? UUID()
                    source.tracks.append(Track(id:id,title:details.title.isEmpty ? item.url.deletingPathExtension().lastPathComponent : details.title,artist:details.artist,album:details.album,duration:details.duration,sourceTrackID:"loose:"+path,usbRelativePath:path))
                }
            }
            let sourceIDs=Set(source.tracks.map(\.id)),identities=Set(source.playlists.map { $0.transferIdentity ?? $0.id.uuidString })
            for playlist in draft.playlists where !identities.contains(playlist.transferIdentity ?? playlist.id.uuidString) && playlist.trackIDs.allSatisfy({ sourceIDs.contains($0) }) { source.playlists.append(playlist) }
            var locals=[String:[Track]]()
            for (i,track) in phone.tracks.enumerated() {
                try Task.checkCancellation()
                if i % 32==0 { progress("Matching library \(i)/\(phone.tracks.count)",0.05+0.15*Double(i)/Double(max(1,phone.tracks.count))) }
                let hash=track.transferHash ?? track.localFile.flatMap { name in name==URL(fileURLWithPath:name).lastPathComponent ? try? LibraryTransfer.hash(audio.appendingPathComponent(name)) : nil }
                if let hash { locals[hash,default:[]].append(track) }
            }
            var identityCache=AudioIdentityCache(file:identityFile)
            let payloadLocals=try identityCache.index(phone.tracks,audio:audio)
            defer { try? identityCache.save() }
            let references=try revision.map { try contentIndex.hardware(under:usbRoot,current:$0) } ?? DeviceAnalysis.hardwareIndex(under:usbRoot)
            let byPath=Dictionary(uniqueKeysWithValues:references.map { ($0.audioPath,$0) })
            let origins=try ExperimentalUSBWriter.conversionOrigins(under:usbRoot)
            let (playlistOrigins,ownExport)=ExperimentalUSBWriter.inboundPlaylistOrigins(under:usbRoot)
            var observed=baseline,fingerprints=USBInboundBaseline(),hashes=[String:String](),revisions=[String:String](),trackHashes=[UUID:String](),mapping=[UUID:UUID]()
            var changed=Set<UUID>(),newHashes=Set<String>(),updatedIDs=Set<UUID>()
            var manualTitles=[String]()
            var conflicts = [PlayerRatingConflict](), ratingOnly = Set<UUID>()
            var redistribute = false
            fingerprints.ratings = [:]
            if observed.ratings == nil { observed.ratings = [:] }
            for (i,track) in source.tracks.enumerated() {
                try Task.checkCancellation()
                progress("\(i+1)/\(source.tracks.count) · \(track.title)",0.2+0.75*Double(i)/Double(max(1,source.tracks.count)))
                guard let path=track.usbRelativePath else { continue }
                try autoreleasepool {
                    let url=try DeviceLibrary.resolve(path,under:usbRoot)
                    guard FileManager.default.fileExists(atPath:url.path) else { return }
                    let hash=try contentIndex.hash(path,in:revision) ?? verifiedHashes[path] ?? LibraryTransfer.hash(url),reference=byPath[path]
                    hashes[path]=hash;trackHashes[track.id]=hash
                    if let reference { revisions[path]=reference.revision }
                    let origin=origins[path].flatMap { $0.exportSHA256==hash ? $0.sourceSHA256 : nil }
                    var candidates=(locals[hash] ?? [])+(origin.flatMap { locals[$0] } ?? [])
                    if candidates.isEmpty,let payload=try identityCache.identity(url,hash:hash) {
                        if let conversion=origins[path],let original=identityCache.originalForConverted(hash:conversion.exportSHA256,source:conversion.sourceSHA256,payload:payload) { candidates=locals[original] ?? [] }
                        if candidates.isEmpty { candidates=payloadLocals[payload] ?? [] }
                    }
                    let localMatch=AudioIdentityCache.preferred(candidates)
                    if let local=localMatch { mapping[track.id]=local.id }
                    var player = track
                    var base = baseline.ratings?[path]
                    let legacy = sourceCatalog.secondaryRatings?[path]
                    // Older receipts stored only a full track fingerprint. Accept a
                    // proposed baseline only when every other field also matches.
                    if base == nil, let saved = baseline.tracks[path], let local = localMatch {
                        for value in Set([track.rating, local.rating, legacy ?? track.rating]) {
                            var candidate = track
                            candidate.rating = value
                            if try USBInboundFingerprint.track(candidate,hash:hash,revision:reference?.revision ?? "") == saved {
                                base = value
                                break
                            }
                        }
                    }
                    if let local = localMatch, track.sourceTrackID?.hasPrefix("loose:") != true {
                        let conflict = PlayerRatingConflict(id: path, title: track.title, phone: local.rating, plus: track.rating, legacy: legacy)
                        let decision = decisions[path] ?? conflict.resolve(base: base)
                        if let decision {
                            if decision != track.rating || (legacy != nil && legacy != decision) { redistribute = true }
                            // A phone-only edit must not look like an inbound change.
                            if decision != local.rating || decisions[path] != nil || legacy != track.rating && legacy != nil {
                                player.rating = decision
                            }
                            source.tracks[i].rating = decision
                        } else { conflicts.append(conflict) }
                    }
                    let fingerprint = try USBInboundFingerprint.track(player, hash:hash, revision:reference?.revision ?? "")
                    fingerprints.tracks[path] = fingerprint
                    fingerprints.ratings?[path] = player.rating
                    if baseline.tracks[path] == fingerprint { observed.ratings?[path] = player.rating }
                    if baseline.tracks[path] == fingerprint, let choice = decisions[path], let local = localMatch, local.rating != choice {
                        ratingOnly.insert(track.id); changed.insert(track.id); updatedIDs.insert(local.id)
                        return
                    }
                    if baseline.tracks[path]==fingerprint,(localMatch?.confirmedAnalysis != nil || localMatch?.hasManualBeatGrid==true) { return }
                    guard let local=localMatch else { changed.insert(track.id);newHashes.insert(hash);return }
                    var incoming = player
                    if let base, player.rating != base {
                        var prior = player
                        prior.rating = base
                        if try USBInboundFingerprint.track(prior,hash:hash,revision:reference?.revision ?? "") == baseline.tracks[path] {
                            if local.rating != player.rating {
                                ratingOnly.insert(track.id); changed.insert(track.id); updatedIDs.insert(local.id)
                            } else {
                                observed.tracks[path] = fingerprint; observed.ratings?[path] = player.rating
                            }
                            return
                        }
                    }
                    if let reference {
                        let file=try reference.load(under:usbRoot)
                        incoming.beatGrid=try DeviceAnalysis.grid(file.dat,extended:file.ext)
                        if let grid=incoming.beatGrid { incoming.bpm=grid.bpm }
                        let a=try DeviceAnalysis.read(file.dat),b=file.ext.isEmpty ? DeviceAnalysis.CueLists() : try DeviceAnalysis.read(file.ext)
                        if a.memory != nil || a.hot != nil || b.memory != nil || b.hot != nil { incoming.cues=(b.memory ?? a.memory ?? [])+(b.hot ?? a.hot ?? []) }
                        if !file.extra.isEmpty,try DeviceAnalysis.sections(file.extra).contains(where: { $0.0=="PWV7" }) {
                            incoming.hardwareWaveformFile="bands-v2-"+file.revision+".rbw";incoming.useLocalWaveform=false
                        }
                    }
                    let manualConflict=local.hasManualBeatGrid && ((incoming.bpm.map { abs($0-(local.beatGrid?.bpm ?? 0))>0.03 } ?? false) || (incoming.beatGrid != nil && !USBInboundComparison.equivalentGrid(incoming.beatGrid,local.beatGrid)))
                    if manualConflict { manualTitles.append(local.title) }
                    if manualConflict || local.confirmedAnalysis == nil || USBInboundComparison.differs(incoming,from:local) { changed.insert(track.id);updatedIDs.insert(local.id) }
                    else { observed.tracks[path]=fingerprint; observed.ratings?[path] = player.rating }
                }
            }
            var changedPlaylists=Set<String>()
            for playlist in source.playlists {
                let identity=playlist.transferIdentity ?? playlist.id.uuidString
                let fingerprint=try USBInboundFingerprint.playlist(playlist,hashes:trackHashes)
                fingerprints.playlists[identity]=fingerprint
                guard baseline.playlists[identity] != fingerprint else { continue }
                let mapped=playlist.trackIDs.compactMap { mapping[$0] }
                if let i=USBInboundComparison.playlistIndex(playlist,mapped:mapped,in:phone,origin:playlistOrigins[identity],ownExport:ownExport),mapped.count==playlist.trackIDs.count,phone.playlists[i].name==playlist.name,phone.playlists[i].trackIDs==mapped { observed.playlists[identity]=fingerprint }
                else { changedPlaylists.insert(identity) }
            }
            contentIndex.record(hashes,snapshot:revision)
            if let indexFile { try JSONEncoder().encode(contentIndex).write(to:indexFile,options:.atomic) }
            var offer=USBInboundOffer(connection:connection,newTracks:newHashes.count,updatedTracks:updatedIDs.count,changedPlaylists:changedPlaylists.count,changedIDs:changed,changedPlaylistIDs:changedPlaylists,hashes:hashes,revisions:revisions,fingerprints:fingerprints,catalogDigest:digest,playlistOrigins:playlistOrigins,ownExport:ownExport,manualAnalysisTitles:manualTitles,trackMapping:mapping)
            offer.ratingOnly = ratingOnly
            offer.ratingConflicts = conflicts
            offer.redistributeRatings = redistribute
            return (source,offer,observed)
        }
        guard connection==usbConnection else { return }
        usbLibrary=result.0
        checkedUSBRevision = revision
        ratingConflicts = result.1.ratingConflicts
        if !ratingConflicts.isEmpty {
            usbSyncOffer = nil
            throw ExperimentalUSBWriter.Failure.invalid("Choose which ratings to keep in USB Sync Manager.")
        }
        if result.1.redistributeRatings && syncProfile().usbExportFields.metadata, let preferences = usbPreferencesFolder {
            try Data().write(to: preferences.appendingPathComponent("ratings-pending"), options: .atomic)
        }
        try saveInboundBaseline(result.2)
        usbSyncOffer=result.1.hasChanges ? result.1 : nil
        if !result.1.hasChanges { await rememberUSBRevision(revision) }
        notice=nil
        if !result.1.hasChanges { offerOutboundSyncIfNeeded() }
    }
    func applyUSBUpdates(_ offer: USBInboundOffer,profile: USBImportProfile,replaceManual:Bool?=nil) async {
        guard offer.connection==usbConnection,!importing else { error="Reconnect the USB and check for updates again.";return }
        if replaceManual==nil,!offer.manualAnalysisTitles.isEmpty,(profile.fields.metadata || profile.fields.beatgrid) {
            manualAnalysisDecision=ManualAnalysisDecision(offer:offer,profile:profile);return
        }
        manualAnalysisDecision=nil
        usbSyncOffer=nil
        let outboundWasClean=outboundIsCurrent()
        await syncUSBToLibrary(profile,approval:offer,allowManualAnalysis:replaceManual==true)
        var baseline=inboundBaselineFile.flatMap { try? Data(contentsOf:$0) }.flatMap { try? JSONDecoder().decode(USBInboundBaseline.self,from:$0) } ?? USBInboundBaseline()
        if baseline.ratings == nil { baseline.ratings = [:] }
        let included=profile.selectedIDs(in:usbLibrary)
        for track in usbLibrary.tracks {
            guard let path=track.usbRelativePath,let fingerprint=offer.fingerprints.tracks[path] else { continue }
            if !included.contains(track.id) || lastInboundSuccessfulIDs.contains(track.id) { baseline.tracks[path]=fingerprint; baseline.ratings?[path] = offer.fingerprints.ratings?[path] }
        }
        if !profile.playlists || lastInboundPlaylistsSucceeded { baseline.playlists.merge(offer.fingerprints.playlists) { _,new in new } }
        do { try saveInboundBaseline(baseline) } catch { self.error="Sync completed, but its revision record could not be saved: "+error.localizedDescription }
        if error==nil {
            await rememberUSBRevision()
            if replaceManual==false,!offer.manualAnalysisTitles.isEmpty {
                // The chosen manual grid still differs from the USB. Do not
                // acknowledge it as synchronized or inherit stale ANLZ hashes.
                if let preferences=usbPreferencesFolder {
                    try? FileManager.default.removeItem(at:preferences.appendingPathComponent("last-outbound-fingerprint.txt"))
                    try? FileManager.default.removeItem(at:preferences.appendingPathComponent("last-export-tracks.json"))
                }
                experimentalStage=nil
                try? FileManager.default.removeItem(at:root.appendingPathComponent("last-experimental-export.txt"))
            } else if outboundWasClean { markOutboundCurrent() }
            await maintainLocalStorage()
            offerOutboundSyncIfNeeded()
        }
    }
}


extension LibraryStore {
    private func runUSBWorker<T:Sendable>(priority:TaskPriority,operation:@escaping @Sendable () async throws -> T) async throws -> T {
        if disconnectRequested { throw CancellationError() }
        let worker=Task.detached(priority:priority,operation:operation),id=UUID()
        usbWorkers[id]={ worker.cancel() }
        defer { usbWorkers.removeValue(forKey:id) }
        return try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
    }
    private struct RememberedUSB:Codable { var bookmark:Data;var identity:String }
    /// Releases app access only. iOS has no public filesystem unmount API.
    func stopAndDisconnectUSB() async {
        disconnectRequested=true
        pairedSyncTask?.cancel()
        for cancel in usbWorkers.values { cancel() }
        transferProgress="Stopping sync…"
        while importing { try? await Task.sleep(for:.milliseconds(100)) }
        disconnectUSB()
        manuallyDisconnected=true
        disconnectRequested=false
        notice=nil
    }
    func reconnectKnownUSB() async {
        guard ready,!importing else { return }
        await cleanupUSBBackupsIfRequested()
        if !localStorageMaintained { await maintainLocalStorage() }
        guard !importing else { return }
        if let usbRoot {
            if await clearUSBFromRequest(usbRoot) { return }
            if (try? usbRootInspector(usbRoot)) == nil {
                disconnectUSB();manuallyDisconnected=false
            }
            return
        }
        guard let data=try? Data(contentsOf:root.appendingPathComponent("remembered-usb.json")),
              let remembered=try? JSONDecoder().decode(RememberedUSB.self,from:data) else { return }
        var stale=false
        guard let url=try? URL(resolvingBookmarkData:remembered.bookmark,options:[],relativeTo:nil,bookmarkDataIsStale:&stale) else { return }
        let scoped=url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let drive=try? usbRootInspector(url),drive.identity.split(separator:"|").first==remembered.identity.split(separator:"|").first else { manuallyDisconnected=false;return }
        if await clearUSBFromRequest(url) { return }
        guard !manuallyDisconnected else { return }
        await openUSB(url)
    }
}

extension LibraryStore {
    @discardableResult func persistTrackEdits(original:Track,edited:Track,originalTempo:String,tempo:String) -> Bool {
        guard let current=library.tracks.first(where: { $0.id==edited.id }) else {
            error="This track is no longer in the library.";return false
        }
        let merged=TrackEditPersistence.merging(original:original,edited:edited,current:current,originalTempo:originalTempo,tempo:tempo)
        if current==merged { return true }
        change { library in
            if let index=library.tracks.firstIndex(where: { $0.id==edited.id }) { library.tracks[index]=merged }
        }
        return library.tracks.first(where: { $0.id==edited.id })==merged
    }
}


extension LibraryStore {
    private func applyRequestedPlaylistRepair() {
        let request=root.appendingPathComponent("playlist-repair-request.json")
        guard FileManager.default.fileExists(atPath:request.path) else { return }
        do {
            let groups=try JSONDecoder().decode([[UUID]].self,from:Data(contentsOf:request))
            guard repairPlaylists(groups) else { return }
            try FileManager.default.removeItem(at:request)
        } catch { self.error="Playlist repair did not complete: "+error.localizedDescription }
    }
    @discardableResult func repairPlaylists(_ groups:[[UUID]]) -> Bool {
        do {
            // A completed request is safe to retry if interruption left its marker.
            let pending=groups.filter { group in group.dropFirst().contains { id in library.playlists.contains { $0.id==id } } }
            if pending.isEmpty { return true }
            let repaired=try PlaylistRepair.combining(pending,in:library)
            let backups=root.appendingPathComponent("Transfer Backups",isDirectory:true)
            try FileManager.default.createDirectory(at:backups,withIntermediateDirectories:true)
            try JSONEncoder().encode(library).write(to:backups.appendingPathComponent("playlist-repair-"+UUID().uuidString+".json"),options:.withoutOverwriting)
            try JSONEncoder().encode(repaired).write(to:file,options:.atomic)
            library=repaired
            let remap=Dictionary(uniqueKeysWithValues:pending.flatMap { group in group.dropFirst().map { ($0,group[0]) } })
            var profiles=[root.appendingPathComponent("last-sync-profile.json")]
            let preferences=root.appendingPathComponent("USB Preferences")
            if let iterator=FileManager.default.enumerator(at:preferences,includingPropertiesForKeys:nil) {
                for case let url as URL in iterator where url.lastPathComponent=="sync-profile.json" { profiles.append(url) }
            }
            for url in profiles {
                guard let data=try? Data(contentsOf:url),var profile=try? JSONDecoder().decode(USBSyncProfile.self,from:data) else { continue }
                profile.playlistIDs=Set(profile.playlistIDs.map { remap[$0] ?? $0 })
                try JSONEncoder().encode(profile).write(to:url,options:.atomic)
            }
            notice="Combined duplicate playlists, retaining all tracks. Original playlist records are backed up on this device."
            return true
        } catch { self.error="Could not combine playlists: "+error.localizedDescription;return false }
    }
}


extension LibraryStore {
    func outboundFingerprint(_ profile:USBSyncProfile,legacyPlaylistIdentity:Bool=false) throws -> String {
        struct State:Encodable { var writerVersion=6;var library:Library;var fields:USBSyncFields;var all:Bool;var selected:[String] }
        let exportProfile=profile.usbExportProfile
        var selected=exportProfile.selectedLibrary(library)
        selected.tracks=selected.tracks.map { canonicalExportTrack($0,profile:exportProfile) }
        if !legacyPlaylistIdentity {
            for index in selected.playlists.indices { selected.playlists[index].transferIdentity=nil }
        }
        let state=State(library:selected,fields:exportProfile.fields,all:profile.entireLibrary,selected:profile.entireLibrary ? [] : profile.playlistIDs.map(\.uuidString).sorted())
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        return ExperimentalUSBWriter.sha(try encoder.encode(state))
    }
    private func currentExportManifest() -> ExperimentalUSBWriter.Manifest? {
        guard let experimentalStage,let data=try? Data(contentsOf:experimentalStage.appendingPathComponent("Recordbox-Experimental-Export.json")) else { return nil }
        return try? JSONDecoder().decode(ExperimentalUSBWriter.Manifest.self,from:data)
    }
    func currentExportMatches(_ profile:USBSyncProfile) -> Bool {
        guard let expected=try? outboundFingerprint(profile) else { return false }
        guard let manifest=currentExportManifest(),manifest.version>=6 else { return false }
        return manifest.sourceFingerprint==expected
    }
    @discardableResult func prepareCurrentExport(_ profile:USBSyncProfile) async -> Bool {
        guard !importing else { return false }
        saveSyncProfile(profile)
        if !profile.entireLibrary {
            let missing=profile.playlistIDs.subtracting(Set(library.playlists.map(\.id)))
            guard missing.isEmpty else { error="\(missing.count) saved playlist selection(s) no longer exist. Review sync selection or choose All Tracks. The old staged export will not be written.";return false }
        }
        guard !profile.selectedTrackIDs(in:library).isEmpty else { error="Choose playlists or All Tracks to sync.";return false }
        if currentExportMatches(profile) {
            if let stage=experimentalStage,let data=try? Data(contentsOf:stage.appendingPathComponent(USBIncrementalSync.sparseFile)),let sparse=try? JSONDecoder().decode(USBIncrementalSync.Sparse.self,from:data),let usbRoot {
                let valid=(try? await runUSBWorker(priority:.utility) {
                    let manifest=try USBIncrementalSync.manifest(under:usbRoot)
                    return try manifest.id==sparse.baseID && sparse.catalogSHA == LibraryTransfer.hash(DeviceLibrary.resolve("PIONEER/rekordbox/exportLibrary.db",under:usbRoot))
                }) ?? false
                if valid { error=nil;return true }
            } else { error=nil;return true }
        }
        if await preparePlaylistOnly(profile) { return true }
        guard error==nil else { return false }
        await prepareExperimentalExport(profile)
        guard error==nil else { return false }
        guard currentExportMatches(profile) else {
            error="The library or export candidate changed during preparation. No USB write started. Retry Sync using the current library."
            return false
        }
        return true
    }
    func offerOutboundSyncIfNeeded() {
        guard !suppressAutomaticOutbound else { return }
        schedulePairedUSBSync()
    }
    private func schedulePairedUSBSync(reuseComparison:Bool=false) {
        guard !recoveryPending,isUSBPaired,!suppressAutomaticOutbound,!pairedSyncRunning,!disconnectRequested,!manuallyDisconnected else { return }
        let connection=usbConnection
        pairedSyncTask?.cancel()
        pairedSyncTask=Task { @MainActor [weak self] in
            guard let self,!Task.isCancelled else { return }
            while self.importing && !Task.isCancelled { try? await Task.sleep(for:.milliseconds(50)) }
            guard !Task.isCancelled,connection==self.usbConnection else { return }
            await self.syncPairedUSB(reuseComparison:reuseComparison)
        }
    }
    func pairUSB(expectedIdentity:String) throws {
        guard let folder=usbRoot,let preferences=usbPreferencesFolder,usbDriveIdentity==expectedIdentity else { throw DeviceLibrary.Failure.invalid }
        let drive=try usbRootInspector(folder)
        try ExperimentalUSBWriter.require(drive.identity==expectedIdentity && !drive.readOnly,"The USB changed or is read-only. Connect it again.")
        try FileManager.default.createDirectory(at:preferences,withIntermediateDirectories:true)
        try JSONEncoder().encode(["identity":expectedIdentity,"name":drive.name]).write(to:preferences.appendingPathComponent("paired.json"),options:.atomic)
        objectWillChange.send()
    }
    func pairAndSyncUSB(expectedIdentity:String) async {
        do { try pairUSB(expectedIdentity:expectedIdentity);await syncPairedUSB() }
        catch { self.error="Could not pair USB: "+error.localizedDescription }
    }
    func forgetUSB() async {
        let remembered=(try? Data(contentsOf:root.appendingPathComponent("remembered-usb.json"))).flatMap { try? JSONDecoder().decode(RememberedUSB.self,from:$0) }
        guard let identity=usbDriveIdentity ?? remembered?.identity else { return }
        await forgetUSB(ids:[preferenceID(identity)])
    }
    func forgetUSB(ids:Set<String>) async {
        let fm=FileManager.default
        let allowed=Set(associatedUSBs.map(\.id)),selected=ids.intersection(allowed)
        guard !selected.isEmpty else { return }
        let remembered=(try? Data(contentsOf:root.appendingPathComponent("remembered-usb.json"))).flatMap { try? JSONDecoder().decode(RememberedUSB.self,from:$0) }
        let forgetConnected=usbDriveIdentity.map { selected.contains(preferenceID($0)) } ?? false
        let forgetRemembered=remembered.map { selected.contains(preferenceID($0.identity)) } ?? false
        let draftProfile=forgetConnected ? usbFile?.deletingLastPathComponent().appendingPathComponent("sync-profile.json") : nil
        if forgetConnected { await stopAndDisconnectUSB() }
        do {
            var files=[URL]()
            if forgetRemembered { files.append(root.appendingPathComponent("remembered-usb.json")) }
            if forgetConnected || forgetRemembered { files.append(root.appendingPathComponent("last-sync-profile.json")) }
            if let draftProfile { files.append(draftProfile) }
            for file in files where fm.fileExists(atPath:file.path) { try fm.removeItem(at:file) }
            for id in selected {
                let preferences=root.appendingPathComponent("USB Preferences").appendingPathComponent(id)
                if fm.fileExists(atPath:preferences.path) { try fm.removeItem(at:preferences) }
                // Empty per-volume choices block legacy global/draft fallbacks.
                try fm.createDirectory(at:preferences,withIntermediateDirectories:true)
                try JSONEncoder().encode(USBSyncProfile()).write(to:preferences.appendingPathComponent("sync-profile.json"),options:.atomic)
                try JSONEncoder().encode(USBImportProfile()).write(to:preferences.appendingPathComponent("simple-inbound-profile.json"),options:.atomic)
            }
            notice=nil;error=nil;objectWillChange.send()
        } catch { self.error="Could not forget USB: "+error.localizedDescription }
    }
    func syncPairedUSB(reuseComparison:Bool=false) async {
        guard isUSBPaired,!pairedSyncRunning,!importing,!disconnectRequested,let identity=usbDriveIdentity else { return }
        if !ratingConflicts.isEmpty { return }
        pairedSyncRunning=true
        defer { pairedSyncRunning=false }
        let profile=syncProfile()
        if await refreshUSBForOutboundSync(profile,expectedIdentity:identity,reuseComparison:reuseComparison) { await applyDJPreferences();notice=nil;return }
        guard isUSBPaired,usbDriveIdentity==identity,!Task.isCancelled,!disconnectRequested,error==nil,usbSyncOffer==nil else { return }
        guard !profile.selectedTrackIDs(in:library).isEmpty else { return }
        guard await prepareCurrentExport(profile),!Task.isCancelled,!disconnectRequested,let folder=usbRoot else { return }
        do {
            let (drive,action)=try await syncDestination(folder,expectedIdentity:identity)
            guard isUSBPaired,!Task.isCancelled,!disconnectRequested else { return }
            switch action {
            case .writeEmpty,.resume: await publishExperimentalExport(to:drive.url,confirmedIdentity:identity)
            case .replace: await publishExperimentalExport(to:drive.url,replaceExisting:true,confirmedIdentity:identity)
            case .update: await publishExperimentalExport(to:drive.url,updateExisting:true,confirmedIdentity:identity)
            }
            if error==nil { await applyDJPreferences() }
            notice=nil
        } catch { self.error="USB sync failed: "+error.localizedDescription }
    }
    /// Refresh hardware changes before considering an outbound no-op. A saved
    /// selection fingerprint alone cannot prove the destination still exists.
    func refreshUSBForOutboundSync(_ profile:USBSyncProfile,expectedIdentity:String,reuseComparison:Bool=false) async -> Bool {
        guard ready,!importing,let folder=usbRoot else { return false }
        guard ratingConflicts.isEmpty else { error = "Resolve player ratings in USB Sync Manager."; return false }
        saveSyncProfile(profile)
        let previousSuppression=suppressAutomaticOutbound
        suppressAutomaticOutbound=true
        defer { suppressAutomaticOutbound=previousSuppression }
        error=nil;notice=nil
        // An interrupted app-owned export is not a new hardware library. Resume
        // its validated candidate before considering any USB-to-library changes.
        if FileManager.default.fileExists(atPath:folder.appendingPathComponent(".recordbox-export-transaction.json").path) || FileManager.default.fileExists(atPath:folder.appendingPathComponent(ExperimentalUSBWriter.replacementMarker).path) || FileManager.default.fileExists(atPath:folder.appendingPathComponent(USBIncrementalSync.marker).path) {
            do {
                let (drive,action)=try await syncDestination(folder,expectedIdentity:expectedIdentity)
                guard case .resume=action else {
                    error="This USB has an interrupted sync without a matching prepared candidate. Its files were kept; reconnect the original library to resume."
                    return false
                }
                usbSyncOffer=nil
                await publishExperimentalExport(to:drive.url,confirmedIdentity:expectedIdentity)
                return error==nil
            } catch { self.error="Could not resume USB sync: "+error.localizedDescription;return false }
        }
        // openUSB already compared this connection. Reuse it if a fresh,
        // lightweight revision is unchanged, instead of reading all audio twice.
        let revision:USBChangeSnapshot?
        if reuseComparison,let checkedUSBRevision { revision=checkedUSBRevision }
        else { revision=await usbRevision() }
        if revision==nil || revision != checkedUSBRevision { await openUSB(folder,automaticOutbound:false) }
        guard error==nil else { return false }
        guard usbDriveIdentity==expectedIdentity else { error="The selected USB changed. Check sync again.";return false }
        if let offer=usbSyncOffer,isUSBPaired { await applyUSBUpdates(offer,profile:usbImportProfile()) }
        guard error==nil else { return false }
        guard usbSyncOffer==nil else { if manualAnalysisDecision==nil { error="Pair this USB before syncing." };return false }
        if !outboundIsCurrent() { await acceptEquivalentExport(profile) }
        guard outboundIsCurrent() else { return false }
        let inspector=usbRootInspector,identityFile=root.appendingPathComponent("audio-identities.json"),comparedRevision=checkedUSBRevision
        let intact=(try? await runUSBWorker(priority:.utility) {
            var identityCache=AudioIdentityCache(file:identityFile)
            defer { try? identityCache.save() }
            let drive=try inspector(folder)
            guard drive.identity==expectedIdentity else { return false }
            let manifest=try JSONDecoder().decode(ExperimentalUSBWriter.Manifest.self,from:Data(contentsOf:folder.appendingPathComponent("Recordbox-Experimental-Export.json")))
            guard !manifest.files.isEmpty else { return false }
            for entry in manifest.files {
                if let comparedRevision {
                    // This snapshot already checked every file's regular-file,
                    // symlink, size and change metadata. Do not repeat thousands
                    // of provider round trips for an unchanged drive.
                    guard let file=comparedRevision.files[entry.path] else { return false }
                    if !entry.path.hasPrefix("Contents/") || file.bytes==Int64(entry.bytes) { continue }
                }
                let url=try DeviceLibrary.resolve(entry.path,under:folder)
                let values=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                guard values.isRegularFile==true,values.isSymbolicLink != true else { return false }
                // Hardware can legitimately resize its catalog and ANLZ data.
                // Audio payloads must still match the published size; the inbound
                // scan above also hashes their content when checking for changes.
                if entry.path.hasPrefix("Contents/"),(values.fileSize ?? -1) != entry.bytes {
                    guard let expected=identityCache.knownIdentity(hash:entry.sha256),
                          let actual=try identityCache.identity(url,hash:LibraryTransfer.hash(url)),actual==expected else { return false }
                }
            }
            return true
        }) ?? false
        guard intact else { return false }
        usbOutboundOffer=nil;notice=nil
        if let preferences=usbPreferencesFolder,!FileManager.default.fileExists(atPath:preferences.appendingPathComponent("last-export-tracks.json").path) { await savePublishedTracks(verified:false) }
        return true
    }
    private var ratingsPending: Bool {
        guard let folder = usbPreferencesFolder else { return false }
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent("ratings-pending").path)
    }
    private func outboundIsCurrent() -> Bool {
        guard !ratingsPending else { return false }
        guard let preferences=usbPreferencesFolder,let previous=try? String(contentsOf:preferences.appendingPathComponent("last-outbound-fingerprint.txt"),encoding:.utf8),let current=try? outboundFingerprint(syncProfile()) else { return false }
        return previous==current || previous == (try? outboundFingerprint(syncProfile(),legacyPlaylistIdentity:true))
    }
    private func markOutboundCurrent() {
        guard let preferences=usbPreferencesFolder,let current=try? outboundFingerprint(syncProfile()) else { return }
        do { try current.write(to:preferences.appendingPathComponent("last-outbound-fingerprint.txt"),atomically:true,encoding:.utf8) }
        catch { self.error="Could not save outbound sync state: "+error.localizedDescription }
    }
    func prepareOutboundSync(_ offer:USBOutboundOffer) async {
        guard offer.connection==usbConnection else { error="The USB connection changed.";return }
        _=await prepareCurrentExport(offer.profile)
    }
    func publishOutboundSync(_ offer:USBOutboundOffer) async {
        guard offer.connection==usbConnection,let usbRoot,let identity=usbDriveIdentity,currentExportMatches(offer.profile) else { error="The USB or library changed. Check sync again.";return }
        await publishExperimentalExport(to:usbRoot,replaceExisting:true,confirmedIdentity:identity)
    }
}


extension LibraryStore {
    struct RecoveryBackup:Identifiable {
        var id:String { url.path }
        var url:URL
        var record:ExperimentalUSBWriter.USBRecoveryRecord
        var bytes:Int64 { record.files.reduce(0) { $0+Int64($1.bytes) } }
    }
    func recoveryBackups() throws -> [RecoveryBackup] {
        let parent=root.appendingPathComponent("USB Recovery Backups"),fm=FileManager.default
        guard let iterator=fm.enumerator(at:parent,includingPropertiesForKeys:nil) else { return [] }
        var result=[RecoveryBackup]()
        for case let url as URL in iterator where url.lastPathComponent=="RECOVERY.json" {
            let record=try JSONDecoder().decode(ExperimentalUSBWriter.USBRecoveryRecord.self,from:Data(contentsOf:url))
            result.append(RecoveryBackup(url:url.deletingLastPathComponent(),record:record))
        }
        return result.sorted { $0.id<$1.id }
    }
    func restoreUSBRecovery(_ backup:RecoveryBackup) async {
        guard !importing,let usbRoot else { return }
        importing=true;error=nil;transferProgress="Restoring USB recovery…"
        defer { importing=false;transferProgress="" }
        let inspector=usbRootInspector
        do {
            try await runUSBWorker(priority:.utility) {
                let drive=try inspector(usbRoot)
                try ExperimentalUSBWriter.require(!drive.readOnly,"The USB is read-only")
                try ExperimentalUSBWriter.restorePhoneRecovery(backup.url,to:usbRoot,identity:drive.identity)
            }
            notice="USB recovery restored. Reconnect the drive to refresh its catalog."
        } catch { self.error="Recovery restore did not finish: "+error.localizedDescription+". The phone backup is kept; a marked partial restore can be retried." }
    }
}

extension LibraryStore {
    struct ClearUSBRequest:Codable { var id:UUID;var name:String;var volumeID:String;var discardWithoutBackup:Bool?=nil }
    /// One-shot maintenance request created only after the user explicitly requests a clear.
    @discardableResult func clearUSBFromRequest(_ folder:URL) async -> Bool {
        let requestURL=root.appendingPathComponent("clear-usb-request.json"),receipt=root.appendingPathComponent("usb-clear-result.json")
        guard !importing,let data=try? Data(contentsOf:requestURL),let request=try? JSONDecoder().decode(ClearUSBRequest.self,from:data),clearAttemptedID != request.id else { return false }
        clearAttemptedID=request.id
        importing=true;error=nil;notice=nil;usbSyncOffer=nil;usbOutboundOffer=nil
        preloadTask?.cancel();transferProgress="Clearing authorized disposable USB…"
        let scoped=folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() };importing=false;transferProgress="" }
        let inspector=usbRootInspector
        let report:@Sendable (Int,Int,String)->Void={ [weak self] i,n,text in Task { @MainActor in self?.transferProgress=text;self?.transferFraction=Double(i)/Double(max(1,n)) } }
        do {
            try await runUSBWorker(priority:.utility) {
                let drive=try inspector(folder),volume=String(drive.identity.split(separator:"|").first ?? Substring(drive.identity))
                try ExperimentalUSBWriter.require(drive.name==request.name && volume==request.volumeID && !drive.readOnly,"The connected USB does not match the explicitly requested disposable drive. Nothing was cleared.")
                if request.discardWithoutBackup==true {
                    try ExperimentalUSBWriter.require(request.name=="5859028099","Unbacked clearing is restricted to the explicitly named disposable development USB")
                    try ExperimentalUSBWriter.eraseDisposableContents(folder,progress:report)
                } else {
                    throw ExperimentalUSBWriter.Failure.invalid("Full USB backups are disabled. Clearing requires explicit disposable-drive erase authorization.")
                }
                let remaining=try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
                try ExperimentalUSBWriter.require(remaining.allSatisfy { $0.lastPathComponent.hasPrefix(".") && !$0.lastPathComponent.hasPrefix(".recordbox-reset-") },"Some DJ files remain; recovery backups are retained.")
            }
            let fm=FileManager.default
            let preferences=root.appendingPathComponent("USB Preferences").appendingPathComponent(ExperimentalUSBWriter.sha(Data(request.volumeID.utf8)))
            let settings=preferences.appendingPathComponent("sync-profile.json")
            let settingsBackup=root.appendingPathComponent("Transfer Backups",isDirectory:true)
            try fm.createDirectory(at:settingsBackup,withIntermediateDirectories:true)
            let previousSettings=settingsBackup.appendingPathComponent("before-usb-clear-"+request.id.uuidString+".json")
            if fm.fileExists(atPath:settings.path),!fm.fileExists(atPath:previousSettings.path) { try fm.copyItem(at:settings,to:previousSettings) }
            try fm.createDirectory(at:preferences,withIntermediateDirectories:true)
            try JSONEncoder().encode(USBSyncProfile()).write(to:settings,options:.atomic)
            try JSONEncoder().encode(USBSyncProfile()).write(to:root.appendingPathComponent("last-sync-profile.json"),options:.atomic)
            try JSONEncoder().encode(USBInboundBaseline()).write(to:preferences.appendingPathComponent("inbound-baseline.json"),options:.atomic)
            try? fm.removeItem(at:preferences.appendingPathComponent("last-outbound-fingerprint.txt"))
            let pathHash=ExperimentalUSBWriter.sha(Data(folder.standardizedFileURL.path.utf8))
            let emptyDraft=root.appendingPathComponent("USB Drafts/audio-"+pathHash).appendingPathComponent("preparation.json")
            try fm.createDirectory(at:emptyDraft.deletingLastPathComponent(),withIntermediateDirectories:true)
            let previousDraft=settingsBackup.appendingPathComponent("before-usb-clear-draft-"+request.id.uuidString+".json")
            if fm.fileExists(atPath:emptyDraft.path),!fm.fileExists(atPath:previousDraft.path) { try fm.copyItem(at:emptyDraft,to:previousDraft) }
            try JSONEncoder().encode(Library()).write(to:emptyDraft,options:.atomic)
            let fresh=URL(fileURLWithPath:folder.path)
            let free=(try? fresh.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity) ?? -1
            let visible=try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil).filter { !$0.lastPathComponent.hasPrefix(".") }.map(\.lastPathComponent)
            let verified=(try recoveryBackups()).filter { $0.record.driveIdentity==request.volumeID && $0.record.verified }
            let result:[String:Any]=["cleared":true,"name":request.name,"volumeID":request.volumeID,"date":Date().timeIntervalSince1970,"libraryTracks":library.tracks.count,"libraryPlaylists":library.playlists.count,"visibleItems":visible,"freeBytes":free,"verifiedBackups":verified.count,"discardedWithoutBackup":request.discardWithoutBackup==true]
            try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]).write(to:receipt,options:.atomic)
            try fm.removeItem(at:requestURL)
            importing=false
            await openUSB(folder)
            notice="\(request.name) cleared. The phone library is unchanged. " + (request.discardWithoutBackup==true ? "Disposable USB contents were erased without another recovery backup. " : "Previous DJ files are retained in a verified phone recovery backup. ") + "Choose playlists or All Tracks before the next export."
        } catch {
            self.error="USB clear did not finish: "+error.localizedDescription+". Recovery copies are kept."
            let result:[String:Any]=["cleared":false,"name":request.name,"error":error.localizedDescription]
            try? JSONSerialization.data(withJSONObject:result,options:.prettyPrinted).write(to:receipt,options:.atomic)
        }
        return true
    }
}


extension LibraryStore {
    func usbBackupStorageBytes() async throws -> Int64 {
        let folder=root
        return try await Task.detached(priority:.utility) { try USBBackupStorage.measure(under:folder) }.value
    }
    @discardableResult func discardUSBRecoveryBackups() async -> Bool {
        guard ready,!importing else { return false }
        importing=true;error=nil;transferProgress="Removing old USB backup copies…"
        preloadTask?.cancel()
        defer { importing=false;transferProgress="";schedulePreload() }
        do {
            let folder=root
            let bytes=try await runUSBWorker(priority:.utility) { try USBBackupStorage.clear(under:folder) }
            let receipt:[String:Any]=["removed":true,"bytes":bytes,"libraryTracks":library.tracks.count,"libraryPlaylists":library.playlists.count]
            try JSONSerialization.data(withJSONObject:receipt,options:.prettyPrinted).write(to:root.appendingPathComponent("usb-backup-cleanup-result.json"),options:.atomic)
            notice="Removed "+ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)+" of USB backup copies. Your library music, edits and current export are kept."
            return true
        } catch { self.error="USB backup cleanup did not finish: "+error.localizedDescription+". Library files are kept; retry cleanup to finish.";return false }
    }
    private func cleanupUSBBackupsIfRequested() async {
        let request=root.appendingPathComponent("cleanup-usb-backups-request.json")
        guard let data=try? Data(contentsOf:request),let approved=(try? JSONSerialization.jsonObject(with:data)) as? [String:Bool],approved["approved"]==true else { return }
        if await discardUSBRecoveryBackups() { try? FileManager.default.removeItem(at:request) }
    }
}

@MainActor enum TransportHaptics {
    private static let buttons=UIImpactFeedbackGenerator(style:.light)
    private static let beats=UISelectionFeedbackGenerator()
    private static let playbackBeats=UIImpactFeedbackGenerator(style:.light)
    static func preparePlaybackBeat() { playbackBeats.prepare() }
    static func playbackBeat() { playbackBeats.impactOccurred(intensity:0.65);playbackBeats.prepare() }
    static func prepareButtons() { buttons.prepare() }
    static func button() { buttons.impactOccurred();buttons.prepare() }
    static func prepareScrub() { beats.prepare() }
    static func crossedBeats(_ count:Int) {
        guard count>0 else { return }
        // Coalesce boundaries crossed in a single display update rather than queueing
        // stale vibrations during very fast overview drags. Normal beat crossings tick once each.
        beats.selectionChanged();beats.prepare()
    }
}


extension LibraryStore {
    enum SyncDestinationAction { case writeEmpty,resume,replace,update }
    func matchesUSBConnection(_ offer:USBOutboundOffer) -> Bool { offer.connection==usbConnection }
    func syncDestination(_ folder:URL,expectedIdentity:String?=nil) async throws -> (USBDriveRoot,SyncDestinationAction) {
        let scoped=folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let inspector=usbRootInspector,manifest=currentExportManifest()
        return try await runUSBWorker(priority:.utility) {
            let drive=try inspector(folder)
            if let expectedIdentity { try ExperimentalUSBWriter.require(drive.identity==expectedIdentity,"The USB changed while preparing. Select it again before syncing.") }
            try ExperimentalUSBWriter.require(!drive.readOnly,"The USB is read-only")
            let fm=FileManager.default,marker=folder.appendingPathComponent(".recordbox-export-transaction.json")
            if let pending=try USBIncrementalSync.pending(under:folder) {
                try ExperimentalUSBWriter.require(pending.manifest==manifest,"An incremental USB update requires its original candidate")
                return (drive,.resume)
            }
            if let replacement=try ExperimentalUSBWriter.replacement(under:folder) {
                try ExperimentalUSBWriter.require(replacement.manifest==manifest,"USB replacement is interrupted; reconnect its original prepared candidate. Nothing was changed.")
                return (drive,.resume)
            }
            if fm.fileExists(atPath:marker.path),let manifest {
                let size=try marker.resourceValues(forKeys:[.fileSizeKey,.isSymbolicLinkKey])
                if size.isSymbolicLink != true,(size.fileSize ?? Int.max)<=8*1024*1024,
                   let data=try? Data(contentsOf:marker),let owned=try? JSONDecoder().decode(ExperimentalUSBWriter.Manifest.self,from:data),owned==manifest { return (drive,.resume) }
            }
            let system:Set<String>=[".Spotlight-V100",".fseventsd",".TemporaryItems"]
            let files=try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
            let empty=files.allSatisfy { system.contains($0.lastPathComponent) }
            if empty,let manifest,let available=USBStorageCapacity.trusted(folder)?.available {
                let required=try ExperimentalUSBWriter.exportPayloadBytes(manifest)
                try ExperimentalUSBWriter.require(Int64(available)>=required+16*1024*1024,"The selected music needs "+ByteCountFormatter.string(fromByteCount:required,countStyle:.file)+", but the USB has only "+ByteCountFormatter.string(fromByteCount:Int64(available),countStyle:.file)+" free. Select fewer playlists or use a larger USB.")
            }
            if !empty,(try? USBIncrementalSync.manifest(under:folder)) != nil { return (drive,.update) }
            return (drive,empty ? .writeEmpty : .replace)
        }
    }
}


extension LibraryStore {
    func maintainLocalStorage() async {
        guard ready,!importing else { return }
        importing=true;transferProgress="Removing unused temporary exports…"
        defer { importing=false;transferProgress="" }
        let localRoot=root,retained=experimentalStage,names=Set(library.tracks.compactMap(\.hardwareWaveformFile)),tracks=library.tracks,audio=audioFolder
        do { try await runUSBWorker(priority:.utility) {
            let exports=localRoot.appendingPathComponent("Experimental Exports"),cache=localRoot.appendingPathComponent("Hardware Waveforms")
            let beforeExport=MobileStorageMaintenance.bytes(exports),beforeCache=MobileStorageMaintenance.bytes(cache)
            try MobileStorageMaintenance.prune(root:localRoot,keeping:retained,waveforms:names)
            let shared=try retained.map { try MobileStorageMaintenance.shareAudio(in:$0,tracks:tracks,audio:audio) } ?? 0
            let report:[String:Any]=["beforeExportBytes":beforeExport,"afterExportLogicalBytes":MobileStorageMaintenance.bytes(exports),"beforeCacheBytes":beforeCache,"afterCacheBytes":MobileStorageMaintenance.bytes(cache),"sharedAudioLinks":shared,"retainedCandidate":retained?.lastPathComponent ?? "none"]
            try JSONSerialization.data(withJSONObject:report,options:.sortedKeys).write(to:localRoot.appendingPathComponent("local-storage-maintenance.json"),options:.atomic)
        }
            localStorageMaintained=true
        }
        catch { self.error="Temporary storage cleanup failed: "+error.localizedDescription }
    }
    func localStorageBreakdown() async -> [(String,Int64)] {
        let localRoot=root
        return (try? await runUSBWorker(priority:.utility) {
            ["Audio","Experimental Exports","Hardware Waveforms"].map { ($0,MobileStorageMaintenance.bytes(localRoot.appendingPathComponent($0))) }
        }) ?? []
    }
}

extension LibraryStore {
    private func canonicalExportTrack(_ track:Track,profile:USBSyncProfile) -> Track {
        var value=profile.preparationTrack(track,forUSB:true)
        value.confirmedAnalysis=nil;value.sourceTrackID=nil;value.usbRelativePath=nil;value.analysisRelativePath=nil;value.sourceLocation=nil
        if let cues=value.cues { value.cues=cues.map { cue in var c=cue;c.id=UUID(uuidString:"00000000-0000-0000-0000-000000000000")!;return c } }
        return value
    }
    private struct PublishedTracks:Codable {
        var digest:String
        var catalogSHA:String
        var manifestID:String
        var verified:USBChangeSnapshot?
    }
    private func trackExportDigest(_ profile:USBSyncProfile) throws -> String {
        struct Value:Encodable { var tracks:[Track];var fields:USBSyncFields }
        let export=profile.usbExportProfile
        let tracks=export.selectedLibrary(library).tracks.map { canonicalExportTrack($0,profile:export) }
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        return ExperimentalUSBWriter.sha(try encoder.encode(Value(tracks:tracks,fields:export.fields)))
    }
    private func savePublishedTracks(verified:Bool,inherited:USBChangeSnapshot?=nil) async {
        guard let usbRoot,let preferences=usbPreferencesFolder,let digest=try? trackExportDigest(syncProfile()) else { return }
        let snapshot=verified ? (inherited ?? checkedUSBRevision) : nil
        do {
            let state=try await runUSBWorker(priority:.utility) {
                let manifest=try USBIncrementalSync.manifest(under:usbRoot)
                let catalog=try DeviceLibrary.resolve("PIONEER/rekordbox/exportLibrary.db",under:usbRoot)
                return PublishedTracks(digest:digest,catalogSHA:try LibraryTransfer.hash(catalog),manifestID:manifest.id,verified:snapshot)
            }
            try JSONEncoder().encode(state).write(to:preferences.appendingPathComponent("last-export-tracks.json"),options:.atomic)
        } catch { /* Unknown exports use the fully checked incremental path instead. */ }
    }
    private func preparePlaylistOnly(_ profile:USBSyncProfile) async -> Bool {
        guard !ratingsPending else { return false }
        guard let usbRoot,let preferences=usbPreferencesFolder,
              let data=try? Data(contentsOf:preferences.appendingPathComponent("last-export-tracks.json")),
              let saved=try? JSONDecoder().decode(PublishedTracks.self,from:data),saved.digest == (try? trackExportDigest(profile)),
              let baseline=inboundBaselineFile.flatMap({ try? Data(contentsOf:$0) }).flatMap({ try? JSONDecoder().decode(USBInboundBaseline.self,from:$0) }) else { return false }
        let selected=profile.selectedLibrary(library),stage=root.appendingPathComponent("Experimental Exports").appendingPathComponent(UUID().uuidString+".stage")
        let eligible=(try? await runUSBWorker(priority:.utility) {
            let manifest=try USBIncrementalSync.manifest(under:usbRoot)
            let catalog=try DeviceLibrary.resolve("PIONEER/rekordbox/exportLibrary.db",under:usbRoot)
            let hash=try LibraryTransfer.hash(catalog)
            return manifest.id==saved.manifestID && hash==saved.catalogSHA && manifest.files.first(where:{ $0.path=="PIONEER/rekordbox/exportLibrary.db" })?.sha256==hash && !FileManager.default.fileExists(atPath:catalog.path+"-wal")
        }) ?? false
        guard eligible else { return false }
        importing=true;error=nil;transferProgress="Preparing playlist changes…"
        defer { importing=false;transferProgress="" }
        do {
            var manifest=try await runUSBWorker(priority:.utility) { try USBIncrementalSync.playlists(selected,from:usbRoot,at:stage,baseline:baseline) }
            manifest.sourceFingerprint=try outboundFingerprint(profile)
            try JSONEncoder().encode(manifest).write(to:stage.appendingPathComponent("Recordbox-Experimental-Export.json"),options:.atomic)
            try stage.lastPathComponent.write(to:root.appendingPathComponent("last-experimental-export.txt"),atomically:true,encoding:.utf8)
            experimentalStage=stage;experimentalSummary=manifest.summary
            return true
        } catch { try? FileManager.default.removeItem(at:stage);self.error="Could not prepare playlist changes: "+error.localizedDescription;return false }
    }
}

extension LibraryStore {
    private func acceptEquivalentExport(_ profile:USBSyncProfile) async {
        guard !ratingsPending else { return }
        guard let usbRoot,let preferences=usbPreferencesFolder,
              let data=try? Data(contentsOf:preferences.appendingPathComponent("last-export-tracks.json")),
              let saved=try? JSONDecoder().decode(PublishedTracks.self,from:data),saved.digest == (try? trackExportDigest(profile)) else { return }
        let selected=profile.selectedLibrary(library)
        let actual:Library?=try? await runUSBWorker(priority:.utility) {
            let manifest=try USBIncrementalSync.manifest(under:usbRoot)
            let url=try DeviceLibrary.resolve("PIONEER/rekordbox/exportLibrary.db",under:usbRoot)
            let hash=try LibraryTransfer.hash(url)
            guard manifest.id==saved.manifestID,hash==saved.catalogSHA,!FileManager.default.fileExists(atPath:url.path+"-wal") else { throw DeviceLibrary.Failure.invalid }
            return try OneLibrary.read(Data(contentsOf:url))
        }
        guard let actual,actual.playlists.count==selected.playlists.count else { return }
        for (usb,local) in zip(actual.playlists,selected.playlists) {
            let ids=actual.tracks(in:usb).compactMap { track in track.usbRelativePath.flatMap { UUID(uuidString:String(URL(fileURLWithPath:$0).deletingPathExtension().lastPathComponent.prefix(36))) } }
            guard usb.name==local.name,ids==local.trackIDs else { return }
        }
        // Playlist UUID/source bookkeeping may differ while the exported set is identical.
        change { library in
            for (usb,local) in zip(actual.playlists,selected.playlists) {
                if let i=library.playlists.firstIndex(where:{ $0.id==local.id }) { library.playlists[i].transferIdentity=usb.transferIdentity }
            }
        }
        markOutboundCurrent()
    }
}

extension LibraryStore {
    func chooseRating(_ value: Int, conflict: PlayerRatingConflict) async {
        guard !usbOperationActive, ratingConflicts.contains(conflict), conflict.choices.contains(value) else { return }
        ratingDecisions[conflict.id] = value
        ratingConflicts.removeAll { $0.id == conflict.id }
        guard ratingConflicts.isEmpty else { return }
        guard let checkedUSBRevision, await usbRevision() == checkedUSBRevision else {
            error = "The drive changed during rating review. Check USB updates again."
            ratingDecisions = [:]
            await checkUSBForUpdates(automaticSync: false)
            return
        }
        importing = true
        defer { importing = false }
        error = nil
        let previous = suppressAutomaticOutbound
        suppressAutomaticOutbound = true
        defer { suppressAutomaticOutbound = previous }
        do {
            try await detectUSBUpdates(forceDeep: true)
            notice = "Ratings reviewed. Sync to apply your choices."
        } catch { self.error = error.localizedDescription }
    }

    func reviewUSB(_ profile: USBSyncProfile, identity: String) async throws -> USBReview {
        guard let stage = experimentalStage else {
            throw ExperimentalUSBWriter.Failure.invalid("The prepared export is missing. Recovery needs its original candidate. USB files are unchanged.")
        }
        guard !usbOperationActive, isUSBPaired, let folder = usbRoot,
              ratingConflicts.isEmpty, usbSyncOffer == nil else {
            throw ExperimentalUSBWriter.Failure.invalid("Finish pending USB changes before previewing.")
        }
        importing = true; transferProgress = "Comparing USB files…"
        defer { importing = false; transferProgress = "" }
        let (drive, action) = try await syncDestination(folder, expectedIdentity: identity)
        let mode: USBReview.Mode
        switch action {
        case .writeEmpty: mode = .initial
        case .update: mode = .update
        case .replace: mode = .replacement
        case .resume: mode = .recovery
        }
        guard mode == .recovery || currentExportMatches(profile) else {
            throw ExperimentalUSBWriter.Failure.invalid("The music selection changed. Preview again.")
        }
        let current = hardwareCatalog
        if mode == .update, let checkedUSBRevision, await usbRevision() != checkedUSBRevision {
            throw ExperimentalUSBWriter.Failure.invalid("USB contents changed since comparison. Preview again.")
        }
        let saved = usbPreferencesFolder.flatMap { try? Data(contentsOf: $0.appendingPathComponent("last-export-tracks.json")) }
            .flatMap { try? JSONDecoder().decode(PublishedTracks.self, from: $0) }
        return try await runUSBWorker(priority: .utility) {
            let prior = try? USBIncrementalSync.manifest(under: folder)
            let proof = saved?.manifestID == prior?.id ? saved?.verified : nil
            return try USBReview.make(stage: stage, drive: drive, mode: mode, current: current, verified: proof)
        }
    }

    func confirmUSB(_ preview: USBReview, profile: USBSyncProfile) async {
        do {
            var fresh = try await reviewUSB(profile, identity: preview.identity)
            fresh.available = preview.available // Free space is checked again by the writer.
            guard fresh == preview, let folder = usbRoot, usbDriveIdentity == preview.identity, isUSBPaired else {
                throw ExperimentalUSBWriter.Failure.invalid("USB changes differ from the preview. Review again.")
            }
            await publishExperimentalExport(to: folder, replaceExisting: preview.mode == .replacement,
                updateExisting: preview.mode == .update, confirmedIdentity: preview.identity)
        } catch { self.error = error.localizedDescription }
    }
}
