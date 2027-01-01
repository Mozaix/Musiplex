import SwiftUI
import UIKit

/// The whole StandBy screen: two sides, each a stack you swipe up and down. Tap for the buttons, hold a side to
/// change what it shows.
struct StandByView: View {
    @Environment(PhoneModel.self) private var model
    @State private var standBy = StandBy.shared
    @State private var buttons = false
    @State private var scrubbing = false
    @State private var hide: Task<Void, Never>?

    var body: some View {
        let s = standBy.settings, state = model.session.state, track = model.currentTrack, store = LyricsStore.shared
        // While they're being looked up, it's worth waiting for them.
        let lyrics = !(store.trackID == track?.id && [.none, .offline].contains(store.status))
        let drawn = StandBySettings.drawn(left: s.at(.left), right: s.at(.right), song: track != nil, lyrics: lyrics)
        let wide = s.left.isEmpty || s.right.isEmpty
        TimelineView(.everyMinute) { now in
            let minute = Calendar.current.component(.minute, from: now.date)
            ZStack {
                if s.glow, !standBy.saving { StandByGlow(id: state.currentID) }
                GeometryReader { geo in
                    // The iPad held upright has one above the other.
                    let tall = geo.size.height > geo.size.width
                    let size = CGSize(width: wide || tall ? geo.size.width : geo.size.width / 2,
                                      height: wide || !tall ? geo.size.height : geo.size.height / 2)
                    (tall ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))) {
                        ForEach(StandBySide.allCases.filter { !s[$0].isEmpty }, id: \.self) { side in
                            StandByStack(side: side, wide: wide, tall: tall, song: track != nil, lyrics: lyrics,
                                         here: side == .left ? drawn.left : drawn.right, other: side == .left ? drawn.right : drawn.left,
                                         dots: buttons, scrubbing: $scrubbing)
                                .frame(width: size.width, height: size.height)
                        }
                    }
                }
                // Nothing stays in the very same place all night.
                .offset(x: CGFloat([0, 3, 5, 3, 0, -3, -5, -3][minute % 8]), y: CGFloat([0, 2, 0, -2][minute % 4]))
                .simultaneousGesture(TapGesture().onEnded { showButtons(!buttons) })
                if buttons { overlay.transition(.opacity) }
            }
            .modifier(NightRed(on: s.isRed(hour: Calendar.current.component(.hour, from: now.date))))
        }
        .background(Color.black.ignoresSafeArea())
        .persistentSystemOverlays(.hidden)
        .statusBarHidden()
        .onAppear { showButtons(true) }                   // for a moment, so it's clear they're there
        .task(id: "\(track?.id ?? "") \(s.left.contains(.lyrics) || s.right.contains(.lyrics))") {
            if s.left.contains(.lyrics) || s.right.contains(.lyrics) { LyricsStore.shared.load(track) }
        }
    }

    private func showButtons(_ on: Bool) {
        hide?.cancel()
        withAnimation(.easeOut(duration: 0.25)) { buttons = on }
        guard on else { return }
        hide = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.5)) { buttons = false } }
        }
    }

    private var overlay: some View {
        let state = model.session.state
        return VStack {
            HStack {
                if let level = standBy.level {
                    Label("\(Int((level * 100).rounded()))%", systemImage: standBy.charging ? "bolt.fill" : "battery.100percent")
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(.black.opacity(0.82), in: Capsule())
                }
                Spacer()
                Button { standBy.close() } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .bold))
                        .frame(width: 44, height: 44).background(.black.opacity(0.82), in: Circle()).contentShape(Circle())
                }
                .accessibilityLabel("Close StandBy")
            }
            Spacer()
            if model.currentTrack != nil {
                HStack(spacing: 6) {
                    button("backward.fill", "Previous") { model.send("prev") }
                    button(state.isPlaying ? "pause.fill" : "play.fill", state.isPlaying ? "Pause" : "Play") { model.send("toggle") }
                    button("forward.fill", "Next") { model.send("next") }
                }
                .padding(.horizontal, 12).padding(.vertical, 2)
                .background(.black.opacity(0.82), in: Capsule())
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.vertical, 14).padding(.horizontal, standBy.inset)
    }

    private func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button { action(); showButtons(true) } label: {
            Image(systemName: symbol).font(.system(size: 19, weight: .semibold)).frame(width: 48, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }
}

