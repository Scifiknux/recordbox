import Foundation
import AVFoundation

@main struct ExportStorageStoreTests {
    @MainActor static func main() async throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("RB-storage-store-"+UUID().uuidString)
        let audio=root.appendingPathComponent("Audio/overrange.wav")
        try fm.createDirectory(at:audio.deletingLastPathComponent(),withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let format=AVAudioFormat(standardFormatWithSampleRate:44100,channels:1)!
        do {
            let file=try AVAudioFile(forWriting:audio,settings:format.settings),buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:44100)!
            buffer.frameLength=44100;buffer.floatChannelData![0].initialize(repeating:1.2,count:44100);try file.write(from:buffer)
        }
        let parent=root.appendingPathComponent("Experimental Exports"),old=parent.appendingPathComponent(UUID().uuidString+".stage")
        try fm.createDirectory(at:old.appendingPathComponent("Contents"),withIntermediateDirectories:true)
        try Data("Experimental OneLibrary export building; not ready for hardware.\n".utf8).write(to:old.appendingPathComponent("BUILDING.txt"))
        try Data("old temporary audio".utf8).write(to:old.appendingPathComponent("Contents/temp.wav"))
        let hash=try LibraryTransfer.hash(audio),track=Track(title:"Clipped signal",bpm:120,key:"8A",duration:1,localFile:"overrange.wav",cues:[CuePoint(seconds:0.2)],transferHash:hash)
        let store=LibraryStore(root:root);store.change { $0.tracks=[track] }
        var profile=USBSyncProfile();profile.entireLibrary=true
        await store.prepareExperimentalExport(profile)
        precondition(store.error?.contains("clipping")==true)
        let remaining=try fm.contentsOfDirectory(atPath:parent.path)
        precondition(remaining==[old.lastPathComponent],"A new failed build leaked staging data, or removed an older attempt without selection")
        let measured=try await store.failedExportStorage();precondition(measured.count==1 && measured[0].bytes>0)
        await store.clearFailedExportStorage(Set(measured.map(\.id)))
        let after=try await store.failedExportStorage();precondition(after.isEmpty && store.notice?.contains("Cleared 1")==true)
        precondition(store.library.tracks.count==1 && store.library.tracks[0].cues==track.cues && store.audioURL(track)==audio)
        let audioHash=try LibraryTransfer.hash(audio);precondition(audioHash==hash)
        print("PASS: failed build automatically cleans only its own new stage; explicit cleanup measures/removes selected old attempts; library audio/cues and source hash preserved")
    }
}
