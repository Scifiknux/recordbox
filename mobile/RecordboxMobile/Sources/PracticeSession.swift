import SwiftUI
import AVFoundation

struct PracticeDeck {
    var track: Track?
    var generation: Int32 = 0
    var seekID: Int32 = 0
    var position = 0.0, target = 0.0, duration = 0.0, sampleRate = 0.0
    var playing = false, loading = false
    var speed = 1.0, bend = 0.0, pitch = 0.0
    var range = 8.0
    var quantize = true, keyLock = false, reverse = false, slip = false, monitor = false
    var scratch: Double?
    var ghost: Double?
    var mainCueID:UUID?
    var cue:Double? {
        guard let mainCueID else { return nil }
        return cues.first { $0.id==mainCueID }?.seconds
    }
    mutating func replaceCue(_ seconds:Double?) {
        if let mainCueID { cues.removeAll { $0.id==mainCueID } }
        mainCueID=nil
        if let seconds {
            let point=CuePoint(seconds:bounded(seconds),name:"Main Cue")
            cues.append(point)
            cues.sort { $0.seconds<$1.seconds }
            mainCueID=point.id
        }
    }
    var heldCue = false
    var loopIn: Double?, loopOut: Double?
    var loopSize = 4.0
    var mix: Double?
    var cues = [CuePoint]()
    var bins = [WaveformBin](), overview = [WaveformBin]()
    var volume = 1.0, trim = 1.0, bass = 1.0, lowMid = 1.0, highMid = 1.0, high = 1.0
    var compressor = 0.0
    var filter = 0.0, echo = 0.0, meter = 0.0
    var played = false
    var loaded: Bool { sampleRate > 0 && !loading }
    var grid: BeatGrid? {
        if let grid = track?.preparationGrid, grid.valid { return grid }
        guard let bpm = track?.preparationBPM, (30...300).contains(bpm) else { return nil }
        return BeatGrid(bpm:bpm,downbeat:track?.audioAnalysis?.beatPhase ?? 0)
    }
    // Use one tempo for the readout and sync. Keep the original anchor
    // times for beat phase, seeking, quantization and loop boundaries.
    static func playbackBPM(_ grid: BeatGrid, at seconds: Double) -> Double {
        let local = grid.bpm(at: max(0, seconds))
        return abs(local - grid.bpm) <= grid.bpm * 0.005 ? grid.bpm : local
    }
    var bpm: Double? { grid.map { Self.playbackBPM($0, at: position) } }
    var tempo: Double? { bpm.map { $0 * speed } }
    // Share the readout’s 0.01% resolution without quantizing the audio rate.
    var tempoHundredths:Int { Int(((speed-1)*10_000).rounded()) }
    var tempoLabel:String {
        let offset=tempoHundredths
        return offset==0 ? "0.00%" : String(format:"%+.2f%%",Double(offset)/100)
    }
    var tempoFader:Double { tempoHundredths==0 ? 0.5 : (speed-1)*50/range+0.5 }
    var camelot:String {
        guard let key=PracticeMath.wheel(track?.preparationKey ?? "") else { return "—" }
        return String((key.number-1+7*Int(pitch)+120)%12+1)+(key.minor ? "A":"B")
    }
    var beat: Double? { grid?.beat(at:position) }
    var activeLoop: Bool { loopIn != nil && loopOut != nil }
    var markedPosition: Double {
        var time = position
        if quantize, let grid { time = grid.time(for:grid.beat(at:position).rounded()) }
        return bounded(time)
    }
    func bounded(_ t: Double) -> Double { min(max(0,t),max(0,duration-0.001)) }
    mutating func seek(_ time: Double, preroll: Bool = false) {
        position = preroll ? min(time,duration) : bounded(time)
        target = position
        seekID &+= 1
    }
    mutating func loop(from start: Double, to end: Double) {
        guard start >= 0, end-start >= 0.02, end <= duration else { return }
        loopIn = start; loopOut = end
        if position >= end || position < start { seek(start) }
    }
    mutating func clearLoop() { loopIn = nil; loopOut = nil }
    func channel(click: Bool, isolator: Bool) -> RBChannel {
        var c = RBChannel()
        c.generation = generation; c.seekID = seekID
        c.sampleRate = sampleRate; c.duration = duration; c.seek = target
        c.rate = scratch ?? ((reverse ? -1 : 1) * max(0.05,speed+bend))
        c.playing = loaded && (playing || scratch != nil)
        c.pitch = scratch == nil && (keyLock || pitch != 0) ? pow(2,pitch/12) : 0
        c.loopIn = loopIn ?? 0; c.loopOut = loopOut ?? 0
        c.bpm = bpm ?? 120
        c.tempoRate = speed
        c.origin = grid.map { position - $0.beat(at: position)*60/c.bpm } ?? 0
        c.click = click && grid != nil; c.monitor = monitor
        c.volume = Float(volume); c.trim = Float(trim)
        c.low = Float(max(isolator ? 0 : 0.15,bass))
        c.lowMid = Float(max(isolator ? 0 : 0.15,lowMid))
        c.highMid = Float(max(isolator ? 0 : 0.15,highMid))
        c.compressor = Float(compressor)
        c.high = Float(max(isolator ? 0 : 0.15,high))
        c.filter = Float(filter); c.echo = Float(echo)
        return c
    }
}

