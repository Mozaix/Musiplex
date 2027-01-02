import SwiftUI

/// Musiplex's small movements (4.6), each in one place: what they're for, how long they take, and what's left of them
/// with Reduce Motion on (a plain fade, or nothing). None of them runs on its own: something you did, or something that
/// finished, starts it, and it's over in about half a second.
enum Motion {
    static let swap = Animation.smooth(duration: 0.28)
    static let pop = Animation.spring(response: 0.34, dampingFraction: 0.62)
    static let search = Animation.spring(response: 0.38, dampingFraction: 0.82)
}

// MARK: Text morph and icon swap

private struct Blurred: ViewModifier {
    let radius: CGFloat, scale: CGFloat, opacity: Double
    func body(content: Content) -> some View { content.blur(radius: radius).scaleEffect(scale).opacity(opacity) }
}

private extension AnyTransition {
    /// Out of focus and small, then sharp.
    static func sharpen(_ radius: CGFloat, _ scale: CGFloat) -> AnyTransition {
        .modifier(active: Blurred(radius: radius, scale: scale, opacity: 0), identity: Blurred(radius: 0, scale: 1, opacity: 1))
    }
}

/// What's in it melts into the next thing when `value` changes.
struct Morph<Value: Hashable, Content: View>: View {
    let value: Value
    var alignment = Alignment.leading
    var blur: CGFloat = 5, scale: CGFloat = 0.97
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack(alignment: alignment) {
            content().id(value).transition(still ? .opacity : .sharpen(blur, scale))
        }
        .animation(Motion.swap, value: value)
    }
}

/// A line of text that changes now and then: a song's name, a status.
struct MorphText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Morph(value: text) { Text(text) } }
}

/// A symbol that changes: Play to Pause, Repeat to Repeat One.
struct SwapIcon: View {
    let name: String
    init(_ name: String) { self.name = name }
    var body: some View { Morph(value: name, alignment: .center, blur: 6, scale: 0.55) { Image(systemName: name) } }
}

// MARK: Odometer

private struct Odometer: ViewModifier {
    let value: Double
    @Environment(\.accessibilityReduceMotion) private var still
    func body(content: Content) -> some View {
        content.monospacedDigit()
            .contentTransition(still ? .identity : .numericText(value: value))
            .animation(.snappy(duration: 0.35), value: value)
    }
}

extension View {
    /// A number's digits roll to the new ones, one by one.
    func odometer(_ value: Double) -> some View { modifier(Odometer(value: value)) }
    func odometer(_ value: Int) -> some View { modifier(Odometer(value: Double(value))) }
}

// MARK: Squash and stretch

/// A switch whose knob has some weight: it widens under your finger, stretches on its way, and squashes a little
/// against the far end.
struct BouncySwitch: ToggleStyle {
    /// Only the switch, for a row that has its name already.
    var bare = false
    #if os(iOS)
    var width: CGFloat = 51, height: CGFloat = 30
    #else
    var width: CGFloat = 36, height: CGFloat = 21
    #endif

    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration, style: self) }

    private struct Row: View {
        let configuration: Configuration, style: BouncySwitch
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            HStack(spacing: 10) {
                if !style.bare {
                    configuration.label
                    #if os(iOS)
                    Spacer(minLength: 8)
                    #endif
                }
                Button { configuration.isOn.toggle() } label: { Color.clear.frame(width: style.width, height: style.height) }
                    .buttonStyle(Press(on: configuration.isOn))
                    .opacity(enabled ? 1 : 0.45)
            }
            #if os(iOS)
            .sensoryFeedback(.impact(weight: .light), trigger: configuration.isOn)
            #endif
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
        }
    }

    private struct Press: ButtonStyle {
        let on: Bool
        @Environment(\.accessibilityReduceMotion) private var still
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .background {
                    Capsule().fill(Theme.text.opacity(0.2))
                    Capsule().fill(Theme.accent).opacity(on ? 1 : 0)
                }
                .overlay { Knob(at: on ? 1 : 0, press: configuration.isPressed ? 1 : 0, still: still) }
                .contentShape(Capsule())
                .animation(still ? .easeOut(duration: 0.15) : Motion.pop, value: on)
                .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
        }
    }

    private struct Knob: View, Animatable {
        var at: CGFloat, press: CGFloat
        let still: Bool
        var animatableData: AnimatablePair<CGFloat, CGFloat> {
            get { AnimatablePair(at, press) }
            set { at = newValue.first; press = newValue.second }
        }

        var body: some View {
            GeometryReader { geo in
                let gap: CGFloat = 2, size = geo.size.height - gap * 2
                let along = min(max(at, 0), 1), past = abs(at - along)          // past the end: the spring's overshoot
                let stretch = still ? 0 : sin(along * .pi) * 0.34 + press * 0.2 - min(past * 1.6, 0.22)
                let w = size * (1 + stretch), h = size * (1 - max(stretch, 0) * 0.22)
                Capsule().fill(.white).frame(width: w, height: h)
                    .shadow(color: .black.opacity(0.22), radius: 1.5, y: 1)
                    .position(x: gap + w / 2 + (geo.size.width - gap * 2 - w) * along, y: geo.size.height / 2)
            }
        }
    }
}

