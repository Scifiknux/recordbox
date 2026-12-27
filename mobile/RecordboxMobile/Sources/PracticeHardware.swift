import SwiftUI

private let gold = Color(red:1,green:0.69,blue:0.12)
private let metal = LinearGradient(colors:[Color(white:0.205),Color(white:0.105),Color(white:0.16)],startPoint:.top,endPoint:.bottom)
private let face = LinearGradient(colors:[Color(white:0.135),Color(white:0.08)],startPoint:.topLeading,endPoint:.bottomTrailing)

private extension View {
    func legend(_ size:CGFloat = 10) -> some View {
        font(.system(size:size,weight:.bold,design:.default)).tracking(0.5).lineLimit(1).minimumScaleFactor(0.7)
    }
    func hardwareKey(_ color:Color = .white, lit:Bool=false) -> some View {
        legend(11).foregroundStyle(lit ? color : Color(white:0.88))
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(metal,in:RoundedRectangle(cornerRadius:4))
            .overlay(RoundedRectangle(cornerRadius:4).stroke(lit ? color : .white.opacity(0.15),lineWidth:1))
            .overlay(alignment:.bottom) {
                Capsule().fill(lit ? color : color.opacity(0.22)).frame(width:19,height:2)
                    .shadow(color:lit ? color : .clear,radius:3).padding(.bottom,3)
            }
            .shadow(color:.black,radius:1,y:2).contentShape(Rectangle())
    }
}

struct PlayerActions: View {
    @ObservedObject var session: PracticeSession
    let i:Int
    var landscape=false
    @State private var keyOpen=false
    @State private var sizeOpen=false
    private var d:PracticeDeck { session.decks[i] }
    private func jump(_ direction:Int) -> some View {
        Button { session.jump(i,Double(direction)) } label: {
            HStack(spacing:1) {
                if direction<0 { Image(systemName:"chevron.left") }
                Text("4")
                if direction>0 { Image(systemName:"chevron.right") }
            }.hardwareKey(gold)
        }.frame(width:landscape ? 31:38)
        .disabled(!d.loaded || d.grid==nil)
        .accessibilityLabel(direction<0 ? "Jump back four beats":"Jump forward four beats")
    }
    private func shift(_ steps:Double) {
        session.decks[i].pitch=min(12,max(-12,steps))
        session.publish()
    }
    var body:some View {
        HStack(spacing:6) {
            Button { session.decks[i].quantize.toggle() } label: {
                Text("QUANTIZE").hardwareKey(.red,lit:d.quantize && d.loaded)
            }.disabled(!d.loaded || d.grid==nil)
            .accessibilityValue(d.quantize ? "On":"Off")
            HStack(spacing:2) {
                jump(-1)
                Text(String(format:"BEAT LOOP  %g",d.loopSize)).hardwareKey(gold,lit:d.activeLoop)
                .gesture(LongPressGesture(minimumDuration:0.4).exclusively(before:TapGesture()).onEnded { result in
                    switch result {
                    case .first: sizeOpen=true
                    case .second: session.loop(i)
                    }
                })
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { session.loop(i) }
                .accessibilityAction(named:"Loop length") { sizeOpen=true }
                .disabled(!d.loaded || d.grid==nil)
                .popover(isPresented:$sizeOpen) {
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:3)) {
                        ForEach([0.125,0.25,0.5,1,2,4,8,16,32,64],id:\.self) { size in
                            Button {
                                if d.activeLoop { if size != d.loopSize { session.loop(i,scale:size/d.loopSize) } }
                                else { session.decks[i].loopSize=size }
                                sizeOpen=false
                            } label: { Text(String(format:"%g",size)).hardwareKey(gold,lit:d.loopSize==size).frame(height:42) }
                        }
                    }.frame(width:255).padding().buttonStyle(.plain).presentationCompactAdaptation(.popover)
                }
                jump(1)
            }.frame(width:landscape ? 139:159)
            Button { keyOpen=true } label: {
                Text(d.pitch==0 ? "KEY SHIFT" : String(format:"KEY SHIFT  %+.0f",d.pitch)).hardwareKey(tintFor(i),lit:d.pitch != 0)
            }.disabled(!d.loaded)
            .popover(isPresented:$keyOpen) {
                HStack {
                    Button { shift(d.pitch-1) } label: { Image(systemName:"arrow.down").hardwareKey() }.disabled(d.pitch<=(-12)).accessibilityLabel("Down one semitone")
                    Button { shift(0) } label: {
                        let match=session.keyMatchesMaster(i)
                        VStack {
                            Text(session.trainer ? "—" : d.camelot).font(.headline)
                                .foregroundStyle(match ? Color.green : tintFor(i))
                            Text("RESET")
                        }.hardwareKey(match ? .green : tintFor(i),lit:true)
                        .accessibilityHint(match ? "Compatible with master" : "")
                    }
                    Button { shift(d.pitch+1) } label: { Image(systemName:"arrow.up").hardwareKey() }.disabled(d.pitch>=12).accessibilityLabel("Up one semitone")
                }.frame(width:245,height:58).padding().buttonStyle(.plain).presentationCompactAdaptation(.popover)
            }
            if landscape { EchoButton(session:session,i:i) }
        }
    }
}

