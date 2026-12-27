import Foundation
import AVFoundation

@main struct USBIncrementalSyncTests {
    @MainActor static func main() async throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("incremental-"+UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let phone=root.appendingPathComponent("Phone"),audio=phone.appendingPathComponent("Audio"),usb=root.appendingPathComponent("USB")
        try fm.createDirectory(at:audio,withIntermediateDirectories:true);try fm.createDirectory(at:usb,withIntermediateDirectories:true)
        let format=AVAudioFormat(standardFormatWithSampleRate:44100,channels:1)!
        var tracks=[Track]()
        for index in 0..<2 {
            let name="\(index).wav",url=audio.appendingPathComponent(name)
            do {
                let file=try AVAudioFile(forWriting:url,settings:[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:44100,AVNumberOfChannelsKey:1,AVLinearPCMBitDepthKey:16,AVLinearPCMIsFloatKey:false],commonFormat:.pcmFormatFloat32,interleaved:false)
                let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:88200)!;buffer.frameLength=88200
                for i in 0..<88200 { buffer.floatChannelData![0][i]=Float(0.2*sin(Double(i)*Double(index+1)*0.07)) }
                try file.write(from:buffer)
            }
            var track=Track(title:"Track \(index)",bpm:120,key:"8A",duration:2,localFile:name,transferHash:try LibraryTransfer.hash(url),beatGrid:BeatGrid(bpm:120,downbeat:0.05))
            track.confirmedAnalysis=ConfirmedAnalysis(bpm:120,key:"8A",grid:track.beatGrid)
            tracks.append(track)
        }
        let main=Playlist(name:"Main",trackIDs:tracks.map(\.id)),test=Playlist(name:"Test",trackIDs:[tracks[0].id])
        let store=LibraryStore(root:phone,usbRootInspector:{ .init(url:$0,name:"Fixture USB",identity:"delta-fixture|"+$0.path,readOnly:false) })
        store.change { $0.tracks=tracks;$0.playlists=[main,test] }
        await store.openUSB(usb,automaticOutbound:false)
        try store.pairUSB(expectedIdentity:"delta-fixture|"+usb.path)
        var profile=USBSyncProfile();profile.entireLibrary=true;store.saveSyncProfile(profile)
        await store.prepareExperimentalExport(profile);precondition(store.error==nil)
        let identity = "delta-fixture|" + usb.path
        let initial = try await store.reviewUSB(profile, identity: identity)
        precondition(initial.mode == .initial && initial.added.count == 2 && initial.playlists.count == 2)
        let empty = try fm.contentsOfDirectory(atPath: usb.path)
        precondition(empty.isEmpty)
        await store.confirmUSB(initial, profile: profile);precondition(store.error==nil,store.error ?? "")
        let fingerprint=try store.outboundFingerprint(profile)
        store.change {
            $0.tracks[0].sourceLocation="Provider changed bookkeeping"
        }
        let afterLocalEdit=try store.outboundFingerprint(profile)
        precondition(afterLocalEdit==fingerprint,"Provider bookkeeping must not trigger a USB rebuild")
        store.change { $0.tracks[0].beatGrid=BeatGrid(bpm:128,downbeat:0.3).overridingBPM(128) }
        let manualFingerprint=try store.outboundFingerprint(profile)
        precondition(manualFingerprint != fingerprint,"Explicit manual grid edits must now trigger export")
        store.change { $0.tracks[0]=tracks[0] }
        let original=try USBChangeSnapshot.capture(under:usb),catalog="PIONEER/rekordbox/exportLibrary.db"
        store.change { $0.playlists.removeAll { $0.id==test.id };$0.playlists.append(Playlist(name:"Test")) }
        let staged = await store.prepareCurrentExport(profile); precondition(staged)
        let review = try await store.reviewUSB(profile, identity: identity)
        precondition(review.mode == .update && review.writes.count == 2 && review.unchanged == 2 && review.playlists == ["Test"])
        let unmodified = try USBChangeSnapshot.capture(under:usb)
        precondition(original == unmodified)
        await store.confirmUSB(review, profile: profile);precondition(store.error==nil,store.error ?? "")
        let result=try JSONDecoder().decode(USBIncrementalSync.Result.self,from:Data(contentsOf:phone.appendingPathComponent("last-usb-diff.json")))
        precondition(result.written==2 && result.removed==0,"Playlist-only changes must write only the two catalogues")
        let after=try USBChangeSnapshot.capture(under:usb)
        precondition(original.files.filter { $0.key != catalog && $0.key != LegacyDeviceLibrary.path && $0.key != "Recordbox-Experimental-Export.json" }==after.files.filter { $0.key != catalog && $0.key != LegacyDeviceLibrary.path && $0.key != "Recordbox-Experimental-Export.json" },"Audio, cues, grids and waveform bytes/stamps must remain unchanged")
        let parsed=try OneLibrary.read(Data(contentsOf:usb.appendingPathComponent(catalog)))
        precondition(parsed.playlists.first { $0.name=="Test" }!.trackIDs.isEmpty)
        let catalogHash=try LibraryTransfer.hash(usb.appendingPathComponent(catalog)),deep=store.usbDeepCheckCount
        await store.syncPairedUSB();precondition(store.error==nil && store.usbDeepCheckCount==deep)
        let unchanged=try LibraryTransfer.hash(usb.appendingPathComponent(catalog));precondition(unchanged==catalogHash)
        // A new internal playlist UUID with identical visible content is also a no-op.
        store.change { $0.playlists.removeAll { $0.name=="Test" };$0.playlists.append(Playlist(name:"Test"));$0.tracks[0].sourceTrackID="bookkeeping changed" }
        await store.syncPairedUSB();precondition(store.error==nil)
        let equivalent=try LibraryTransfer.hash(usb.appendingPathComponent(catalog));precondition(equivalent==catalogHash,"Equivalent export content must not rewrite the USB")
        // Real metadata changes use a full candidate, but must still retain unchanged audio.
        store.change { $0.tracks[0].title="Renamed" }
        await store.syncPairedUSB();precondition(store.error==nil,store.error ?? "")
        let metadataResult=try JSONDecoder().decode(USBIncrementalSync.Result.self,from:Data(contentsOf:phone.appendingPathComponent("last-usb-diff.json")))
        precondition(metadataResult.written==2,"A title change must not rewrite audio or ANLZ")
        let metadataAfter=try USBChangeSnapshot.capture(under:usb)
        precondition(after.files.filter { $0.key.hasPrefix("Contents/") }==metadataAfter.files.filter { $0.key.hasPrefix("Contents/") })
        let renamed=try OneLibrary.read(Data(contentsOf:usb.appendingPathComponent(catalog)));precondition(renamed.tracks.contains { $0.title=="Renamed" })
        // Resume before the first file replacement, without importing a partial catalog.
        let resumeList=Playlist(name:"Resume")
        store.change { $0.playlists.append(resumeList) }
        let prepared=await store.prepareCurrentExport(profile);precondition(prepared)
        let pendingStage=store.experimentalStage!,pendingManifest=try USBIncrementalSync.manifest(under:pendingStage),previous=try USBIncrementalSync.manifest(under:usb)
        let oldCatalog=try LibraryTransfer.hash(usb.appendingPathComponent(catalog))
        let oldLegacy=try LibraryTransfer.hash(usb.appendingPathComponent(LegacyDeviceLibrary.path))
        try USBIncrementalSync.save(.init(manifest:pendingManifest,previous:previous,changed:[catalog,LegacyDeviceLibrary.path],removed:[],before:[catalog:oldCatalog,LegacyDeviceLibrary.path:oldLegacy]),under:usb)
        let resumed=LibraryStore(root:phone,usbRootInspector:{ .init(url:$0,name:"Fixture USB",identity:"delta-fixture|"+$0.path,readOnly:false) })
        await resumed.openUSB(usb,automaticOutbound:false)
        precondition(resumed.usbDeepCheckCount==0 && resumed.usbSyncOffer==nil)
        let recovery = try await resumed.reviewUSB(profile, identity: identity)
        precondition(recovery.mode == .recovery && recovery.writes.count == 2 && resumed.recoveryPending)
        let protected=previous.files.first { $0.path.hasSuffix(".DAT") }!.path
        let protectedURL=usb.appendingPathComponent(protected),protectedBytes=try Data(contentsOf:protectedURL)
        var externalEdit=protectedBytes;externalEdit[externalEdit.count-1] ^= 1;try externalEdit.write(to:protectedURL)
        await resumed.confirmUSB(recovery, profile:profile);precondition(resumed.error != nil,"An external edit to retained cues must stop interrupted publication")
        let preserved=try Data(contentsOf:protectedURL);precondition(preserved==externalEdit)
        try protectedBytes.write(to:protectedURL)
        await resumed.confirmUSB(recovery, profile:profile);precondition(resumed.error==nil,resumed.error ?? "")
        precondition(!fm.fileExists(atPath:usb.appendingPathComponent(USBIncrementalSync.marker).path))
        await store.openUSB(usb,automaticOutbound:false)
        // A catalog already swapped before a crash must not be written again.
        store.change { library in library.playlists[library.playlists.firstIndex { $0.id==resumeList.id }!].name="Resumed after swap" }
        let preparedSwap=await store.prepareCurrentExport(profile);precondition(preparedSwap)
        let swapStage=store.experimentalStage!,swap=try USBIncrementalSync.manifest(under:swapStage),beforeSwap=try USBIncrementalSync.manifest(under:usb)
        let beforeSwapHash=try LibraryTransfer.hash(usb.appendingPathComponent(catalog)),entry=swap.files.first { $0.path==catalog }!
        let beforeSwapLegacy=try LibraryTransfer.hash(usb.appendingPathComponent(LegacyDeviceLibrary.path))
        try USBIncrementalSync.save(.init(manifest:swap,previous:beforeSwap,changed:[catalog,LegacyDeviceLibrary.path],removed:[],before:[catalog:beforeSwapHash,LegacyDeviceLibrary.path:beforeSwapLegacy]),under:usb)
        try USBIncrementalSync.replace(swapStage.appendingPathComponent(catalog),to:usb.appendingPathComponent(catalog),hash:entry.sha256)
        let swapDate=try usb.appendingPathComponent(catalog).resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
        let afterSwap=LibraryStore(root:phone,usbRootInspector:{ .init(url:$0,name:"Fixture USB",identity:"delta-fixture|"+$0.path,readOnly:false) })
        await afterSwap.openUSB(usb,automaticOutbound:false);await afterSwap.syncPairedUSB()
        precondition(afterSwap.error==nil,afterSwap.error ?? "")
        let resumedDate=try usb.appendingPathComponent(catalog).resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
        precondition(swapDate==resumedDate)
        await store.openUSB(usb,automaticOutbound:false)
        // Selection removal prunes obsolete audio only after publishing the new catalog.
        store.change { library in library.playlists[library.playlists.firstIndex { $0.id==main.id }!].trackIDs=[tracks[1].id] }
        profile.entireLibrary=false;profile.playlistIDs=[main.id];store.saveSyncProfile(profile)
        let retainedPath=metadataAfter.files.keys.first { $0.hasPrefix("Contents/") && $0.contains(tracks[1].id.uuidString.lowercased()) }!
        let retainedStamp=metadataAfter.files[retainedPath]!
        await store.syncPairedUSB();precondition(store.error==nil,store.error ?? "")
        let selected=try OneLibrary.read(Data(contentsOf:usb.appendingPathComponent(catalog)))
        precondition(selected.tracks.count==1 && selected.playlists.map(\.name)==["Main"])
        let final=try USBChangeSnapshot.capture(under:usb)
        precondition(final.files[retainedPath]==retainedStamp && final.files.keys.filter { $0.hasPrefix("Contents/") }.count==1)
        let trackID=tracks[1].id
        store.change { library in
            let i=library.tracks.firstIndex { $0.id==trackID }!
            library.tracks[i].bpm=128
            library.tracks[i].beatGrid=BeatGrid(bpm:128,downbeat:0.3).overridingBPM(128)
            library.tracks[i].manualBeatGrid=true
        }
        await store.syncPairedUSB();precondition(store.error==nil,store.error ?? "")
        let manualCatalog=try OneLibrary.read(Data(contentsOf:usb.appendingPathComponent(catalog)))
        precondition(manualCatalog.tracks[0].bpm==128,"Manual BPM must appear in serialized USB catalog")
        let manualPath=manualCatalog.tracks[0].analysisRelativePath!
        let analysisURL=try DeviceLibrary.resolve(manualPath,under:usb)
        let manualGrid=try DeviceAnalysis.grid(Data(contentsOf:analysisURL),extended:Data(contentsOf:analysisURL.deletingPathExtension().appendingPathExtension("EXT")))!
        precondition(abs(manualGrid.bpm-128)<0.03 && abs(manualGrid.downbeat-0.3)<0.002)
        let afterManual=try USBChangeSnapshot.capture(under:usb)
        precondition(afterManual.files[retainedPath]==retainedStamp,"Manual analysis export must reuse audio")
        // Simulate new hardware analysis. It must wait for a decision rather than
        // overwriting the manual grid during reconnect or automatic sync.
        var hardwareTrack=tracks[1];hardwareTrack.bpm=126;hardwareTrack.beatGrid=BeatGrid(bpm:126,downbeat:0.4)
        let hardwareFiles=try ExperimentalUSBWriter.analysis(.init(track:hardwareTrack,audio:audio.appendingPathComponent(tracks[1].localFile!),analysis:analysisURL,preserveGrid:false),audioPath:"/"+retainedPath,duration:2,samples:0)
        for (i,ext) in ["DAT","EXT","2EX"].enumerated() { try hardwareFiles.0[i].write(to:analysisURL.deletingPathExtension().appendingPathExtension(ext)) }
        await store.openUSB(usb,automaticOutbound:false)
        await store.syncPairedUSB()
        precondition(store.manualAnalysisDecision != nil,"Hardware/manual conflict must request approval")
        precondition(store.library.tracks.first { $0.id==trackID }!.beatGrid!.bpm==128)
        let decision=store.manualAnalysisDecision!
        await store.applyUSBUpdates(decision.offer,profile:decision.profile,replaceManual:true)
        let resolved=store.library.tracks.first { $0.id==trackID }!
        precondition(store.error==nil,store.error ?? "")
        precondition(!resolved.hasManualBeatGrid && abs(resolved.beatGrid!.bpm-126)<0.03,"Only explicit approval replaces manual grid")
        store.change { library in
            let i=library.tracks.firstIndex { $0.id==trackID }!
            library.tracks[i].bpm=129;library.tracks[i].beatGrid=BeatGrid(bpm:129,downbeat:0.3).overridingBPM(129);library.tracks[i].manualBeatGrid=true
        }
        hardwareTrack.bpm=125;hardwareTrack.beatGrid=BeatGrid(bpm:125,downbeat:0.4)
        let changedHardware=try ExperimentalUSBWriter.analysis(.init(track:hardwareTrack,audio:audio.appendingPathComponent(tracks[1].localFile!),analysis:analysisURL,preserveGrid:false),audioPath:"/"+retainedPath,duration:2,samples:0)
        for (i,ext) in ["DAT","EXT","2EX"].enumerated() { try changedHardware.0[i].write(to:analysisURL.deletingPathExtension().appendingPathExtension(ext)) }
        await store.openUSB(usb,automaticOutbound:false);await store.syncPairedUSB()
        let keep=store.manualAnalysisDecision!
        await store.applyUSBUpdates(keep.offer,profile:keep.profile,replaceManual:false)
        precondition(store.library.tracks.first { $0.id==trackID }!.beatGrid!.bpm==129)
        await store.syncPairedUSB()
        precondition(store.error==nil,store.error ?? "")
        let keptCatalog=try OneLibrary.read(Data(contentsOf:usb.appendingPathComponent(catalog)))
        precondition(keptCatalog.tracks[0].bpm==129,"Keeping manual edits must not falsely mark divergent USB analysis as synchronized")
        print("PASS: playlist-only catalog update; no audio/analysis writes; unchanged and semantically equivalent no-op; metadata-only file delta; interrupted catalog resume; selective pruning")
    }
}
