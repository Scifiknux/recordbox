import Foundation
import AVFoundation
import SQLite3

@main struct UnanalysedExportTests {
    static func main() async throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("unanalysed-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let audio=root.appendingPathComponent("Untitled.wav")
        let format=AVAudioFormat(standardFormatWithSampleRate:44100,channels:1)!
        do {
            let file=try AVAudioFile(forWriting:audio,settings:[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:44100,AVNumberOfChannelsKey:1,AVLinearPCMBitDepthKey:16,AVLinearPCMIsFloatKey:false],commonFormat:.pcmFormatFloat32,interleaved:false)
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:44100*2)!
            buffer.frameLength=44100*2;memset(buffer.floatChannelData![0],0,Int(buffer.frameLength)*4)
            try file.write(from:buffer)
        }
        // A sufficiently long silent track should also produce no confident tempo,
        // independently of the short-track analysis error used by the staged export.
        let silence=root.appendingPathComponent("Silence.wav")
        do {
            let file=try AVAudioFile(forWriting:silence,settings:format.settings)
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:44100*12)!
            buffer.frameLength=44100*12;memset(buffer.floatChannelData![0],0,Int(buffer.frameLength)*4)
            try file.write(from:buffer)
        }
        let estimate=try AudioAnalysis.analyze(silence,preliminary:true)
        precondition(estimate.bpm==nil,"Silence must not acquire an invented tempo")
        let cue=CuePoint(seconds:0.5,hotSlot:0,name:"A")
        let unknown=Track(title:"Untitled",cues:[cue])
        let known=Track(title:"Known",bpm:120,beatGrid:BeatGrid(bpm:120,downbeat:0.25))
        let playlist=Playlist(name:"Mixed",trackIDs:[unknown.id,known.id])
        let stage=root.appendingPathComponent("stage")
        let hash=try LibraryTransfer.hash(audio)
        let manifest=try await ExperimentalUSBWriter.stage([.init(track:unknown,audio:audio),.init(track:known,audio:audio)],library:Library(tracks:[unknown,known],playlists:[playlist]),at:stage)
        try ExperimentalUSBWriter.validate(manifest,under:stage)
        let encrypted=try Data(contentsOf:stage.appendingPathComponent("PIONEER/rekordbox/exportLibrary.db"))
        let library=try OneLibrary.read(encrypted)
        precondition(library.tracks.count==2 && library.playlists[0].trackIDs.count==2)
        for track in library.tracks {
            let url=stage.appendingPathComponent(track.analysisRelativePath!)
            let dat=try Data(contentsOf:url),ext=try Data(contentsOf:url.deletingPathExtension().appendingPathExtension("EXT"))
            let grid=try DeviceAnalysis.grid(dat,extended:ext)
            if track.title=="Untitled" {
                precondition(track.bpm==nil && grid==nil && track.artist.isEmpty && track.key.isEmpty)
                let tags=try DeviceAnalysis.sections(dat)+DeviceAnalysis.sections(ext)
                precondition(!tags.contains { ["PQTZ","PQT2","PSSI"].contains($0.0) })
                let cues=try DeviceAnalysis.read(ext)
                precondition(HardwareMerge.sameCues(cues.hot ?? [],[cue]))
            } else { precondition(track.bpm==120 && grid != nil) }
            let extra=try Data(contentsOf:url.deletingPathExtension().appendingPathExtension("2EX"))
            let waveform=try AudioWaveform.hardware(extra);precondition(waveform?.isEmpty == false)
        }
        // Inspect catalog values independently of the app's OneLibrary reader.
        let plain=root.appendingPathComponent("catalog.sqlite")
        try OneLibrary.decode(encrypted).write(to:plain)
        var db:OpaquePointer?,statement:OpaquePointer?
        precondition(sqlite3_open_v2(plain.path,&db,SQLITE_OPEN_READONLY,nil)==SQLITE_OK)
        defer { sqlite3_finalize(statement);sqlite3_close(db) }
        precondition(sqlite3_prepare_v2(db,"SELECT bpmx100,analysedBits FROM content WHERE title='Untitled'",-1,&statement,nil)==SQLITE_OK)
        precondition(sqlite3_step(statement)==SQLITE_ROW && sqlite3_column_int(statement,0)==0 && sqlite3_column_int(statement,1)==0)
        let after=try LibraryTransfer.hash(audio);precondition(hash==after)
        print("PASS: mixed playlist exports without metadata/BPM/grid; unknown stays unknown, cues/waveforms retained, known grid preserved, source unchanged")
    }
}
