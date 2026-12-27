import Foundation
import AVFoundation

/// Isolated local fixtures only; the retained output can be independently read
/// with OneManBand ExportIndex/ExportPlaylists (see LEGACY_EXPORT_VALIDATION.md).
@main struct LegacyExportTests {
    static func main() async throws {
        let fm=FileManager.default
        if CommandLine.arguments.count==4 && CommandLine.arguments[1]=="--interrupt" {
            _=try USBIncrementalSync.publish(stage:URL(fileURLWithPath:CommandLine.arguments[2]),to:URL(fileURLWithPath:CommandLine.arguments[3]),progress:{ _,_,message in
                if message=="Updating · PIONEER/rekordbox/exportLibrary.db" { exit(86) }
            })
            fatalError("Interruption checkpoint not reached")
        }
        let root=CommandLine.arguments.count>1 ? URL(fileURLWithPath:CommandLine.arguments[1]) : fm.temporaryDirectory.appendingPathComponent("legacy-export-"+UUID().uuidString)
        precondition(root.path.hasPrefix(fm.temporaryDirectory.path) || root.path.hasPrefix("/tmp/"),"Tests must use temporary storage, never USB")
        precondition(!fm.fileExists(atPath:root.path),"Use a new fixture directory")
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        let fixture=URL(fileURLWithPath:"mobile/Tests/Fixtures/writer-16bit.flac")
        for bits in [16, 24] {
            let url = fixture.deletingLastPathComponent().appendingPathComponent("writer-\(bits)bit.flac")
            let file = try AVAudioFile(forReading: url)
            var info = try ExperimentalUSBWriter.flacInfo(url)
            precondition(info.bits == bits && info.frames == file.length)
            try ExperimentalUSBWriter.checkFLAC(file, info: info, title: "fixture")
            precondition(file.framePosition == 0)
            guard let seek = try ExperimentalUSBWriter.flacSeekIndex(url, frames: info.frames) else {
                fatalError("No FLAC seek index")
            }
            precondition(seek.count == 8032)
            try seek.write(to: root.appendingPathComponent("writer-\(bits)bit.pvb2"))
            info.frames += 1
            do {
                try ExperimentalUSBWriter.checkFLAC(file, info: info, title: "mismatch")
                fatalError("Incorrect FLAC length accepted")
            } catch {}
        }
        let original=try LibraryTransfer.hash(fixture)
        var tracks=(0..<20).map { i -> Track in
            var track=Track(title:i==0 ? "O'Brien 東京 🎶" : "Track \(i)",artist:"Björk 音楽",album:"Album 🎧",genre:"Électronique",bpm:i==0 ? nil : 120,key:"8A",rating:4,notes:"Notes ' \(i)",playCount:7)
            track.id=UUID(uuidString:String(format:"10000000-0000-0000-0000-%012d",i+1))!
            if i != 0 { track.beatGrid=BeatGrid(bpm:120,downbeat:0.25,steadyTempo:true) }
            return track
        }
        var lists=[Playlist(name:"Sets / 日本語 / Shared",trackIDs:[tracks[1].id,tracks[0].id,tracks[1].id]),Playlist(name:"Sets / Empty"),Playlist(name:"Other",trackIDs:[tracks[0].id])]
        for i in lists.indices { lists[i].id=UUID(uuidString:String(format:"20000000-0000-0000-0000-%012d",i+1))! }
        var library=Library(tracks:tracks,playlists:lists)
        func stage(_ name:String,_ library:Library) async throws -> URL {
            let stage=root.appendingPathComponent(name)
            _=try await ExperimentalUSBWriter.stage(library.tracks.map { .init(track:$0,audio:fixture) },library:library,at:stage)
            return stage
        }
        let initial=try await stage("initial",library),usb=root.appendingPathComponent("USB")
        try fm.createDirectory(at:usb,withIntermediateDirectories:true)
        try ExperimentalUSBWriter.publish(stage:initial,to:usb)
        let manifest=try USBIncrementalSync.manifest(under:usb)
        precondition(manifest.version==6 && manifest.analysisCoverage!.filter { !$0.beatGrid }.count==1)
        precondition(manifest.analysisCoverage!.allSatisfy { !$0.phrase && $0.waveform })
        let pdb=try DeviceLibrary.read(Data(contentsOf:usb.appendingPathComponent(LegacyDeviceLibrary.path)))
        precondition(pdb.tracks.count==20 && pdb.tracks.contains { $0.title==tracks[0].title })
        let ext = usb.appendingPathComponent(pdb.tracks[0].analysisRelativePath!).deletingPathExtension().appendingPathExtension("EXT")
        let sections = try DeviceAnalysis.sections(Data(contentsOf: ext))
        let expectedSeek = try Data(contentsOf: root.appendingPathComponent("writer-16bit.pvb2"))
        precondition(sections.last?.1 == expectedSeek)
        let first=pdb.tracks.first { $0.title==tracks[0].title }!
        precondition(first.bpm==nil && first.playCount==7)
        let plus=try OneLibrary.read(Data(contentsOf:usb.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db")))
        precondition(first.sourceTrackID != plus.tracks.first { $0.title==first.title }!.sourceTrackID)
        func mustReject(_ operation: () throws -> Void) {
            do { try operation() } catch { return }
            fatalError("Invalid catalogue accepted")
        }
        var duplicate = plus.tracks
        duplicate[1].usbRelativePath = duplicate[0].usbRelativePath
        mustReject { _ = try LegacyDeviceLibrary.matchTracks(pdb.tracks, duplicate) }
        mustReject { _ = try LegacyDeviceLibrary.matchTracks(duplicate, pdb.tracks) }
        duplicate = plus.tracks
        duplicate[1].id = duplicate[0].id
        mustReject { _ = try LegacyDeviceLibrary.matchTracks(pdb.tracks, duplicate) }

        let a = tracks[0].id, b = tracks[1].id
        let repeated = Playlist(name:"Set", trackIDs:[a,b,a])
        let reordered = Playlist(name:"Set", trackIDs:[a,a,b])
        let mapping = [a:a, b:b]
        try LegacyDeviceLibrary.comparePlaylists([repeated,reordered], [reordered,repeated], mapping:mapping)
        mustReject { try LegacyDeviceLibrary.comparePlaylists([repeated,repeated], [repeated,reordered], mapping:mapping) }
        mustReject { try LegacyDeviceLibrary.comparePlaylists([repeated], [Playlist(name:"Set",trackIDs:[a,a])], mapping:[a:a]) }
        let sentinel=usb.appendingPathComponent("PIONEER/unrelated.txt")
        try Data("keep unrelated".utf8).write(to:sentinel)
        // Metadata and input order changes retain legacy content identities.
        tracks[0].title="Updated 東京 🎶";library.tracks=Array(tracks.reversed())
        let metadata=try await stage("metadata",library)
        let updated=try DeviceLibrary.read(Data(contentsOf:metadata.appendingPathComponent(LegacyDeviceLibrary.path)))
        precondition(updated.tracks.first { $0.title==tracks[0].title }!.sourceTrackID==first.sourceTrackID)
        let oldFiles=try USBIncrementalSync.manifest(under:usb).files
        // Cancel while publishing the second catalogue, after the legacy swap.
        let cancelled=Task {
            try USBIncrementalSync.publish(stage:metadata,to:usb,progress:{ _,_,message in
                if message=="Updating · PIONEER/rekordbox/exportLibrary.db" { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        do { _=try await cancelled.value;fatalError("Cancellation did not stop publication") } catch is CancellationError {} catch { throw error }
        for entry in oldFiles { let hash=try LibraryTransfer.hash(usb.appendingPathComponent(entry.path));precondition(hash==entry.sha256,"Failed update changed previous export: "+entry.path) }
        let pending=try USBIncrementalSync.pending(under:usb);precondition(pending != nil)
        let result=try USBIncrementalSync.publish(stage:metadata,to:usb)
        precondition(result.written==2 && result.removed==0,"Metadata must update only the two catalogues")
        // Sparse playlist edit retains every audio/analysis byte and timestamp.
        lists[0].trackIDs=[tracks[0].id,tracks[1].id];lists[0].name="Sets / 日本語 / Renamed"
        library.playlists=lists
        let sparse=root.appendingPathComponent("sparse")
        let before=try USBChangeSnapshot.capture(under:usb)
        let baseline=try USBInboundFingerprint.exportedBaseline(under:usb)
        _=try USBIncrementalSync.playlists(library,from:usb,at:sparse,baseline:baseline)
        // Real process termination (no catch/defer/rollback) between renames.
        let child=Process();child.executableURL=URL(fileURLWithPath:CommandLine.arguments[0])
        child.arguments=["--interrupt",sparse.path,usb.path]
        try child.run();child.waitUntilExit();precondition(child.terminationStatus==86)
        let interrupted=try USBIncrementalSync.pending(under:usb)
        precondition(interrupted?.prepared==true && interrupted?.published==false)
        let interimLegacy=try DeviceLibrary.read(Data(contentsOf:usb.appendingPathComponent(LegacyDeviceLibrary.path)))
        let interimPlus=try OneLibrary.read(Data(contentsOf:usb.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db")))
        precondition(interimLegacy.tracks.count==20 && interimPlus.tracks.count==20)
        for track in interimLegacy.tracks+interimPlus.tracks {
            for path in [track.usbRelativePath,track.analysisRelativePath].compactMap({ $0 }) {
                let url=try DeviceLibrary.resolve(path,under:usb);precondition(fm.fileExists(atPath:url.path))
            }
        }
        let sparseResult=try USBIncrementalSync.publish(stage:sparse,to:usb)
        precondition(sparseResult.written==2 && sparseResult.removed==0)
        let after=try USBChangeSnapshot.capture(under:usb)
        precondition(before.files.filter { $0.key.hasPrefix("Contents/") || $0.key.hasPrefix("PIONEER/USBANLZ/") }==after.files.filter { $0.key.hasPrefix("Contents/") || $0.key.hasPrefix("PIONEER/USBANLZ/") })
        // Simulate a disconnect after catalog commit but before cleanup.
        let committed = try USBIncrementalSync.manifest(under: usb)
        let media = committed.files.first { $0.path.hasPrefix("Contents/") }!
        let mediaURL = usb.appendingPathComponent(media.path)
        let saved = try Data(contentsOf: mediaURL)
        try USBIncrementalSync.save(.init(manifest: committed, previous: manifest,
            changed: [media.path], removed: [], before: [:], published: true), under: usb)
        try Data("external edit".utf8).write(to: mediaURL)
        mustReject { _ = try USBIncrementalSync.publish(stage: sparse, to: usb) }
        let edited = try Data(contentsOf: mediaURL)
        precondition(edited == Data("external edit".utf8))
        let journal = try USBIncrementalSync.pending(under: usb)
        precondition(journal?.published == true)
        try saved.write(to: mediaURL)
        _ = try USBIncrementalSync.publish(stage: sparse, to: usb)
        let cleared = try USBIncrementalSync.pending(under: usb)
        precondition(cleared == nil)
        // A missing staged asset is rejected before either USB catalogue changes.
        let bad=try await stage("missing",library)
        let badManifest=try USBIncrementalSync.manifest(under:bad)
        let missing=badManifest.files.first { $0.path.hasSuffix(".DAT") }!
        try fm.removeItem(at:bad.appendingPathComponent(missing.path))
        let prior=try Data(contentsOf:usb.appendingPathComponent(LegacyDeviceLibrary.path))
        do { _=try USBIncrementalSync.publish(stage:bad,to:usb);fatalError("Missing analysis accepted") } catch {}
        let kept=try Data(contentsOf:usb.appendingPathComponent(LegacyDeviceLibrary.path));precondition(kept==prior)
        // Confirmed replacement keeps arbitrary USB files and old audio assets.
        let replacement=root.appendingPathComponent("replacement")
        try fm.createDirectory(at:replacement.appendingPathComponent("PIONEER/rekordbox"),withIntermediateDirectories:true)
        try Data("previous legacy".utf8).write(to:replacement.appendingPathComponent(LegacyDeviceLibrary.path))
        let unrelated=replacement.appendingPathComponent("PIONEER/unrelated.txt")
        try Data("unrelated".utf8).write(to:unrelated)
        _=try USBIncrementalSync.publish(stage:metadata,to:replacement,replaceExisting:true)
        let unrelatedData=try Data(contentsOf:unrelated);precondition(unrelatedData==Data("unrelated".utf8))
        let originalAfter=try LibraryTransfer.hash(fixture);precondition(originalAfter==original)
        let sentinelData=try Data(contentsOf:sentinel);precondition(sentinelData==Data("keep unrelated".utf8))
        // All references exist and agree after incremental and sparse publication.
        try LegacyDeviceLibrary.validatePair(legacy:Data(contentsOf:usb.appendingPathComponent(LegacyDeviceLibrary.path)),plus:Data(contentsOf:usb.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db")),root:usb)
        print("PASS: Unicode/multipage metadata, folders, shared/repeated/empty playlists, independent IDs, stable reordered incremental IDs, cancellation rollback/resume, process-termination recovery, sparse dual catalogues, unchanged audio/ANLZ, missing analysis, unrelated-file preservation")
        print("Fixtures: "+root.path)
    }
}
