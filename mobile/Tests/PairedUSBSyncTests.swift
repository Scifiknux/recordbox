import Foundation
import AVFoundation

@main struct PairedUSBSyncTests {
    @MainActor static func main() async throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("paired-sync-"+UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let phone=root.appendingPathComponent("Phone"),audio=phone.appendingPathComponent("Audio"),usb=root.appendingPathComponent("USB")
        try fm.createDirectory(at:audio,withIntermediateDirectories:true);try fm.createDirectory(at:usb,withIntermediateDirectories:true)
        let format=AVAudioFormat(standardFormatWithSampleRate:44100,channels:1)!
        for (index,name) in ["a.wav","b.wav"].enumerated() {
            let file=try AVAudioFile(forWriting:audio.appendingPathComponent(name),settings:[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:44100,AVNumberOfChannelsKey:1,AVLinearPCMBitDepthKey:16,AVLinearPCMIsFloatKey:false],commonFormat:.pcmFormatFloat32,interleaved:false)
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:88200)!;buffer.frameLength=88200
            for i in 0..<88200 { buffer.floatChannelData![0][i]=Float(0.2*sin(Double(i)*Double(index+1)*0.1)) }
            try file.write(from:buffer)
        }
        let a=Track(title:"A",bpm:120,key:"8A",localFile:"a.wav")
        var b=Track(title:"B",bpm:120,localFile:"b.wav")
        b.confirmedAnalysis=ConfirmedAnalysis(bpm:123,key:"9A",grid:nil)
        let one=Playlist(name:"One",trackIDs:[a.id]),two=Playlist(name:"Two",trackIDs:[b.id])
        let store=LibraryStore(root:phone,usbRootInspector:{ .init(url:$0,name:"Fixture USB",identity:"paired-fixture|"+$0.path,readOnly:false) })
        store.change { $0.tracks=[a,b];$0.playlists=[one,two] }
        await store.openUSB(usb,automaticOutbound:false)
        precondition(!store.isUSBPaired)
        var profile=USBSyncProfile();profile.entireLibrary=true;store.saveSyncProfile(profile)
        await store.syncPairedUSB()
        precondition(!fm.fileExists(atPath:usb.appendingPathComponent("PIONEER").path),"An unpaired USB cannot auto-publish")
        do { try store.pairUSB(expectedIdentity:"wrong-drive");fatalError("Wrong identity paired") } catch {}
        try store.pairUSB(expectedIdentity:"paired-fixture|"+usb.path)
        await store.prepareExperimentalExport(profile);precondition(store.error==nil)
        let pending=store.experimentalStage!
        let manifestData=try Data(contentsOf:pending.appendingPathComponent("Recordbox-Experimental-Export.json"))
        let pendingManifest=try JSONDecoder().decode(ExperimentalUSBWriter.Manifest.self,from:manifestData)
        try manifestData.write(to:usb.appendingPathComponent(".recordbox-export-transaction.json"))
        let first=pendingManifest.files.first { $0.path.hasPrefix("Contents/") }!
        let partialAudio=usb.appendingPathComponent(first.path)
        try fm.createDirectory(at:partialAudio.deletingLastPathComponent(),withIntermediateDirectories:true)
        try ExperimentalUSBWriter.copyFile(pending.appendingPathComponent(first.path),to:partialAudio,expected:first.sha256)
        let beforeResume=store.library
        await store.syncPairedUSB();precondition(store.error==nil && store.isUSBPaired && store.notice==nil)
        precondition(store.library==beforeResume,"Partial USB publication must resume without importing its incomplete catalog into the phone")
        precondition(!fm.fileExists(atPath:usb.appendingPathComponent(".recordbox-export-transaction.json").path))
        let catalog=usb.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db")
        let full=try OneLibrary.read(Data(contentsOf:catalog));precondition(full.tracks.count==2 && full.playlists.count==2)
        let estimatedExport=full.tracks.first { $0.title=="A" }!, confirmedExport=full.tracks.first { $0.title=="B" }!
        precondition(estimatedExport.bpm==nil && estimatedExport.key.isEmpty,"App-only analysis must never enter the USB catalog")
        precondition(confirmedExport.bpm==123 && confirmedExport.key=="9A","Confirmed BPM/key must export independently of an absent grid")
        profile.entireLibrary=false;profile.playlistIDs=[one.id];store.saveSyncProfile(profile)
        await store.syncPairedUSB();precondition(store.error==nil && store.notice==nil)
        let selected=try OneLibrary.read(Data(contentsOf:catalog));precondition(selected.tracks.count==1 && selected.playlists.map(\.name)==["One"])
        precondition(store.library.tracks.count==2 && store.library.playlists.count==2,"Selection removal must not delete phone music")
        let catalogHash=try LibraryTransfer.hash(catalog)
        let catalogDate=try catalog.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
        let deepBeforeNoop=store.usbDeepCheckCount
        await store.syncPairedUSB();let unchangedHash=try LibraryTransfer.hash(catalog)
        let afterNoopDate=try catalog.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
        precondition(store.usbDeepCheckCount==deepBeforeNoop && catalogDate==afterNoopDate,"Unchanged sync must skip deep audio checks and USB writes")
        let restarted=LibraryStore(root:phone,usbRootInspector:{ .init(url:$0,name:"Fixture USB",identity:"paired-fixture|"+$0.path,readOnly:false) })
        await restarted.openUSB(usb,automaticOutbound:false)
        precondition(restarted.error==nil && restarted.usbDeepCheckCount==0 && restarted.usbSyncOffer==nil,"An unchanged app restart must reuse the persisted comparison receipt")
        await restarted.checkUSBForUpdates(automaticSync:false)
        precondition(restarted.error==nil && restarted.usbDeepCheckCount==1,"Explicit Check for updates must bypass the quick receipt")
        await restarted.stopAndDisconnectUSB()
        precondition(store.error==nil && store.notice==nil && catalogHash==unchangedHash,"An unchanged paired sync must be silent and leave USB intact")
        let track=selected.tracks[0],path=usb.appendingPathComponent(track.analysisRelativePath!),source=usb.appendingPathComponent(track.usbRelativePath!)
        let updated=Track(title:"A",bpm:124,cues:[CuePoint(seconds:0.5,hotSlot:0,name:"Hardware")],beatGrid:BeatGrid(bpm:124,downbeat:0.1))
        let analysis=try ExperimentalUSBWriter.analysis(.init(track:updated,audio:source),audioPath:"/"+track.usbRelativePath!,duration:2,samples:0)
        let oldDate=try path.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate!
        for (i,ext) in ["DAT","EXT","2EX"].enumerated() { try analysis.0[i].write(to:path.deletingPathExtension().appendingPathExtension(ext)) }
        try fm.setAttributes([.modificationDate:oldDate],ofItemAtPath:path.path)
        let deepBeforeHardware=store.usbDeepCheckCount
        await store.openUSB(usb)
        precondition(store.usbDeepCheckCount>deepBeforeHardware,"Hardware cue/grid updates must invalidate the quick receipt")
        for _ in 0..<200 {
            if store.library.tracks.first(where: { $0.id==a.id })?.bpm==124 && !store.importing { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        precondition(store.error==nil && store.usbSyncOffer==nil && store.notice==nil)
        precondition(store.library.tracks.first { $0.id==a.id }?.bpm==124 && store.library.tracks.first { $0.id==a.id }?.cues?.first?.hotSlot==0,"Paired USB analysis and cues must sync without review")
        let hardwareDat=try Data(contentsOf:path);precondition(hardwareDat==analysis.0[0],"Import must not immediately overwrite hardware data")
        let libraryBefore=store.library,usbBefore=try LibraryTransfer.hash(catalog)
        // Multiple stored drives can be forgotten without disconnecting or
        // changing the active, unselected USB. Selection uses volume IDs, not names.
        var otherIDs=Set<String>()
        for volume in ["other-volume","third-volume"] {
            let id=ExperimentalUSBWriter.sha(Data(volume.utf8));otherIDs.insert(id)
            let preference=phone.appendingPathComponent("USB Preferences").appendingPathComponent(id)
            try fm.createDirectory(at:preference,withIntermediateDirectories:true)
            try JSONEncoder().encode(["identity":volume+"|fixture","name":"Same USB name"]).write(to:preference.appendingPathComponent("paired.json"))
        }
        precondition(store.associatedUSBs.count==3 && store.associatedUSBs.filter { $0.connected }.count==1)
        await store.forgetUSB(ids:otherIDs.union(["../../not-owned"]))
        precondition(store.error==nil && store.associatedUSBs.count==1 && store.isUSBPaired && store.usbName != nil && store.library==libraryBefore)
        let usbAfterOtherRemoval=try LibraryTransfer.hash(catalog);precondition(usbAfterOtherRemoval==usbBefore)
        await store.forgetUSB()
        precondition(!store.isUSBPaired && !store.canForgetUSB && store.usbName==nil && store.library==libraryBefore)
        let usbAfter=try LibraryTransfer.hash(catalog);precondition(usbBefore==usbAfter)
        await store.openUSB(usb,automaticOutbound:false)
        precondition(!store.isUSBPaired && !store.syncProfile().entireLibrary && store.syncProfile().playlistIDs.isEmpty,"A forgotten drive must require new pairing and configuration")
        await store.stopAndDisconnectUSB()
        await store.forgetUSB() // Forget also works while the remembered drive is disconnected.
        precondition(!store.canForgetUSB)
        print("PASS: explicit identity-bound pairing; silent all/selected sync and removal; silent hardware/cue import; unchanged no-op; forgetting preserves both libraries and resets trust/preferences")
    }
}