/// One side. Only the one you see does anything; the ones above and below keep still.
private struct StandByStack: View {
    let side: StandBySide, wide: Bool, tall: Bool
    let song: Bool, lyrics: Bool
    /// What's drawn here and on the other side (see StandBySettings.drawn).
    let here: StandByPart?, other: StandByPart?
    let dots: Bool
    @Binding var scrubbing: Bool
    @State private var standBy = StandBy.shared
    /// The page in view, counted from the top.
    @State private var at = 0
    @State private var moved = false
    /// On its way to a part picked in the menu or in Settings.
    @State private var going = false
    @State private var settle: Task<Void, Never>?
    @State private var calm: Task<Void, Never>?

    var body: some View {
        let parts = standBy.settings[side], current = standBy.settings.at(side), inset = standBy.inset
        GeometryReader { geo in
            ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(parts) { part in
                        let on = part == current
                        StandByTile(part: on ? here ?? part : StandBySettings.drawn(part, beside: other, song: song, lyrics: lyrics),
                                    wide: wide, still: !on, scrubbing: { scrubbing = $0 })
                            .padding(.leading, wide || tall || side == .left ? inset + 5 : 12)
                            .padding(.trailing, wide || tall || side == .right ? inset + 5 : 12)
                            .padding(.vertical, 22)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .contentShape(Rectangle())
                            .contextMenu { menu(part, parts) }
                            .accessibilityHidden(!on)
                    }
                }
                .onGeometryChange(for: Int.self) { p in
                    Int((-p.frame(in: .scrollView).minY / max(geo.size.height, 1)).rounded())
                } action: { at = $0; settled() }
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollDisabled(scrubbing || parts.count < 2)
            .onAppear { go(proxy, current, slide: false) }
            .onChange(of: geo.size) { _, _ in go(proxy, current, slide: false) }          // the iPad was turned
            .onChange(of: current) { _, part in
                if parts.firstIndex(where: { $0 == part }) != at { go(proxy, part, slide: true) }
            }
            .onChange(of: parts) { _, _ in go(proxy, current, slide: false) }
            }
        }
        .overlay(alignment: side == .left && !tall ? .leading : .trailing) {
            if parts.count > 1, dots || moved {
                VStack(spacing: 6) {
                    ForEach(parts) { Circle().fill(.white.opacity($0 == current ? 1 : 0.35)).frame(width: 6, height: 6) }
                }
                .padding(.horizontal, max(inset - 9, 6))
                .transition(.opacity)
                .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(side == .left ? "Left side" : "Right side")
    }

    /// Only where a swipe came to rest counts, not the places on its way there.
    private func settled() {
        guard !going else { return }
        settle?.cancel()
        settle = Task {
            try? await Task.sleep(for: .milliseconds(150))
            let parts = standBy.settings[side]
            guard !Task.isCancelled, !going, parts.indices.contains(at), parts[at] != standBy.settings.at(side) else { return }
            standBy.settings.go(side, parts[at])
            showDots()
        }
    }

    private func go(_ proxy: ScrollViewProxy, _ part: StandByPart?, slide: Bool) {
        guard let part else { return }
        settle?.cancel()
        going = true
        settle = Task {
            await Task.yield()                              // (a part just added has to be there first)
            if slide { withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(part.id, anchor: .top) } } else { proxy.scrollTo(part.id, anchor: .top) }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            if at != standBy.settings[side].firstIndex(of: part) { proxy.scrollTo(part.id, anchor: .top) }
            await Task.yield()
            going = false
        }
    }

    private func showDots() {
        calm?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { moved = true }
        calm = Task {
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.4)) { moved = false } }
        }
    }

    /// Hold a side to change it, without going to Settings.
    @ViewBuilder private func menu(_ part: StandByPart, _ parts: [StandByPart]) -> some View {
        Picker("Show here", selection: Binding(get: { part }, set: { standBy.settings.show(side, $0) })) {
            ForEach(StandByPart.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
        }
        if wide {
            Menu("Add Another Side", systemImage: "rectangle.split.2x1") {
                ForEach(StandByPart.allCases.filter { $0 != part }) { p in
                    Button(p.title, systemImage: p.symbol) { standBy.settings.show(side.other, p) }
                }
            }
        }
        if parts.count > 1 || !wide {
            Button(parts.count > 1 ? "Remove \(part.title)" : "Remove This Side", systemImage: "minus.circle") { standBy.settings.remove(side, part) }
        }
    }
}

