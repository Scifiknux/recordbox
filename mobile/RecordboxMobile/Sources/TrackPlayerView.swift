import SwiftUI
import QuartzCore
import UIKit
import Combine

struct TrackPlayerView: View {
    @EnvironmentObject private var store: LibraryStore
    let track: Track
    let bpm: Double?
    var gridEditor: AnyView? = nil
    @State private var editingGrid = false
    var body: some View {
        ScrollView {
            VStack(spacing:14) {
                TrackWaveformPanel(track:track,bpm:bpm)
                if gridEditor != nil {
                    HStack {
                        Spacer()
                        Button(editingGrid ? "Done editing grid" : "Edit beatgrid",systemImage:"slider.horizontal.3") { editingGrid.toggle() }
                            .font(.caption)
                    }
                }
                if editingGrid,let gridEditor { gridEditor }
            }.padding(18)
        }.background { TrackArtworkBackdrop(url:store.audioURL(track)) }
    }
}

struct TrackWaveformPanel: View {
    @EnvironmentObject private var player: PreviewPlayer
    let track: Track
    let bpm: Double?
    var onCollapse:(()->Void)? = nil
    private var active: Bool { player.track?.id==track.id }
    var body: some View {
        VStack(spacing:8) {
            TrackWaveforms(track:track,bpm:bpm,height:240,onCollapse:onCollapse)
            TimelineView(.periodic(from:.now,by:0.1)) { _ in
                Text(TrackTime.precise(active ? player.position : 0)+" / "+TrackTime.label(active ? player.duration : max(0,track.duration)))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.trailing)
            }
        }
    }


}

struct TrackWaveforms: View {
    @EnvironmentObject private var player: PreviewPlayer
    let track: Track
    let bpm: Double?
    var height: CGFloat = 240
    var onCollapse:(()->Void)? = nil
    private let window = 16.0
    private var active: Bool { player.track?.id == track.id }
    private var duration: Double { active ? player.duration : max(0, track.duration) }
    var body: some View {
        VStack(spacing: 12) {
                WaveformSurface(player: player, trackID: track.id, duration: duration, window: duration,
                                overview: true, cues: CuePoint.singlePrimary(track.cues ?? []), bpm: bpm,grid:track.preparationGrid,onSwipeDown:onCollapse)
                    .frame(height: 44).background(.black)

                WaveformSurface(player: player, trackID: track.id, duration: duration, window: window,
                                overview: false, cues: CuePoint.singlePrimary(track.cues ?? []), bpm: bpm, grid: track.preparationGrid,onSwipeDown:onCollapse)
                    .frame(height: height).background(.black)
                    .overlay(alignment: .topLeading) {
                        if active && player.waveformLoading {
                            ProgressView("Reading waveform…").font(.caption).padding(12).allowsHitTesting(false)
                        } else if !active || player.detailWaveform.isEmpty {
                            Text("Connect or attach decodable audio to load the waveform.")
                                .font(.caption).foregroundStyle(.secondary).padding(12).allowsHitTesting(false)
                        }
                    }


        }
    }
}

