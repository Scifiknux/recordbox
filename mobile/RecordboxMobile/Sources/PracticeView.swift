import SwiftUI
import AVFoundation

private let ice = Color(red:0.29,green:0.83,blue:1)
private let fire = Color(red:1,green:0.55,blue:0.31)
private let panel = Color(red:0.087,green:0.105,blue:0.133)
let padColors: [Color] = [.mint,.cyan,.blue,.purple,.pink,.red,.orange,.yellow]
func tintFor(_ i: Int) -> Color { i == 0 ? ice : fire }
func stamp(_ time: Double) -> String {
    let n = Int(abs(time))
    return String(format:"%@%02d:%02d",time<0 ? "−" : "",n/60,n%60)
}
private func number(_ x: Double) -> String { String(format:"%.1f",x) }
func deckName(_ i: Int) -> String { i == 0 ? "A" : "B" }
private enum PracticePage: Int,Identifiable {
    case loadA,loadB,studio,set,settings
    var id: Int { rawValue }
}

struct PracticeView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.scenePhase) private var phase
    @StateObject private var session = PracticeSession()
    @State private var page: PracticePage?
    @State private var focus = 0
    @State private var mixing = false
    @State private var zoomStart: Double?
    @State private var pending: Track?
    @State private var destination = 0
    let exit: () -> Void

    private func request(_ track: Track,_ i: Int) {
        if session.decks[i].playing { pending = track; destination = i }
        else { session.load(track,on:i,store:store); focus = i; mixing = false }
    }
    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > 610 && geo.size.width > geo.size.height
            let tablet = geo.size.width > 960 && geo.size.height > 600
            let dense = geo.size.height < 430
            HStack(spacing:8) {
                VStack(spacing:wide ? (dense ? 4 : 9) : 5) {
                    topBar
                    if !wide && !mixing {
                        PlayerActions(session:session,i:focus).id(focus).frame(height:39)
                        HardwareDisplay(session:session,store:store,focus:focus) { i in
                            page=i==0 ? .loadA : .loadB
                        }.id(focus)
                        .frame(height:session.trainer && session.hideWaves ? 50 : min(285,max(165,geo.size.height*0.30)))
                        .simultaneousGesture(zoomGesture)
                    } else if !session.trainer || !session.hideWaves {
                        VStack(spacing:2) {
                            ForEach(0..<2,id:\.self) { i in
                                PracticeWave(deck:session.decks[i],index:i,beats:session.zoom,blind:session.trainer) { time in
                                    session.seek(i,time,releaseLoop:true)
                                }
                                .onTapGesture { if session.decks[i].track == nil { page = i==0 ? .loadA : .loadB }; focus=i }
                            }
                        }
                        .frame(height:wide ? min(212,max(48,geo.size.height*(dense ? 0.18:0.245))) : min(330,max(90,geo.size.height-428)))
                        .simultaneousGesture(zoomGesture)
                    } else {
                        Text("MATCH BY EAR   ·   PLAY BOTH DECKS").font(.caption.bold()).foregroundStyle(.secondary)
                    }
                    if wide {
                        HStack(spacing:6) {
                            deck(0,dense:dense)
                            deck(1,dense:dense)
                        }
                    } else {
                        HardwareConsole(session:session,focus:$focus,mixing:$mixing)
                    }
                    if wide {
                        HStack(spacing:16) {
                            Text("A").foregroundStyle(tintFor(0))
                            Crossfader(session:session)
                            Text("B").foregroundStyle(tintFor(1))
                        }.font(.headline).padding(.horizontal,16)
                    }
                }
                if tablet {
                    PracticeBrowser(store:store,session:session,deck:focus,choose:request).id(focus)
                        .frame(width:285)
                }
            }.padding(.horizontal,8).padding(.vertical,dense ? 2 : 6)
        }
        .background(Color(red:0.032,green:0.041,blue:0.055).ignoresSafeArea())
        .buttonStyle(.plain)
        .sheet(item:$page) { item in
            NavigationStack {
                Group {
                    switch item {
                    case .loadA,.loadB:
                        let i = item == .loadA ? 0 : 1
                        PracticeBrowser(store:store,session:session,deck:i) { track,index in
                            page = nil
                            request(track,index)
                        }
                    case .studio: TransitionStudio(session:session)
                    case .set: SetRehearsal(session:session)
                    case .settings: PracticeSettings(session:session)
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Done") { page=nil } } }
            }
            .environmentObject(store).tint(Theme.accent).preferredColorScheme(.dark)
            .alert("Practice",isPresented:notice) { Button("OK") { session.message=nil } } message: { Text(session.message ?? "") }
        }
        .alert("Replace playing deck " + deckName(destination) + "?",isPresented:Binding(get:{ pending != nil && page == nil },set:{ if !$0 { pending=nil } }),presenting:pending) { track in
            Button("Load "+track.title,role:.destructive) { session.load(track,on:destination,store:store); focus=destination; mixing=false }
            Button("Cancel",role:.cancel) {}
        }
        .alert("Practice",isPresented:Binding(get:{ page == nil && session.message != nil },set:{ if !$0 { session.message=nil } })) {
            Button("OK") { session.message=nil }
        } message: { Text(session.message ?? "") }
        .onAppear { session.enter() }
        .onDisappear { session.leave() }
        .onChange(of:phase) { _,value in if value == .background { session.stopAll() } }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { _ in session.stopAll() }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.routeChangeNotification)) { note in
            if let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
               reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                session.stopAll(); session.route = 0
                session.message = "Audio output disconnected. Playback paused."
            }
        }
    }
    private var notice: Binding<Bool> {
        Binding(get:{ session.message != nil },set:{ if !$0 { session.message=nil } })
    }
    private var zoomGesture:some Gesture {
        MagnifyGesture().onChanged { v in
            if zoomStart == nil { zoomStart = session.zoom }
            session.zoom = min(64,max(2,(zoomStart ?? 8)/v.magnification))
        }.onEnded { _ in zoomStart = nil }
    }
    private func deck(_ i: Int,dense: Bool) -> some View {
        VStack(spacing:3) {
            let d=session.decks[i]
            Button { focus=i; page=i==0 ? .loadA : .loadB } label: {
                HStack(spacing:5) {
                    TrackArtwork(url:d.track.flatMap { store.audioURL($0) },size:dense ? 27:38)
                    Text(deckName(i)).foregroundStyle(tintFor(i))
                    Text(d.track?.title ?? "Load track").lineLimit(1)
                    Spacer(minLength:0)
                    if !session.trainer, let tempo=d.tempo { Text(number(tempo)).foregroundStyle(tintFor(i)) }
                    Text(stamp(d.position-d.duration))
                }.font(.caption.bold()).monospacedDigit()
            }
            PlayerPlate(session:session,i:i,wide:true)
        }
    }
    private var topBar: some View {
        HStack(spacing:10) {
            Menu {
                Button("Export",systemImage:"externaldrive",action:exit)
                Button("Practice",systemImage:"checkmark") {}
            } label: { HStack(spacing:5) { Text("Practice").font(.subheadline.bold()); Image(systemName:"chevron.down").font(.caption2) } }
            Spacer(minLength:0)
            if session.trainer {
                Button("Finish drill") { session.finishTrainer(); page = .studio }.font(.caption.bold()).foregroundStyle(.yellow)
            } else if session.rehearsing {
                Button("Stop · "+String(session.attempts)) { session.stopAll() }.font(.caption.bold()).foregroundStyle(.orange)
            } else {
                Text(stamp(session.elapsed)).font(.caption.monospacedDigit()).foregroundStyle(session.recording ? .red : .secondary)
            }
            Spacer(minLength:0)
            Button { session.record() } label: {
                Image(systemName:session.recording ? "stop.circle.fill" : "record.circle")
                    .foregroundStyle(.red).frame(width:30,height:32)
            }.accessibilityLabel(session.recording ? "Stop recording" : "Record mix")
            Button { page = .studio } label: { Image(systemName:"arrow.triangle.swap").frame(width:30,height:32) }.accessibilityLabel("Transitions and trainer")
            Button { page = .set } label: { Image(systemName:"music.note.list").frame(width:30,height:32) }.accessibilityLabel("Set rehearsal")
            Button { page = .settings } label: { Image(systemName:"slider.horizontal.3").frame(width:30,height:32) }.accessibilityLabel("Settings")
        }.padding(.horizontal,5)
    }
}

