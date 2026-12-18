import Foundation
import AVFoundation

@main struct ConversionSyncTests {
    @MainActor static func main() async throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("RB-conversion-sync-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let phone=root.appendingPathComponent("Phone"),audio=phone.appendingPathComponent("Audio/float.wav")
        try fm.createDirectory(at:audio.deletingLastPathComponent(),withIntermediateDirectories:true)
        let format=AVAudioFormat(standardFormatWithSampleRate:44100,channels:1)!
        do {
            let file=try AVAudioFile(forWriting:audio,settings:format.settings),buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:44100)!
            buffer.frameLength=44100
            for i in 0..<44100 { buffer.floatChannelData![0][i]=Float(0.3*sin(Double(i)*0.09)) };try file.write(from:buffer)
        }
        let hash=try LibraryTransfer.hash(audio),track=Track(title:"Original float",bpm:120,key:"8A",duration:1,localFile:"float.wav",cues:[CuePoint(seconds:0.2)],transferHash:hash,beatGrid:BeatGrid(bpm:120,downbeat:0))
        let store=LibraryStore(root:phone,usbRootInspector: { .init(url:$0,name:"Fixture USB",identity:$0.path,readOnly:false) });store.change { $0.tracks=[track] }
        var outbound=USBSyncProfile();outbound.entireLibrary=true
        await store.prepareExperimentalExport(outbound)
        precondition(store.error==nil && store.experimentalConversions.count==1)
        let usb=root.appendingPathComponent("USB");try fm.createDirectory(at:usb,withIntermediateDirectories:true)
        await store.publishExperimentalExport(to:usb)
        precondition(store.error==nil)
        let converted=store.experimentalConversions[0],exported=usb.appendingPathComponent(converted.path)
        let actualHash=try LibraryTransfer.hash(exported);precondition(actualHash==converted.exportSHA256 && actualHash != hash)
        let reloaded=LibraryStore(root:phone,usbRootInspector: { .init(url:$0,name:"Fixture USB",identity:$0.path,readOnly:false) });precondition(reloaded.experimentalConversions.count==1)
        await store.openUSB(usb);precondition(store.error==nil && store.library.tracks.count==1)
        guard let usbTrack=store.usbLibrary.tracks.first,let relative=usbTrack.analysisRelativePath else { fatalError("Missing USB track") }
        func hardware(_ bpm: Double, _ cue: Double) throws {
            let edited=Track(title:track.title,bpm:bpm,key:"8A",duration:1,cues:[CuePoint(seconds:cue)],beatGrid:BeatGrid(bpm:bpm,downbeat:0))
            let result=try ExperimentalUSBWriter.analysis(.init(track:edited,audio:exported),audioPath:"/"+converted.path,duration:1,samples:44100)
            let path=usb.appendingPathComponent(relative).deletingPathExtension()
            for (i,ext) in ["DAT","EXT","2EX"].enumerated() { try result.0[i].write(to:path.appendingPathExtension(ext)) }
        }
        try hardware(122,0.7)
        await store.refreshUSBAnalysis()
        try await store.reconcileHardware() // Exercise the legacy explicit reconciliation API.
        precondition(store.error==nil && store.library.tracks.count==1 && store.library.tracks[0].beatGrid?.bpm==122)
        precondition(store.library.tracks[0].cues?.first?.seconds==0.2 && store.cueConflicts.count==1)
        store.resolveCueConflict(store.cueConflicts[0],useUSB:true)
        precondition(store.library.tracks[0].cues?.first?.seconds==0.7)
        var inbound=USBImportProfile();inbound.allTracks=true
        await store.syncUSBToLibrary(inbound)
        precondition(store.error==nil && store.library.tracks.count==1 && store.library.tracks[0].localFile=="float.wav")
        let unchanged=try LibraryTransfer.hash(audio);precondition(unchanged==hash)
        // A conversion record alone cannot identify an audio file changed after export.
        let h=try FileHandle(forWritingTo:exported);try h.seekToEnd();try h.write(contentsOf:Data([0]));try h.close()
        try hardware(140,0.9)
        await store.refreshUSBAnalysis()
        try await store.reconcileHardware() // Exercise the legacy explicit reconciliation API.
        precondition(store.library.tracks[0].beatGrid?.bpm==122 && store.library.tracks[0].cues?.first?.seconds==0.7)
        print("PASS: converted export matches original library audio; no duplicate inbound copy; hardware grid precedence and consented cue replacement; original preserved; altered payload does not trust recorded origin")
    }
}