private struct EchoButton:View {
    @ObservedObject var session:PracticeSession
    let i:Int
    var body:some View {
        let d=session.decks[i]
        Button {
            session.decks[i].echo=d.echo>0 ? 0 : 0.7
            session.publish()
        } label: {
            Text("ECHO").hardwareKey(gold,lit:d.echo>0)
        }.disabled(!d.loaded)
        .accessibilityValue(d.echo>0 ? "On":"Off")
    }
}

private struct FilterDial:View {
    @Binding var value:Double
    @State private var start:Double?
    private var angle:Double { value*135 }
    private var color:Color { value<0 ? .cyan : gold }

    var body:some View {
        VStack(spacing:3) {
            Text("FILTER").legend(10).foregroundStyle(.secondary)
            HStack(spacing:7) {
                Text("LP").legend(9).foregroundStyle(value<0 ? .cyan : .secondary)
                ZStack {
                    Circle().trim(from:0.125,to:0.875)
                        .stroke(.white.opacity(0.3),style:StrokeStyle(lineWidth:4,dash:[1,3]))
                        .rotationEffect(.degrees(90))
                    Circle().trim(from:0.5+min(0,value)*0.375,to:0.5+max(0,value)*0.375)
                        .stroke(color,lineWidth:3).rotationEffect(.degrees(90))
                    Circle().fill(.black).padding(5).shadow(radius:3,y:3)
                    Circle().fill(metal).padding(8)
                    Capsule().fill(value==0 ? .white : color).frame(width:3,height:15)
                        .offset(y:-15).rotationEffect(.degrees(angle))
                }.frame(width:62,height:62).contentShape(Circle())
                .gesture(DragGesture(minimumDistance:3).onChanged { drag in
                    if start==nil { start=value }
                    let next=(start ?? value)+(drag.translation.width-drag.translation.height)/90
                    value=min(1,max(-1,next))
                }.onEnded { _ in start=nil })
                .onTapGesture { value=0 }
                .accessibilityElement().accessibilityLabel("Filter")
                .accessibilityValue(value==0 ? "Neutral" : (value<0 ? "Low pass " : "High pass ")+String(Int(abs(value)*100))+" percent")
                .accessibilityAction { value=0 }
                .accessibilityAdjustableAction { value=min(1,max(-1,value+($0 == .increment ? 0.05 : -0.05))) }
                Text("HP").legend(9).foregroundStyle(value>0 ? gold : .secondary)
            }
        }
    }
}

// Trigger on touch-down so Play can latch a cue before either finger lifts.
private struct DeckPlay<Label:View>:View {
    @ObservedObject var session:PracticeSession
    let i:Int
    @ViewBuilder let label:()->Label
    @State private var pressed=false
    var body:some View {
        label()
            .gesture(DragGesture(minimumDistance:0).onChanged { _ in
                guard !pressed else { return }
                pressed=true
                session.play(i)
            }.onEnded { _ in pressed=false })
            .onDisappear { pressed=false }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { session.play(i) }
    }
}