struct PracticeWave: View {
    let deck: PracticeDeck
    let index: Int
    let beats: Double
    let blind: Bool
    let seek: (Double) -> Void
    @State private var anchor: Double?
    private var span: Double { beats*60/(deck.bpm ?? 120) }
    var body: some View {
        GeometryReader { g in
            let color = tintFor(index)
            Canvas { ctx,size in
                let w = size.width, h = size.height, mid = h/2
                let start = deck.position-span/2
                func x(_ time: Double) -> CGFloat { (time-start)*w/span }
                func line(_ px: CGFloat,_ y: CGFloat,_ end: CGFloat,_ width: CGFloat,_ tint: Color) {
                    ctx.fill(Path(CGRect(x:px,y:y,width:width,height:end-y)),with:.color(tint))
                }
                if let a = deck.loopIn, let b = deck.loopOut { line(x(a),0,h,x(b)-x(a),.yellow.opacity(0.17)) }
                line(0,mid,mid+1,w,color.opacity(0.28))
                if let grid = deck.grid, !blind {
                    let first = Int(floor(grid.beat(at:start)))
                    for beat in first...max(first,Int(ceil(grid.beat(at:start+span)))) {
                        let px = x(grid.time(for:Double(beat)))
                        line(px,0,h,beat%4 == 0 ? 1.5 : 0.7,.white.opacity(beat%4==0 ? 0.45 : 0.16))
                        if beat%4 == 0 { line(px,0,4,7,color) }
                    }
                }
                if !deck.bins.isEmpty && deck.duration > 0 {
                    let n = max(1,Int(w/1.7))
                    for j in 0..<n {
                        let time = start+Double(j)*span/Double(n)
                        let k = Int(time/deck.duration*Double(deck.bins.count))
                        guard time>=0,deck.bins.indices.contains(k) else { continue }
                        let b = deck.bins[k], height = Double(b.peak)*mid*0.95
                        let tint = Color(red:Double(b.low)*0.8+0.18,green:Double(b.mid)*0.8+0.26,blue:Double(b.high)*0.7+0.3)
                        let px = w*Double(j)/Double(n)
                        line(px,mid-height,mid+height,1.6,tint)
                        line(px,mid-height*0.42,mid+height*0.42,1.5,color.opacity(0.64))
                    }
                }
                for cue in deck.cues {
                    let slot = cue.hotSlot
                    let tint = slot.map { padColors.indices.contains($0) ? padColors[$0] : color } ?? .white
                    line(x(cue.seconds),0,h,1.4,tint); line(x(cue.seconds),0,6,9,tint)
                }
                if let point = deck.mix { line(x(point),0,h,2,.yellow) }
                line(w/2-1,0,h,2,.white)
            }
            .background(color.opacity(0.065)).clipShape(RoundedRectangle(cornerRadius:5))
            .overlay(alignment:.leading) {
                Text(deckName(index)).font(.caption2.bold()).foregroundStyle(color).padding(5).background(.black.opacity(0.7),in:RoundedRectangle(cornerRadius:4)).padding(4)
            }
            .overlay {
                if deck.track == nil { Text("Load deck " + deckName(index)).font(.caption).foregroundStyle(color.opacity(0.85)) }
                else if deck.bins.isEmpty { Text("Preparing waveform…").font(.caption).foregroundStyle(.secondary) }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:3).onChanged { v in
                if anchor == nil { anchor = deck.position }
                seek((anchor ?? deck.position)-v.translation.width/max(1,g.size.width)*span)
            }.onEnded { _ in anchor=nil })
        }
    }
}