struct TrackTransport: View {
    @EnvironmentObject private var player: PreviewPlayer
    @EnvironmentObject private var store: LibraryStore
    let track: Track
    let bpm: Double?
    var onCue:(()->Void)? = nil
    var onClearCue:(()->Void)? = nil
    var onAddToPlaylist:(()->Void)? = nil
    var hasCue=false
    var canRecordCue=true
    private var active: Bool { player.track?.id == track.id }
    private var canJump: Bool { active && (bpm.map { $0.isFinite && $0 > 0 } ?? false) && player.duration > 0 }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                TransportHaptics.button()
                player.prepare(track,url:store.audioURL(track));player.seek(0)
            } label: { Image(systemName:"backward.end.fill").frame(width:44,height:44) }
                .accessibilityLabel("Return to start").disabled(store.audioURL(track)==nil)
            Spacer(minLength:0)
            HStack(spacing:6) {
                if let onCue {
                    let recall=hasCue && player.playing
                    Text(hasCue ? "CUE":"SET").font(.system(size:10,weight:.bold))
                        .frame(width:36,height:36)
                        .background((hasCue ? Color.orange : Theme.accent).opacity(hasCue ? 0.4 : 0.18),in:Circle())
                        .frame(width:44,height:44).contentShape(Circle())
                        .gesture(LongPressGesture(minimumDuration:0.5).exclusively(before:TapGesture()).onEnded { gesture in
                            switch gesture {
                            case .first: if hasCue { onClearCue?() }
                            case .second: onCue()
                            }
                        })
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel(recall ? "Return to cue" : "Set cue")
                        .accessibilityAction { onCue() }
                        .accessibilityAction(named:"Clear cue") { if hasCue { onClearCue?() } }
                        .disabled(!canRecordCue)
                }
                Button {
                    player.toggle(track,url:store.audioURL(track))
                } label: {
                    Image(systemName:active && player.playing ? "pause.fill" : "play.fill")
                        .font(.title2).frame(width:64,height:64)
                        .background(Theme.accent,in:Circle()).foregroundStyle(.black)
                }.accessibilityLabel(active && player.playing ? "Pause" : "Play")
                    .disabled(store.audioURL(track)==nil)
                if let onAddToPlaylist {
                    Button(action:onAddToPlaylist) {
                        Image(systemName:"folder.badge.plus").font(.system(size:17,weight:.semibold))
                            .frame(width:36,height:36)
                            .background(Theme.accent.opacity(0.18),in:Circle())
                            .frame(width:44,height:44).contentShape(Circle())
                    }.accessibilityLabel("Add track to playlist")
                }
            }
            Spacer(minLength: 0)
            VStack(spacing: 3) {
                Text("JUMP · 4 BEATS").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                HStack(spacing: 0) {
                    Button { jump(-4) } label: { Image(systemName: "backward.fill").frame(width: 44, height: 40) }
                        .accessibilityLabel("Jump back four beats")
                    Button { jump(4) } label: { Image(systemName: "forward.fill").frame(width: 44, height: 40) }
                        .accessibilityLabel("Jump forward four beats")
                }.disabled(!canJump)
            }
        }
        .buttonStyle(.plain).tint(Theme.accent)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(Theme.surface)
        .onAppear { TransportHaptics.prepareButtons() }
    }

    private func jump(_ beats: Double) {
        TransportHaptics.button()
        if let grid = track.preparationGrid, grid.valid {
            player.seek(min(player.duration, max(0, grid.time(for: grid.beat(at: player.position) + beats))))
        } else if let target = PlaybackMath.jump(position: player.position, beats: beats, bpm: bpm, duration: player.duration) { player.seek(target) }
    }
}


/// Native layers move at the display refresh rate. SwiftUI's metadata timer is
/// deliberately not the source of waveform motion or gesture feedback.
struct WaveformSurface: UIViewRepresentable {
    @ObservedObject var player: PreviewPlayer
    let trackID: UUID
    let duration: Double
    let window: Double
    let overview: Bool
    let cues: [CuePoint]
    let bpm: Double?
    var grid: BeatGrid? = nil
    var onTap: (() -> Void)? = nil
    var onSwipeUp: (() -> Void)? = nil
    var onSwipeDown: (() -> Void)? = nil
    var accessibilityTitle = "Track waveform"

    func makeUIView(context: Context) -> NativeWaveformView { NativeWaveformView() }
    func updateUIView(_ view: NativeWaveformView, context: Context) {
        view.configure(player: player, trackID: trackID, duration: duration, visible: window,
                       overview: overview, cues: cues, bpm: bpm, grid: grid, onTap: onTap, onSwipeUp: onSwipeUp, onSwipeDown:onSwipeDown, title: accessibilityTitle)
    }
    static func dismantleUIView(_ view: NativeWaveformView, coordinator: ()) { view.stopDisplayLink() }
}