// Bound the portrait button to its own square, independent of the jog and pitch drags.
private struct CueTouchSurface:UIViewRepresentable {
    let session:PracticeSession
    let i:Int

    final class Control:UIControl {
        var action:((Bool,Bool)->Void)?
        private var pressed=false

        override func beginTracking(_ touch:UITouch,with event:UIEvent?) -> Bool {
            guard isEnabled, !pressed else { return false }
            pressed=true
            action?(true,false)
            return true
        }
        override func endTracking(_ touch:UITouch?,with event:UIEvent?) {
            release(cancelled:false)
        }
        override func cancelTracking(with event:UIEvent?) {
            release(cancelled:true)
        }
        func release(cancelled:Bool) {
            guard pressed else { return }
            pressed=false
            action?(false,cancelled)
        }
        override func accessibilityActivate() -> Bool {
            guard isEnabled else { return false }
            action?(true,false)
            action?(false,false)
            return true
        }
    }
    func makeUIView(context:Context) -> Control {
        let control=Control()
        control.isExclusiveTouch=false
        control.isAccessibilityElement=true
        control.accessibilityTraits = .button
        return control
    }
    func updateUIView(_ control:Control,context:Context) {
        control.accessibilityLabel=(session.shiftDeck==i ? "Clear cue deck " : session.decks[i].cue==nil ? "Set cue deck ":"Cue deck ")+deckName(i)
        control.isEnabled=context.environment.isEnabled
        control.action={ [weak session] down,cancelled in
            session?.cue(i,down:down,cancelled:cancelled)
        }
    }
    static func dismantleUIView(_ control:Control,coordinator:()) {
        control.release(cancelled:true)
        control.action=nil
    }
}

private struct DeckCue:View {
    @ObservedObject var session:PracticeSession
    let i:Int
    var directTouch=false
    @State private var touching=false
    private var d:PracticeDeck { session.decks[i] }
    var body:some View {
        let face=transport(session.shiftDeck==i ? "CLR" : d.cue==nil ? "SET":"CUE",color:session.shiftDeck==i ? .red : gold,lit:session.shiftDeck==i || (d.cue != nil && (!d.playing || d.heldCue)))
        if directTouch {
            face.allowsHitTesting(false)
                .accessibilityHidden(true)
                .overlay { CueTouchSurface(session:session,i:i) }
        } else {
            face
            .gesture(DragGesture(minimumDistance:0).onChanged { _ in
                if !touching { touching=true;session.cue(i,down:true) }
            }.onEnded { _ in touching=false;session.cue(i,down:false) })
            .onDisappear { if touching { touching=false;session.cue(i,down:false,cancelled:true) } }
            .accessibilityAddTraits(.isButton).accessibilityAction { session.cue(i,down:true);session.cue(i,down:false) }
        }
    }
    private func transport(_ text:String,color:Color,lit:Bool) -> some View {
        ZStack {
            Circle().fill(.black).shadow(color:.black,radius:2,y:2)
            Circle().fill(metal).padding(6)
            Circle().stroke(color.opacity(lit ? 1:0.48),lineWidth:3).padding(4)
                .shadow(color:color.opacity(lit ? 0.7:0),radius:4)
            Text(text).legend(14)
        }.aspectRatio(1,contentMode:.fit).contentShape(Circle())
    }
}

private struct DeckEffects:View {
    @ObservedObject var session:PracticeSession
    let i:Int
    var body:some View {
        let d=session.decks[i]
        VStack(spacing:8) {
            Text("DECK "+deckName(i)).legend(12).foregroundStyle(tintFor(i))
            HStack(spacing:5) {
                EchoButton(session:session,i:i)
                Button {
                    session.decks[i].compressor=d.compressor>0 ? 0 : 0.5
                    session.publish()
                } label: { Text("COMP").hardwareKey(tintFor(i),lit:d.compressor>0) }
                .accessibilityLabel("Compressor")
            }.frame(height:38)
            FilterDial(value:Binding(get:{ session.decks[i].filter },set:{ value in
                session.decks[i].filter=value
                session.publish()
            }))
            HStack(spacing:15) {
                DeckCue(session:session,i:i)
                DeckPlay(session:session,i:i) {
                    Image(systemName:d.playing ? "pause.fill" : "play.fill")
                        .font(.headline).foregroundStyle(.white)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .background(metal,in:Circle())
                        .overlay(Circle().strokeBorder(.green.opacity(d.playing ? 1:0.5),lineWidth:3).padding(3))
                        .aspectRatio(1,contentMode:.fit).contentShape(Circle())
                }.accessibilityLabel(d.playing ? "Pause":"Play")
            }.frame(height:54)
        }.padding(9).background(face,in:RoundedRectangle(cornerRadius:8)).disabled(!d.loaded)
    }
}