// MARK: Ring to checkmark

/// A ring that fills while something loads (or turns, when nobody knows how far it is), closes, and becomes a checkmark.
struct RingCheck: View {
    /// 0…1; nil turns.
    var progress: Double?
    let done: Bool
    var size: CGFloat = 21
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            Circle().stroke(Theme.text.opacity(done ? 0 : 0.15), lineWidth: size * 0.14)
            if !done, progress == nil {
                Turning(size: size)
            } else {
                Circle().trim(from: 0, to: done ? 1 : max(0.03, progress ?? 0))
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: size * 0.14, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.smooth(duration: 0.25), value: progress)
            }
            Circle().fill(Theme.accent).scaleEffect(done ? 1.1 : 0.2).opacity(done ? 1 : 0)
            Tick().trim(from: 0, to: done ? 1 : 0)
                .stroke(Theme.ink, style: StrokeStyle(lineWidth: size * 0.11, lineCap: .round, lineJoin: .round))
                .animation(still ? nil : .easeOut(duration: 0.22).delay(0.14), value: done)
        }
        .frame(width: size, height: size)
        .animation(still ? nil : Motion.pop, value: done)
        .accessibilityElement()
        .accessibilityLabel(done ? "Done" : progress.map { "\(Int($0 * 100)) percent" } ?? "Loading")
    }

    /// Goes by the clock. (A `repeatForever` animation also catches whatever else moves on the page at that moment.)
    private struct Turning: View {
        let size: CGFloat
        var body: some View {
            TimelineView(.animation(minimumInterval: 1 / 40)) { now in
                Circle().trim(from: 0, to: 0.28)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: size * 0.14, lineCap: .round))
                    .rotationEffect(.degrees(now.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9 * 360))
            }
        }
    }

    private struct Tick: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.minX + r.width * 0.28, y: r.minY + r.height * 0.53))
            p.addLine(to: CGPoint(x: r.minX + r.width * 0.44, y: r.minY + r.height * 0.68))
            p.addLine(to: CGPoint(x: r.minX + r.width * 0.73, y: r.minY + r.height * 0.35))
            return p
        }
    }
}

/// Turns while `busy`, shows the checkmark for a moment when it's finished, then goes.
struct BusyCheck: View {
    let busy: Bool
    var size: CGFloat = 15
    @State private var shown = false

    var body: some View {
        ZStack { if busy || shown { RingCheck(done: !busy, size: size).transition(.opacity) } }
            .animation(.easeOut(duration: 0.2), value: busy || shown)
            .task(id: busy) {
                if busy { shown = true; return }
                guard shown else { return }
                try? await Task.sleep(for: .seconds(1.4))
                if !Task.isCancelled { shown = false }
            }
    }
}

// MARK: Edge glow

private struct EdgeGlow: ViewModifier {
    let on: Bool, corner: CGFloat
    @State private var shown = false

    func body(content: Content) -> some View {
        content.overlay {
            ZStack { if shown { Rim(corner: corner).transition(.opacity) } }
                .animation(.easeInOut(duration: 0.5), value: shown)
                .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
        }
        .task(id: on) {
            guard on else { shown = false; return }
            try? await Task.sleep(for: .milliseconds(400))          // what's quick doesn't flash
            if Task.isCancelled { return }
            shown = true
            try? await Task.sleep(for: .seconds(12))                // nothing glows on and on
            if !Task.isCancelled { shown = false }
        }
    }

    private struct Rim: View {
        let corner: CGFloat
        @Environment(\.accessibilityReduceMotion) private var still
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
            let glow = ZStack {
                shape.strokeBorder(Theme.gradient, lineWidth: 10).blur(radius: 12)
                shape.strokeBorder(Theme.gradient, lineWidth: 1.5).opacity(0.7)
            }
            .clipShape(shape)
            // (By the clock, like the ring: 2.2 s from dim to bright and back.)
            TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { now in
                glow.opacity(still ? 0.75 : 0.525 - 0.225 * cos(now.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.2) / 2.2 * 2 * .pi))
            }
        }
    }
}