struct PracticeTransition: Identifiable, Codable, Equatable {
    var id = UUID()
    var a: UUID, b: UUID
    var out: Double, incoming: Double
    var bars: Int
    var notes: String
    var flagged: Bool
}

enum PracticeMath {
    static func wheel(_ raw: String) -> (number:Int, minor:Bool)? {
        let s = raw.lowercased().replacingOccurrences(of:"♯",with:"#").replacingOccurrences(of:"♭",with:"b")
            .replacingOccurrences(of:" ",with:"")
        if let n = Int(s.dropLast()), (1...12).contains(n), s.last == "a" || s.last == "b" { return (n,s.last=="a") }
        let keys = ["c":0,"c#":1,"db":1,"d":2,"d#":3,"eb":3,"e":4,"f":5,"f#":6,"gb":6,"g":7,"g#":8,"ab":8,"a":9,"a#":10,"bb":10,"b":11]
        let minor = s.hasSuffix("m") || s.hasSuffix("minor") || s.hasSuffix("min")
        let root = ["minor","major","min","maj","m"].reduce(s) { $0.replacingOccurrences(of:$1,with:"") }
        guard let pitch = keys[root] else { return nil }
        return ((7 + 7 * (pitch + (minor ? 3 : 0))) % 12 + 1, minor)
    }
    static func compatible(_ first: String, _ second: String) -> Bool {
        guard let a = wheel(first), let b = wheel(second) else { return false }
        let delta = abs(a.number-b.number)
        return delta == 0 || (a.minor == b.minor && (delta == 1 || delta == 11))
    }
    // Adjacent Camelot numbers move seven semitones. When the modes differ,
    // match the relative key so the two tracks share their pitch collection.
    static func keyShift(from: String, to: String) -> Int? {
        guard let a = wheel(from), let b = wheel(to) else { return nil }
        let shift = ((b.number-a.number)*7 + 120) % 12
        return shift > 6 ? shift-12 : shift
    }
    static func phase(_ a: Double, _ b: Double) -> Double {
        let delta = a-b
        return delta - delta.rounded()
    }
    static func ratio(_ master: Double, _ follower: Double) -> Double {
        let r = master/follower
        return [r,r*2,r/2].min { abs(log2($0)) < abs(log2($1)) } ?? r
    }
    static func start(out: Double, incoming: Double, lead: Double, rateA: Double, rateB: Double) -> (Double,Double) {
        let time = min(lead,out/rateA)
        return (max(0,out-time*rateA), incoming-time*rateB)
    }
}