struct HardwareDisplay:View {
    @ObservedObject var session:PracticeSession
    let store:LibraryStore
    let focus:Int
    let load:(Int)->Void
    private var d:PracticeDeck { session.decks[focus] }
    var body:some View {
        VStack(spacing:3) {
            Button { load(focus) } label: {
                HStack(spacing:9) {
                    TrackArtwork(url:d.track.flatMap { store.audioURL($0) },size:44)
                    VStack(alignment:.leading,spacing:3) {
                        Text(d.loading ? "Loading…" : d.track?.title ?? "Load deck "+deckName(focus)).font(.subheadline.bold())
                        Text(d.track?.artist ?? "Browse Library").font(.caption).foregroundStyle(.secondary)
                    }.lineLimit(1)
                    Spacer(minLength:0)
                    VStack(alignment:.trailing) {
                        if !session.trainer {
                            HStack { Text(d.camelot).legend(12).foregroundStyle(tintFor(focus));Text(d.tempo.map { String(format:"%.1f BPM",$0) } ?? "—").font(.subheadline.bold()) }
                        }
                        Text(d.playing ? stamp(d.position-d.duration) : TrackTime.precise(d.position)).font(.subheadline.monospacedDigit())
                    }
                }.padding(.horizontal,6).frame(height:50).background(tintFor(focus).opacity(0.09))
            }
            if !session.trainer {
                let master=session.master
                let currentBeat=session.decks[master].beat
                let zoom=session.zoom
                Canvas { ctx,size in
                    if let beat=currentBeat {
                        let step=size.width/zoom
                        for n in -34...34 {
                            let index=floor(beat)+Double(n)
                            let x=size.width/2+(index-beat)*step
                            let bar=Int(index)%4==0
                            ctx.fill(Path(CGRect(x:x-1,y:bar ? 0:7,width:bar ? 4:2,height:size.height)),with:.color(bar ? gold : tintFor(master)))
                        }
                    }
                    ctx.fill(Path(CGRect(x:size.width/2-1,y:0,width:2,height:size.height)),with:.color(.white))
                }.frame(height:19).clipped()
                .overlay(alignment:.leading) { Text("MASTER "+deckName(master)).legend(9).padding(3).background(.black).foregroundStyle(tintFor(master)) }
            }
            if !session.trainer || !session.hideWaves {
                PracticeWave(deck:d,index:focus,beats:session.zoom,blind:session.trainer) { session.seek(focus,$0,releaseLoop:true) }
                    .onTapGesture { if d.track==nil { load(focus) } }
                overview.frame(height:33).disabled(!d.loaded)
            }
        }.background(.black)
    }
    private var overview:some View {
        GeometryReader { geo in
            let deck=d, accent=tintFor(focus)
            Canvas { ctx,size in
                let dx=size.width/Double(max(1,deck.overview.count))
                for (j,b) in deck.overview.enumerated() {
                    let h=max(1,Double(b.peak)*size.height)
                    ctx.fill(Path(CGRect(x:Double(j)*dx,y:size.height-h,width:dx,height:h)),with:.color(accent.opacity(0.78)))
                }
                for cue in deck.cues {
                    let x=size.width*cue.seconds/max(deck.duration,0.01)
                    ctx.fill(Path(CGRect(x:x,y:0,width:2,height:size.height)),with:.color(gold))
                }
                let x=size.width*deck.position/max(deck.duration,0.01)
                ctx.fill(Path(CGRect(x:0,y:0,width:max(0,x),height:size.height)),with:.color(.black.opacity(0.5)))
                ctx.fill(Path(CGRect(x:x,y:0,width:2,height:size.height)),with:.color(.white))
            }.background(.black).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { session.seek(focus,$0.location.x/max(1,geo.size.width)*deck.duration,releaseLoop:true) })
        }
    }
}

