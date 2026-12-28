import Foundation
import AVFoundation

@MainActor enum PracticeSessionTests {
    static func run(fixture: URL) async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let phone = root.appendingPathComponent("Phone")
        let directory = root.appendingPathComponent("Practice")
        let audio = phone.appendingPathComponent("Audio")
        try fm.createDirectory(at:audio,withIntermediateDirectories:true)
        try fm.copyItem(at:fixture,to:audio.appendingPathComponent("tone.flac"))
        let store = LibraryStore(root:phone)
        // Completed fixture metadata keeps LibraryStore's background analyzer
        // from independently writing estimates during the isolation assertion.
        let a = Track(title:"A",bpm:120,key:"8A",duration:16,localFile:"tone.flac",beatGrid:BeatGrid(bpm:120,downbeat:0),hardwareRevision:"fixture")
        let b = Track(title:"B",bpm:125,key:"9A",duration:16,localFile:"tone.flac",beatGrid:BeatGrid(bpm:125,downbeat:0),hardwareRevision:"fixture")
        store.change { $0.tracks=[a,b] }
        var expected = store.library
        let unordered=[b,a]
        for column in [TrackSort.Column.title,.bpm,.key] {
            var sort=TrackSort(column:column)
            precondition(sort.apply(unordered).map(\.id)==[a.id,b.id])
            sort.select(column)
            precondition(sort.apply(unordered).map(\.id)==[b.id,a.id])
            sort.select(.order)
            precondition(sort.apply(unordered).map(\.id)==[b.id,a.id])
        }
        let suite=UUID().uuidString
        let defaults=UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let first=BrowserPlace.deck(0,collection:"house")
        let second=BrowserPlace.deck(1,collection:"house")
        first.save(TrackSort(column:.key,descending:true),in:defaults)
        second.save(TrackSort(column:.bpm),in:defaults)
        first.saveTop(a.id,in:defaults)
        second.saveTop(b.id,in:defaults)
        precondition(first.position(in:defaults)==a.id && second.position(in:defaults)==b.id)
        precondition(first.sort(in:defaults)==TrackSort(column:.key,descending:true))
        precondition(second.sort(in:defaults)==TrackSort(column:.bpm))
        precondition(BrowserPlace.deck(0,collection:"other").position(in:defaults)==nil)
        for key in ["7A","8A","6A","7B"] { precondition(PracticeMath.compatible("7A",key)) }
        for key in ["8B","6B","9A",""] { precondition(!PracticeMath.compatible("7A",key)) }
        precondition(PracticeMath.compatible("A minor","C major"))
        precondition(PracticeMath.compatible("12B","1B"))
        precondition(!PracticeMath.compatible("5A","7B"))
        precondition(PracticeMath.keyShift(from:"A minor",to:"B minor")==2)
        precondition(PracticeMath.ratio(128,64)==1)
        let points = PracticeMath.start(out:8,incoming:1,lead:4,rateA:1,rateB:0.96)
        precondition(points.0 == 4 && abs(points.1+2.84)<0.001)
        let session = PracticeSession(directory:directory)
        session.enter()
        defer { session.leave() }
        session.load(a,on:0,store:store)
        session.load(b,on:1,store:store)
        for _ in 0..<100 where !session.hasPair { try await Task.sleep(for:.milliseconds(50)) }
        precondition(session.pairGrids,session.message ?? "decode")
        precondition(session.keyMatchesMaster(1) && !session.keyMatchesMaster(0))
        session.decks[1].pitch=1
        precondition(!session.keyMatchesMaster(1))
        session.decks[0].pitch=1
        precondition(session.keyMatchesMaster(1))
        session.decks[0].pitch=0
        session.decks[1].pitch=0
        var display=PracticeDeck()
        let grid=BeatGrid(bpm:120,downbeat:0)
        for frame in 0..<3600 {
            let t=Double(frame)/30
            display.speed=grid.bpm(at:t)/grid.bpm(at:t+9.123)
            precondition(display.speed==1 && display.tempoHundredths==0 && display.tempoLabel=="0.00%" && display.tempoFader==0.5)
        }
        for speed in [0.99999999999,1.00000000001] {
            display.speed=speed
            precondition(display.tempoLabel=="0.00%" && display.tempoFader==0.5 && display.tempoHundredths==0)
        }
        display.speed=1.0001
        precondition(display.tempoLabel=="+0.01%" && display.tempoFader>0.5)
        display.speed=0.9999
        precondition(display.tempoLabel=="-0.01%" && display.tempoFader<0.5)
        var variable=grid
        variable.anchors=[.init(beat:0,seconds:0),.init(beat:4,seconds:2),.init(beat:8,seconds:4.4)]
        precondition(variable.bpm(at:1.999)==120 && abs(variable.bpm(at:2)-100)<0.00001)
        precondition(abs(PracticeDeck.playbackBPM(variable, at: 2) - 100) < 0.00001)
        var uneven = grid
        uneven.anchors = [.init(beat:0,seconds:0), .init(beat:4,seconds:2.004), .init(beat:8,seconds:4)]
        precondition(uneven.bpm(at:1) < 119.9 && uneven.bpm(at:3) > 120.1)
        session.decks[0].track?.beatGrid = uneven
        session.decks[1].keyLock=true
        session.decks[1].quantize=false
        session.sync(1)
        for position in [1.0, 2.004, 3.0] {
            session.decks[0].position = position
            session.setTempo(0,1)
            precondition(session.decks[0].tempo == 120 && session.decks[1].speed == 120.0/125)
            precondition(session.decks[0].beat == uneven.beat(at:position))
        }
        session.setTempo(0,1.02)
        precondition(abs((session.decks[1].tempo ?? 0) - 122.4) < 0.00001)
        session.decks[0].track = a
        session.decks[0].position = 0
        session.setTempo(0,1)
        session.load(b,on:1,store:store)
        for _ in 0..<100 where !session.hasPair { try await Task.sleep(for:.milliseconds(50)) }
        precondition(session.hasPair && session.decks[1].keyLock && !session.decks[1].quantize)
        precondition(session.synced && session.master==0 && abs((session.decks[1].tempo ?? 0)-120)<0.00001)
        // Once B is the only playing deck, replacing A must not retime B.
        session.decks[0].volume=0
        session.decks[1].volume=0
        session.play(0)
        session.play(1)
        precondition(session.master==0 && session.decks.allSatisfy { $0.playing })
        session.play(0)
        precondition(!session.decks[0].playing && session.decks[1].playing)
        precondition(session.master==1 && session.playingMasterKey=="9A")
        let speedB=session.decks[1].speed
        let fast=Track(title:"Fast",bpm:140,key:"4B",duration:16,localFile:"tone.flac",beatGrid:BeatGrid(bpm:140,downbeat:0))
        session.load(fast,on:0,store:store)
        for _ in 0..<100 where !session.hasPair { try await Task.sleep(for:.milliseconds(50)) }
        precondition(session.master==1 && session.synced && session.decks[1].speed==speedB)
        precondition(abs((session.decks[0].tempo ?? 0)-120)<0.0001)
        session.sync(1)
        precondition(session.master==1 && session.synced)
        session.setMaster(1)
        session.decks[1].playing=false
        session.decks[0].playing=true
        session.publish()
        precondition(session.masterLocked && session.master==1)
        session.setMaster(1)
        precondition(!session.masterLocked && session.master==0)
        session.decks[0].playing=false
        session.setMaster(0)
        session.load(a,on:0,store:store)
        for _ in 0..<100 where !session.hasPair { try await Task.sleep(for:.milliseconds(50)) }
        precondition(session.masterLocked && session.master==0 && abs((session.decks[1].tempo ?? 0)-120)<0.0001)
        session.setMaster(0)
        session.seek(1,0)
        session.turnJog(1,radians:.pi,elapsed:0.2)
        session.turnJog(1,radians: -.pi/2,elapsed:0.2)
        precondition(!session.decks[1].playing && abs(session.decks[1].position-0.45)<0.00001)
        session.hot(1,slot:2)
        precondition(abs((session.decks[1].cues.last?.seconds ?? 0)-0.45)<0.00001)
        let reopened = LibraryStore(root:phone)
        precondition(reopened.library.tracks[1].cues == session.decks[1].cues)
        session.toggleShift(1)
        session.hot(1,slot:2)
        precondition(LibraryStore(root:phone).library.tracks[1].cues == [])
        expected.tracks[1].cues = []
        precondition(session.shiftDeck==nil && session.decks[1].cues.isEmpty && !session.decks[1].playing)
        session.decks[1].replaceCue(0)
        let position=session.decks[1].position
        session.toggleShift(1)
        session.cue(1,down:true);session.cue(1,down:false)
        precondition(session.shiftDeck==nil && session.decks[1].cue==nil && session.decks[1].position==position)
        session.decks[1].quantize=true
        session.seek(1,0.927)
        session.cue(1,down:true)
        precondition(session.decks[1].position==0.927 && session.decks[1].heldCue)
        session.cue(1,down:false)
        precondition(session.decks[1].cue==0.927 && session.decks[1].position==0.927)
        precondition(TrackTime.precise(0.927)=="0:00.927")
        session.turnJog(1,radians: -2 * .pi,elapsed:0.1)
        precondition(session.decks[1].position==0)
        session.sync(1)
        session.decks[1].keyLock=false
        session.decks[1].quantize=true
        precondition(session.decks[0].camelot=="8A")
        session.decks[0].pitch=1
        precondition(session.decks[0].camelot=="3A")
        precondition(session.playingMasterKey==nil)
        session.decks[0].playing=true
        precondition(session.playingMasterKey=="3A")
        session.decks[0].playing=false
        session.decks[0].pitch = -1
        precondition(session.decks[0].camelot=="1A")
        session.decks[0].pitch=0
        session.seek(0,0.125)
        session.jump(0,1)
        precondition(abs(session.decks[0].position-2.125)<0.00001)
        session.jump(0,-1)
        precondition(abs(session.decks[0].position-0.125)<0.00001)
        session.seek(0,0)
        session.jump(0,1)
        precondition(session.decks[0].position == 2)
        session.loop(0)
        precondition(session.decks[0].loopOut == 4)
        session.loop(0,scale:0.5)
        precondition(session.decks[0].loopSize==2 && session.decks[0].loopOut==3)
        session.loop(0,scale:2)
        session.hot(0,slot:3)
        precondition(session.decks[0].cues[0].loopEnd == 4)
        session.exitLoop(0)
        session.seek(0,5.02);session.mark(0)
        session.seek(1,0.02);session.mark(1)
        session.notes = "Check first beat"
        session.saveTransition()
        precondition(session.transitions.first?.out == 5 && session.transitions.first?.incoming == 0)
        session.message=nil
        // Muted faders for simulator automation. The C suite checks nonzero output.
        session.decks[0].volume=0;session.decks[1].volume=0
        session.seek(0,1.5)
        session.cue(0,down:true);session.cue(0,down:false)
        precondition(session.decks[0].cue==1.5 && !session.decks[0].playing)
        session.seek(0,4)
        session.cue(0,down:true)
        precondition(session.decks[0].playing && session.decks[0].heldCue && session.decks[0].position==1.5)
        try await Task.sleep(for:.milliseconds(420))
        precondition(session.decks[0].heldCue && session.decks[0].playing)
        precondition(session.decks[0].position>=1.5 && session.decks[0].position<4)
        session.cue(0,down:false)
        precondition(!session.decks[0].playing && session.decks[0].position==1.5)
        session.cue(0,down:true)
        precondition(session.decks[0].playing)
        session.play(0);session.cue(0,down:false)
        try await Task.sleep(for:.milliseconds(150))
        precondition(session.decks[0].playing && !session.decks[0].heldCue && session.decks[0].position>1.5)
        session.cue(0,down:true)
        precondition(session.decks[0].playing && session.decks[0].heldCue && session.decks[0].position==1.5)
        session.cue(0,down:false)
        precondition(!session.decks[0].playing && session.decks[0].position==1.5)
        session.rehearse()
        precondition(session.rehearsing && session.decks[1].position<0,session.message ?? "link")
        session.record()
        try await Task.sleep(for:.milliseconds(800))
        session.record()
        precondition(session.decks[0].position>0 && session.decks[1].position<0)
        precondition(session.recordings.count==1)
        let result = try AVAudioFile(forReading:session.recordings[0])
        precondition(result.length>1000 && result.processingFormat.channelCount==2)
        session.stopAll()
        session.seek(0,1);session.seek(1,1)
        session.sync(1)
        precondition(abs(session.decks[1].speed-0.96)<0.001)
        session.setTempo(0,0.5)
        precondition(session.synced && abs((session.decks[1].tempo ?? 0)-60)<0.000001)
        session.sync(1)
        session.sync(1)
        precondition(abs((session.decks[1].tempo ?? 0)-60)<0.000001)
        session.setTempo(0,1)
        precondition(abs((session.decks[1].tempo ?? 0)-120)<0.000001)
        session.seek(1,1.1)
        session.decks[1].quantize=false
        precondition(session.decks[1].markedPosition==1.1)
        session.decks[1].quantize=true
        precondition(abs(session.decks[1].markedPosition-0.96)<0.001)
        session.startTrainer()
        precondition(!session.synced && session.trainer)
        session.play(0);session.play(1)
        try await Task.sleep(for:.milliseconds(750))
        session.finishTrainer()
        precondition(session.feedback.contains("ms mean offset"))
        session.stopAll()
        expected.tracks[0].cues = session.decks[0].cues.filter { $0.hotSlot == 3 }
        precondition(store.library == expected)
        precondition(LibraryStore(root:phone).library.tracks[0].cues == expected.tracks[0].cues)
        session.saveCues(0,store:store,mixOnly:false)
        precondition(store.library.tracks[0].cues?.contains { $0.hotSlot==3 } == true)
        session.saveCues(1,store:store,mixOnly:false)
        let saved=store.library.tracks[1]
        precondition(CuePoint.primary(in:saved.cues ?? [])?.seconds==0.927)
        session.load(saved,on:1,store:store)
        precondition(session.decks[1].cue==0.927)
        let later=CuePoint(seconds:9,name:"Mix out")
        let exportCues=CuePoint.settingPrimary([CuePoint(seconds:0),CuePoint(seconds:2,hotSlot:0),later],seconds:0.927)
        precondition(exportCues.contains(later) && CuePoint.clearingPrimary(exportCues).contains(later))
        precondition(CuePoint.primary(in:exportCues)?.seconds==0.927 && exportCues.contains { $0.hotSlot==0 })
        session.history=[a.id,b.id,a.id]
        session.saveSet(store:store)
        precondition(store.library.playlists.last?.trackIDs == session.history)
        let other = PracticeSession(directory:directory)
        other.enter()
        precondition(other.transitions == session.transitions)
        // Even a browser snapshot taken before the edit must reload current pads.
        other.load(a,on:0,store:store)
        other.load(a,on:1,store:store)
        for _ in 0..<100 where !other.hasPair { try await Task.sleep(for:.milliseconds(50)) }
        precondition(other.hasPair && other.decks[1].cues.first(where: { $0.hotSlot == 3 })?.loopEnd == 4)
        other.decks[0].replaceCue(0.5)
        other.hot(0,slot:7)
        precondition(other.decks[1].cues.contains { $0.hotSlot == 7 })
        precondition(CuePoint.primary(in:store.library.tracks[0].cues ?? [])?.seconds == 1.5)
        other.toggleShift(1)
        other.hot(1,slot:3)
        precondition(other.decks[0].cue == 0.5 && !other.decks[0].cues.contains { $0.hotSlot == 3 })
        other.saveCues(0,store:store,mixOnly:false)
        let finalCues = LibraryStore(root:phone).library.tracks[0].cues ?? []
        precondition(CuePoint.primary(in:finalCues)?.seconds == 0.5)
        precondition(finalCues.compactMap { $0.hotSlot } == [7])
        other.leave()
        print("PASS: Practice session, dual decode, link, recording, trainer, library isolation, explicit saves and transition reload")
    }
}