struct Crossfader: View {
    @ObservedObject var session: PracticeSession
    var body: some View {
        GeometryReader { g in
            let width = max(1,g.size.width-24)
            ZStack(alignment:.leading) {
                ForEach(0...20,id:\.self) { tick in
                    Rectangle().fill(tick == 0 ? ice : tick == 20 ? fire : Color.white.opacity(0.56))
                        .frame(width:1,height:tick.isMultiple(of:5) ? 23 : 14)
                        .offset(x:12+CGFloat(tick)*width/20)
                }
                Capsule().fill(.black).frame(height:6)
                RoundedRectangle(cornerRadius:3)
                    .fill(LinearGradient(colors:[.gray,.black,.gray,.black,.gray],startPoint:.leading,endPoint:.trailing))
                    .frame(width:24,height:29).shadow(color:.black,radius:3,y:2)
                    .overlay { Rectangle().frame(width:3).foregroundStyle(.white) }
                    .offset(x:session.cross*width)
            }.frame(maxHeight:.infinity).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { v in
                session.cross = min(1,max(0,(v.location.x-12)/width)); session.publish()
            })
            .onTapGesture(count:2) { session.cross = 0.5; session.publish() }
            .accessibilityElement().accessibilityLabel("Crossfader").accessibilityValue("\(Int(session.cross*100)) percent")
            .accessibilityAdjustableAction { direction in
                session.cross = min(1,max(0,session.cross+(direction == .increment ? 0.05 : -0.05))); session.publish()
            }
        }.frame(height:36)
    }
}