/// Everything in dark red, and dimmer.
private struct NightRed: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on {
            content
                .background(Color.black.ignoresSafeArea())          // black stays black under the red
                .grayscale(1)
                .overlay { Color(red: 0.75, green: 0.06, blue: 0.03).blendMode(.multiply).allowsHitTesting(false).ignoresSafeArea() }
                .compositingGroup()
        } else {
            content                                                 // by day, no second pass over the whole screen
        }
    }
}

/// The cover's colors as soft light behind everything, in every look.
private struct StandByGlow: View {
    let id: String?
    @State private var image: PlatformImage?
    var body: some View {
        ZStack {
            if let image { Image(platform: image).resizable().transition(.opacity).id(ObjectIdentifier(image)) }
        }
        .opacity(0.55)
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .task(id: id) {
            let next = await ArtCache.shared.glow(id, warm: false)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.8)) { image = next }
        }
    }
}

/// One thing on one side, also drawn small in Settings (`live` false: nothing can be pressed there).
struct StandByTile: View {
    @Environment(PhoneModel.self) private var model
    let part: StandByPart
    /// It has the whole screen.
    var wide = false
    var live = true
    /// Out of sight, above or below the one that shows.
    var still = false
    /// The song's bar is being dragged (the pages keep still then).
    var scrubbing: (Bool) -> Void = { _ in }
    @State private var colors: [Color]?

    private var settings: StandBySettings { StandBy.shared.settings }
    private var saving: Bool { StandBy.shared.saving }

    /// The clock's colors (two, for the big one).
    private var tint: [Color] {
        if live, settings.isRed(hour: Calendar.current.component(.hour, from: .now)) { return [.white, .white.opacity(0.7)] }
        return switch settings.tint {
        case .cover: colors ?? [.white, .white]
        case .white: [.white, .white]
        case .look: [Theme.accent, Theme.accent2]
        case .orange: [.orange, .red]
        case .yellow: [.yellow, .orange]
        case .green: [.green, .mint]
        case .blue: [.cyan, .blue]
        case .pink: [.pink, .purple]
        }
    }