struct HardwareConsole: View {
    @ObservedObject var session:PracticeSession
    @Binding var focus:Int
    @Binding var mixing:Bool
    var body:some View {
        VStack(spacing:6) {
            if mixing {
                HStack(spacing:8) {
                    DeckEffects(session:session,i:0)
                    DeckEffects(session:session,i:1)
                }
                HStack {
                    Text("A").foregroundStyle(tintFor(0))
                    Crossfader(session:session)
                    Text("B").foregroundStyle(tintFor(1))
                }.font(.headline).padding().frame(maxHeight:.infinity)
            } else {
                PlayerPlate(session:session,i:focus,wide:false).id(focus)
            }
            HStack(spacing:6) {
                tab(0)
                Button { mixing=true } label: {
                    Label("MIXER",systemImage:"slider.vertical.3").hardwareKey(.white,lit:mixing)
                }
                tab(1)
            }.frame(height:38)
        }
        .buttonStyle(.plain)
    }
    private func tab(_ i:Int) -> some View {
        Button { focus=i;mixing=false } label: {
            Text("DECK "+deckName(i)).hardwareKey(tintFor(i),lit:!mixing && i==focus)
        }
    }
}

struct PlayerPlate: View {
    @ObservedObject var session: PracticeSession
    let i:Int
    let wide:Bool