private struct PracticeBrowser: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var session:PracticeSession
    private var reference:Track? { session.decks[1-deck].track }
    private var links:[PracticeTransition] { session.transitions }
    let deck: Int
    let choose:(Track,Int)->Void
    @FocusState private var focused:Bool
    private var lastKey:String { "practice.lastCollection.\(deck)" }
    private var place:BrowserPlace {
        .deck(deck,collection:root ? "library" : playlist?.uuidString ?? "all")
    }
    private var scrollPlace:BrowserPlace? {
        guard restored, !suggested, !results.isEmpty else { return nil }
        if !query.isEmpty { return .deck(deck,collection:"filtered") }
        return root ? nil : place
    }
    private func rememberQuery() {
        guard restored else { return }
        let defaults=UserDefaults.standard
        if !query.isEmpty {
            defaults.set(place.collection,forKey:lastKey)
            if defaults.string(forKey:lastKey+".query") != query {
                BrowserPlace.deck(deck,collection:"filtered").saveTop(nil)
            }
        }
        defaults.set(query,forKey:lastKey+".query")
    }
    @State private var played=Set<UUID>()
    @State private var compatible=Set<UUID>()
    @State private var sort=TrackSort()
    @State private var restored=false
    @State private var root=true
    @State private var query = ""
    @State private var playlist: UUID?
    @State private var suggested = false
    @State private var results: [Track] = []
    @State private var energies = [UUID:Double]()
    @State private var matches = Set<UUID>()
    private var playlists:[Playlist] {
        store.library.playlists.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
    }
    private func open(_ id:UUID?) {
        focused=false;query="";playlist=id;root=false
        UserDefaults.standard.set(id?.uuidString ?? "all",forKey:lastKey)
        sort=place.sort();suggested=false;update()
    }
    var body: some View {
        VStack(spacing:0) {
            LibrarySearchField(query:$query,focused:$focused)
            if !root {
                HStack {
                    Button { focused=false;query="";playlist=nil;root=true;suggested=false;sort=place.sort();update() } label: { Label("Library",systemImage:"chevron.left") }
                    Spacer()
                    Button { suggested.toggle() } label: {
                        Label("Matches",systemImage:"wand.and.stars").foregroundStyle(suggested ? Theme.accent : .secondary)
                    }.disabled(reference==nil)
                }.font(.subheadline).padding(.horizontal).padding(.bottom,6)
            }
            List {
                if root {
                    if query.isEmpty {
                        Section {
                            Button { open(nil) } label: {
                                HStack { Label("All Tracks",systemImage:"waveform");Spacer();Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary) }
                                    .frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                    if !playlists.isEmpty {
                        Section {
                            ForEach(playlists) { item in
                                Button { open(item.id) } label: { LibraryPlaylistRow(item:item) }.buttonStyle(.plain)
                            }
                        } header: { if !query.isEmpty { Text("Playlists") } }
                    }
                }
                if !root || !query.isEmpty {
                    Section {
                        ForEach(Array(results.enumerated()),id:\.offset) { _,track in
                            Button { choose(track,deck) } label: {
                                HStack(spacing:8) {
                                    TrackArtwork(url:store.audioURL(track),size:44).frame(width:50,height:52)
                                    LibraryTrackDetails(track:track,compatible:compatible.contains(track.id),played:played.contains(track.id))
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).rememberRow(track.id)
                        }
                    } header: {
                        if !results.isEmpty || suggested {
                            TrackSortHeader(sort:Binding(get:{sort},set:{ value in
                                suggested=false;sort=value;place.save(value);update()
                            }),ranked:suggested)
                        }
                    }
                    if results.isEmpty && (!root || playlists.isEmpty) { Text("No matching playlists or tracks").foregroundStyle(.secondary) }
                }
            }.listStyle(.plain).scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
            .rememberList(scrollPlace,tracks:results)
        }
        .navigationTitle(root ? "Library" : store.library.playlists.first { $0.id==playlist }?.name ?? "All Tracks")
        .onAppear {
            guard !restored else { return }
            restored=true
            played=Set(session.history)
            sort=place.sort()
            let defaults=UserDefaults.standard
            let lastCollection=defaults.string(forKey:lastKey) ?? defaults.string(forKey:"library.lastCollection") ?? ""
            if lastCollection=="all" { open(nil) }
            else if let id=UUID(uuidString:lastCollection), store.library.playlists.contains(where:{ $0.id==id }) { open(id) }
            if lastCollection==place.collection {
                query=defaults.string(forKey:lastKey+".query") ?? ""
                update()
            }
        }
        .onChange(of:query) { rememberQuery();update() }
        .onChange(of:session.history) { played=Set(session.history) }
        .onChange(of:session.playingMasterKey) { updateKeys() }
        .onChange(of:playlist) { update() }.onChange(of:reference?.id) { update() }
        .onChange(of:suggested) { update() }
        .task(id: suggested) {
            guard suggested else { return }
            var values = [UUID:Double]()
            for track in results.prefix(40) + [reference].compactMap({ $0 }) {
                guard !Task.isCancelled else { return }
                guard let url = store.audioURL(track) else { continue }
                if let value = await WaveformCache.shared.practiceEnergy(url) { values[track.id]=value }
            }
            energies=values;update()
        }
    }
    private func update() {
        let library = store.library
        let tracks = playlist.flatMap { id in library.playlists.first { $0.id == id } }.map { library.tracks(in:$0) } ?? library.tracks
        var list = tracks.filter { $0.matches(query) }
        if let ref = reference {
            matches = Set(list.filter { PracticeMath.compatible(ref.preparationKey,$0.preparationKey) }.map(\.id))
            if suggested {
                let used = Set(links.filter { !$0.flagged && ($0.a==ref.id || $0.b==ref.id) }.map { $0.a==ref.id ? $0.b : $0.a })
                func score(_ t: Track) -> Double {
                    var total = matches.contains(t.id) ? 3.0 : 0
                    if used.contains(t.id) { total += 5 }
                    if let a = ref.preparationBPM,let b=t.preparationBPM,a>0,b>0 { total += max(0,3-abs(a-b)/3) }
                    if let a = energies[ref.id], let b=energies[t.id] { total += max(0,1-abs(a-b)*4) }
                    return total
                }
                list.removeAll { $0.id == ref.id }
                list.sort { score($0)>score($1) }
            }
        }
        results = suggested ? list : sort.apply(list)
        updateKeys()
    }
    private func updateKeys() {
        guard let key=session.playingMasterKey else { compatible=[];return }
        compatible=Set(results.lazy.filter { PracticeMath.compatible(key,$0.preparationKey) }.map(\.id))
    }
}

private struct TransitionStudio: View {
    @ObservedObject var session: PracticeSession
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    private func title(_ id: UUID) -> String { store.library.tracks.first { $0.id == id }?.title ?? "Missing track" }
    var body: some View {
        Form {
            Section("Mix Point Link") {
                ForEach(0..<2,id:\.self) { i in
                    let d = session.decks[i]
                    Button { session.mark(i) } label: {
                        HStack {
                            Text(i == 0 ? "A · Mark OUT" : "B · Mark IN").foregroundStyle(tintFor(i))
                            Spacer()
                            Text(d.mix.map(stamp) ?? "Unset").monospacedDigit()
                        }
                    }.disabled(!d.loaded)
                }
                Picker("Bars either side",selection:$session.bars) {
                    ForEach([4,8,16,32],id:\.self) { Text(String($0)).tag($0) }
                }
                Toggle("Automatic crossfade",isOn:$session.autoFade)
                Toggle("Repeat transition",isOn:$session.repeating)
                Button("Rehearse") { session.rehearse(); if session.rehearsing { dismiss() } }
                    .disabled(!session.pairGrids || session.decks.contains { $0.mix == nil })
                Text("Deck A starts before OUT. Deck B starts in time for IN to meet OUT. The crossfader starts on A. Mix by hand or let it move through the midpoint at the link. Both decks need a tempo.").font(.caption)
            }
            Section("Transition notes") {
                TextField("What worked? What needs another try?",text:$session.notes,axis:.vertical).lineLimit(2...5)
                Toggle("Needs practice",isOn:$session.flagged)
                Button("Save transition") { session.saveTransition() }
            }
            Section("Beatmatching trainer") {
                Toggle("Hide waveforms",isOn:$session.hideWaves)
                Button(session.trainer ? "Finish drill" : "Randomize B and hide BPM") {
                    if session.trainer { session.finishTrainer() } else { session.startTrainer(); if session.trainer { dismiss() } }
                }.disabled(!session.pairGrids)
                if !session.feedback.isEmpty { Text(session.feedback).monospacedDigit() }
                Text("Start both decks and match B to A by ear. Finish the drill to see timing and tempo differences.").font(.caption)
            }
            Section("Saved transitions") {
                ForEach(session.transitions) { item in
                    Button { session.recall(item,store:store);dismiss() } label: {
                        VStack(alignment:.leading) {
                            Text((item.flagged ? "⚑ " : "")+title(item.a)+" → "+title(item.b))
                            Text(stamp(item.out)+" / "+stamp(item.incoming)+" · "+String(item.bars)+" bars").font(.caption)
                            if !item.notes.isEmpty { Text(item.notes).font(.caption).foregroundStyle(.secondary) }
                        }
                    }.swipeActions { Button("Delete",role:.destructive) { session.persist(session.transitions.filter { $0.id != item.id }) } }
                }
            }
        }.navigationTitle("Transitions")
    }
}

private struct SetRehearsal: View {
    @ObservedObject var session: PracticeSession
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var remove: URL?
    @State private var tracks = [UUID:Track]()
    var body: some View {
        Form {
            Section("Rehearsal queue") {
                Menu("Choose playlist") {
                    ForEach(store.library.playlists) { list in Button(list.name) { session.enqueue(list,store:store) } }
                }
                LabeledContent("Elapsed",value:stamp(session.elapsed))
                if !session.queue.isEmpty {
                    LabeledContent("Queued audio",value:stamp(session.queue.reduce(0.0) { $0+(tracks[$1]?.duration ?? 0) }))
                    Text("Next · "+(session.queue.first.flatMap { tracks[$0]?.title } ?? "Unavailable"))
                    HStack {
                        ForEach(0..<2,id:\.self) { i in
                            Button("Load "+deckName(i)) { session.next(i,store:store);dismiss() }.disabled(session.decks[i].playing)
                        }
                        Spacer()
                        Button("Skip") { session.queue.removeFirst() }
                    }.buttonStyle(.bordered)
                }
            }
            Section("Performed order") {
                ForEach(session.history.indices,id:\.self) { i in
                    Text(String(i+1)+"   "+(tracks[session.history[i]]?.title ?? "Missing track"))
                }
                Button("Save order as playlist") { session.saveSet(store:store) }.disabled(session.history.isEmpty)
                Button("Start new set") { session.history = []; session.elapsed=0; for i in 0...1 { session.decks[i].played=false } }
            }
            Section("Local recordings") {
                Button(session.recording ? "Stop recording" : "Record master output") { session.record() }
                Text("Stereo CAF · about 23 MB per minute at 48 kHz. Swipe to delete or use Share to save to Files.").font(.caption)
                ForEach(session.recordings,id:\.self) { url in
                    ShareLink(item:url) { Label(url.lastPathComponent,systemImage:"square.and.arrow.up").lineLimit(1) }
                        .swipeActions { Button("Delete",role:.destructive) { remove=url } }
                }
            }
        }
        .navigationTitle("Set rehearsal")
        .onAppear { tracks = Dictionary(store.library.tracks.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a }) }
        .alert("Delete recording?",isPresented:Binding(get:{ remove != nil },set:{ if !$0 { remove=nil } }),presenting:remove) { url in
            Button("Delete",role:.destructive) {
                do { try FileManager.default.removeItem(at:url);session.refreshRecordings() }
                catch { session.message=error.localizedDescription }
            }
            Button("Cancel",role:.cancel) {}
        }
    }
}

private struct PracticeSettings: View {
    @EnvironmentObject private var store: LibraryStore
    @ObservedObject var session: PracticeSession
    var body: some View {
        Form {
            Section("Monitor routing") {
                Picker("Output",selection:Binding(get:{session.route},set:{session.changeRoute($0)})) {
                    Text("Stereo master").tag(0)
                    Text("DJ splitter · L master / R cue").tag(1)
                    Text("USB · 1–2 master / 3–4 cue").tag(2)
                }.pickerStyle(.inline)
                Text("Changing outputs stops playback and recording. Start at low volume. Split mode sends two mono mixes. USB mode requires four output channels.").font(.caption)
                ForEach(0..<2,id:\.self) { i in
                    Toggle("Monitor deck "+deckName(i),isOn:$session.decks[i].monitor)
                        .disabled(session.route==0).onChange(of:session.decks[i].monitor) { session.publish() }
                }
                Slider(value:$session.monitor,in:0...1) { Text("Cue level") }.disabled(session.route==0)
            }
            Section("Practice aids") {
                Toggle("Master beat haptics",isOn:$session.haptics)
                Toggle("Master metronome",isOn:$session.click)
                Slider(value:$session.zoom,in:2...64) { Text("Visible beats") }
                Text("Pinch waveforms to zoom. Drag the overview to seek. Hold a pad to clear it. Drag the filter dial and tap to reset. Tap CUE while playing to return, or hold it at the cue to preview.").font(.caption)
            }
            Section {
                ForEach(0..<2,id:\.self) { i in
                    Button("Save practice cues · Deck "+deckName(i)) { session.saveCues(i,store:store,mixOnly:false) }
                        .disabled(!session.decks[i].loaded)
                    Button("Save mix point · Deck "+deckName(i)) { session.saveCues(i,store:store,mixOnly:true) }
                        .disabled(session.decks[i].mix == nil)
                }
            } footer: { Text("Saving practice cues replaces the track’s library cue list.") }
            Section("MIDI input") {
                Button(session.midiCount == 0 ? "Connect MIDI controllers" : "Disconnect · "+String(session.midiCount)+" inputs") {
                    session.midi(session.midiCount == 0)
                }
                Text("Channels 1 and 2 control A and B. Notes 36–39 trigger play, cue, loop and sync. Notes 40–47 trigger pads A–H. CC 7 controls volume, 10 crossfader, 16–18 low/mid/high, 19 filter, 20 tempo, 21 low mid, 22 high mid, 23 compressor.").font(.caption)
            }
            Section("Audio status") {
                LabeledContent("Buffers missing audio",value:String(session.gaps))
                LabeledContent("Buffers above limiter threshold",value:String(session.limitedBuffers))
                Text("Counts since entering Practice. Missing audio can cause gaps. The limiter reduces loud peaks before output.").font(.caption)
            }
        }.navigationTitle("Practice settings")
    }
}
