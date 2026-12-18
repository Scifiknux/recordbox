import Foundation
import AVFoundation

@main struct StorageAndAudioIdentityTests {
    @MainActor static func main() async throws {
        let hot=CuePoint(seconds:0.5,hotSlot:0),memory=CuePoint(seconds:0.1,name:"Imported memory")
        let cues=CuePoint.settingPrimary(CuePoint.settingPrimary([hot,memory],seconds:1),seconds:1.5)
        precondition(cues.filter { $0.name=="Main Cue" && $0.hotSlot==nil }.count==1 && cues.contains(hot) && !cues.contains(memory))
        precondition(CuePoint.primary(in:cues)?.seconds==1.5)
        precondition(CuePoint.clearingPrimary(cues)==[hot])
        precondition(CuePoint.singlePrimary([memory,hot,CuePoint(seconds:0.8,name:"Later")]).filter { $0.hotSlot==nil }==[memory])
        precondition(CuePoint.clearingPrimary(CuePoint.clearingPrimary(cues))==[hot])
        precondition(CuePoint.settingPrimary(cues,seconds:Double.nan)==cues)
        precondition(TrackCardMotion.expansion(expanded:false,translation:0,available:742)==0)
        precondition(TrackCardMotion.expansion(expanded:false,translation:-300,available:742)==0.5)
        precondition(TrackCardMotion.expansion(expanded:true,translation:300,available:742)==0.5)
        precondition(TrackCardMotion.expansion(expanded:false,translation:-900,available:742)==1)
        precondition(TrackCardMotion.expansion(expanded:true,translation:900,available:742)==0)
        for step in 1...200 {
            let movement=Double(step)
            precondition(TrackCardMotion.dragOffset(expanded:false,horizontal:0,vertical:-movement,limit:700)==(-movement))
            precondition(TrackCardMotion.dragOffset(expanded:true,horizontal:0,vertical:movement,limit:700)==movement)
        }
        precondition(TrackCardMotion.dragOffset(expanded:false,horizontal:0,vertical:-900,limit:700)==(-700))
        precondition(TrackCardMotion.dragOffset(expanded:true,horizontal:100,vertical:20,limit:700)==0)
        precondition(TrackCardMotion.destination(horizontal:5,vertical:-60,predictedVertical:-70)==true)
        precondition(TrackCardMotion.destination(horizontal:5,vertical:70,predictedVertical:80)==false)
        precondition(TrackCardMotion.destination(horizontal:100,vertical:20,predictedVertical:200)==nil)
        precondition(TrackCardMotion.destination(horizontal:0,vertical:10,predictedVertical:20)==nil)
        precondition(TrackCardMotion.destination(horizontal:0,vertical:20,predictedVertical:180)==false)
        precondition(TrackCardMotion.destination(horizontal:0,vertical:-20,predictedVertical:-120)==true)
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("storage-identity-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let phone=root.appendingPathComponent("Phone"),folder=phone.appendingPathComponent("Audio"),usb=root.appendingPathComponent("USB")
        try fm.createDirectory(at:folder,withIntermediateDirectories:true);try fm.createDirectory(at:usb,withIntermediateDirectories:true)
        let audio=folder.appendingPathComponent("original.wav"),format=AVAudioFormat(standardFormatWithSampleRate:44100,channels:1)!
        do {
            let file=try AVAudioFile(forWriting:audio,settings:[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:44100,AVNumberOfChannelsKey:1,AVLinearPCMBitDepthKey:16,AVLinearPCMIsFloatKey:false],commonFormat:.pcmFormatFloat32,interleaved:false)
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:88200)!;buffer.frameLength=88200
            for i in 0..<88200 { buffer.floatChannelData![0][i]=Float(0.25*sin(Double(i)*0.11)) }
            try file.write(from:buffer)
        }
        var bytes=try Data(contentsOf:audio)
        let tagged=root.appendingPathComponent("tagged.wav")
        bytes.append(Data("LIST".utf8));bytes.append(contentsOf:[4,0,0,0]);bytes.append(Data("INFO".utf8))
        var size=UInt32(bytes.count-8).littleEndian
        withUnsafeBytes(of:&size) { bytes.replaceSubrange(4..<8,with:$0) };try bytes.write(to:tagged)
        let raw=try LibraryTransfer.hash(audio),taggedRaw=try LibraryTransfer.hash(tagged)
        let payload=try AudioPayloadIdentity.fingerprint(audio),taggedPayload=try AudioPayloadIdentity.fingerprint(tagged)
        precondition(raw != taggedRaw && payload==taggedPayload,"Container metadata must not create a new audio identity")
        var changed=bytes
        let samples=bytes.range(of:Data("data".utf8))!.upperBound+4
        changed[samples+1000] ^= 127
        let different=root.appendingPathComponent("different.wav");try changed.write(to:different)
        let other=try AudioPayloadIdentity.fingerprint(different);precondition(other != payload,"Different audio must not merge based on name/duration")
        if CommandLine.arguments.count>1 {
            let mp3=URL(fileURLWithPath:CommandLine.arguments[1]),copy=root.appendingPathComponent("tagged.mp3")
            var tagged=try Data(contentsOf:mp3);tagged.append(Data("TAG".utf8));tagged.append(Data(repeating:0,count:125));try tagged.write(to:copy)
            let originalID=try AudioPayloadIdentity.fingerprint(mp3),taggedID=try AudioPayloadIdentity.fingerprint(copy)
            precondition(originalID==taggedID,"MP3 ID3 metadata must not change identity")
        }
        let aac=root.appendingPathComponent("original.m4a"),aacTagged=root.appendingPathComponent("tagged.m4a")
        do {
            let file=try AVAudioFile(forWriting:aac,settings:[AVFormatIDKey:kAudioFormatMPEG4AAC,AVSampleRateKey:44100,AVNumberOfChannelsKey:1,AVEncoderBitRateKey:128000],commonFormat:.pcmFormatFloat32,interleaved:false)
            let input=try AVAudioFile(forReading:audio),buffer=AVAudioPCMBuffer(pcmFormat:input.processingFormat,frameCapacity:88200)!
            try input.read(into:buffer);try file.write(from:buffer)
        }
        var aacBytes=try Data(contentsOf:aac);aacBytes.append(contentsOf:[0,0,0,8]);aacBytes.append(Data("free".utf8));try aacBytes.write(to:aacTagged)
        let aacID=try AudioPayloadIdentity.fingerprint(aac),aacTaggedID=try AudioPayloadIdentity.fingerprint(aacTagged)
        precondition(aacID==aacTaggedID,"MP4 container atoms must not change audio identity")
        let track=Track(title:"Original",bpm:120,localFile:"original.wav",transferHash:raw)
        let store=LibraryStore(root:phone,usbRootInspector:{ .init(url:$0,name:"Test USB",identity:"storage-fixture|"+$0.path,readOnly:false) })
        store.change { $0.tracks=[track];$0.playlists=[Playlist(name:"One",trackIDs:[track.id])] }
        // Consecutive playlist deletions retain shared library audio and persist
        // even when two playlists have the same display name.
        let one=store.library.playlists[0]
        let duplicate=Playlist(name:one.name,trackIDs:[track.id]),survivor=Playlist(name:"Keep",trackIDs:[track.id])
        store.change { $0.playlists += [duplicate,survivor] }
        for id in [one.id,duplicate.id] {
            store.change { $0.playlists.removeAll { $0.id==id } }
            let saved=try JSONDecoder().decode(Library.self,from:Data(contentsOf:phone.appendingPathComponent("library.json")))
            precondition(!saved.playlists.contains { $0.id==id } && saved.tracks==[track])
            precondition(fm.fileExists(atPath:audio.path),"Deleting a playlist must retain its shared library audio")
        }
        precondition(store.library.playlists.map(\.id)==[survivor.id])
        await store.openUSB(usb,automaticOutbound:false)
        var profile=USBSyncProfile();profile.entireLibrary=true
        await store.prepareExperimentalExport(profile);precondition(store.error==nil,store.error ?? "")
        let stage=store.experimentalStage!,entries=try ExperimentalUSBWriter.entries(under:stage,ignoreControlFiles:true)
        let staged=stage.appendingPathComponent(entries.first { $0.path.hasPrefix("Contents/") }!.path)
        let a=try fm.attributesOfItem(atPath:audio.path),b=try fm.attributesOfItem(atPath:staged.path)
        precondition((a[.systemFileNumber] as? NSNumber)==(b[.systemFileNumber] as? NSNumber),"Candidate audio must share the original inode")
        // Migrate a previous-version candidate that retained a real audio copy.
        let oldBytes=try Data(contentsOf:staged);try fm.removeItem(at:staged);try oldBytes.write(to:staged)
        let stale=phone.appendingPathComponent("Experimental Exports/"+UUID().uuidString+".stage")
        try fm.createDirectory(at:stale,withIntermediateDirectories:true);try Data("old".utf8).write(to:stale.appendingPathComponent("old.bin"))
        await store.maintainLocalStorage();precondition(!fm.fileExists(atPath:stale.path) && fm.fileExists(atPath:staged.path))
        let rootAlias=root.appendingPathComponent("PhoneAlias")
        try fm.createSymbolicLink(at:rootAlias,withDestinationURL:phone)
        try MobileStorageMaintenance.prune(root:rootAlias,keeping:URL(fileURLWithPath:stage.path,isDirectory:false),waveforms:[])
        precondition(fm.fileExists(atPath:staged.path),"Canonical parent aliases and file-style directory URLs must preserve the active candidate")
        try MobileStorageMaintenance.prune(root:phone,keeping:URL(fileURLWithPath:stage.path+"/",isDirectory:true),waveforms:[])
        precondition(fm.fileExists(atPath:staged.path),"Explicit directory URLs must preserve the same candidate")
        let migrated=try fm.attributesOfItem(atPath:staged.path)
        precondition((a[.systemFileNumber] as? NSNumber)==(migrated[.systemFileNumber] as? NSNumber),"Legacy candidate must migrate to shared audio without losing resume")
        await store.publishExperimentalExport(to:usb);precondition(store.error==nil && store.experimentalStage==nil && !fm.fileExists(atPath:stage.path))
        // Browsing/copying an unpaired drive must not pair, alter the USB,
        // create playlists, replace edits, or persist a sync configuration.
        let copyPhone=root.appendingPathComponent("CopyPhone")
        let copyStore=LibraryStore(root:copyPhone,usbRootInspector:{ .init(url:$0,name:"Copy USB",identity:"copy-fixture|"+$0.path,readOnly:false) })
        let usbBefore=try ExperimentalUSBWriter.entries(under:usb,ignoreControlFiles:false)
        await copyStore.openUSB(usb)
        precondition(!copyStore.isUSBPaired && copyStore.library.tracks.isEmpty)
        await copyStore.copyUSBMusicToLibrary(trackIDs:[])
        precondition(copyStore.error==nil && copyStore.library.tracks.isEmpty)
        await copyStore.copyUSBMusicToLibrary()
        precondition(copyStore.error==nil && copyStore.library.tracks.count==1 && copyStore.library.playlists.isEmpty)
        copyStore.change { $0.tracks[0].title="Keep my title";$0.tracks[0].cues=[CuePoint(seconds:0.7)] }
        let kept=copyStore.library.tracks
        await copyStore.copyUSBMusicToLibrary()
        precondition(copyStore.error==nil && copyStore.library.tracks==kept && !copyStore.isUSBPaired)
        let copyPreferences=copyPhone.appendingPathComponent("USB Preferences")
        let preferenceFiles=(fm.enumerator(at:copyPreferences,includingPropertiesForKeys:nil)?.allObjects as? [URL]) ?? []
        precondition(!preferenceFiles.contains { ["paired.json","simple-inbound-profile.json","sync-profile.json"].contains($0.lastPathComponent) })
        let usbAfter=try ExperimentalUSBWriter.entries(under:usb,ignoreControlFiles:false)
        precondition(usbBefore==usbAfter,"Copy-only import must never modify USB contents")
        let sourceAfter=try LibraryTransfer.hash(audio);precondition(sourceAfter==raw,"Removing candidate must preserve source audio")
        // Replace only the USB container tags. The importer must reuse the phone track.
        let catalog=try OneLibrary.read(Data(contentsOf:usb.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db")))
        let target=usb.appendingPathComponent(catalog.tracks[0].usbRelativePath!)
        try bytes.write(to:target)
        await store.openUSB(usb,automaticOutbound:false)
        if let offer=store.usbSyncOffer { await store.applyUSBUpdates(offer,profile:USBImportProfile()) }
        precondition(store.error==nil && store.library.tracks.count==1 && store.library.tracks[0].id==track.id,"Tag-only changes must update instead of copying")
        let newAudioFiles=try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
        precondition(newAudioFiles.count==1 && store.library.playlists.count==1)
        let current=await store.refreshUSBForOutboundSync(profile,expectedIdentity:"storage-fixture|"+usb.path)
        precondition(current,"Accepted tag-only size changes must not force another USB rewrite")
        let newPlaylist=Playlist(name:"New playlist")
        store.change { $0.playlists.append(newPlaylist) }
        await store.importFiles([tagged],destinationPlaylistID:newPlaylist.id)
        precondition(store.error==nil && store.library.tracks.count==1,"File imports must also reuse metadata-only duplicates")
        await store.importFiles([tagged],destinationPlaylistID:newPlaylist.id)
        precondition(store.library.playlists.first { $0.id==newPlaylist.id }!.trackIDs==[track.id],"Add new must attach reused library tracks without duplicating membership")
        await store.importFiles([different],destinationPlaylistID:newPlaylist.id)
        precondition(store.error==nil && store.library.tracks.count==2,"Distinct payloads must remain separate tracks")
        precondition(store.library.playlists.first { $0.id==newPlaylist.id }!.trackIDs.count==2,"New audio must enter both the library and chosen playlist")
        let importedFolder=root.appendingPathComponent("Playlist folder")
        try fm.createDirectory(at:importedFolder,withIntermediateDirectories:true)
        try fm.copyItem(at:tagged,to:importedFolder.appendingPathComponent("again.wav"))
        await store.importFolder(importedFolder,recursive:true,separatePlaylists:false,destinationPlaylistID:newPlaylist.id)
        precondition(store.error==nil && store.library.tracks.count==2 && store.library.playlists.first { $0.id==newPlaylist.id }!.trackIDs.count==2,"Folder imports must reuse tracks and retain the target playlist")
        let alias=Track(title:"Shared reference",localFile:"original.wav")
        store.change { $0.tracks.append(alias) };store.change { $0.removeTrack(alias.id) }
        precondition(fm.fileExists(atPath:audio.path),"Deleting one reference must preserve another track's audio")
        let removed=store.library.tracks.first { $0.id != track.id }!
        let removedFile=folder.appendingPathComponent(removed.localFile!)
        store.change { $0.removeTrack(removed.id) }
        precondition(!fm.fileExists(atPath:removedFile.path) && fm.fileExists(atPath:audio.path),"Explicit library deletion must release its unreferenced audio")
        // Conversion origins remain valid when the exported container is retagged:
        // original float/gain and USB integer payloads are intentionally different.
        let floatPhone=root.appendingPathComponent("FloatPhone"),floatAudio=floatPhone.appendingPathComponent("Audio")
        try fm.createDirectory(at:floatAudio,withIntermediateDirectories:true)
        let floatSource=floatAudio.appendingPathComponent("float.wav")
        do {
            let file=try AVAudioFile(forWriting:floatSource,settings:format.settings),buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:88200)!
            buffer.frameLength=88200;buffer.floatChannelData![0].initialize(repeating:1.2,count:88200);try file.write(from:buffer)
        }
        let floatStore=LibraryStore(root:floatPhone,usbRootInspector:{ .init(url:$0,name:"Converted USB",identity:"converted-fixture|"+$0.path,readOnly:false) })
        let floatTrack=Track(title:"Float",bpm:120,localFile:"float.wav")
        floatStore.change { $0.tracks=[floatTrack] }
        let convertedUSB=root.appendingPathComponent("ConvertedUSB");try fm.createDirectory(at:convertedUSB,withIntermediateDirectories:true)
        await floatStore.openUSB(convertedUSB,automaticOutbound:false)
        await floatStore.prepareExperimentalExport(profile);precondition(floatStore.error==nil)
        let floatStage=floatStore.experimentalStage!
        let floatManifest=try JSONDecoder().decode(ExperimentalUSBWriter.Manifest.self,from:Data(contentsOf:floatStage.appendingPathComponent("Recordbox-Experimental-Export.json")))
        let origin=floatManifest.conversions![0]
        var registry=AudioIdentityCache(file:floatPhone.appendingPathComponent("audio-identities.json"))
        var colliding=floatManifest
        var alternate=origin;alternate.sourceSHA256=String(repeating:"f",count:64)
        colliding.conversions=[alternate]
        try registry.recordConversions(colliding,under:floatStage)
        let exportedIdentity=registry.knownIdentity(hash:origin.exportSHA256)
        precondition(registry.originalForConverted(hash:origin.exportSHA256,source:origin.sourceSHA256,payload:exportedIdentity)==origin.sourceSHA256,"Another master with identical exported bytes must not replace this origin")
        precondition(registry.originalForConverted(hash:origin.exportSHA256,source:String(repeating:"a",count:64),payload:exportedIdentity)==nil,"Unknown origin metadata must not identify a library track")
        try registry.save()
        await floatStore.publishExperimentalExport(to:convertedUSB);precondition(floatStore.error==nil)
        let convertedLibrary=try OneLibrary.read(Data(contentsOf:convertedUSB.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db")))
        let convertedFile=convertedUSB.appendingPathComponent(convertedLibrary.tracks[0].usbRelativePath!)
        var convertedData=try Data(contentsOf:convertedFile);convertedData.append(Data("LIST".utf8));convertedData.append(contentsOf:[4,0,0,0]);convertedData.append(Data("INFO".utf8))
        var convertedSize=UInt32(convertedData.count-8).littleEndian
        withUnsafeBytes(of:&convertedSize) { convertedData.replaceSubrange(4..<8,with:$0) };try convertedData.write(to:convertedFile)
        await floatStore.openUSB(convertedUSB,automaticOutbound:false)
        if let offer=floatStore.usbSyncOffer { await floatStore.applyUSBUpdates(offer,profile:USBImportProfile()) }
        precondition(floatStore.error==nil && floatStore.library.tracks.count==1 && floatStore.library.tracks[0].id==floatTrack.id,"Retagged converted audio must reuse its original float source")
        let convertedCurrent=await floatStore.refreshUSBForOutboundSync(profile,expectedIdentity:"converted-fixture|"+convertedUSB.path)
        precondition(convertedCurrent,"Retagged converted payload must remain up to date")
        print("PASS: audio payload identity ignores tags; different audio stays distinct; shared candidate audio; old candidates pruned; successful export removed; direct publication and metadata-only USB import deduplicate")
    }
}