extension View {
    /// The screen's edge glows softly while something loads.
    func edgeGlow(_ on: Bool, corner: CGFloat) -> some View { modifier(EdgeGlow(on: on, corner: corner)) }
}

// MARK: Stagger

extension View {
    /// Parts of a page come in one after the other when it opens (`open` turns true). Those further down are just there.
    @ViewBuilder func stagger(_ index: Int, _ open: Bool) -> some View {
        modifier(Stagger(index: index, open: open))
    }
}

private struct Stagger: ViewModifier {
    let index: Int, open: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    func body(content: Content) -> some View {
        let here = open || index > 6
        content.opacity(here ? 1 : 0).offset(y: here || still ? 0 : 16)
            .animation(.spring(response: 0.42, dampingFraction: 0.85).delay(still ? 0 : Double(index) * 0.05), value: open)
    }
}

// MARK: Genie

/// The full-screen player pours back into the small one: its bottom edge narrows first, the top follows.
private struct Genie: GeometryEffect {
    /// 0 open … 1 gone.
    var t: CGFloat
    /// Where it goes, as a part of the width.
    let to: CGFloat
    var animatableData: CGFloat { get { t } set { t = newValue } }

    func effectValue(size: CGSize) -> ProjectionTransform {
        guard t > 0.001, size.width > 0, size.height > 0 else { return ProjectionTransform() }
        func ease(_ x: CGFloat) -> CGFloat { let v = min(max(x, 0), 1); return v * v * (3 - 2 * v) }
        let low = ease(t * 1.5), high = ease((t - 0.25) / 0.75), w = size.width, h = size.height
        let mid = w * to, half: CGFloat = w * 0.09
        func mix(_ a: CGFloat, _ b: CGFloat, _ k: CGFloat) -> CGFloat { a + (b - a) * k }
        // Where the four corners are now.
        let top = h * 0.93 * ease(t), x0 = mix(0, mid - half, high), x1 = mix(w, mid + half, high)
        let x3 = mix(0, mid - half, low), x2 = mix(w, mid + half, low), foot = h * 0.985
        let bottom = mix(h, foot, low)
        #if os(macOS)
        // The sliders in it are AppKit's and can't be drawn slanted: the same way down, straight.
        let sx = (mix(x1 - x0, x2 - x3, 0.5)) / w, sy = max(bottom - top, 1) / h
        return ProjectionTransform(CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: mix(x0, x3, 0.5), ty: top))
        #else
        // The rectangle onto that shape; its top and bottom stay level, so only one term of the perspective is left.
        let k = (x0 - x1 + x2 - x3) / (x3 - x2)
        var p = ProjectionTransform()
        p.m11 = (x1 - x0) / w; p.m21 = (x3 - x0 + k * x3) / h;           p.m31 = x0
        p.m12 = 0;             p.m22 = (bottom - top + k * bottom) / h;  p.m32 = top
        p.m13 = 0;             p.m23 = k / h;                            p.m33 = 1
        return p
        #endif
    }
}

private struct GenieAway: ViewModifier {
    let t: CGFloat, to: CGFloat
    func body(content: Content) -> some View { content.opacity(t > 0 ? 0 : 1).modifier(Genie(t: t, to: to)) }
}

extension AnyTransition {
    /// Up from the bottom, and back into the small player (`to`: how far along the width it is).
    static func genie(to: CGFloat, still: Bool) -> AnyTransition {
        if still { return .opacity }
        return .asymmetric(insertion: .move(edge: .bottom),
                           removal: .modifier(active: GenieAway(t: 1, to: to), identity: GenieAway(t: 0, to: to)))
    }
}

// MARK: Arc

/// A cover that flies along a curve to where the song went: Play Next and Add to Queue.
@MainActor @Observable
final class Arc {
    static let shared = Arc()
    struct Flight: Identifiable { let id = UUID(); let song: String; let from: CGRect, to: CGRect }
    fileprivate(set) var flights: [Flight] = []
    fileprivate var landed = false
    /// Where the covers on screen are, and where songs go.
    @ObservationIgnored fileprivate var covers: [String: CGRect] = [:]
    @ObservationIgnored fileprivate var target: CGRect?

    func fly(_ song: String) {
        Task {
            #if os(iOS)
            try? await Task.sleep(for: .milliseconds(280))      // the menu closes first
            #endif
            guard let from = covers[song], let to = target, flights.count < 4 else { return }
            flights.append(Flight(song: song, from: from, to: to))
        }
    }

