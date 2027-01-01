import SwiftUI
import UIKit

/// The whole StandBy screen: your pages side by side. Tap for the buttons, hold a side to change what it shows.
struct StandByView: View {
    @Environment(PhoneModel.self) private var model
    @State private var standBy = StandBy.shared
    @State private var page: UUID?
    @State private var buttons = false
    @State private var scrubbing = false
    @State private var hide: Task<Void, Never>?

    var body: some View {
        let s = standBy.settings, state = model.session.state
        TimelineView(.everyMinute) { now in
            let minute = Calendar.current.component(.minute, from: now.date)
            ZStack {
                if s.glow { StandByGlow(id: state.currentID) }
                GeometryReader { geo in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 0) {
                            ForEach(s.pages) { p in
                                StandByPageView(page: p, inset: standBy.inset, change: { side, part in change(p.id, side, part) },
                                                scrubbing: { scrubbing = $0 })
                                    .frame(width: geo.size.width, height: geo.size.height)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .scrollPosition(id: $page)
                    .scrollIndicators(.hidden)
                    .scrollDisabled(scrubbing)
                }
                // Nothing stays in the very same place all night.
                .offset(x: CGFloat([0, 3, 5, 3, 0, -3, -5, -3][minute % 8]), y: CGFloat([0, 2, 0, -2][minute % 4]))
                .simultaneousGesture(TapGesture().onEnded { showButtons(!buttons) })
                if buttons { overlay(s).transition(.opacity) }
            }
            .modifier(NightRed(on: s.isRed(hour: Calendar.current.component(.hour, from: now.date))))
        }
        .background(Color.black.ignoresSafeArea())
        .persistentSystemOverlays(.hidden)
        .statusBarHidden()
        .onAppear {
            page = s.pages.indices.contains(s.page) ? s.pages[s.page].id : s.pages.first?.id
            showButtons(true)                   // for a moment, so it's clear they're there
        }
        .onChange(of: page) { _, id in
            if let i = standBy.settings.pages.firstIndex(where: { $0.id == id }) { standBy.settings.page = i }
            if buttons { showButtons(true) }
        }
        .onChange(of: s.pages.map(\.id)) { _, ids in
            if page.map({ !ids.contains($0) }) ?? true { page = ids.first }
        }
        .task(id: model.currentTrack?.id) {
            if s.pages.contains(where: { $0.left == .lyrics || $0.right == .lyrics }) { LyricsStore.shared.load(model.currentTrack) }
        }
    }

    private func change(_ id: UUID, _ side: Int, _ part: StandByPart?) {
        guard let i = standBy.settings.pages.firstIndex(where: { $0.id == id }) else { return }
        standBy.settings.pages[i].set(side, part)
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

    private func overlay(_ s: StandBySettings) -> some View {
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
            HStack(spacing: 18) {
                if s.pages.count > 1 {
                    HStack(spacing: 6) {
                        ForEach(s.pages) { p in Circle().fill(.white.opacity(p.id == page ? 1 : 0.35)).frame(width: 7, height: 7) }
                    }
                    .accessibilityHidden(true)
                }
                if model.currentTrack != nil {
                    HStack(spacing: 6) {
                        button("backward.fill", "Previous") { model.send("prev") }
                        button(state.isPlaying ? "pause.fill" : "play.fill", state.isPlaying ? "Pause" : "Play") { model.send("toggle") }
                        button("forward.fill", "Next") { model.send("next") }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 2).frame(minHeight: 30)
            .background(.black.opacity(0.82), in: Capsule())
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

extension StandByPage {
    /// Side 1 may be empty; then the other fills the screen.
    mutating func set(_ side: Int, _ part: StandByPart?) {
        if side == 1 { right = part } else if let part { left = part } else if let other = right { left = other; right = nil }
    }
}

/// Everything in dark red, and dimmer.
private struct NightRed: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        content
            .background(Color.black.ignoresSafeArea())          // black stays black under the red
            .grayscale(on ? 1 : 0)
            .overlay { if on { Color(red: 0.75, green: 0.06, blue: 0.03).blendMode(.multiply).allowsHitTesting(false).ignoresSafeArea() } }
            .compositingGroup()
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

/// One page, also drawn small in Settings (`live` false: nothing can be pressed there).
struct StandByPageView: View {
    @Environment(PhoneModel.self) private var model
    let page: StandByPage
    var live = true
    var inset: CGFloat = 28
    var change: (Int, StandByPart?) -> Void = { _, _ in }
    var scrubbing: (Bool) -> Void = { _ in }

    var body: some View {
        let track = model.currentTrack, store = LyricsStore.shared
        // While they're being looked up, it's worth waiting for them.
        let lyrics = !(store.trackID == track?.id && [.none, .offline].contains(store.status))
        let parts = page.shown(song: track != nil, lyrics: lyrics)
        GeometryReader { geo in
            HStack(spacing: 24) {
                ForEach(Array(parts.enumerated()), id: \.element) { i, part in
                    StandByTile(part: part, wide: parts.count == 1, live: live, scrubbing: scrubbing)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .modifier(Changing(on: live, part: i == 0 ? page.left : page.right, side: i,
                                           alone: page.right == nil, change: change))
                }
            }
            .padding(.horizontal, inset)
            .padding(.vertical, 22)
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

/// Hold a side to change it, without going to Settings.
private struct Changing: ViewModifier {
    let on: Bool, part: StandByPart?, side: Int, alone: Bool
    let change: (Int, StandByPart?) -> Void
    func body(content: Content) -> some View {
        if on {
            content.contextMenu {
                Picker("Show here", selection: Binding(get: { part }, set: { change(side, $0) })) {
                    ForEach(StandByPart.allCases) { Label($0.title, systemImage: $0.symbol).tag(Optional($0)) }
                }
                if alone {
                    Menu("Add Another Side", systemImage: "rectangle.split.2x1") {
                        ForEach(StandByPart.allCases.filter { $0 != part }) { p in
                            Button(p.title, systemImage: p.symbol) { change(1, p) }
                        }
                    }
                } else {
                    Button("Remove This Side", systemImage: "rectangle") { change(side, nil) }
                }
            }
        } else { content }
    }
}

struct StandByTile: View {
    @Environment(PhoneModel.self) private var model
    let part: StandByPart
    /// It has the whole screen.
    var wide = false
    var live = true
    /// The song's bar is being dragged (the pages keep still then).
    var scrubbing: (Bool) -> Void = { _ in }
    @State private var colors: [Color]?

    private var settings: StandBySettings { StandBy.shared.settings }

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
            Group {
                switch part {
                case .clock: clock(w, h)
                case .cover, .record:
                    VStack(spacing: 10) {
                        RecordView(id: track?.id, playing: state.isPlaying, vinyl: part == .record)
                            .aspectRatio(1, contentMode: .fit)
                            .shadow(color: .black.opacity(0.5), radius: 16, y: 8)
                        VStack(spacing: 1) {
                            Text(track?.title ?? "").font(.system(size: 19, weight: .bold))
                            Text(track?.artist ?? "").font(.system(size: 15)).foregroundStyle(.white.opacity(0.65))
                        }
                        .lineLimit(1)
                    }
                case .lyrics:
                    LyricsView(track: track, position: { model.session.livePosition }, playing: state.isPlaying,
                               onSeek: { _ in }, fontSize: wide ? 36 : 27)
                        .allowsHitTesting(false)            // a tap here is for the buttons, not a jump in the song
                case .song: song(track, state)
                case .next: next(state)
                case .visualizer:
                    VStack(spacing: 14) {
                        if live { VisualizerView(playing: state.isPlaying, bars: wide ? 40 : 20, colors: tint).frame(height: h * 0.6) }
                        else { bars.frame(height: h * 0.6) }
                        Text([track?.title, track?.artist].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 17, weight: .semibold)).lineLimit(1)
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
                        .font(.system(size: min(w * 0.46, h * 0.72), weight: .semibold, design: .rounded).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.4)
                        .foregroundStyle(LinearGradient(colors: tint, startPoint: .topLeading, endPoint: .bottomTrailing))
                    date(c.date, wide ? 26 : 19)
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
            TimelineView(.periodic(from: .now, by: 1)) { c in
                StandByDial(date: c.date, tint: tint[0]).aspectRatio(1, contentMode: .fit)
                    .accessibilityLabel(c.date.formatted(date: .omitted, time: .shortened))
            }
        }
    }

    private func big(_ text: String, _ size: CGFloat, _ color: Color) -> some View {
        Text(text).font(.system(size: size, weight: .heavy, design: .rounded).monospacedDigit())
            .lineLimit(1).minimumScaleFactor(0.5).foregroundStyle(color)
    }

    private func date(_ d: Date, _ size: CGFloat) -> some View {
        Text(d.formatted(.dateTime.weekday(.wide).month(.wide).day())).font(.system(size: size, weight: .medium, design: .rounded))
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

    private func song(_ track: Track?, _ state: SessionState) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                ArtworkView(id: track?.id, radius: 12).frame(width: 92, height: 92)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track?.title ?? "").font(.system(size: 24, weight: .bold)).lineLimit(2).minimumScaleFactor(0.75)
                    Text(track?.artist ?? "").font(.system(size: 17)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            ScrubBar(duration: track?.duration ?? 0, position: { model.session.livePosition },
                     onSeek: { model.send("seek", value: $0) }, playing: state.isPlaying, onDrag: scrubbing)
            HStack {
                Spacer()
                control("backward.fill", "Previous", 30) { model.send("prev") }
                Spacer()
                control(state.isPlaying ? "pause.fill" : "play.fill", state.isPlaying ? "Pause" : "Play", 44) { model.send("toggle") }
                Spacer()
                control("forward.fill", "Next", 30) { model.send("next") }
                Spacer()
            }
        }
        .frame(maxWidth: 480)
        .allowsHitTesting(live)
    }

    private func control(_ symbol: String, _ label: String, _ size: CGFloat, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold)).frame(width: 70, height: 64).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func next(_ state: SessionState) -> some View {
        let ids = Array(state.queue.enumerated().dropFirst(state.index + 1).prefix(4))
        return VStack(alignment: .leading, spacing: 12) {
            Text(ids.isEmpty ? "Nothing Next" : "Up Next").font(.system(size: 17, weight: .bold)).foregroundStyle(.white.opacity(0.65))
            ForEach(ids, id: \.offset) { index, id in
                if let t = model.track(id) {
                    Button { model.send(Command(action: "jump", index: index)) } label: {
                        HStack(spacing: 12) {
                            ArtworkView(id: id, radius: 7).frame(width: 50, height: 50)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(t.title).font(.system(size: 18, weight: .semibold)).lineLimit(1)
                                Text(t.artist).font(.system(size: 14)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: 480, alignment: .leading)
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
                Image(systemName: charging ? "bolt.fill" : "iphone").font(.system(size: size * 0.13)).foregroundStyle(.green)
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
    var body: some View {
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        let s = Double(c.second ?? 0), m = Double(c.minute ?? 0) + s / 60, h = Double((c.hour ?? 0) % 12) + m / 60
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
                g.draw(Text("\(n)").font(.system(size: r * 0.17, weight: .semibold, design: .rounded)).foregroundStyle(.white), at: at(Double(n) / 12, 0.7))
            }
            line(h / 12, 0, 0.48, 0.065, .white)
            line(m / 60, 0, 0.8, 0.045, .white)
            line(s / 60, -0.14, 0.86, 0.016, tint)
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

// MARK: - Settings

/// StandBy in Settings: on or off, and the way to everything else.
struct StandBySection: View {
    @State private var standBy = StandBy.shared
    @State private var editing = false

    var body: some View {
        Section {
            Toggle("StandBy", isOn: $standBy.settings.on)
            Button { editing = true } label: { Label("Customize StandBy", systemImage: StandBy.symbol) }
                .sheet(isPresented: $editing) { StandBySheet() }
            ScreenOnGuide()
        } header: {
            Text("StandBy")
        } footer: {
            Text("With Musiplex open, charge your iPhone on its side and it turns into a clock, the album cover, lyrics and more. Not charging? Open the player and tap the StandBy button next to the lyrics button. When the iPhone is locked, Apple's own StandBy shows instead.")
        }
    }
}

/// How to keep the screen from turning off. StandBy does it by itself; Low Power Mode and Auto-Lock are iOS's own
/// settings, which no app can change, so here's where they are.
struct ScreenOnGuide: View {
    @State private var saving = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var open = false

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 12) {
                Text("StandBy keeps the screen on by itself, charging or not, without you touching it. If your screen still turns off, check these two in the iPhone's Settings app:")
                step(1, "Turn off Low Power Mode", "Settings › Battery (then Power Mode, if it's there) › Low Power Mode off. While it's on, the iPhone locks after 30 seconds and Auto‑Lock can't be changed.")
                step(2, "Set Auto‑Lock to Never", "Settings › Display & Brightness › Auto‑Lock › Never. This counts for every app, so lock the iPhone with the side button when you're done.")
                Text("Without a charger, a screen that stays on uses the battery much faster.").foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .padding(.vertical, 6)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Label("Keep the Screen On", systemImage: "sun.max")
                if saving {
                    Label("Low Power Mode is on, so the screen may turn off", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)) { _ in
            saving = ProcessInfo.processInfo.isLowPowerModeEnabled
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
                    Toggle("StandBy", isOn: $standBy.settings.on)
                    Button { standBy.show() } label: { Label("Show It Now", systemImage: "play.rectangle") }
                } footer: {
                    Text("Swipe left or right for your other pages. Tap for the buttons. Hold one side to change what it shows. Nothing playing, or a song without lyrics? That side shows a clock or something else until there is.")
                }
                Section { ScreenOnGuide() }
                ForEach(Array(s.pages.enumerated()), id: \.element.id) { i, page in
                    Section {
                        StandByPreview(page: page).listRowInsets(EdgeInsets())
                        Picker("Left", selection: Binding(get: { page.left }, set: { set(page.id, 0, $0) })) { choices }
                        Picker("Right", selection: Binding(get: { page.right }, set: { set(page.id, 1, $0) })) {
                            Text("Nothing (left fills the screen)").tag(StandByPart?.none)
                            ForEach(StandByPart.allCases) { Label($0.title, systemImage: $0.symbol).tag(Optional($0)) }
                        }
                    } header: {
                        HStack {
                            Text("Page \(i + 1)")
                            Spacer()
                            if s.pages.count > 1 {
                                Menu {
                                    if i > 0 { Button("Move Up", systemImage: "arrow.up") { move(i, i - 1) } }
                                    if i < s.pages.count - 1 { Button("Move Down", systemImage: "arrow.down") { move(i, i + 1) } }
                                    Button("Delete Page", systemImage: "trash", role: .destructive) { delete(page.id) }
                                } label: {
                                    Image(systemName: "ellipsis.circle").font(.body).frame(width: 44, height: 30).contentShape(Rectangle())
                                }
                                .accessibilityLabel("Page \(i + 1) options")
                            }
                        }
                    }
                }
                if s.pages.count < StandBySettings.maxPages {
                    Button { withAnimation { standBy.settings.pages.append(StandByPage(left: .calendar, right: .clock)) } } label: {
                        Label("Add Page", systemImage: "plus")
                    }
                }
                Section("Clock") {
                    Picker("Style", selection: $standBy.settings.clock) {
                        ForEach(StandBySettings.Clock.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Color", selection: $standBy.settings.tint) {
                        ForEach(StandBySettings.Tint.allCases) { Text($0.title).tag($0) }
                    }
                }
                Section {
                    Toggle("Glow from the album cover", isOn: $standBy.settings.glow)
                    Picker("Red and dim", selection: $standBy.settings.night) {
                        ForEach(StandBySettings.Night.allCases) { Text($0.title).tag($0) }
                    }
                } header: {
                    Text("Background & Night")
                } footer: {
                    Text("Red light is easier on your eyes in a dark room. The screen stays on while StandBy shows.")
                }
                Section {
                    Button("Back to the Standard Pages") { withAnimation { standBy.settings.pages = StandBySettings.start } }
                        .disabled(s.pages.map { [$0.left, $0.right] } == StandBySettings.start.map { [$0.left, $0.right] })
                }
            }
            .navigationTitle("StandBy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .looked()
    }

    private var choices: some View {
        ForEach(StandByPart.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
    }

    private func set(_ id: UUID, _ side: Int, _ part: StandByPart?) {
        guard let i = standBy.settings.pages.firstIndex(where: { $0.id == id }) else { return }
        withAnimation { standBy.settings.pages[i].set(side, part) }
    }
    private func move(_ from: Int, _ to: Int) { withAnimation { standBy.settings.pages.swapAt(from, to) } }
    private func delete(_ id: UUID) { withAnimation { standBy.settings.pages.removeAll { $0.id == id } } }
}

/// The real page, drawn small.
private struct StandByPreview: View {
    let page: StandByPage
    private let full = CGSize(width: 760, height: 372)
    var body: some View {
        GeometryReader { geo in
            let k = geo.size.width / full.width
            StandByPageView(page: page, live: false)
                .foregroundStyle(.white)
                .environment(\.colorScheme, .dark)
                .frame(width: full.width, height: full.height)
                .background(.black)
                .scaleEffect(k, anchor: .topLeading)
        }
        .aspectRatio(full.width / full.height, contentMode: .fit)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