@MainActor final class PracticeSession: ObservableObject {
    private weak var cueStore: LibraryStore?
    @Published var decks = [PracticeDeck(),PracticeDeck()]
    @Published var cross = 0.5
    @Published var curve = 0.0
    @Published var monitor = 0.65
    @Published private(set) var master = 0
    @Published private(set) var masterLocked = false
    @Published var shiftDeck:Int?
    @Published var route = 0
    @Published var synced = false
    @Published var isolator = true
    @Published var click = false
    @Published var haptics = false
    @Published var trainer = false
    @Published var hideWaves = true
    @Published var feedback = ""
    @Published var message: String?
    @Published var meter = 0.0
    @Published var elapsed = 0.0
    @Published var gaps = 0
    @Published var limitedBuffers = 0
    @Published var midiCount = 0
    @Published var recording = false
    @Published var autoFade = false
    @Published var repeating = false
    @Published var rehearsing = false
    @Published var bars = 8
    @Published var attempts = 0
    @Published var notes = ""
    @Published var flagged = false
    @Published var transitions: [PracticeTransition] = []
    @Published var history = [UUID]()
    @Published var queue = [UUID]()
    @Published var recordings = [URL]()
    @Published var zoom = 8.0
    private let audio = PracticeAudio()
    private var recorder: PracticeRecorder?
    private var timer: Timer?
    private var cueCandidates:[(point:Double,down:TimeInterval)?]=[nil,nil]
    private var waveTasks: [Task<Void,Never>?] = [nil,nil]
    private var lastTick = 0.0
    private var lastHaptic: Int?
    private var lastBeat: Double?
    private var errors = [Double]()
    private var active = false
    private var transitionID: UUID?
    private var rehearsalStart = 0.0
    private var rehearsalEnd = 0.0
    private let directory: URL
    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("RecordboxPractice")
    }
    private var file: URL { directory.appendingPathComponent("transitions.json") }
    private func selectAutomaticMaster() {
        guard !masterLocked, !trainer, !rehearsing else { return }
        let other=1-master
        if (!decks[master].playing || decks[master].heldCue) &&
            decks[other].playing && !decks[other].heldCue {
            master=other
            lastHaptic=nil
        }
    }
    func keyMatchesMaster(_ i:Int) -> Bool {
        guard i != master, hasPair, !trainer else { return false }
        return PracticeMath.compatible(decks[master].camelot,decks[i].camelot)
    }
    var playingMasterKey:String? {
        let deck=decks[master]
        guard deck.playing, !deck.heldCue, !trainer else { return nil }
        return deck.camelot
    }
    var hasPair: Bool { decks.allSatisfy(\.loaded) }
    var pairGrids: Bool { hasPair && decks.allSatisfy { $0.grid != nil } }
    var phase: Double? {
        guard let a = decks[0].beat, let b = decks[1].beat else { return nil }
        return PracticeMath.phase(a,b)
    }
    func enter() {
        guard !active else { return }
        active = true
        do {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            if FileManager.default.fileExists(atPath:file.path) {
                transitions = try JSONDecoder().decode([PracticeTransition].self,from:Data(contentsOf:file))
            }
            refreshRecordings()
        } catch { message = error.localizedDescription }
        lastTick = ProcessInfo.processInfo.systemUptime
        timer = Timer(timeInterval:1/30,repeats:true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer!,forMode:.common)
        if audio == nil { message = "Insufficient memory to start Practice." }
    }
    func leave() {
        active = false
        timer?.invalidate(); timer = nil
        waveTasks.forEach { $0?.cancel() }
        stopAll()
        audio?.shutdown()
    }
    func stopAll() {
        for i in 0...1 {
            cueCandidates[i]=nil
            decks[i].playing = false; decks[i].scratch = nil; decks[i].heldCue = false
            decks[i].bend = 0
        }
        rehearsing = false
        publish()
        audio?.pause()
        if recording { record() }
    }
    func changeRoute(_ value: Int) {
        stopAll()
        route = value
        if !start() { route = 0 }
        publish()
    }
    @discardableResult private func start() -> Bool {
        guard let audio else { return false }
        do { try audio.start(route: route); return true }
        catch { message = error.localizedDescription; return false }
    }
    func publish() {
        selectAutomaticMaster()
        guard let audio else { return }
        var a=decks[0].channel(click:click && master==0,isolator:isolator)
        var b=decks[1].channel(click:click && master==1,isolator:isolator)
        // A short phase correction must not change the tempo fader or the BPM readout.
        if synced, pairGrids, !rehearsing, decks.allSatisfy({ $0.playing && $0.scratch == nil && !$0.reverse && $0.position >= 0 }),
           let lead=decks[master].beat, let follow=decks[1-master].beat {
            let correction=min(0.03,max(-0.03,PracticeMath.phase(lead,follow)*0.2))
            if master==0 { b.rate+=correction } else { a.rate+=correction }
        }
        rb_controls(audio.kernel.handle,a,b,
                    Float(cross),Float(curve),Int32(route),Float(monitor))
    }
    func load(_ track: Track, on i: Int, store: LibraryStore) {
        guard let url = store.audioURL(track), let audio else { message = "Import the audio for this track first."; return }
        rehearsing = false; trainer = false; feedback = ""
        transitionID = nil; notes = ""; flagged = false; attempts = 0
        cueCandidates[i]=nil
        shiftDeck=nil
        // Preserve the live tempo before replacing a track, even if the deck
        // being replaced was previously the sync source.
        let previousTempo=decks[master].tempo
        if i==master && !masterLocked && decks[1-i].loaded && (synced || decks[1-i].playing) {
            master=1-i
            lastHaptic=nil
        }
        cueStore = store
        // Browser and transition selections may predate a pad edit.
        var track = track
        if let current = store.library.tracks.first(where: { $0.id == track.id }) {
            track.cues = current.cues
        }
        var deck = PracticeDeck()
        deck.generation = decks[i].generation &+ 1
        deck.seekID = decks[i].seekID &+ 1
        deck.track = track; deck.loading = true
        deck.cues = track.cues ?? []
        deck.mainCueID=CuePoint.primary(in:deck.cues)?.id
        deck.volume = decks[i].volume
        deck.keyLock = decks[i].keyLock
        deck.quantize = decks[i].quantize
        if synced && masterLocked && i==master, let previousTempo, let bpm=deck.bpm {
            deck.speed=previousTempo/bpm
        }
        decks[i] = deck
        if !masterLocked && decks[1-i].track == nil { master=i }
        publish()
        let generation = deck.generation
        audio.readers[i].open(url,generation:generation) { [weak self] rate,duration in
            Task { @MainActor in
                guard let self, self.active, self.decks[i].generation == generation else { return }
                self.decks[i].sampleRate = rate
                self.decks[i].duration = duration
                self.decks[i].loading = false
                self.audio?.readers[i].protectCue(self.decks[i].cue ?? 0)
                // Start the silent render graph before the first transport press.
                if self.audio?.running == false, UIApplication.shared.applicationState == .active {
                    self.start()
                }
                self.followTempo()
                self.publish()
            }
        } failure: { [weak self] text in
            Task { @MainActor in
                guard let self, self.active, self.decks[i].generation == generation else { return }
                self.decks[i].loading = false; self.decks[i].playing = false
                self.decks[i].sampleRate = 0
                self.message = text; self.publish()
            }
        }
        waveTasks[i]?.cancel()
        waveTasks[i] = Task { [weak self] in
            do {
                let levels = try await WaveformCache.shared.levels(for:url,hardwareFile:track.useLocalWaveform == true ? nil : track.hardwareWaveformFile)
                guard !Task.isCancelled, let self, self.decks[i].generation == generation else { return }
                self.decks[i].bins = levels.first ?? []
                self.decks[i].overview = levels.last ?? []
            } catch { if !Task.isCancelled { self?.message = "Waveform unavailable. " + error.localizedDescription } }
        }
    }
    func seek(_ i: Int,_ time: Double, releaseLoop: Bool = false) {
        guard decks[i].loaded, time.isFinite else { return }
        if releaseLoop { decks[i].clearLoop(); decks[i].ghost = nil }
        decks[i].seek(time)
        audio?.readers[i].prefetch(time)
        publish()
    }
    func turnJog(_ i:Int,radians:Double,elapsed:Double) {
        guard decks[i].loaded else { return }
        // Same 1.8 seconds per revolution as the 200 degrees/sec platter display.
        let seconds=radians*1.8/(2*Double.pi)
        if decks[i].playing {
            decks[i].bend=min(0.1,max(-0.1,seconds/max(0.008,elapsed)*0.05))
            publish()
        } else {
            decks[i].bend=0
            seek(i,decks[i].position+seconds,releaseLoop:true)
        }
    }
    func play(_ i: Int) {
        guard decks[i].loaded else { return }
        if decks[i].heldCue {
            cueCandidates[i]=nil
            decks[i].heldCue=false
            decks[i].played=false
            return
        }
        if !decks[i].playing {
            guard start() else { return }
            if decks[i].reverse && decks[i].position <= 0 { seek(i,decks[i].duration-0.001) }
            else if decks[i].position >= decks[i].duration-0.002 { seek(i,0) }
            if synced && master != i { align(i) }
            decks[i].played = false
        }
        decks[i].playing.toggle()
        decks[i].bend=0
        rehearsing = false
        publish()
    }
    func toggleShift(_ i:Int) {
        shiftDeck = shiftDeck==i ? nil : i
    }
    private func clearShiftedCue(_ i:Int,slot:Int?) -> Bool {
        guard shiftDeck==i else { return false }
        shiftDeck=nil
        if let slot {
            saveHotPad(i, slot: slot, point: nil)
        } else {
            cueCandidates[i]=nil
            decks[i].replaceCue(nil)
            audio?.readers[i].protectCue(0)
        }
        return true
    }
    func cue(_ i:Int,down:Bool,cancelled:Bool=false) {
        let deck=decks[i]
        guard deck.loaded else { return }
        if down {
            if clearShiftedCue(i,slot:nil) { return }
            guard !deck.heldCue else { return }
            if deck.cue==nil {
                decks[i].replaceCue(deck.position)
                audio?.readers[i].protectCue(deck.position)
            }
            guard let point=decks[i].cue, start() else { return }
            // Classify a cue-setting tap on release, never on the audio start path.
            if !deck.playing && abs(deck.position-point)>=0.001 {
                cueCandidates[i]=(deck.position,ProcessInfo.processInfo.systemUptime)
            }
            rehearsing=false
            decks[i].bend=0
            decks[i].heldCue=true
            decks[i].playing=true
            decks[i].played=false
            seek(i,point,releaseLoop:true)
        } else if deck.heldCue {
            defer { cueCandidates[i]=nil }
            decks[i].heldCue=false
            decks[i].playing=false
            if !cancelled, let candidate=cueCandidates[i],
               ProcessInfo.processInfo.systemUptime-candidate.down<0.18 {
                decks[i].replaceCue(candidate.point)
                audio?.readers[i].protectCue(candidate.point)
            }
            if let point=decks[i].cue { seek(i,point,releaseLoop:true) }
        }
    }
    // Persist one pad without committing a provisional main cue or mix point.
    private func saveHotPad(_ i: Int, slot: Int, point: CuePoint?) {
        guard let store = cueStore, let id = decks[i].track?.id,
              let index = store.library.tracks.firstIndex(where: { $0.id == id }) else {
            message = "Cannot save hot cue. Reload the track from the library."
            return
        }
        let current = store.library.tracks[index].cues ?? []
        let previous = current.filter { $0.hotSlot == slot }
        guard previous == decks[i].cues.filter({ $0.hotSlot == slot }) else {
            message = "This hot cue changed in the library. Reload the track before editing it."
            return
        }
        guard point != nil || !previous.isEmpty else { return }
        func updated(_ cues: [CuePoint]) -> [CuePoint] {
            var result = cues.filter { $0.hotSlot != slot }
            if let point { result.append(point) }
            return result
        }
        let saved = updated(current)
        store.change { $0.tracks[index].cues = saved }
        guard store.library.tracks[index].cues == saved else {
            message = store.error ?? "Could not save hot cue."
            return
        }
        // Keep both decks' manual-save baselines in step with this slot only.
        for j in decks.indices where decks[j].track?.id == id {
            let baseline = decks[j].track?.cues ?? []
            decks[j].track?.cues = updated(baseline)
            decks[j].cues = updated(decks[j].cues)
        }
    }

    func hot(_ i: Int, slot: Int) {
        guard decks[i].loaded, !clearShiftedCue(i,slot:slot) else { return }
        if let cue = decks[i].cues.first(where: { $0.hotSlot == slot }) {
            guard start() else { return }
            seek(i,cue.seconds,releaseLoop:true)
            if let end = cue.loopEnd {
                decks[i].loop(from:cue.seconds,to:end)
                audio?.readers[i].protect(loop:cue.seconds,mix:decks[i].mix)
            }
            decks[i].playing = true
        } else {
            let d = decks[i]
            saveHotPad(i, slot: slot, point: CuePoint(seconds:d.loopIn ?? d.markedPosition,hotSlot:slot,loopEnd:d.loopOut))
        }
        publish()
    }
    func memory(_ i: Int, forward: Bool) {
        let t = decks[i].position
        let points = decks[i].cues.filter { $0.hotSlot == nil }.sorted { $0.seconds < $1.seconds }
        let point = forward ? points.first { $0.seconds > t+0.05 } : points.last { $0.seconds < t-0.05 }
        if let point { seek(i,point.seconds,releaseLoop:true) }
    }
    func jump(_ i: Int, _ direction: Double) {
        let d = decks[i]
        guard let grid = d.grid else { return }
        let beat = grid.beat(at:d.position)
        seek(i,grid.time(for:beat+direction*4),releaseLoop:true)
    }
    func loop(_ i: Int, scale: Double = 1) {
        let d = decks[i]
        guard let grid = d.grid else { return }
        if scale == 1 && d.activeLoop { exitLoop(i); return }
        let size = min(64,max(0.125,d.loopSize*scale))
        let start = d.loopIn ?? d.markedPosition
        let end = grid.time(for:grid.beat(at:start)+size)
        guard end <= d.duration else { message = "Loop exceeds the end of this track."; return }
        if !d.activeLoop { beginSlip(i) }
        decks[i].loopSize = size
        decks[i].loop(from:start,to:end)
        audio?.readers[i].protect(loop:start,mix:d.mix)
        publish()
    }
    func manualLoop(_ i: Int) {
        let d = decks[i]
        if d.activeLoop { exitLoop(i) }
        else if let start = d.loopIn {
            guard d.markedPosition > start + 0.02 else { message = "Move past the loop start before setting OUT."; return }
            beginSlip(i)
            decks[i].loop(from:start,to:d.markedPosition)
            if let grid = d.grid { decks[i].loopSize = grid.beat(at:d.markedPosition)-grid.beat(at:start) }
            audio?.readers[i].protect(loop:start,mix:d.mix)
        } else { decks[i].loopIn = d.markedPosition }
        publish()
    }
    func exitLoop(_ i: Int) {
        decks[i].clearLoop()
        endSlip(i)
        publish()
    }
    func beginSlip(_ i: Int) {
        let d = decks[i]
        if d.slip && d.playing && d.ghost == nil { decks[i].ghost = d.position }
    }
    func endSlip(_ i: Int) {
        if let ghost = decks[i].ghost { decks[i].ghost = nil; seek(i,ghost) }
    }
    func reverse(_ i: Int) {
        if decks[i].reverse { endSlip(i) } else { beginSlip(i) }
        decks[i].reverse.toggle()
        synced = false; publish()
    }
    func scratch(_ i: Int, velocity: Double?) {
        if let velocity {
            if decks[i].scratch == nil { guard start() else { return }; beginSlip(i) }
            decks[i].scratch = min(5,max(-5,velocity))
        } else {
            decks[i].scratch = nil; endSlip(i)
        }
        publish()
    }
    func setMaster(_ i:Int) {
        guard decks[i].loaded, !trainer, !rehearsing else { return }
        if master==i && masterLocked {
            masterLocked=false
            selectAutomaticMaster()
        } else {
            master=i
            masterLocked=true
        }
        lastHaptic=nil
        followTempo()
        publish()
    }
    func setTempo(_ i:Int,_ speed:Double) {
        if i != master { synced=false }
        decks[i].speed=speed
        followTempo()
        publish()
    }
    private func followTempo() {
        selectAutomaticMaster()
        guard synced, pairGrids, let target=decks[master].tempo, let bpm=decks[1-master].bpm else { return }
        decks[1-master].speed=target/bpm
    }
    func sync(_ i: Int) {
        selectAutomaticMaster()
        guard pairGrids, !trainer, i != master else { return }
        synced.toggle()
        if synced { align(i) }
        publish()
    }
    private func align(_ i: Int) {
        let other = decks[1-i], d = decks[i]
        guard let target = other.tempo, let bpm = d.bpm, let grid = d.grid, let beat = d.beat, let reference = other.beat else { return }
        decks[i].speed = target/bpm
        let aligned = (beat-reference).rounded()+reference
        seek(i,grid.time(for:aligned))
    }
    private func tick() {
        guard let audio, active else { return }
        let now = ProcessInfo.processInfo.systemUptime, dt = min(0.2,now-lastTick)
        lastTick = now
        guard audio.running else { return }
        meter = Double(rb_peak(audio.kernel.handle)); gaps = Int(rb_gaps(audio.kernel.handle))
        limitedBuffers = Int(rb_limited(audio.kernel.handle))
        var audible = false
        for i in 0...1 {
            let status = rb_read(audio.kernel.handle,Int32(i))
            guard status.seekID == decks[i].seekID else { continue }
            decks[i].meter = Double(status.peak)
            if status.ended && decks[i].playing {
                decks[i].playing = false
                let end = decks[i].reverse ? 0 : decks[i].duration
                decks[i].seek(end)
            }
            guard decks[i].playing || decks[i].scratch != nil else { continue }
            decks[i].position = status.position
            let d = decks[i]
            if let ghost = d.ghost { decks[i].ghost = ghost + dt*d.speed }
            if d.position >= 0 && d.volume > 0.01 && (i == 0 ? cross < 0.99 : cross > 0.01) {
                audible = true
                if !d.heldCue, !d.played, let id = d.track?.id {
                    if history.last != id { history.append(id) }
                    decks[i].played = true
                }
            }
        }
        if audible { elapsed += dt }
        if haptics, decks[master].playing, let beat = decks[master].beat {
            let index = Int(floor(beat))
            if let lastHaptic, index != lastHaptic { TransportHaptics.playbackBeat() }
            lastHaptic = index
        }
        followTempo()
        if trainer, decks.allSatisfy(\.playing), let beat = decks[master].beat, let phase,
           lastBeat == nil || abs(beat-lastBeat!) >= 1 {
            lastBeat = beat
            errors.append(abs(phase)*60000/(decks[master].tempo ?? 120))
            if errors.count > 256 { errors.removeFirst() }
        }
        if rehearsing && autoFade {
            let out = decks[0].mix ?? rehearsalEnd
            let now = decks[0].position
            let part = now < out ? (now-rehearsalStart)/max(0.01,out-rehearsalStart) :
                1+(now-out)/max(0.01,rehearsalEnd-out)
            cross = max(0,min(1,part/2))
        }
        if rehearsing && (decks[0].position >= rehearsalEnd || !decks[0].playing) {
            if repeating { rehearse() }
            else { rehearsing = false; decks[0].playing = false; decks[1].playing = false }
        }
        publish()
    }
}