    fileprivate func land(_ flight: Flight) {
        flights.removeAll { $0.id == flight.id }
        landed = true
        Task { try? await Task.sleep(for: .milliseconds(140)); landed = false }
    }
}

private struct ArcTarget: ViewModifier {
    func body(content: Content) -> some View {
        content.scaleEffect(Arc.shared.landed ? 1.14 : 1).animation(Motion.pop, value: Arc.shared.landed)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { Arc.shared.target = $0 }
            .onDisappear { Arc.shared.target = nil }
    }
}

extension View {
    /// This cover can fly off (see `Arc`).
    func arcStart(_ song: String) -> some View {
        onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { Arc.shared.covers[song] = $0 }
    }
    func arcTarget() -> some View { modifier(ArcTarget()) }
}

/// Over everything in the window: the covers on their way.
struct ArcLayer: View {
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            if !still {
                ForEach(Arc.shared.flights) { flight in
                    Flying(flight: flight, origin: origin) { Arc.shared.land(flight) }
                }
            }
        }
        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }

    private struct Flying: View {
        let flight: Arc.Flight, origin: CGPoint
        let done: () -> Void
        @State private var t: CGFloat = 0
        var body: some View {
            ArtworkView(id: flight.song, radius: 6)
                .frame(width: flight.from.width, height: flight.from.height)
                .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                .modifier(Path(t: t, flight: flight, origin: origin))
                .onAppear { withAnimation(.timingCurve(0.45, 0.05, 0.55, 0.95, duration: 0.62)) { t = 1 } completion: { done() } }
        }
    }

    private struct Path: ViewModifier, Animatable {
        var t: CGFloat
        let flight: Arc.Flight, origin: CGPoint
        var animatableData: CGFloat { get { t } set { t = newValue } }

        func body(content: Content) -> some View {
            let a = CGPoint(x: flight.from.midX - origin.x, y: flight.from.midY - origin.y)
            let b = CGPoint(x: flight.to.midX - origin.x, y: flight.to.midY - origin.y)
            // Thrown a little up and to the side, then it falls into place.
            let c = CGPoint(x: a.x + (b.x - a.x) * 0.35 + (abs(b.x - a.x) < 60 ? 110 : 0), y: min(a.y, b.y) - 70)
            let u = 1 - t
            let end = max(0.35, min(1, flight.to.width / max(flight.from.width, 1)))
            content
                .scaleEffect(1 + (end - 1) * t + sin(t * .pi) * 0.12)
                .rotationEffect(.degrees(sin(Double(t) * .pi) * 8))
                .opacity(t > 0.9 ? Double((1 - t) * 10) : 1)
                .position(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
        }
    }
}

// MARK: Icon to search field

/// A magnifying glass that widens into the search field, and back when it's empty and you leave it.
struct SearchPill: View {
    @Binding var text: String
    @Binding var open: Bool
    var prompt = "Search"
    var size: CGFloat = 42, widest: CGFloat = .infinity
    @FocusState private var typing: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let wide = open || !text.isEmpty
        HStack(spacing: 0) {
            Button { show() } label: {
                Image(systemName: "magnifyingglass").font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(wide ? Theme.dim : Theme.text)
                    .frame(width: size, height: size).contentShape(Rectangle())
            }
            .accessibilityLabel("Search").accessibilityHidden(wide)
            .keyboardShortcut("f", modifiers: .command)
            .help("Search (⌘F)")
            if wide {
                TextField(prompt, text: $text).textFieldStyle(.plain).focused($typing).autocorrectionDisabled()
                    .submitLabel(.search)
                    .transition(.opacity)
                Button { close() } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.dim)
                        .frame(width: size * 0.9, height: size).contentShape(Rectangle())
                }
                .accessibilityLabel("Close search")
                .transition(still ? .opacity : .sharpen(5, 0.5))
            }
        }
        .buttonStyle(.plain)
        .frame(minWidth: size, maxWidth: wide ? widest : size, minHeight: size, maxHeight: size, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: min(size / 2, max(Theme.style.corner, 10)), style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: min(size / 2, max(Theme.style.corner, 10)), style: .continuous))
        .onChange(of: typing) { _, now in
            if !now, text.isEmpty { withAnimation(move) { open = false } }
        }
        #if os(macOS)
        .onExitCommand { close() }
        #endif
    }

    private var move: Animation { still ? .easeOut(duration: 0.15) : Motion.search }

    private func show() {
        withAnimation(move) { open = true }
        Task { try? await Task.sleep(for: .milliseconds(60)); typing = true }
    }

    private func close() {
        typing = false
        withAnimation(move) { text = ""; open = false }
    }
}