    private var d:PracticeDeck { session.decks[i] }
    private var accent:Color { tintFor(i) }
    var body: some View {
        GeometryReader { geo in
            let compact=geo.size.height<310
            let side=min(compact ? 43 : 74,max(39,geo.size.width*0.18))
            let row:CGFloat=compact ? 26 : 42
            VStack(spacing:compact ? 3:9) {
                if wide { PlayerActions(session:session,i:i,landscape:true).frame(height:row) }
                pads.frame(height:compact ? 27:48).disabled(!d.loaded)
                HStack(spacing:5) {
                    if wide { masterButton }
                    Button { session.sync(i) } label: { Text("BEAT SYNC").hardwareKey(accent,lit:session.synced && session.master != i) }.disabled(!session.pairGrids || session.trainer || session.master==i)
                    Button { session.setTempo(i,1) } label: {
                        Text("TEMPO RESET").hardwareKey(gold,lit:d.tempoHundredths==0)
                    }
                    Button { session.decks[i].keyLock.toggle();session.publish() } label: {
                        Text("MASTER TEMPO").hardwareKey(.red,lit:d.keyLock)
                    }
                }.frame(height:row).disabled(!d.loaded)
                HStack(spacing:5) {
                    if compact { cue.frame(width:side) }
                    Platter(session:session,i:i)
                        .overlay(alignment:.topLeading) {
                            if !wide {
                                Button { session.toggleShift(i) } label: {
                                    Text("SHIFT").legend(9).foregroundStyle(session.shiftDeck==i ? .red : .white)
                                        .frame(width:42,height:24).background(metal,in:RoundedRectangle(cornerRadius:4))
                                        .overlay(RoundedRectangle(cornerRadius:4).stroke(session.shiftDeck==i ? .red : .gray))
                                        .frame(width:44,height:44,alignment:.top).contentShape(Rectangle())
                                }
                                .accessibilityValue(session.shiftDeck==i ? "Clear next cue":"Off")
                                .onDisappear { if session.shiftDeck==i { session.shiftDeck=nil } }
                            }
                        }
                        .overlay(alignment:.bottomLeading) {
                            if !wide { masterButton }
                        }
                    VStack(spacing:3) {
                        HardwareFader(value:Binding(get:{ d.tempoFader },set:{
                            session.setTempo(i,1+($0-0.5)*d.range/50)
                        }),tempo:true)
                        if !session.trainer {
                            Text(d.tempoLabel).legend(11).monospacedDigit().frame(maxWidth:.infinity,minHeight:17).background(.black)
                        }
                        if !compact { cue.frame(width:side,height:side) }
                    }.frame(width:side)
                }.disabled(!d.loaded)
            }.padding(compact ? 3:8).background(face,in:RoundedRectangle(cornerRadius:7))
            .overlay(RoundedRectangle(cornerRadius:7).stroke(.white.opacity(0.12)).allowsHitTesting(false))
            .buttonStyle(.plain)
        }
    }
    private var masterButton:some View {
        let selected=session.master==i
        return Button { session.setMaster(i) } label: {
            if wide {
                HStack(spacing:2) {
                    if selected && session.masterLocked { Image(systemName:"lock.fill") }
                    Text("MASTER")
                }.hardwareKey(gold,lit:selected)
            } else {
                VStack(spacing:1) {
                    if selected && session.masterLocked { Image(systemName:"lock.fill").font(.system(size:9)) }
                    Text("MASTER").font(.system(size:8,weight:.bold))
                }.foregroundStyle(selected ? gold : .white)
                .frame(width:40,height:40).background(metal,in:Circle())
                .overlay(Circle().stroke(selected ? gold : .gray,lineWidth:2))
                .shadow(color:selected ? gold.opacity(0.45) : .black,radius:3)
                .frame(width:44,height:44).contentShape(Circle())
            }
        }.disabled(session.trainer || session.rehearsing)
        .accessibilityLabel("Master")
        .accessibilityValue(selected ? (session.masterLocked ? "Locked":"Automatic") : "Off")
    }
    private var cue:some View { DeckCue(session:session,i:i,directTouch:!wide).frame(maxWidth:.infinity,maxHeight:.infinity).aspectRatio(1,contentMode:.fit) }
    private var pads:some View {
        HStack(spacing:5) {
            ForEach(0..<8,id:\.self) { slot in
                let lit=d.cues.contains { $0.hotSlot==slot }
                let color=session.shiftDeck==i && lit ? Color.red : padColors[slot]
                Button { session.hot(i,slot:slot) } label: {
                    Text(String(UnicodeScalar(65+slot)!)).legend(13)
                        .foregroundStyle(lit ? .black : color)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .background(LinearGradient(colors:lit ? [color,color.opacity(0.8)]:[color.opacity(0.17),Color(white:0.06)],startPoint:.top,endPoint:.bottom),in:RoundedRectangle(cornerRadius:4))
                        .overlay(RoundedRectangle(cornerRadius:4).stroke(color.opacity(lit ? 1:0.42)))
                        .overlay(alignment:.bottom) { Capsule().fill(color).frame(height:3).padding(.horizontal,4).padding(.bottom,3) }
                        .shadow(color:color.opacity(lit ? 0.45:0),radius:4)
                }.accessibilityLabel((session.shiftDeck==i ? "Clear hot cue ":"Hot cue ")+String(slot+1))
                    .contextMenu { Button("Clear practice pad",role:.destructive) { session.decks[i].cues.removeAll { $0.hotSlot==slot } } }
            }
        }
    }

}

