import Foundation
import AVFoundation

/// Run as a simulator command-line executable; uses an isolated temporary root.
@main struct TransferStoreTests {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("RB-transfer-test-" + UUID().uuidString)
        defer { try? fm.removeItem(at: sandbox) }
        let phone = sandbox.appendingPathComponent("Phone"), usb = sandbox.appendingPathComponent("AZ-copy")
        let audio = phone.appendingPathComponent("Audio/original.wav")
        try fm.createDirectory(at: audio.deletingLastPathComponent(), withIntermediateDirectories: true)
        func writeAudio(_ url: URL, frequency: Double) throws {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000)!
            buffer.frameLength = 16000
            for i in 0..<16000 { buffer.floatChannelData![0][i] = Float(0.3 * sin(2 * .pi * frequency * Double(i) / 16000)) }
            try file.write(from: buffer)
        }
        try writeAudio(audio, frequency: 220)
        let originalHash = try LibraryTransfer.hash(audio)
        let database = usb.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db")
        try fm.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fixture = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "mobile/Tests/Fixtures/one-library-synthetic.db"
        let sentinel = try Data(contentsOf: URL(fileURLWithPath: fixture))
        try sentinel.write(to: database)
        let store = LibraryStore(root: phone,usbRootInspector: { .init(url:$0,name:"Fixture USB",identity:$0.path,readOnly:false) })
        let original = Track(title: "Phone original", duration: 1, notes: "phone edits", localFile: "original.wav")
        store.change { $0.tracks = [original]; $0.playlists = [Playlist(name: "Phone set", trackIDs: [original.id])] }
        await store.openUSB(usb)
        precondition(store.usbUsesOneLibrary && store.usbHasOneLibrary && store.phoneTracks.count == 1 && store.library.tracks.count == 1)
        await store.transferTracks([original.id], toUSB: true, includePlaylists: true)
        precondition(store.usbLibrary.tracks.count == 2 && store.usbLibrary.playlists.count == 2)
        precondition(store.usbLibrary.tracks[1].usbRelativePath?.hasPrefix("Recordbox Prep/Audio/") == true)
        await store.transferTracks([original.id], toUSB: true, includePlaylists: true)
        precondition(store.usbLibrary.tracks.count == 2 && store.usbLibrary.playlists.count == 2)
        store.changeUSB { $0.tracks[1].notes = "USB target edit" }
        await store.transferTracks([store.usbLibrary.tracks[1].id], toUSB: false, includePlaylists: true)
        precondition(store.phoneTracks.count == 1 && store.phoneTracks[0].notes == "phone edits")
        let extraURL = usb.appendingPathComponent("Music/new.wav")
        try writeAudio(extraURL, frequency: 330)
        let extra = Track(title: "USB new track", duration: 1, usbRelativePath: "Music/new.wav")
        store.changeUSB { $0.tracks.append(extra); $0.playlists.append(Playlist(name: "USB set", trackIDs: [extra.id])) }
        await store.transferTracks([extra.id], toUSB: false, includePlaylists: true)
        precondition(store.phoneTracks.count == 2)
        let broken = Track(title: "Missing audio", usbRelativePath: "Music/missing.wav")
        store.changeUSB { $0.tracks.append(broken) }
        await store.transferTracks([broken.id], toUSB: false, includePlaylists: true)
        precondition(store.phoneTracks.count == 2 && store.error != nil)
        let unchangedDatabase = try Data(contentsOf: database), finalHash = try LibraryTransfer.hash(audio)
        precondition(unchangedDatabase == sentinel && finalHash == originalHash)
        var profile = USBSyncProfile()
        profile.entireLibrary = true; profile.fields.hotCues = false; profile.fields.playCount = false
        store.saveSyncProfile(profile)
        precondition(store.syncProfile() == profile)
        store.saveSyncPlan(profile)
        store.change { $0.tracks[0].notes = "new library edit"; $0.tracks[0].key = "9B" }
        await store.transferTracks([original.id, extra.id], toUSB: true, includePlaylists: true, syncProfile: profile)
        precondition(store.usbLibrary.tracks.first(where: { $0.id == original.id })?.notes == "new library edit")
        precondition(store.usbLibrary.tracks.first(where: { $0.id == original.id })?.key == "9B")
        // Simulate hardware analysis appearing after an iPhone preparation copy.
        let prepPath = store.usbLibrary.tracks.first(where: { $0.id == original.id })!.usbRelativePath!
        let hardwareDAT = usb.appendingPathComponent("PIONEER/USBANLZ/P001/00000001/ANLZ0000.DAT")
        try fm.createDirectory(at: hardwareDAT.deletingLastPathComponent(), withIntermediateDirectories: true)
        func set(_ number: Int, _ offset: Int, _ width: Int, _ bytes: inout Data) {
            for i in 0..<width { bytes[offset+i] = UInt8(truncatingIfNeeded: number >> (8*(width-i-1))) }
        }
        func section(_ name: String, header: Int, body: Data = Data()) -> Data {
            var bytes = Data(repeating: 0,count: header); bytes.replaceSubrange(0..<4,with: name.utf8)
            set(header,4,4,&bytes); set(header+body.count,8,4,&bytes); bytes.append(body); return bytes
        }
        func hardware(_ tempo: Int) -> Data {
            let path = ("/"+prepPath+"\0").data(using: .utf16BigEndian)!
            var pp = section("PPTH",header: 16,body: path); set(path.count,12,4,&pp)
            var grid = section("PQTZ",header: 24,body: Data(repeating: 0,count: 16)); set(2,20,4,&grid)
            for i in 0..<2 { set(i+1,24+i*8,2,&grid); set(tempo,26+i*8,2,&grid); set(50+i*500,28+i*8,4,&grid) }
            var hot = section("PCOB",header: 24); set(1,12,4,&hot)
            let memory = section("PCOB",header: 24)
            return section("PMAI",header: 28,body: pp+grid+hot+memory)
        }
        store.change { $0.tracks[0].cues = [CuePoint(seconds: 0.3,hotSlot: 0)] }
        try hardware(12000).write(to: hardwareDAT)
        // A large USB can carry analysis that has no corresponding phone track.
        // Connection must not decode/cache that unrelated waveform.
        let unrelatedAudio=usb.appendingPathComponent("Music/unrelated.wav")
        try writeAudio(unrelatedAudio,frequency:550)
        let unrelated=usb.appendingPathComponent("PIONEER/USBANLZ/P099/00000099")
        try fm.createDirectory(at:unrelated,withIntermediateDirectories:true)
        let unrelatedPath=("/Music/unrelated.wav\0").data(using:.utf16BigEndian)!
        var unrelatedPPTH=section("PPTH",header:16,body:unrelatedPath);set(unrelatedPath.count,12,4,&unrelatedPPTH)
        try section("PMAI",header:28,body:unrelatedPPTH).write(to:unrelated.appendingPathComponent("ANLZ0000.DAT"))
        var invalidWave=section("PWV7",header:24);set(3,12,4,&invalidWave);set(2_000_000,16,4,&invalidWave)
        try section("PMAI",header:28,body:invalidWave).write(to:unrelated.appendingPathComponent("ANLZ0000.2EX"))
        store.error=nil
        await store.refreshUSBAnalysis()
        try await store.reconcileHardware() // Exercise the legacy explicit reconciliation API.
        precondition(store.error==nil,"Decoded unrelated USB waveform before identity matching")
        try fm.removeItem(at:unrelated);try fm.removeItem(at:unrelatedAudio)
        precondition(store.library.tracks[0].bpm == 120 && store.library.tracks[0].cues?.count == 1)
        precondition(store.cueConflicts.count == 1)
        let pending = LibraryStore(root: phone,usbRootInspector: { .init(url:$0,name:"Fixture USB",identity:$0.path,readOnly:false) })
        precondition(pending.cueConflicts == store.cueConflicts)
        store.resolveCueConflict(store.cueConflicts[0], useUSB: false)
        store.change { $0.tracks[0].beatGrid = BeatGrid(bpm: 119,downbeat: 0.1) }
        await store.refreshUSBAnalysis()
        try await store.reconcileHardware() // Exercise the legacy explicit reconciliation API.
        precondition(store.cueConflicts.isEmpty && store.library.tracks[0].beatGrid?.bpm == 119)
        try hardware(12200).write(to: hardwareDAT)
        await store.refreshUSBAnalysis()
        try await store.reconcileHardware() // Exercise the legacy explicit reconciliation API.
        precondition(store.library.tracks[0].bpm == 122 && store.library.tracks[0].beatGrid?.bpm == 122)
        precondition(store.cueConflicts.count == 1)
        store.resolveCueConflict(store.cueConflicts[0], useUSB: true)
        precondition(store.library.tracks[0].cues == [] && store.cueConflicts.isEmpty)
        let resolvedOnDisk = try JSONDecoder().decode(Library.self, from: Data(contentsOf: phone.appendingPathComponent("library.json")))
        precondition(resolvedOnDisk.tracks[0].cues == [] && resolvedOnDisk.hardwareCueConflicts?.isEmpty != false)
        let unchangedHardware = try Data(contentsOf: hardwareDAT)
        precondition(unchangedHardware == hardware(12200))
        print("PASS: post-copy hardware discovery, hash identity, authoritative grids, cue conflict persistence, both resolutions and unchanged-revision manual edits")
        // Explicit USB → Library can update selected data without copying audio.
        var inbound = USBImportProfile(); inbound.audio = false; inbound.playlists = false; inbound.allTracks = false
        inbound.trackIDs = [original.id]
        inbound.fields = USBSyncFields(metadata: false,memoryCues: true,hotCues: false,beatgrid: false,waveforms: false,key: false,playCount: false,tags: false)
        let keptTitle = store.library.tracks[0].title, keptKey = store.library.tracks[0].key
        store.change { $0.tracks[0].cues = [CuePoint(seconds: 0.1),CuePoint(seconds: 0.2,hotSlot: 1)] }
        let filesBefore = try fm.contentsOfDirectory(atPath: audio.deletingLastPathComponent().path)
        await store.syncUSBToLibrary(inbound)
        precondition(store.usbImportProfile() == inbound && store.library.tracks[0].title == keptTitle && store.library.tracks[0].key == keptKey)
        precondition(store.library.tracks[0].cues?.count == 2 && store.cueConflicts.count == 1)
        // A later edit to an unchecked hot-cue type survives resolving the memory-cue prompt.
        store.change { $0.tracks[0].cues = [CuePoint(seconds: 0.1),CuePoint(seconds: 0.4,hotSlot: 2)] }
        store.resolveCueConflict(store.cueConflicts[0],useUSB: true)
        precondition(store.library.tracks[0].cues?.count == 1 && store.library.tracks[0].cues?.first?.hotSlot == 2)
        let filesAfter = try fm.contentsOfDirectory(atPath: audio.deletingLastPathComponent().path)
        precondition(Set(filesBefore) == Set(filesAfter))
        let newUSBURL = usb.appendingPathComponent("Music/no-copy.wav")
        try writeAudio(newUSBURL,frequency: 440)
        let noCopy = Track(title: "No copy",duration: 1,usbRelativePath: "Music/no-copy.wav")
        store.changeUSB { $0.tracks.append(noCopy) }
        inbound.trackIDs = [noCopy.id]
        await store.syncUSBToLibrary(inbound)
        precondition(store.library.tracks.count == 2 && store.notice?.contains("skipped 1") == true)
        inbound.audio = true
        await store.syncUSBToLibrary(inbound)
        precondition(store.library.tracks.count == 3)
        precondition(store.library.tracks.last?.key == "" && store.library.tracks.last?.beatGrid == nil)
        let finalSentinel = try Data(contentsOf: database), finalHardware = try Data(contentsOf: hardwareDAT)
        precondition(finalSentinel == sentinel && finalHardware == unchangedHardware)
        print("PASS: selective inbound fields, metadata-only matching, no duplicate audio, durable import preferences, partial cue consent preserving later unchecked edits, audio-off skip and new-track audio copy")
        store.disconnectUSB()
        precondition(store.library.tracks.count == 3 && store.library.playlists.count == 2)
        let reopened = LibraryStore(root: phone,usbRootInspector: { .init(url:$0,name:"Fixture USB",identity:$0.path,readOnly:false) })
        precondition(reopened.library.tracks.count == 3)
        precondition(reopened.library.tracks.allSatisfy { reopened.audioURL($0) != nil })
        let backups = try fm.contentsOfDirectory(atPath: phone.appendingPathComponent("Transfer Backups").path)
        precondition(backups.count >= 6)
        print("PASS: isolated iOS-store round trip, OneLibrary audio-only access, copy/retry deduplication, target-edit preservation, playlist memberships, persisted reconnect, partial failure and untouched production files")
    }
}
