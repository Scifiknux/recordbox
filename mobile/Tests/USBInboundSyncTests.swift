import Foundation
import AVFoundation
import SQLite3

@main struct USBInboundSyncTests {
    @MainActor static func main() async throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("RB-inbound-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let phone=root.appendingPathComponent("Phone"),audio=phone.appendingPathComponent("Audio/tone.wav")
        try fm.createDirectory(at:audio.deletingLastPathComponent(),withIntermediateDirectories:true)
        let format=AVAudioFormat(standardFormatWithSampleRate:44100,channels:1)!
        do {
            let file=try AVAudioFile(forWriting:audio,settings:format.settings),buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:44100)!
            buffer.frameLength=44100
            for i in 0..<44100 { buffer.floatChannelData![0][i]=Float(0.3*sin(Double(i)*0.09)) }
            try file.write(from:buffer)
        }
        let hash=try LibraryTransfer.hash(audio)
        let track=Track(title:"Tone",duration:1,localFile:"tone.wav",cues:[CuePoint(seconds:0.2)],transferHash:hash)
        let store=LibraryStore(root:phone,usbRootInspector: { .init(url:$0,name:"Fixture USB",identity:"fixture-volume|"+$0.path,readOnly:false) })
        let playlist=Playlist(name:"Roundtrip",trackIDs:[track.id])
        store.change { $0.tracks=[track];$0.playlists=[playlist] }
        let usb=root.appendingPathComponent("USB");try fm.createDirectory(at:usb,withIntermediateDirectories:true)
        await store.openUSB(usb,automaticOutbound:false)
        var outbound=USBSyncProfile();outbound.entireLibrary=true
        await store.prepareExperimentalExport(outbound);precondition(store.error==nil)
        await store.publishExperimentalExport(to:usb);precondition(store.error==nil)
        await store.openUSB(usb,automaticOutbound:false);precondition(store.error==nil && store.usbSyncOffer==nil,"Our own fresh export is not a hardware edit")
        let fresh=await store.refreshUSBForOutboundSync(outbound,expectedIdentity:"fixture-volume|"+usb.path)
        precondition(fresh && store.notice==nil,"Freshly synced USB must not request replacement")
        if let offer=store.usbSyncOffer { await store.applyUSBUpdates(offer,profile:USBImportProfile()) }
        precondition(store.error==nil && store.library.tracks.count==1 && store.library.playlists.count==1)
        guard let usbTrack=store.usbLibrary.tracks.first,let relative=usbTrack.analysisRelativePath else { fatalError("Missing track") }
        precondition(usbTrack.bpm==nil && store.library.tracks[0].beatGrid==nil,"Unanalysed export must not invent a grid")
        let converted=store.experimentalConversions[0],exported=usb.appendingPathComponent(converted.path)
        let exportedHash=try LibraryTransfer.hash(exported)
        let hidden=root.appendingPathComponent("temporarily-missing.wav")
        try fm.moveItem(at:exported,to:hidden)
        let missing=await store.refreshUSBForOutboundSync(outbound,expectedIdentity:"fixture-volume|"+usb.path)
        precondition(!missing,"A missing audio file must not be reported as up to date")
        try fm.moveItem(at:hidden,to:exported)
        let restored=await store.refreshUSBForOutboundSync(outbound,expectedIdentity:"fixture-volume|"+usb.path)
        let restoredHash=try LibraryTransfer.hash(exported)
        precondition(restored && restoredHash==exportedHash,"No-op check must not alter USB audio")
        func hardware(_ bpm:Double,_ cues:[CuePoint]) throws {
            let edited=Track(title:"Tone",bpm:bpm,key:"8A",duration:1,cues:cues,beatGrid:BeatGrid(bpm:bpm,downbeat:0))
            let analysis=try ExperimentalUSBWriter.analysis(.init(track:edited,audio:exported),audioPath:"/"+converted.path,duration:1,samples:44100)
            let path=usb.appendingPathComponent(relative).deletingPathExtension()
            for (i,ext) in ["DAT","EXT","2EX"].enumerated() { try analysis.0[i].write(to:path.appendingPathExtension(ext)) }
            // Simulate committed hardware catalog analysis as well as ANLZ changes.
            let catalog=usb.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db")
            let plain=root.appendingPathComponent("hardware.sqlite")
            try OneLibrary.decode(Data(contentsOf:catalog)).write(to:plain)
            var db:OpaquePointer?
            precondition(sqlite3_open(plain.path,&db)==SQLITE_OK)
            let sql="INSERT OR REPLACE INTO key(key_id,name) VALUES(1,'8A'); UPDATE content SET bpmx100=\(Int(bpm*100)),key_id=1,analysedBits=41;"
            let status=sqlite3_exec(db,sql,nil,nil,nil);sqlite3_close(db)
            precondition(status==SQLITE_OK)
            try OneLibrary.encode(Data(contentsOf:plain)).write(to:catalog,options:.atomic)
            try fm.removeItem(at:plain)
        }
        try hardware(122,[CuePoint(seconds:0.7)])
        store.disconnectUSB();await store.openUSB(usb,automaticOutbound:false)
        precondition(store.error==nil && store.library.tracks[0].cues?.first?.seconds==0.2 && store.library.tracks[0].beatGrid==nil,"Detecting hardware analysis must wait for approval")
        guard let offer=store.usbSyncOffer else { fatalError("Missing hardware update prompt") }
        await store.applyUSBUpdates(offer,profile:USBImportProfile())
        precondition(store.error==nil && store.library.tracks.count==1 && store.library.playlists.count==1)
        precondition(store.library.tracks[0].cues?.first?.seconds==0.7 && store.library.tracks[0].beatGrid?.bpm==122 && store.cueConflicts.isEmpty)
        precondition(store.library.tracks[0].bpm==122 && store.library.tracks[0].key=="8A" && store.library.tracks[0].hardwareWaveformFile != nil && store.library.tracks[0].useLocalWaveform==false,"Hardware BPM/grid/waveform must fill an unanalysed library track")
        precondition(store.library.tracks[0].localFile=="tone.wav" && (try! LibraryTransfer.hash(audio))==hash)
        await store.checkUSBForUpdates(automaticSync:false);precondition(store.usbSyncOffer==nil,"Unchanged USB must not prompt")
        let upToDate=await store.refreshUSBForOutboundSync(outbound,expectedIdentity:"fixture-volume|"+usb.path)
        precondition(upToDate && store.error==nil && store.notice==nil,"Accepted hardware analysis must not trigger an overwrite")
        // Phone display keys are independent of the confirmed export key.
        store.change { $0.tracks[0].key="4A" }
        let displayOnly = await store.refreshUSBForOutboundSync(outbound,expectedIdentity:"fixture-volume|"+usb.path)
        precondition(displayOnly,"An unconfirmed display key must not replace hardware analysis")
        store.change { $0.tracks[0].confirmedAnalysis?.key="4A" }
        let changed=await store.refreshUSBForOutboundSync(outbound,expectedIdentity:"fixture-volume|"+usb.path)
        precondition(!changed,"A local edit must require outbound sync")
        try hardware(124,[])
        await store.checkUSBForUpdates(automaticSync:false);guard let deletion=store.usbSyncOffer else { fatalError("Missing cue deletion prompt") }
        var exclusions=USBImportProfile();exclusions.fields.key=false
        await store.applyUSBUpdates(deletion,profile:exclusions)
        precondition(store.error==nil && store.library.tracks[0].cues?.isEmpty==true && store.library.tracks[0].key=="4A")
        await store.checkUSBForUpdates(automaticSync:false);precondition(store.usbSyncOffer==nil)
        try hardware(125,[CuePoint(seconds:0.4)])
        await store.checkUSBForUpdates(automaticSync:false);guard let stale=store.usbSyncOffer else { fatalError("Missing offer") }
        store.disconnectUSB();await store.openUSB(usb,automaticOutbound:false)
        await store.applyUSBUpdates(stale,profile:USBImportProfile())
        precondition(store.error != nil && store.library.tracks[0].cues?.isEmpty==true,"Stale connection must reject")
        await store.stopAndDisconnectUSB();precondition(store.usbName==nil)
        await store.reconnectKnownUSB();precondition(store.usbName==nil,"Manual disconnect must suppress reconnect")
        print("PASS: unanalysed export gains hardware BPM/grid/waveform on approved reconnect without duplication; checks do not mutate; one approval replaces cues including deletions; converted audio and playlists deduplicate; unchanged revisions suppress prompts; exclusions persist; stale approvals rejected; app disconnect releases drive")
    }
}