@MainActor final class NativeWaveformView: UIView, UIGestureRecognizerDelegate {
    @MainActor private final class DisplayTarget: NSObject {
        weak var view: NativeWaveformView?
        @objc func tick(_ link: CADisplayLink) { view?.tick() }
    }
    private let displayTarget = DisplayTarget()
    private var displayLink: CADisplayLink?
    private weak var player: PreviewPlayer?
    private var motionSubscription: AnyCancellable?
    private var trackID: UUID?
    private var revision: UUID?
    private var levels = [[WaveformBin]]()
    private var duration = 0.0, visible = 16.0
    private var overview = false
    private var cues = [CuePoint]()
    private var bpm: Double?
    private var grid: BeatGrid?
    private var onTap: (() -> Void)?
    private var onSwipeUp: (() -> Void)?
    private var onSwipeDown: (() -> Void)?
    private let content = CALayer(), wave = CALayer()
    private let beats = CAShapeLayer(), bars = CAShapeLayer(), cueLines = CAShapeLayer(), cursor = CALayer()
    private var cueMarkers=[CAShapeLayer]()
    private var tiles: [Int: CALayer] = [:]
    private var range: ClosedRange<Int>?
    private var level = 0, spacing = 1.0
    private var rebuild = true
    private var dragging = false, dragAnchor = 0.0, dragPosition = 0.0
    private let pan = UIPanGestureRecognizer(), tap = UITapGestureRecognizer(), pinch = UIPinchGestureRecognizer()
    private let swipeUp = UISwipeGestureRecognizer(),swipeDown = UISwipeGestureRecognizer()
    private var requestedVisible = 16.0, pinchStart = 16.0
    private var momentum: ScrubMomentum?
    private var lastTick = 0.0, lastSeek = 0.0
    private var momentumPlaying = false
    private var issuingScrub = false
    private var beatCrossings=ScrubBeatCrossings()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false; backgroundColor = .clear; clipsToBounds = true
        for item in [content, wave, beats, bars, cueLines, cursor] {
            item.anchorPoint = .zero
            item.actions = ["position": NSNull(), "bounds": NSNull(), "transform": NSNull()]
        }
        layer.addSublayer(content); content.addSublayer(wave); content.addSublayer(cueLines)
        layer.addSublayer(beats); layer.addSublayer(bars)
        layer.addSublayer(cursor)
        beats.strokeColor = UIColor.white.withAlphaComponent(0.75).cgColor; beats.lineWidth = 0.8
        bars.strokeColor = UIColor(red: 1, green: 0.35, blue: 0.22, alpha: 1).cgColor; bars.lineWidth = 2
        for line in [beats, bars] { line.shadowColor = UIColor.black.cgColor; line.shadowOpacity = 0.9; line.shadowRadius = 1; line.shadowOffset = .zero }
        cueLines.strokeColor = UIColor.orange.cgColor; cueLines.lineWidth = 2
        cursor.backgroundColor = UIColor.white.cgColor
        pan.addTarget(self, action: #selector(panned(_:))); pan.delegate = self
        pan.maximumNumberOfTouches = 1
        tap.addTarget(self, action: #selector(tapped(_:))); tap.delegate = self
        pinch.addTarget(self, action: #selector(pinched(_:))); pinch.delegate = self
        swipeUp.direction = .up; swipeUp.delegate = self; swipeUp.addTarget(self, action: #selector(swipedUp(_:)))
        swipeDown.direction = .down; swipeDown.delegate = self; swipeDown.addTarget(self, action: #selector(swipedDown(_:)))
        addGestureRecognizer(swipeDown)
        addGestureRecognizer(pan); addGestureRecognizer(tap); addGestureRecognizer(pinch); addGestureRecognizer(swipeUp)
        isAccessibilityElement = true; accessibilityTraits = [.adjustable, .button]
        displayTarget.view = self
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(player: PreviewPlayer, trackID: UUID, duration: Double, visible: Double, overview: Bool,
                   cues: [CuePoint], bpm: Double?, grid: BeatGrid?, onTap: (() -> Void)?, onSwipeUp: (() -> Void)?, onSwipeDown:(() -> Void)?, title: String) {
        let active = player.track?.id == trackID
        let nextRevision = active ? player.waveformRevision : nil
        if !active { momentum = nil; dragging = false;beatCrossings.reset() }
        if self.revision != nextRevision || self.duration != duration || self.requestedVisible != visible || self.overview != overview || self.bpm != bpm || self.grid != grid || self.cues != cues {
            rebuild = true
        }
        if self.trackID != trackID { dragging = false; momentum = nil; self.visible = visible;beatCrossings.reset() }
        if self.bpm != bpm || self.grid != grid { beatCrossings.reset(to:dragging || momentum != nil ? dragPosition : nil) }
        if requestedVisible != visible || overview { self.visible = visible; requestedVisible = visible }
        if momentum != nil && momentumPlaying != player.playing { momentum = nil }
        if self.player !== player {
            motionSubscription = player.motionChanged.sink { [weak self] in
                guard let self, !self.issuingScrub else { return }
                self.momentum = nil; self.displayLink?.isPaused = false; self.tick()
            }
        }
        self.player = player; self.trackID = trackID
        self.duration = max(0, duration); self.visible = max(0.01, self.visible); self.overview = overview
        self.cues = cues; self.bpm = bpm; self.grid = grid; self.onTap = onTap; self.onSwipeUp = onSwipeUp;self.onSwipeDown=onSwipeDown
        if revision != nextRevision { levels = active ? player.waveformLevels : []; revision = nextRevision }
        accessibilityLabel = title
        accessibilityHint = onTap == nil ? "Drag horizontally to scrub with momentum. Pinch to zoom." : "Double-tap to open the track editor; drag horizontally to scrub"
        startDisplayLink(); displayLink?.isPaused = false
        tick()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopDisplayLink() } else { startDisplayLink(); rebuild = true; tick() }
    }
    private var geometrySize = CGSize.zero
    override func layoutSubviews() {
        super.layoutSubviews()
        if geometrySize != bounds.size { geometrySize = bounds.size; rebuild = true }
        tick()
    }
    private func startDisplayLink() {
        guard window != nil, displayLink == nil else { return }
        let link = CADisplayLink(target: displayTarget, selector: #selector(DisplayTarget.tick(_:)))
        let maximum = Float(window?.windowScene?.screen.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maximum), maximum: maximum, preferred: maximum)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }
    func stopDisplayLink() { beatCrossings.reset();if momentum != nil || dragging { player?.scrub(dragPosition,finished:true) };momentum = nil; displayLink?.invalidate(); displayLink = nil }

    fileprivate func tick() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if rebuild { rebuildGeometry(); rebuild = false }
        let active = player?.track?.id == trackID
        let now = ProcessInfo.processInfo.systemUptime
        let dt = lastTick > 0 ? now - lastTick : 1 / 60.0
        lastTick = now
        if var inertia = momentum, let player {
            inertia.step(dt: dt, playing: player.playing, duration: duration)
            momentum = inertia.active ? inertia : nil
            dragPosition = inertia.position
            TransportHaptics.crossedBeats(beatCrossings.update(inertia.position,grid:grid,bpm:bpm))
            if momentum==nil { beatCrossings.reset() }
            if now - lastSeek >= 1 / 30.0 || momentum == nil {
                issuingScrub = true; player.scrub(inertia.position, finished: momentum == nil); issuingScrub = false; lastSeek = now
            }
        }
        let position = dragging || momentum != nil ? dragPosition : (active ? player?.displayPosition ?? 0 : 0)
        let seconds = overview ? max(0.01, duration) : visible
        let pixelsPerSecond = bounds.width / seconds
        let start = overview ? 0 : position - seconds / 2
        content.position = CGPoint(x: -start * pixelsPerSecond, y: 0)
        updateTiles(start: start, end: start + seconds)
        drawGrid(start: start, seconds: seconds)
        cursor.frame = CGRect(x: overview ? min(bounds.width, max(0, position / max(0.01, duration) * bounds.width)) : bounds.width / 2,
                              y: 0, width: 1.5, height: bounds.height)
        accessibilityValue = TrackTime.label(position)
        if !dragging && momentum == nil && !(player?.playing ?? false) && !(player?.clockPlaying ?? false) { displayLink?.isPaused = true }
    }

    private func rebuildGeometry() {
        tiles.values.forEach { $0.removeFromSuperlayer() }; tiles.removeAll(); range = nil
        let seconds = overview ? max(0.01, duration) : visible
        let target = bounds.width * (window?.windowScene?.screen.scale ?? 2)
        level = 0
        while level + 1 < levels.count && Double(levels[level + 1].count) * seconds / max(0.01, duration) >= target { level += 1 }
        spacing = levels.indices.contains(level) ? duration / Double(max(1, levels[level].count)) * bounds.width / seconds : 1
        cueMarkers.forEach { $0.removeFromSuperlayer() };cueMarkers=[]
        for cue in cues where cue.seconds.isFinite && cue.seconds>=0 && cue.seconds<=duration {
            let x=cue.seconds/seconds*bounds.width,mark=CAShapeLayer(),path=CGMutablePath()
            path.move(to:CGPoint(x:x,y:0));path.addLine(to:CGPoint(x:x,y:bounds.height))
            path.move(to:CGPoint(x:x-5,y:0));path.addLine(to:CGPoint(x:x+5,y:0));path.addLine(to:CGPoint(x:x,y:8));path.closeSubpath()
            let color=cue.hotSlot.map { CuePalette.uiColor($0) } ?? UIColor.orange
            mark.path=path;mark.strokeColor=color.cgColor;mark.fillColor=color.cgColor;mark.lineWidth=2
            mark.actions=["position":NSNull(),"bounds":NSNull()]
            content.addSublayer(mark);cueMarkers.append(mark)
        }
        cueLines.path=nil
    }

    private func drawGrid(start: Double, seconds: Double) {
        guard !overview, let bpm, bpm.isFinite, bpm > 0 else { beats.path = nil; bars.path = nil; return }
        let grid = self.grid ?? BeatGrid(bpm: bpm, downbeat: 0)
        guard grid.valid else { return }
        let first = Int(floor(grid.beat(at: start))), last = Int(ceil(grid.beat(at: start + seconds)))
        let beatPath = CGMutablePath(), barPath = CGMutablePath()
        // Keep drawing bounded even at the widest zoom with very fast tracks.
        let stride = max(1, (last - first) / 400 + 1)
        for beat in Swift.stride(from: first, through: last, by: stride) {
            let x = (grid.time(for: Double(beat)) - start) / seconds * bounds.width
            let path = beat % 4 == 0 ? barPath : beatPath
            path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: bounds.height))
        }
        beats.path = beatPath; bars.path = barPath
    }

    private func updateTiles(start: Double, end: Double) {
        guard levels.indices.contains(level), duration > 0, spacing > 0 else { return }
        let bins = levels[level]
        let tileDuration = duration / Double(bins.count) * 128
        let maximum = (bins.count - 1) / 128
        let first = min(maximum, max(0, Int(floor(max(0, start) / tileDuration)) - 1))
        let last = min(maximum, max(first, Int(floor(max(0, end) / tileDuration)) + 1))
        let next = first...last
        guard range != next else { return }
        range = next
        for index in Array(tiles.keys) where !next.contains(index) { tiles.removeValue(forKey: index)?.removeFromSuperlayer() }
        for index in next where tiles[index] == nil {
            let tile = makeTile(index, bins: bins)
            wave.addSublayer(tile); tiles[index] = tile
        }
    }

    private func makeTile(_ index: Int, bins: [WaveformBin]) -> CALayer {
        let origin = index * 128
        let first = max(0, origin - 1), last = min(bins.count - 1, origin + 129)
        var envelopes = [[CGFloat]](repeating: [], count: 3)
        for i in first...last {
            let bin = bins[i]
            let amplitude = CGFloat(pow(max(0, min(1, bin.peak)), 0.65))
            let sum = max(0.000001, bin.low + bin.mid + bin.high)
            envelopes[0].append(amplitude)
            envelopes[1].append(amplitude * CGFloat((bin.low + bin.mid) / sum))
            envelopes[2].append(amplitude * CGFloat(bin.low / sum))
        }
        let container = CALayer()
        container.anchorPoint = .zero
        container.frame = CGRect(x: Double(origin) * spacing, y: 0, width: spacing * 128, height: bounds.height)
        let colors = [UIColor(red: 0.17, green: 0.38, blue: 1, alpha: 1), UIColor(red: 0.05, green: 0.86, blue: 1, alpha: 1), UIColor(red: 1, green: 0.76, blue: 0.1, alpha: 1)]
        for band in 0..<3 {
            let path = CGMutablePath()
            for i in first...last {
                let point = CGPoint(x: Double(i - origin) * spacing, y: bounds.midY - envelopes[band][i - first] * bounds.height * 0.46)
                if i == first { path.move(to: point) } else { path.addLine(to: point) }
            }
            for i in (first...last).reversed() {
                path.addLine(to: CGPoint(x: Double(i - origin) * spacing, y: bounds.midY + envelopes[band][i - first] * bounds.height * 0.46))
            }
            path.closeSubpath()
            let shape = CAShapeLayer()
            shape.path = path; shape.fillColor = colors[band].cgColor
            container.addSublayer(shape)
        }
        return container
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === swipeUp { return onSwipeUp != nil }
        if gestureRecognizer === swipeDown { return onSwipeDown != nil }
        if gestureRecognizer === tap, onTap != nil { return true }
        guard player?.track?.id == trackID, duration > 0 else { return false }
        if gestureRecognizer === pinch { return !overview }
        if gestureRecognizer === pan {
            let velocity = pan.velocity(in: self)
            return abs(velocity.x) >= abs(velocity.y)
        }
        return true
    }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer)->Bool {
        (gestureRecognizer === swipeUp || gestureRecognizer === swipeDown) && other is UIPanGestureRecognizer
    }
    @objc private func panned(_ sender: UIPanGestureRecognizer) {
        guard let player, player.track?.id == trackID, duration > 0 else { return }
        if sender.state == .began { momentum = nil; dragging = true; dragAnchor = player.displayPosition;beatCrossings.reset(to:dragAnchor);TransportHaptics.prepareScrub() }
        let target = overview ? min(duration, max(0, sender.location(in: self).x / max(1, bounds.width) * duration))
            : PlaybackMath.scrub(start: dragAnchor, translation: sender.translation(in: self).x, width: bounds.width, window: visible, duration: duration)
        if overview && sender.state == .began { beatCrossings.reset(to:target) }
        TransportHaptics.crossedBeats(beatCrossings.update(target,grid:grid,bpm:bpm))
        dragPosition = target
        let ended = sender.state == .ended || sender.state == .cancelled || sender.state == .failed
        if ended {
            dragging = false
            if sender.state == .ended && !overview {
                let base = player.playing ? 1.0 : 0.0
                let velocity = -sender.velocity(in: self).x / max(1, bounds.width) * visible - base
                let bounded = min(24, max(-24, velocity))
                if abs(bounded) > 0.5 {
                    momentum = ScrubMomentum(position: target, velocity: bounded)
                    momentumPlaying = player.playing; lastTick = ProcessInfo.processInfo.systemUptime
                }
            }
        }
        if ended && momentum==nil { beatCrossings.reset() }
        issuingScrub=true;player.scrub(target,finished:ended && momentum == nil);issuingScrub=false
        displayLink?.isPaused = false; tick()
    }
    @objc private func pinched(_ sender: UIPinchGestureRecognizer) {
        guard !overview else { return }
        beatCrossings.reset()
        if momentum != nil { player?.scrub(dragPosition,finished:true) }
        momentum = nil
        if sender.state == .began { pinchStart = visible }
        visible = min(120, max(2, pinchStart / max(0.01, sender.scale)))
        rebuild = true; displayLink?.isPaused = false; tick()
    }
    @objc private func swipedDown(_ sender: UISwipeGestureRecognizer) { beatCrossings.reset();if momentum != nil { player?.scrub(dragPosition,finished:true) };momentum=nil;onSwipeDown?() }
    @objc private func swipedUp(_ sender: UISwipeGestureRecognizer) { beatCrossings.reset();if momentum != nil { player?.scrub(dragPosition,finished:true) };momentum = nil; onSwipeUp?() }
    @objc private func tapped(_ sender: UITapGestureRecognizer) {
        beatCrossings.reset()
        if momentum != nil { player?.scrub(dragPosition,finished:true) }
        momentum = nil
        if let onTap { onTap() }
        else if overview { player?.seek(sender.location(in: self).x / max(1, bounds.width) * duration) }
        displayLink?.isPaused = false; tick()
    }
    override func accessibilityActivate() -> Bool { guard let onTap else { return false }; onTap(); return true }
    override func accessibilityIncrement() { player?.seek((player?.displayPosition ?? 0) + 5); tick() }
    override func accessibilityDecrement() { player?.seek((player?.displayPosition ?? 0) - 5); tick() }
}

