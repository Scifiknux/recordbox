import Foundation
import AVFoundation

@main struct USBSelectiveInboundTests {
    @MainActor static func main() async throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("selective-inbound-"+UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let phone=root.appendingPathComponent("Phone"),audio=phone.appendingPathComponent("Audio"),usb=root.appendingPathComponent("USB")
        try fm.createDirectory(at:audio,withIntermediateDirectories:true);try fm.createDirectory(at:usb,withIntermediateDirectories:true)
        var tracks=[Track]()
        for index in 0..<2 {
            let name="\(index).wav",url=audio.appendingPathComponent(name)
            do {
                let file=try AVAudioFile(forWriting:url,settings:[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:44100,AVNumberOfChannelsKey:1,AVLinearPCMBitDepthKey:16,AVLinearPCMIsFloatKey:false],commonFormat:.pcmFormatFloat32,interleaved:false)
                let buffer=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:44100)!;buffer.frameLength=44100
                for i in 0..<44100 { buffer.floatChannelData![0][i]=Float(0.2*sin(Double(i)*Double(index+1)*0.07)) }
                try file.write(from:buffer)
            }
            var track=Track(title:"Track \(index)",bpm:120,duration:1,localFile:name,cues:[],transferHash:try LibraryTransfer.hash(url),beatGrid:BeatGrid(bpm:120,downbeat:0.05))
            track.confirmedAnalysis=ConfirmedAnalysis(bpm:120,key:"",grid:track.beatGrid);tracks.append(track)
        }
        let store=LibraryStore(root:phone,usbRootInspector:{ .init(url:$0,name:"Test USB",identity:"selective|"+$0.path,readOnly:false) })
        store.change { $0.tracks=tracks;$0.playlists=[Playlist(name:"Both",trackIDs:tracks.map(\.id))] }
        await store.openUSB(usb,automaticOutbound:false)
        var profile=USBSyncProfile();profile.entireLibrary=true;store.saveSyncProfile(profile)
        await store.prepareExperimentalExport(profile);await store.publishExperimentalExport(to:usb)
        precondition(store.error==nil,store.error ?? "")
        let catalog=try OneLibrary.read(Data(contentsOf:usb.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db")))
        let exported=catalog.tracks.first { $0.title==tracks[0].title }!,path=exported.analysisRelativePath!
        let analysis=try DeviceLibrary.resolve(path,under:usb)
        var hardware=tracks[0];hardware.cues=[CuePoint(seconds:0.2),CuePoint(seconds:0.7,hotSlot:0)]
        let output=try ExperimentalUSBWriter.analysis(.init(track:hardware,audio:audio.appendingPathComponent(tracks[0].localFile!),analysis:analysis,preserveGrid:false),audioPath:"/"+exported.usbRelativePath!,duration:1,samples:0)
        for (i,ext) in ["DAT","EXT","2EX"].enumerated() { try output.0[i].write(to:analysis.deletingPathExtension().appendingPathExtension(ext)) }
        await store.openUSB(usb,automaticOutbound:false)
        precondition(store.error==nil,store.error ?? "")
        guard let offer=store.usbSyncOffer else { fatalError("Expected cue update") }
        precondition(offer.changedIDs.count==1 && offer.trackMapping.count==2,"Keep unchanged matches for playlist mapping without processing their files")
        await store.applyUSBUpdates(offer,profile:USBImportProfile())
        precondition(store.error==nil,store.error ?? "")
        let diagnostics=try JSONSerialization.jsonObject(with:Data(contentsOf:phone.appendingPathComponent("usb-inbound-diagnostics.json"))) as! [String:Any]
        precondition(diagnostics["processedTracks"] as? Int==1 && diagnostics["copied"] as? Int==0)
        precondition(store.library.tracks.count==2 && store.library.playlists.count==1 && store.library.playlists[0].trackIDs.count==2)
        precondition(HardwareMerge.sameCues(store.library.tracks.first { $0.id==tracks[0].id }!.cues ?? [],hardware.cues!))
        precondition(store.library.tracks.first { $0.id==tracks[1].id }!.cues==[])
        let before=try USBChangeSnapshot.capture(under:usb)
        var cache=USBInboundContentIndex();let refs=try cache.hardware(under:usb,current:before)
        precondition(refs.count==2)
        cache.record(offer.hashes,snapshot:before)
        precondition(cache.hash(exported.usbRelativePath!,in:before) != nil)
        var resized=before;resized.files[exported.usbRelativePath!]!.bytes += 1
        precondition(cache.hash(exported.usbRelativePath!,in:resized)==nil)
        let reused=try cache.hardware(under:usb,current:before);precondition(reused.map(\.revision)==refs.map(\.revision))
        print("PASS: one cue edit updates one of two tracks, zero audio copies, complete playlist mapping, audio/analysis index reuse and size invalidation")
    }
}