extension PracticeSession {
    func mark(_ i: Int) {
        let d = decks[i]
        decks[i].mix = d.markedPosition
        audio?.readers[i].protect(loop:d.loopIn,mix:d.markedPosition)
    }
    func rehearse() {
        let a = decks[0], b = decks[1]
        guard hasPair, let out = a.mix, let incoming = b.mix, let grid = a.grid,
              let other = b.grid else { message = "Load two gridded tracks and mark both points."; return }
        let lead = out-grid.time(for:grid.beat(at:out)-Double(bars*4))
        let tail = grid.time(for:grid.beat(at:out)+Double(bars*4))
        guard out > 0.1, tail-out > 0.1 else { message = "Set OUT later in deck A."; return }
        guard start() else { return }
        trainer = false; synced = false; masterLocked=false; master = 0
        let speed = PracticeMath.ratio(PracticeDeck.playbackBPM(grid, at: out) * a.speed,
                                       PracticeDeck.playbackBPM(other, at: incoming))
        let points = PracticeMath.start(out:out,incoming:incoming,lead:lead/a.speed,rateA:a.speed,rateB:speed)
        for i in 0...1 {
            let time = i==0 ? points.0 : points.1
            decks[i].clearLoop(); decks[i].reverse = false; decks[i].ghost = nil
            decks[i].bend = 0; decks[i].scratch = nil; decks[i].playing = true
            decks[i].seek(time,preroll:true)
            audio?.readers[i].prefetch(time)
        }
        decks[1].speed = speed
        rehearsalStart = points.0
        rehearsalEnd = min(tail,a.duration-0.001)
        cross = 0; attempts += 1; rehearsing = true
        publish()
    }
    func matchKey(_ i: Int) {
        guard let from = decks[i].track?.preparationKey, let to = decks[1-i].track?.preparationKey,
              let shift = PracticeMath.keyShift(from:from,to:to) else {
            message = "Both tracks need a recognized key."; return
        }
        decks[i].keyLock = true
        decks[i].pitch = Double(shift)
        publish()
    }
    func startTrainer() {
        guard pairGrids else { message = "Load two tracks with a tempo first."; return }
        synced = false; rehearsing = false; trainer = true; feedback = ""
        errors = []; lastBeat = nil; masterLocked=false; master = 0
        let target = PracticeMath.ratio(decks[0].tempo!, decks[1].bpm!)
        decks[1].speed = min(1.15,max(0.85,target+Double.random(in:0.02...0.06)*(Bool.random() ? -1 : 1)))
        decks[1].range = 16
        publish()
    }
    func finishTrainer() {
        trainer = false
        guard !errors.isEmpty, let a = decks[0].tempo, let b = decks[1].tempo else {
            feedback = "Play both decks together to measure timing."; return
        }
        let drift = errors.reduce(0,+)/Double(errors.count)
        feedback = String(format:"%d beats · %.0f ms mean offset · %.2f BPM apart",errors.count,drift,abs(a-b))
    }
    func saveTransition() {
        guard let a = decks[0].track?.id, let b = decks[1].track?.id,
              let out = decks[0].mix, let incoming = decks[1].mix else { message = "Mark OUT and IN first."; return }
        let item = PracticeTransition(id:transitionID ?? UUID(),a:a,b:b,out:out,incoming:incoming,bars:bars,notes:notes,flagged:flagged)
        var next = transitions.filter { $0.id != item.id }
        next.insert(item,at:0)
        if persist(next) { transitionID = item.id; message = "Transition saved on this device." }
    }
    @discardableResult func persist(_ next: [PracticeTransition]) -> Bool {
        do {
            try JSONEncoder().encode(next).write(to:file,options:.atomic)
            transitions = next; return true
        } catch { message = error.localizedDescription; return false }
    }
    func recall(_ item: PracticeTransition, store: LibraryStore) {
        guard let a = store.library.tracks.first(where:{ $0.id == item.a }),
              let b = store.library.tracks.first(where:{ $0.id == item.b }),
              store.audioURL(a) != nil, store.audioURL(b) != nil else { message = "One or both tracks are unavailable."; return }
        load(a,on:0,store:store); load(b,on:1,store:store)
        decks[0].mix = item.out; decks[1].mix = item.incoming
        transitionID = item.id; notes = item.notes; bars = item.bars; flagged = item.flagged
    }
    func saveCues(_ i: Int, store: LibraryStore, mixOnly: Bool) {
        let d = decks[i]
        guard let original = d.track, let current = store.library.tracks.first(where:{ $0.id == original.id }) else { return }
        var cues = current.cues ?? []
        if mixOnly {
            guard let mark = d.mix else { return }
            if !cues.contains(where:{ $0.hotSlot == nil && abs($0.seconds-mark)<0.001 }) {
                cues.append(CuePoint(seconds:mark,name:i==0 ? "Mix out" : "Mix in"))
            }
        } else {
            guard original.cues == current.cues else { message = "Library cues changed. Reload the deck before saving."; return }
            cues = d.cues
        }
        guard cues.filter({ $0.hotSlot == nil }).count <= 10 else { message = "A track can hold ten memory cues."; return }
        store.change { library in
            if let index = library.tracks.firstIndex(where:{ $0.id == original.id }) { library.tracks[index].cues = cues }
        }
        guard store.library.tracks.first(where:{ $0.id == original.id })?.cues == cues else { message = store.error; return }
        decks[i].track?.cues = cues
        if mixOnly { decks[i].cues += cues.filter { mark in !(current.cues ?? []).contains { $0.id==mark.id } } }
        message = "Saved cues to " + current.title
    }
    func enqueue(_ list: Playlist, store: LibraryStore) {
        let ids = Set(store.library.tracks.map(\.id))
        queue = list.trackIDs.filter { ids.contains($0) }
    }
    func next(_ i: Int, store: LibraryStore) {
        guard let id = queue.first, let track = store.library.tracks.first(where:{ $0.id == id }),
              store.audioURL(track) != nil else { message = "Next track unavailable."; return }
        load(track,on:i,store:store); queue.removeFirst()
    }
    func saveSet(store: LibraryStore) {
        let ids = Set(store.library.tracks.map(\.id))
        let played = history.filter { ids.contains($0) }
        guard !played.isEmpty else { return }
        let playlist = Playlist(name:"Rehearsal " + Date().formatted(date:.abbreviated,time:.shortened),trackIDs:played)
        store.change { $0.playlists.append(playlist) }
        message = store.library.playlists.contains(playlist) ? "Saved " + playlist.name : store.error
    }
    func record() {
        if let recorder {
            do { try recorder.finish() } catch { message = error.localizedDescription }
            self.recorder = nil; recording = false; refreshRecordings()
        } else if let audio, start() {
            do {
                let url = directory.appendingPathComponent("Practice-" + String(Int(Date().timeIntervalSince1970)) + "-" + UUID().uuidString.prefix(5) + ".caf")
                recorder = try PracticeRecorder(kernel:audio.kernel,destination:url,rate:audio.sampleRate) { [weak self] error in
                    Task { @MainActor in
                        if self?.recording == true { self?.record() }
                        self?.message = "Recording stopped. " + error
                    }
                }
                recording = true
            } catch { message = error.localizedDescription }
        }
    }
    func refreshRecordings() {
        recordings = ((try? FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)) ?? [])
            .filter { $0.pathExtension == "caf" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    func midi(_ enabled: Bool) {
        guard let audio else { return }
        if !enabled { audio.disconnectMIDI(); midiCount = 0; return }
        midiCount = audio.connectMIDI { [weak self] word in
            Task { @MainActor in self?.receive(word) }
        }
        if midiCount == 0 { message = "No MIDI source connected. Connect a controller and scan again." }
    }
    func receive(_ word: UInt32) {
        guard active, midiCount > 0 else { return }
        let status = (word >> 16) & 255, i = Int(status & 15)
        guard i <= 1 else { return }
        let number = Int((word >> 8) & 127), value = Double(word & 127)/127
        switch status >> 4 {
        case 8,9:
            let down = status >> 4 == 9 && value > 0
            if number == 37 { cue(i,down:down); return }
            guard down else { return }
            switch number {
            case 36: play(i)
            case 38: loop(i)
            case 39: sync(i)
            case 40...47: hot(i,slot:number-40)
            default: break
            }
        case 11:
            switch number {
            case 7: decks[i].volume = value
            case 10: cross = value
            case 16: decks[i].bass = value*2
            case 17: decks[i].lowMid = value*2; decks[i].highMid = value*2
            case 21: decks[i].lowMid = value*2
            case 22: decks[i].highMid = value*2
            case 23: decks[i].compressor = value
            case 18: decks[i].high = value*2
            case 19: decks[i].filter = value*2-1
            case 20: setTempo(i,1+(value*2-1)*decks[i].range/100)
            default: break
            }
            publish()
        default: break
        }
    }
}