private struct Platter: View {
    @ObservedObject var session:PracticeSession
    let i:Int
    @State private var last:DragGesture.Value?
    @State private var idle:Task<Void,Never>?
    var body: some View {
        GeometryReader { g in
            let deck=session.decks[i], accent=tintFor(i), diameter=min(g.size.width,g.size.height)
            ZStack {
                Circle().fill(.black).shadow(color:.black,radius:4,y:4)
                Circle().fill(AngularGradient(colors:[.gray,.black,.white.opacity(0.6),.black,.gray,.black,.gray],center:.center)).padding(diameter*0.024)
                Circle().fill(Color(white:0.09)).padding(diameter*0.056)
                Circle().strokeBorder(Color(white:0.28),style:StrokeStyle(lineWidth:diameter*0.045,dash:[2,3])).padding(diameter*0.06)
                Circle().fill(RadialGradient(colors:[.black,Color(white:0.18),.black],center:.center,startRadius:0,endRadius:diameter*0.43)).padding(diameter*0.11)
                ForEach(0..<6,id:\.self) { ring in
                    Circle().stroke(.white.opacity(0.065)).padding(diameter*(0.12+Double(ring)*0.018))
                }
                Circle().stroke(accent.opacity(0.9),lineWidth:2).padding(diameter*0.027).shadow(color:accent,radius:4)
                Circle().fill(.black).padding(diameter*0.244)
                Circle().stroke(.white.opacity(0.32),style:StrokeStyle(lineWidth:3,dash:[1,3])).padding(diameter*0.255)
                Circle().trim(from:0,to:0.08).stroke(.white,lineWidth:4).padding(diameter*0.255)
                    .rotationEffect(.degrees(deck.position*200-104))
            }.frame(width:diameter,height:diameter).contentShape(Circle())
            .gesture(DragGesture(minimumDistance:3).onChanged { value in
                defer { last=value }
                let center=diameter/2
                func angle(_ p:CGPoint)->Double { atan2(p.y-center,p.x-center) }
                let previous=last?.location ?? value.startLocation
                guard hypot(value.location.x-center,value.location.y-center)>diameter*0.12,
                      hypot(previous.x-center,previous.y-center)>diameter*0.12 else { return }
                let delta=angle(value.location)-angle(previous)
                let dt=max(0.008,value.time.timeIntervalSince(last?.time ?? value.time))
                session.turnJog(i,radians:atan2(sin(delta),cos(delta)),elapsed:dt)
                idle?.cancel()
                guard deck.playing else { return }
                idle=Task {
                    try? await Task.sleep(for:.milliseconds(55))
                    guard !Task.isCancelled else { return }
                    session.decks[i].bend=0;session.publish()
                }
            }.onEnded { _ in release() })
            .overlay {
                DeckPlay(session:session,i:i) {
                    Image(systemName:deck.playing ? "pause.fill" : "play.fill")
                        .font(.system(size:diameter*0.145,weight:.bold))
                        .foregroundStyle(.white)
                        .frame(width:diameter*0.40,height:diameter*0.40)
                        .background(metal,in:Circle())
                        .overlay(Circle().stroke(.green.opacity(deck.playing ? 1:0.55),lineWidth:2))
                        .shadow(color:.green.opacity(deck.playing ? 0.45:0),radius:4)
                        .contentShape(Circle())
                }.buttonStyle(.plain).accessibilityLabel(deck.playing ? "Pause":"Play")
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
        }.onDisappear { if last != nil { release() } }
    }
    private func release() {
        last=nil;idle?.cancel();session.decks[i].bend=0;session.publish()
    }
}

private struct HardwareFader: View {
    @Binding var value:Double
    var tempo=false
    var body:some View {
        GeometryReader { g in
            let h=max(1,g.size.height-24)
            let fraction=min(1,max(0,tempo ? value : 1-value))
            ZStack(alignment:.top) {
                Canvas { ctx,size in
                    for n in 0...20 {
                        let width:CGFloat=n%5==0 ? 36 : (n%2==0 ? 25:15)
                        ctx.fill(Path(CGRect(x:(size.width-width)/2,y:12+Double(n)*h/20,width:width,height:n==10 ? 2:1)),with:.color(.white.opacity(n%5==0 ? 0.8:0.36)))
                    }
                }
                Capsule().fill(.black).frame(width:6).padding(.vertical,7)
                if tempo {
                    VStack { Text("−");Spacer(); Text("+") }.legend(13).frame(maxWidth:.infinity,alignment:.trailing)
                }
                RoundedRectangle(cornerRadius:3).fill(LinearGradient(colors:[.gray,.black,Color(white:0.25),.black,.gray],startPoint:.top,endPoint:.bottom))
                    .frame(width:39,height:24).overlay(Rectangle().fill(.white).frame(height:2))
                    .shadow(color:.black,radius:2,y:2).offset(y:fraction*h)
            }.frame(maxWidth:.infinity).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { drag in
                let v=min(1,max(0,(drag.location.y-12)/h))
                value=tempo ? v : 1-v
            })
            .accessibilityElement().accessibilityLabel(tempo ? "Tempo":"Channel level")
            .accessibilityValue("\(Int(value*100)) percent")
            .accessibilityAdjustableAction { value=min(1,max(0,value+($0 == .increment ? 0.01 : -0.01))) }
        }
    }
}