    var body: some View {
        let track = model.currentTrack, state = model.session.state
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let k = max(1, min(w / (wide ? 760 : 380), h / 370))           // larger on the iPad
            let moves = state.isPlaying && !still
            Group {
                switch part {
                case .clock: clock(w, h)
                case .cover, .record:
                    VStack(spacing: 10 * k) {
                        Group {
                            if part == .record { RecordView(id: track?.id, playing: moves && !saving, vinyl: true) }
                            else { ArtworkView(id: track?.id, radius: settings.cover == .square ? 0 : settings.cover == .circle ? 1000 : 14 * k) }
                        }
                        .aspectRatio(1, contentMode: .fit)
                        if settings.names {
                            VStack(spacing: 1) {
                                Text(track?.title ?? "").font(.system(size: 19 * k, weight: .bold))
                                Text(track?.artist ?? "").font(.system(size: 15 * k)).foregroundStyle(.white.opacity(0.65))
                            }
                            .lineLimit(1)
                        }
                    }
                case .lyrics:
                    LyricsView(track: track, position: { model.session.livePosition }, playing: moves,
                               onSeek: { _ in }, fontSize: (wide ? 36 : 27) * k * settings.lyrics.factor, calm: true, rate: state.rate ?? 1)
                        .allowsHitTesting(false)            // a tap here is for the buttons, not a jump in the song
                case .song: song(track, state, k)
                case .next: next(state, k)
                case .notices: StandByNotices(k: k, rows: max(2, Int((h - 40 * k) / (62 * k))))
                case .visualizer:
                    VStack(spacing: 14 * k) {
                        if live {
                            VisualizerView(playing: moves, bars: wide ? 40 : 20, colors: tint, fps: saving ? 4 : 20, listens: moves && !saving)
                                .frame(height: h * 0.6)
                        } else { bars.frame(height: h * 0.6) }
                        Text([track?.title, track?.artist].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 17 * k, weight: .semibold)).lineLimit(1)
                    }
                case .calendar: StandByCalendar(tint: tint[0], size: min(w / 7.4, h / 8))
                case .battery: battery(min(w, h) * 0.72)
                }
            }
            .frame(width: w, height: h)
        }
        .task(id: track?.id) { colors = await ArtCache.shared.palette(track?.id) }
    }

    // MARK: Clock

    @ViewBuilder private func clock(_ w: CGFloat, _ h: CGFloat) -> some View {
        switch settings.clock {
        case .digital:
            TimelineView(.everyMinute) { c in
                VStack(spacing: 0) {
                    Text(Self.time(c.date).joined(separator: ":"))
                        .font(type(min(w * 0.46, h * 0.72), .semibold))
                        .lineLimit(1).minimumScaleFactor(0.4)
                        .foregroundStyle(LinearGradient(colors: tint, startPoint: .topLeading, endPoint: .bottomTrailing))
                    date(c.date, (wide ? 26 : 19) * max(1, h / 370))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(c.date.formatted(date: .complete, time: .shortened))
            }
        case .stacked:
            TimelineView(.everyMinute) { c in
                let t = Self.time(c.date), size = min(h * 0.58, w * 0.62)
                Group {
                    if wide {
                        HStack(spacing: size * 0.18) { big(t[0], size * 1.35, tint[0]); big(t[1], size * 1.35, tint[1]) }
                    } else {
                        VStack(spacing: -size * 0.2) { big(t[0], size, tint[0]); big(t[1], size, tint[1]) }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(c.date.formatted(date: .omitted, time: .shortened))
            }
        case .analog:
            // Without the second hand there's one thing to draw a minute, not sixty.
            if settings.seconds, !saving, !still, live {
                TimelineView(.periodic(from: .now, by: 1)) { c in dial(c.date, seconds: true) }
            } else {
                TimelineView(.everyMinute) { c in dial(c.date, seconds: false) }
            }
        }
    }

    private func dial(_ d: Date, seconds: Bool) -> some View {
        StandByDial(date: d, tint: tint[0], seconds: seconds, design: design).aspectRatio(1, contentMode: .fit)
            .accessibilityLabel(d.formatted(date: .omitted, time: .shortened))
    }

    private var design: Font.Design {
        switch settings.face { case .rounded, .thin: .rounded; case .plain: .default; case .serif: .serif; case .mono: .monospaced }
    }
    private func type(_ size: CGFloat, _ weight: Font.Weight) -> Font {
        .system(size: size, weight: settings.face == .thin ? .thin : weight, design: design).monospacedDigit()
    }

    private func big(_ text: String, _ size: CGFloat, _ color: Color) -> some View {
        Text(text).font(type(size, .heavy))
            .lineLimit(1).minimumScaleFactor(0.5).foregroundStyle(color)
    }

    private func date(_ d: Date, _ size: CGFloat) -> some View {
        Text(d.formatted(.dateTime.weekday(.wide).month(.wide).day())).font(.system(size: size, weight: .medium, design: design))
            .foregroundStyle(.white.opacity(0.65)).lineLimit(1).minimumScaleFactor(0.6)
    }

    /// Hour and minute the way this iPhone writes them (12 or 24 hours), without AM or PM.
    static func time(_ d: Date) -> [String] {
        let day = Locale.current.hourCycle == .zeroToTwentyThree || Locale.current.hourCycle == .oneToTwentyFour
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        let hour = c.hour ?? 0
        return [day ? String(format: "%02d", hour) : "\(hour % 12 == 0 ? 12 : hour % 12)", String(format: "%02d", c.minute ?? 0)]
    }

    // MARK: Song

    private func song(_ track: Track?, _ state: SessionState, _ k: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 18 * k) {
            HStack(spacing: 16) {
                ArtworkView(id: track?.id, radius: 12).frame(width: 92 * k, height: 92 * k)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track?.title ?? "").font(.system(size: 24 * k, weight: .bold)).lineLimit(2).minimumScaleFactor(0.75)
                    Text(track?.artist ?? "").font(.system(size: 17 * k)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            ScrubBar(duration: track?.duration ?? 0, position: { model.session.livePosition },
                     onSeek: { model.send("seek", value: $0) }, showTimes: !saving, playing: state.isPlaying && !still,
                     every: saving ? 10 : 1, onDrag: scrubbing)
            HStack {
                Spacer()
                control("backward.fill", "Previous", 30 * k) { model.send("prev") }
                Spacer()
                control(state.isPlaying ? "pause.fill" : "play.fill", state.isPlaying ? "Pause" : "Play", 44 * k) { model.send("toggle") }
                Spacer()
                control("forward.fill", "Next", 30 * k) { model.send("next") }
                Spacer()
            }
        }
        .frame(maxWidth: 480 * k)
        .allowsHitTesting(live)
    }

    private func control(_ symbol: String, _ label: String, _ size: CGFloat, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold)).frame(width: size * 1.6 + 20, height: size + 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func next(_ state: SessionState, _ k: CGFloat) -> some View {
        let ids = Array(state.queue.enumerated().dropFirst(state.index + 1).prefix(4))
        return VStack(alignment: .leading, spacing: 12 * k) {
            Text(ids.isEmpty ? "Nothing Next" : "Up Next").font(.system(size: 17 * k, weight: .bold)).foregroundStyle(.white.opacity(0.65))
            ForEach(ids, id: \.offset) { index, id in
                if let t = model.track(id) {
                    Button { model.send(Command(action: "jump", index: index)) } label: {
                        HStack(spacing: 12 * k) {
                            ArtworkView(id: id, radius: 7).frame(width: 50 * k, height: 50 * k)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(t.title).font(.system(size: 18 * k, weight: .semibold)).lineLimit(1)
                                Text(t.artist).font(.system(size: 14 * k)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: 480 * k, alignment: .leading)
        .allowsHitTesting(live)
    }

    /// The visualizer's picture in Settings.
    private var bars: some View {
        GeometryReader { geo in
            HStack(spacing: 4) {
                ForEach(0..<20, id: \.self) { i in
                    Capsule().fill(LinearGradient(colors: tint, startPoint: .bottom, endPoint: .top))
                        .frame(height: geo.size.height * (0.35 + 0.3 * abs(sin(Double(i) * 0.9))))
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    // MARK: Battery

    private func battery(_ size: CGFloat) -> some View {
        let level = StandBy.shared.level, charging = StandBy.shared.charging
        return ZStack {
            Circle().stroke(.white.opacity(0.14), lineWidth: size * 0.08)
            Circle().trim(from: 0, to: level ?? 0)
                .stroke(charging || (level ?? 1) > 0.2 ? Color.green : .red, style: StrokeStyle(lineWidth: size * 0.08, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 2) {
                Image(systemName: charging ? "bolt.fill" : StandBy.pad ? "ipad" : "iphone").font(.system(size: size * 0.13)).foregroundStyle(.green)
                Text(level.map { "\(Int(($0 * 100).rounded()))%" } ?? "–")
                    .font(.system(size: size * 0.25, weight: .semibold, design: .rounded).monospacedDigit())
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery \(Int((level ?? 0) * 100)) percent\(charging ? ", charging" : "")")
    }
}

/// A clock with hands.
private struct StandByDial: View {
    let date: Date, tint: Color
    var seconds = true
    var design = Font.Design.rounded
    var body: some View {
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        let s = seconds ? Double(c.second ?? 0) : 0, m = Double(c.minute ?? 0) + s / 60, h = Double((c.hour ?? 0) % 12) + m / 60
        Canvas { g, size in
            let r = min(size.width, size.height) / 2, mid = CGPoint(x: size.width / 2, y: size.height / 2)
            func at(_ turn: Double, _ far: Double) -> CGPoint {
                CGPoint(x: mid.x + sin(turn * 2 * .pi) * r * far, y: mid.y - cos(turn * 2 * .pi) * r * far)
            }
            func line(_ turn: Double, _ from: Double, _ to: Double, _ width: Double, _ color: Color) {
                var p = Path(); p.move(to: at(turn, from)); p.addLine(to: at(turn, to))
                g.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: r * width, lineCap: .round))
            }
            for i in 0..<60 {
                let hour = i % 5 == 0
                line(Double(i) / 60, hour ? 0.86 : 0.93, 0.97, hour ? 0.028 : 0.012, .white.opacity(hour ? 0.9 : 0.35))
            }
            for n in 1...12 {
                g.draw(Text("\(n)").font(.system(size: r * 0.17, weight: .semibold, design: design)).foregroundStyle(.white), at: at(Double(n) / 12, 0.7))
            }
            line(h / 12, 0, 0.48, 0.065, .white)
            line(m / 60, 0, 0.8, 0.045, .white)
            if seconds { line(s / 60, -0.14, 0.86, 0.016, tint) }
            g.fill(Path(ellipseIn: CGRect(x: mid.x - r * 0.045, y: mid.y - r * 0.045, width: r * 0.09, height: r * 0.09)), with: .color(tint))
        }
    }
}

/// This month, with today marked.
private struct StandByCalendar: View {
    let tint: Color, size: CGFloat
    var body: some View {
        TimelineView(.everyMinute) { c in
            let cal = Calendar.current, today = cal.component(.day, from: c.date)
            let first = cal.date(from: cal.dateComponents([.year, .month], from: c.date)) ?? c.date
            let days = cal.range(of: .day, in: .month, for: c.date)?.count ?? 30
            let gap = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
            let names = (0..<7).map { cal.veryShortStandaloneWeekdaySymbols[($0 + cal.firstWeekday - 1) % 7] }
            VStack(spacing: 0) {
                Text(c.date.formatted(.dateTime.month(.wide).year())).font(.system(size: size * 0.52, weight: .bold, design: .rounded))
                    .foregroundStyle(tint).frame(height: size)
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { Text(names[$0]).frame(width: size, height: size * 0.8).foregroundStyle(.white.opacity(0.5)) }
                }
                ForEach(0..<((gap + days + 6) / 7), id: \.self) { week in
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { d in
                            let day = week * 7 + d - gap + 1
                            Text(day >= 1 && day <= days ? "\(day)" : "")
                                .foregroundStyle(day == today ? .black : .white)
                                .frame(width: size, height: size)
                                .background { if day == today { Circle().fill(tint).padding(size * 0.06) } }
                        }
                    }
                }
            }
            .font(.system(size: size * 0.44, weight: .medium, design: .rounded).monospacedDigit())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(c.date.formatted(date: .complete, time: .omitted))
        }
    }
}

/// What Musiplex has to tell you. Apps can't read other apps' notifications; iOS shows those over StandBy by itself.
private struct StandByNotices: View {
    @Environment(PhoneModel.self) private var model
    let k: CGFloat, rows: Int
    private struct Note: Identifiable { let id: String, symbol: String, color: Color, title: String, line: String }

    private var notes: [Note] {
        var out: [Note] = []
        if let ends = AppExpiry.mine, ends.timeIntervalSinceNow < 2 * 86400 {
            out.append(Note(id: "ends", symbol: "exclamationmark.triangle.fill", color: .orange, title: "Refresh Musiplex soon", line: "Works until \(AppExpiry.line(ends))"))
        }
        if !model.isLinked {
            out.append(Note(id: "link", symbol: "wifi.slash", color: .gray, title: "Not connected", line: "Playing what's on this \(StandBy.device)"))
        }
        let busy = model.downloads.progress.count, waiting = model.floaters.pending + model.floating.count
        if busy > 0 {
            out.append(Note(id: "down", symbol: "arrow.down.circle.fill", color: .blue, title: "Downloading \(busy) song\(busy == 1 ? "" : "s")", line: "To this \(StandBy.device)"))
        }
        if waiting > 0 {
            out.append(Note(id: "float", symbol: "tray.and.arrow.down.fill", color: .purple, title: "\(waiting) song\(waiting == 1 ? "" : "s") in Floaters", line: "Waiting for a playlist"))
        }
        for v in model.history.prefix(max(0, rows - out.count)) {
            out.append(Note(id: "v\(v.number)", symbol: "music.note.list", color: .green, title: v.summary,
                            line: "\(v.source) · \(v.date.formatted(.relative(presentation: .named)))"))
        }
        return Array(out.prefix(rows))
    }

    var body: some View {
        let notes = notes
        VStack(alignment: .leading, spacing: 12 * k) {
            Text(notes.isEmpty ? "No Notifications" : "From Musiplex").font(.system(size: 17 * k, weight: .bold)).foregroundStyle(.white.opacity(0.65))
            ForEach(notes) { n in
                HStack(spacing: 12 * k) {
                    Image(systemName: n.symbol).font(.system(size: 18 * k, weight: .semibold)).foregroundStyle(n.color)
                        .frame(width: 42 * k, height: 42 * k).background(n.color.opacity(0.18), in: RoundedRectangle(cornerRadius: 10 * k, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(n.title).font(.system(size: 17 * k, weight: .semibold)).lineLimit(1)
                        Text(n.line).font(.system(size: 14 * k)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: 480 * k, alignment: .leading)
    }
}

// MARK: - Settings

/// StandBy in Settings: on or off, and the way to everything else.
struct StandBySection: View {
    @State private var standBy = StandBy.shared
    @State private var editing = false

    var body: some View {
        Section {
            Toggle("StandBy", isOn: $standBy.settings.on)
            Button { standBy.show() } label: { Label("Show It Now", systemImage: "play.rectangle") }
            Button { editing = true } label: { Label("Customize StandBy", systemImage: StandBy.symbol) }
                .sheet(isPresented: $editing) { StandBySheet() }
            ScreenOnGuide()
        } header: {
            Text("StandBy")
        } footer: {
            Text(StandBy.pad
                 ? "A clock, the album cover, lyrics and more, across the whole screen. Tap the StandBy button at the top of Musiplex or in the player. It also opens by itself when your iPad is charging and nobody has touched it for a minute."
                 : "With Musiplex open, charge your iPhone on its side and it turns into a clock, the album cover, lyrics and more. Not charging? Tap the StandBy button in the player or in the menu. When the iPhone is locked, Apple's own StandBy shows instead.")
        }
    }
}

/// How to keep the screen from turning off. StandBy does it by itself; Low Power Mode and Auto-Lock are iOS's own
/// settings, which no app can change, so here's where they are.
struct ScreenOnGuide: View {
    @State private var standBy = StandBy.shared
    @State private var open = false

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 12) {
                Text("StandBy keeps the screen on by itself, charging or not, without you touching it. If your screen still turns off, check these two in the \(StandBy.device)'s Settings app:")
                step(1, "Turn off Low Power Mode", "Settings › Battery (then Power Mode, if it's there) › Low Power Mode off. While it's on, the \(StandBy.device) locks after 30 seconds and Auto‑Lock can't be changed.")
                step(2, "Set Auto‑Lock to Never", "Settings › Display & Brightness › Auto‑Lock › Never. This counts for every app, so lock the \(StandBy.device) with the \(StandBy.pad ? "top" : "side") button when you're done.")
                Text("Without a charger, a screen that stays on uses the battery faster. Save Battery, in Customize StandBy, keeps that as low as it goes.").foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .padding(.vertical, 6)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Label("Keep the Screen On", systemImage: "sun.max")
                if standBy.lowPower {
                    Label("Low Power Mode is on, so the screen may turn off", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
        }
    }

    private func step(_ n: Int, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)").font(.footnote.bold()).frame(width: 24, height: 24).background(Theme.accent.opacity(0.25), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(text).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct StandBySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var standBy = StandBy.shared

    var body: some View {
        let s = standBy.settings
        NavigationStack {
            Form {
                Section {
                    StandByPreview(left: s.at(.left), right: s.at(.right)).listRowInsets(EdgeInsets())
                    Button { standBy.show() } label: { Label("Show It Now", systemImage: "play.rectangle") }
                } footer: {
                    Text("Swipe up or down on a side for the next thing in it. Tap for the buttons. Hold a side to change it. Nothing playing, or a song without lyrics? That side shows a clock or something else until there is.")
                }
                stack(.left)
                stack(.right)
                Section {
                    Button { withAnimation { standBy.settings.swapSides() } } label: { Label("Swap Sides", systemImage: "arrow.left.arrow.right") }
                    Button { withAnimation { back() } } label: { Label("Back to the Standard Sides", systemImage: "arrow.uturn.backward") }
                        .disabled(s.left == StandBySettings.startLeft && s.right == StandBySettings.startRight)
                }
                Section("Clock") {
                    Picker("Style", selection: $standBy.settings.clock) {
                        ForEach(StandBySettings.Clock.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Type", selection: $standBy.settings.face) {
                        ForEach(StandBySettings.Face.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Color", selection: $standBy.settings.tint) {
                        ForEach(StandBySettings.Tint.allCases) { Text($0.title).tag($0) }
                    }
                    if s.clock == .analog { Toggle("Second hand", isOn: $standBy.settings.seconds) }
                }
                Section("Cover & Lyrics") {
                    Picker("Cover", selection: $standBy.settings.cover) {
                        ForEach(StandBySettings.Cover.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Song's name under the cover", isOn: $standBy.settings.names)
                    Picker("Lyrics size", selection: $standBy.settings.lyrics) {
                        ForEach(StandBySettings.Size.allCases) { Text($0.title).tag($0) }
                    }
                }
                Section {
                    Picker("Save battery", selection: $standBy.settings.saver) {
                        ForEach(StandBySettings.Saver.allCases) { Text($0.title).tag($0) }
                    }
                } header: {
                    Text("Battery")
                } footer: {
                    Text("Dims the screen after 20 seconds without a touch, and stops what moves by itself: the record, the second hand, the glow. It's always on in Low Power Mode. Musiplex also talks to your server less while StandBy shows.")
                }
                Section {
                    Picker("Red and dim", selection: $standBy.settings.night) {
                        ForEach(StandBySettings.Night.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Glow from the album cover", isOn: $standBy.settings.glow)
                } header: {
                    Text("Background & Night")
                } footer: {
                    Text(StandBy.pad ? "Red light is easier on your eyes in a dark room."
                         : "Red light is easier on your eyes in a dark room. Without the glow the background is pure black, and there the iPhone's screen turns its pixels off.")
                }
                Section {
                    Toggle(StandBy.pad ? "Open by itself while charging" : "Open when charging on its side", isOn: $standBy.settings.opens)
                }
                Section { ScreenOnGuide() }
            }
            .navigationTitle("StandBy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .looked()
    }

    /// What's on a side, in its order.
    private func stack(_ side: StandBySide) -> some View {
        let parts = standBy.settings[side], here = standBy.settings.at(side)
        return Section {
            ForEach(parts) { part in
                Button { standBy.settings.go(side, part) } label: {
                    HStack {
                        Label(part.title, systemImage: part.symbol)
                        Spacer()
                        if part == here { Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(Theme.accent) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(part == here ? .isSelected : [])
            }
            .onMove { from, to in standBy.settings[side].move(fromOffsets: from, toOffset: to) }
            .onDelete { gone in for p in gone.map({ parts[$0] }) { withAnimation { standBy.settings.remove(side, p) } } }
            let more = StandByPart.allCases.filter { !parts.contains($0) }
            if !more.isEmpty {
                Menu {
                    ForEach(more) { p in Button(p.title, systemImage: p.symbol) { withAnimation { standBy.settings[side].append(p) } } }
                } label: { Label("Add", systemImage: "plus") }
            }
        } header: {
            Text(side == .left ? "Left Side" : "Right Side")
        } footer: {
            if side == .right {
                Text("Top to bottom, the way you swipe. Edit moves and removes them. A side with nothing in it leaves the whole screen to the other.")
            }
        }
    }

    private func back() {
        standBy.settings.left = StandBySettings.startLeft
        standBy.settings.right = StandBySettings.startRight
        standBy.settings.atLeft = nil
        standBy.settings.atRight = nil
    }
}

/// The real thing, drawn small.
private struct StandByPreview: View {
    @Environment(PhoneModel.self) private var model
    let left: StandByPart?, right: StandByPart?
    private let full = CGSize(width: 820, height: 380)
    var body: some View {
        let store = LyricsStore.shared, track = model.currentTrack
        let lyrics = !(store.trackID == track?.id && [.none, .offline].contains(store.status))
        let drawn = StandBySettings.drawn(left: left, right: right, song: track != nil, lyrics: lyrics)
        GeometryReader { geo in
            HStack(spacing: 24) {
                let wide = drawn.left == nil || drawn.right == nil
                if let l = drawn.left { StandByTile(part: l, wide: wide, live: false) }
                if let r = drawn.right { StandByTile(part: r, wide: wide, live: false) }
            }
            .padding(24)
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .frame(width: full.width, height: full.height)
            .background(.black)
            .scaleEffect(geo.size.width / full.width, anchor: .topLeading)
        }
        .aspectRatio(full.width / full.height, contentMode: .fit)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
