import AVFoundation
import CoreMIDI

/// Keeps the C render state alive for the lifetime of every render and decoder closure.
final class PracticeKernel: @unchecked Sendable {
    let handle: OpaquePointer
    init?() {
        guard let handle = rb_create() else { return nil }
        self.handle = handle
    }
    deinit { rb_destroy(handle) }
}

/// Each deck owns a serial file reader. Only a bounded window of PCM is resident.
final class PracticeReader: @unchecked Sendable {
    private let queue: DispatchQueue
    private let index: Int32
    private var file: AVAudioFile?
    private var buffer: AVAudioPCMBuffer?
    private var generation: Int32 = 0
    private let kernel: PracticeKernel
    private var timer: DispatchSourceTimer?
    private var loop: Double?
    private var mix: Double?
    private var cue=0.0
    private var lastPage: Int?
    init(_ i: Int, kernel: PracticeKernel) {
        self.kernel = kernel
        index = Int32(i)
        queue = DispatchQueue(label: "Practice.decoder.\(i)", qos: .userInitiated)
    }
    func close() {
        queue.async { [self] in
            timer?.cancel(); timer = nil; file = nil; buffer = nil
            mix = nil; loop = nil
        }
    }
    func protectCue(_ seconds:Double) {
        queue.async { [self] in cue=seconds; lastPage=nil }
    }
    func protect(loop: Double?, mix: Double?) {
        queue.async { [self] in self.loop = loop; self.mix = mix; lastPage = nil }
    }
    func open(_ url: URL, generation: Int32,
              ready: @escaping @Sendable (Double, Double) -> Void,
              failure: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in
            do {
                timer?.cancel(); timer = nil
                let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
                let format = file.processingFormat
                guard file.length > 0, (8000...192000).contains(format.sampleRate),
                      (1...8).contains(format.channelCount),
                      let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(RB_PAGE)) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                self.generation = generation
                self.file = file; buffer = buf; lastPage = nil; loop = nil; mix = nil; cue=0
                // Prime across the first boundary before allowing playback.
                try decode(0)
                try decode(1)
                ready(format.sampleRate, Double(file.length)/format.sampleRate)
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now(), repeating: .milliseconds(35))
                timer.setEventHandler { [weak self] in
                    guard let self else { return }
                    do {
                        let status = rb_read(self.kernel.handle, self.index)
                        try self.fill(near: max(0,status.position))
                    } catch {
                        self.timer?.cancel()
                        failure(error.localizedDescription)
                    }
                }
                self.timer = timer; timer.resume()
            } catch { failure(error.localizedDescription) }
        }
    }
    func prefetch(_ seconds: Double) {
        queue.async { [self] in try? fill(near: max(0,seconds)) }
    }
    private func fill(near seconds: Double) throws {
        guard let file else { return }
        let scale = file.processingFormat.sampleRate / Double(RB_PAGE)
        let page = Int(seconds * scale)
        guard page != lastPage else { return }
        for delta in [0,1,-1,2,3,-2,4,5] { try decode(page + delta) }
        for time in [cue,loop,mix].compactMap({ $0 }) {
            let at = Int(max(0,time) * scale)
            try decode(at); try decode(at + 1)
        }
        lastPage = page
    }
    private func decode(_ page: Int) throws {
        guard let file, let buffer, page >= 0, page <= Int(Int32.max),
              !rb_cached(kernel.handle,index,generation,Int32(page)) else { return }
        let start = Int64(page) * Int64(RB_PAGE)
        guard start < file.length else { return }
        if file.framePosition != start { file.framePosition = start }
        try file.read(into: buffer, frameCount: AVAudioFrameCount(min(Int64(RB_PAGE),file.length-start)))
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
        rb_fill(kernel.handle,index,generation,Int32(page),channels[0],channels[file.processingFormat.channelCount > 1 ? 1 : 0],Int32(buffer.frameLength))
    }
}