/// Native cell-level hold recognition shares the scroll view's pan gesture.
/// No SwiftUI DragGesture participates in row scrolling or reordering.
struct TrackRowHold: UIViewRepresentable {
    var enabled = true
    var action: () -> Void
    func makeUIView(context: Context) -> TrackRowHoldView { TrackRowHoldView() }
    func updateUIView(_ view: TrackRowHoldView, context: Context) {
        view.action = action; view.hold.isEnabled = enabled; view.attach()
    }
    static func dismantleUIView(_ view: TrackRowHoldView, coordinator: ()) { view.detach() }
}
@MainActor final class TrackRowHoldView: UIView, UIGestureRecognizerDelegate {
    var action: (() -> Void)?
    private weak var cell: UIView?
    let hold = UILongPressGestureRecognizer()
    override init(frame: CGRect) {
        super.init(frame: frame); isUserInteractionEnabled = false; backgroundColor = .clear
        hold.minimumPressDuration = 0.5; hold.allowableMovement = 8
        hold.cancelsTouchesInView = true; hold.delegate = self
        hold.addTarget(self, action: #selector(held(_:)))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func didMoveToWindow() { super.didMoveToWindow(); if window == nil { detach() } else { attach() } }
    override func didMoveToSuperview() { super.didMoveToSuperview(); attach() }
    func attach() {
        guard window != nil else { return }
        var ancestor = superview
        while let view = ancestor {
            if view is UICollectionViewCell || view is UITableViewCell {
                if cell !== view { detach(); cell = view; view.addGestureRecognizer(hold) }; return
            }
            ancestor = view.superview
        }
    }
    func detach() { cell?.removeGestureRecognizer(hold); cell = nil }
    @objc private func held(_ recognizer: UILongPressGestureRecognizer) {
        if recognizer.state == .began { action?() }
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { other is UIPanGestureRecognizer }
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        var ancestor = cell?.superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView { return !scroll.isDragging }
            ancestor = view.superview
        }
        return true
    }
}

/// Shared by hotcue pads and both waveform marker displays.
enum CuePalette {
    static let rgb:[(Double,Double,Double)]=[(0.30,0.88,0.58),(1,0.62,0.24),(0.24,0.78,0.98),(0.98,0.43,0.67),(0.74,0.55,0.98),(0.98,0.82,0.26),(0.30,0.85,0.80),(0.98,0.42,0.39)]
    static func uiColor(_ slot:Int)->UIColor { let c=rgb[min(7,max(0,slot))];return UIColor(red:c.0,green:c.1,blue:c.2,alpha:1) }
    static func color(_ slot:Int)->Color { Color(uiColor:uiColor(slot)) }
}

/// Owned by the full editor, independently of its overview/detail waveforms.
struct PlaybackBeatHaptics: UIViewRepresentable {
    @ObservedObject var player:PreviewPlayer
    let trackID:UUID
    let grid:BeatGrid?
    let enabled:Bool
    func makeUIView(context:Context) -> PlaybackBeatHapticView { PlaybackBeatHapticView() }
    func updateUIView(_ view:PlaybackBeatHapticView,context:Context) { view.configure(player:player,trackID:trackID,grid:grid,enabled:enabled) }
    static func dismantleUIView(_ view:PlaybackBeatHapticView,coordinator:()) { view.stop() }
}

@MainActor final class PlaybackBeatHapticView:UIView {
    @MainActor private final class Target:NSObject {
        weak var view:PlaybackBeatHapticView?
        @objc func tick(_ link:CADisplayLink) { view?.tick(link) }
    }
    private let target=Target()
    private var link:CADisplayLink?
    private weak var player:PreviewPlayer?
    private var trackID:UUID?
    private var grid:BeatGrid?
    private var enabled=false
    private var pulse=PlaybackBeatPulse()
    private var motion:AnyCancellable?
    override init(frame:CGRect) {
        super.init(frame:frame);isUserInteractionEnabled=false;target.view=self
    }
    required init?(coder:NSCoder) { fatalError("init(coder:) has not been implemented") }
    func configure(player:PreviewPlayer,trackID:UUID,grid:BeatGrid?,enabled:Bool) {
        let validGrid=grid.flatMap { $0.valid ? $0 : nil }
        if self.player !== player || self.trackID != trackID || self.grid != validGrid || self.enabled != enabled { pulse.reset() }
        if self.player !== player {
            motion=player.motionChanged.sink { [weak self] in self?.pulse.reset() }
        }
        self.player=player;self.trackID=trackID;self.grid=validGrid;self.enabled=enabled
        updateRunning()
    }
    override func didMoveToWindow() { super.didMoveToWindow();updateRunning() }
    private func updateRunning() {
        guard window != nil,enabled,grid != nil,player?.track?.id==trackID,player?.playing==true else { stop();return }
        if link==nil {
            pulse.reset();TransportHaptics.preparePlaybackBeat()
            let next=CADisplayLink(target:target,selector:#selector(Target.tick(_:)))
            next.preferredFrameRateRange=CAFrameRateRange(minimum:60,maximum:120,preferred:120)
            next.add(to:.main,forMode:.common);link=next
        }
    }
    fileprivate func tick(_ link:CADisplayLink) {
        guard let player,enabled,window != nil,player.track?.id==trackID,player.playing else { stop();return }
        let position=player.displayPosition
        // Warm near the upcoming beat: preparing just after the last beat can
        // expire before the next one at slower tempos.
        if let grid {
            let next=grid.time(for:ceil(grid.beat(at:position)))
            if next-position>=0 && next-position<=0.1 { TransportHaptics.preparePlaybackBeat() }
        }
        if pulse.update(position:position,grid:grid,time:ProcessInfo.processInfo.systemUptime,
                        frameDuration:link.targetTimestamp-link.timestamp,enabled:enabled,playing:player.clockPlaying) {
            TransportHaptics.playbackBeat()
        }
    }
    func stop() { link?.invalidate();link=nil;pulse.reset() }
}