final class PracticeRecorder: @unchecked Sendable {
    private let kernel: PracticeKernel
    private let queue = DispatchQueue(label: "Practice.record", qos: .utility)
    private let buffer: AVAudioPCMBuffer
    private var file: AVAudioFile?
    private var timer: DispatchSourceTimer?
    init(kernel: PracticeKernel, destination: URL, rate: Double, report: @escaping @Sendable (String) -> Void) throws {
        self.kernel = kernel
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16384) else { throw CocoaError(.fileWriteUnknown) }
        self.buffer = buffer
        file = try AVAudioFile(forWriting: destination, settings: format.settings)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(80))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            do {
                try self.drain()
                if rb_overrun(self.kernel.handle) { throw CocoaError(.fileWriteOutOfSpace) }
            } catch {
                self.timer?.cancel()
                rb_record(self.kernel.handle,false)
                report(error.localizedDescription)
            }
        }
        self.timer = timer
        rb_record(kernel.handle,true)
        timer.resume()
    }
    private func drain() throws {
        guard let channels = buffer.floatChannelData else { return }
        while let file {
            let count = rb_drain(kernel.handle,channels[0],channels[1],Int32(buffer.frameCapacity))
            guard count > 0 else { return }
            buffer.frameLength = AVAudioFrameCount(count)
            try file.write(from: buffer)
        }
    }
    func finish() throws {
        rb_record(kernel.handle,false)
        timer?.cancel()
        try queue.sync { defer { file = nil }; try drain() }
    }
}

@MainActor final class PracticeAudio {
    let kernel: PracticeKernel
    let readers: [PracticeReader]
    private var engine = AVAudioEngine()
    private(set) var sampleRate = 48000.0
    private(set) var route = 0
    var running: Bool { engine.isRunning }
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    init?() {
        guard let kernel = PracticeKernel() else { return nil }
        self.kernel = kernel
        readers = [PracticeReader(0,kernel:kernel),PracticeReader(1,kernel:kernel)]
    }
    func start(route: Int) throws {
        if running && route == self.route { return }
        engine.stop()
        engine = AVAudioEngine()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try? session.setPreferredIOBufferDuration(0.010)
        try session.setActive(true)
        let count = route == 2 ? 4 : 2
        if count == 4 && session.maximumOutputNumberOfChannels < 4 {
            throw NSError(domain: "Practice", code: 1, userInfo: [NSLocalizedDescriptionKey:"Connect a four-output USB audio interface first."])
        }
        if session.maximumOutputNumberOfChannels >= count { try session.setPreferredOutputNumberOfChannels(count) }
        let hardware = engine.outputNode.inputFormat(forBus: 0)
        guard hardware.sampleRate > 0, count != 4 || hardware.channelCount == 4,
              let format = AVAudioFormat(standardFormatWithSampleRate: hardware.sampleRate, channels: AVAudioChannelCount(count)) else {
            throw NSError(domain:"Practice",code:2,userInfo:[NSLocalizedDescriptionKey:"This output cannot provide the requested channel layout."])
        }
        let rate = hardware.sampleRate
        let node = AVAudioSourceNode(format: format) { [kernel] _,_,frames,list in
            let channels = UnsafeMutableAudioBufferListPointer(list)
            guard channels.count == count else { return kAudio_ParamError }
            func data(_ i: Int) -> UnsafeMutablePointer<Float>? { channels[i].mData?.assumingMemoryBound(to: Float.self) }
            rb_render(kernel.handle, rate, Int32(frames), data(0), data(1), count == 4 ? data(2) : nil, count == 4 ? data(3) : nil)
            return noErr
        }
        engine.attach(node)
        if count == 4 { engine.connect(node,to: engine.outputNode,format: format) }
        else { engine.connect(node,to: engine.mainMixerNode,format: format) }
        engine.prepare()
        try engine.start()
        sampleRate = rate; self.route = route
    }
    func pause() { engine.stop() }
    func shutdown() {
        engine.stop()
        readers.forEach { $0.close() }
        disconnectMIDI()
        try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
    }
    func disconnectMIDI() {
        if port != 0 { MIDIPortDispose(port); port = 0 }
        if client != 0 { MIDIClientDispose(client); client = 0 }
    }
    func connectMIDI(_ receive: @escaping @Sendable (UInt32) -> Void) -> Int {
        disconnectMIDI()
        guard MIDIClientCreateWithBlock("PrepDecks Practice" as CFString,&client,nil) == noErr,
              MIDIInputPortCreateWithProtocol(client,"Practice input" as CFString,._1_0,&port,{ list,_ in
                  rb_midi(list, receive)
              }) == noErr else { return 0 }
        return (0..<MIDIGetNumberOfSources()).filter { MIDIPortConnectSource(port,MIDIGetSource($0),nil) == noErr }.count
    }
}
