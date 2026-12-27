import SwiftUI

// The look of 4.2, Glass and Record Shelf: glass panels over the colors of the cover that's playing,
// covers standing on a wooden shelf, and a player that's a record that spins. Client/musiplex.html
// has the same look for Windows, Linux, Android and the web.

extension Theme {
    static let edge = Color(red: 1, green: 0.94, blue: 0.86).opacity(0.15)
    static let glass = Color(red: 1, green: 0.957, blue: 0.894).opacity(0.085)
    static let text = Color(red: 0.984, green: 0.953, blue: 0.902)
    /// Words and symbols on the accent color.
    static let ink = Color(red: 0.125, green: 0.078, blue: 0.043)
    static let wood = LinearGradient(stops: [
        .init(color: Color(red: 0.81, green: 0.60, blue: 0.41), location: 0),
        .init(color: Color(red: 0.66, green: 0.435, blue: 0.263), location: 0.18),
        .init(color: Color(red: 0.49, green: 0.31, blue: 0.18), location: 1)], startPoint: .top, endPoint: .bottom)
    /// The sleeves of Made for You, in turn.
    static let sleeves: [[Color]] = [
        [Color(red: 0.89, green: 0.604, blue: 0.11), Color(red: 0.698, green: 0.247, blue: 0.133)],
        [Color(red: 0.184, green: 0.576, blue: 0.518), Color(red: 0.07, green: 0.25, blue: 0.31)],
        [Color(red: 0.81, green: 0.29, blue: 0.376), Color(red: 0.373, green: 0.102, blue: 0.235)],
        [Color(red: 0.29, green: 0.44, blue: 0.72), Color(red: 0.145, green: 0.141, blue: 0.302)],
        [Color(red: 0.498, green: 0.608, blue: 0.212), Color(red: 0.157, green: 0.322, blue: 0.227)],
        [Color(red: 0.76, green: 0.482, blue: 0.267), Color(red: 0.33, green: 0.16, blue: 0.1)],
    ]
}

extension View {
    /// A glass panel with a thin light edge.
    func glass(_ radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(Theme.glass, in: shape).overlay(shape.strokeBorder(Theme.edge).allowsHitTesting(false))
    }
}

/// The colors of the cover that's playing, as soft light behind everything. The picture is made once per
/// song (nothing is blurred live), and held dark enough that words over it stay readable.
struct GlowView: View {
    let id: String?
    @State private var glow: PlatformImage?

    var body: some View {
        ZStack {
            Theme.bg
            RadialGradient(colors: [Color(red: 0.30, green: 0.196, blue: 0.133), .clear], center: .topLeading, startRadius: 0, endRadius: 700)
            if let glow {
                Image(platform: glow).resizable().interpolation(.high).transition(.opacity).id(ObjectIdentifier(glow))
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: id) {
            let next = await ArtCache.shared.glow(id)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.8)) { glow = next }
        }
    }
}

extension ArtCache {
    func glow(_ id: String?) async -> PlatformImage? {
        guard let id, let cg = await image(id)?.cg else { return nil }
        return await Task.detached(priority: .utility) { Self.glow(of: cg) }.value
    }

    /// Five by five spots of the cover, evened out, then melted together.
    private nonisolated static func glow(of cover: CGImage) -> PlatformImage? {
        func canvas(_ n: Int) -> CGContext? {
            let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            c?.interpolationQuality = .high
            return c
        }
        guard let small = canvas(5), let data = small.data else { return nil }
        small.draw(cover, in: CGRect(x: 0, y: 0, width: 5, height: 5))
        let px = data.bindMemory(to: UInt8.self, capacity: 100)
        for i in stride(from: 0, to: 100, by: 4) {
            let rgb = (0..<3).map { Double(px[i + $0]) }
            let light = 0.3 * rgb[0] + 0.59 * rgb[1] + 0.11 * rgb[2], k = min(1, 70 / max(light, 1))
            // A gray spot (a black-and-white cover) takes the wood's warmth instead of a cold gray.
            let top = max(rgb.max() ?? 0, 1), warm = 0.75 * (1 - min(1, (top - (rgb.min() ?? 0)) / top * 4))
            for j in 0..<3 {
                let own = min(150, max(0, (light + (rgb[j] - light) * 1.35) * k)), wood = light * k * [1.3, 0.93, 0.68][j]
                let v = (own + (wood - own) * warm) * 0.86 + [31.0, 22, 17][j] * 0.14
                px[i + j] = UInt8(v)
            }
        }
        // Every pixel is a soft mix of all 25 spots, the near ones most.
        let n = 96
        guard let big = canvas(n), let out = big.data?.bindMemory(to: UInt8.self, capacity: n * n * 4) else { return nil }
        let pull = (0..<n).map { i in (0..<5).map { spot -> Double in
            let d = (Double(i) + 0.5) / Double(n) * 5 - 0.5 - Double(spot)
            return exp(-d * d / 1.3)
        } }
        for y in 0..<n {
            for x in 0..<n {
                var sum = (0.0, 0.0, 0.0), all = 0.0
                for r in 0..<5 {
                    for c in 0..<5 {
                        let w = pull[y][r] * pull[x][c], i = (r * 5 + c) * 4
                        sum.0 += w * Double(px[i]); sum.1 += w * Double(px[i + 1]); sum.2 += w * Double(px[i + 2]); all += w
                    }
                }
                let o = (y * n + x) * 4
                out[o] = UInt8(sum.0 / all); out[o + 1] = UInt8(sum.1 / all); out[o + 2] = UInt8(sum.2 / all)
            }
        }
        guard let picture = big.makeImage() else { return nil }
        #if os(macOS)
        return NSImage(cgImage: picture, size: NSSize(width: n, height: n))
        #else
        return UIImage(cgImage: picture)
        #endif
    }
}

/// The board a row of covers stands on. Each cover brings its own piece, `gap` wide of it, so the pieces meet.
struct ShelfBoard: View {
    var gap: CGFloat = 14

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.wood).frame(height: 9)
            LinearGradient(colors: [.black.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 9).padding(.bottom, -9)
        }
        .padding(.horizontal, -gap / 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A record with `label` in its middle.
struct Disc<Label: View>: View {
    var size: CGFloat = 0.56
    @ViewBuilder let label: Label

    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            ZStack {
                if let vinyl = Vinyl.picture { Image(platform: vinyl).resizable().interpolation(.high) }
                // Two streaks of light, across from each other.
                Circle().fill(AngularGradient(stops: [
                    .init(color: .clear, location: 0), .init(color: .white.opacity(0.13), location: 0.09), .init(color: .clear, location: 0.18),
                    .init(color: .clear, location: 0.5), .init(color: .white.opacity(0.1), location: 0.59), .init(color: .clear, location: 0.68),
                ], center: .center, angle: .degrees(-70)))
                label.frame(width: s * size, height: s * size).clipShape(Circle())
                    .overlay(Circle().stroke(.black.opacity(0.55), lineWidth: max(1, s * 0.006)))
                Circle().fill(Color(red: 0.07, green: 0.05, blue: 0.04)).frame(width: s * 0.04, height: s * 0.04)
                    .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 0.75))
            }
            .frame(width: s, height: s)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// The record that plays: its label is the song's cover, and it turns while music plays. The system turns
/// it (Core Animation), so it takes the app no work. It keeps still with Reduce Motion and Low Power Mode.
struct RecordView: View {
    let id: String?
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var image: PlatformImage?

    var body: some View {
        Disc {
            if let image {
                Turntable(image: image, turning: playing && !still && !ProcessInfo.processInfo.isLowPowerModeEnabled)
            } else {
                ZStack {
                    Color(red: 0.24, green: 0.18, blue: 0.14)
                    Image(systemName: "music.note").foregroundStyle(.white.opacity(0.35))
                }
            }
        }
        .task(id: id) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: ArtCache.changedNotification)) { n in
            if n.object as? String == id { Task { await load() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: ArtCache.retryNotification)) { _ in
            if image == nil { Task { await load() } }
        }
        .accessibilityHidden(true)
    }

    private func load() async {
        guard let id else { image = nil; return }
        let next = ArtCache.shared.cached(id)
        if let next { image = next; return }
        let loaded = await ArtCache.shared.image(id)
        if !Task.isCancelled { image = loaded }
    }
}

/// The black of the record, drawn once and shared by every record on screen.
private enum Vinyl {
    static let picture: PlatformImage? = {
        let n = 640, mid = CGPoint(x: 320, y: 320)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let all = CGRect(x: 1, y: 1, width: n - 2, height: n - 2)
        c.addEllipse(in: all); c.clip()
        c.setFillColor(red: 0.09, green: 0.078, blue: 0.07, alpha: 1); c.fill(all)
        c.setStrokeColor(red: 0.15, green: 0.13, blue: 0.115, alpha: 1); c.setLineWidth(3)
        for r in stride(from: CGFloat(170), to: 318, by: 6.5) {
            c.strokeEllipse(in: CGRect(x: mid.x - r, y: mid.y - r, width: r * 2, height: r * 2))
        }
        guard let cg = c.makeImage() else { return nil }
        #if os(macOS)
        return NSImage(cgImage: cg, size: NSSize(width: n, height: n))
        #else
        return UIImage(cgImage: cg)
        #endif
    }()
}

// MARK: the turning label

#if os(macOS)
private struct Turntable: NSViewRepresentable {
    let image: PlatformImage
    let turning: Bool
    func makeNSView(context: Context) -> TurningView { TurningView() }
    func updateNSView(_ view: TurningView, context: Context) { view.show(image.cg, turning: turning) }
}

private final class TurningView: NSView {
    private let cover = TurningLayer()
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.addSublayer(cover) }
    required init?(coder: NSCoder) { nil }
    override func layout() { super.layout(); cover.fit(bounds) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func show(_ image: CGImage?, turning: Bool) { cover.show(image, turning: turning, turn: -2 * .pi) }
}
#else
private struct Turntable: UIViewRepresentable {
    let image: PlatformImage
    let turning: Bool
    func makeUIView(context: Context) -> TurningView { TurningView() }
    func updateUIView(_ view: TurningView, context: Context) { view.show(image.cg, turning: turning) }
}

private final class TurningView: UIView {
    private let cover = TurningLayer()
    override init(frame: CGRect) { super.init(frame: frame); isUserInteractionEnabled = false; layer.addSublayer(cover) }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() { super.layoutSubviews(); cover.fit(bounds) }
    func show(_ image: CGImage?, turning: Bool) { cover.show(image, turning: turning, turn: 2 * .pi) }
}
#endif

private final class TurningLayer: CALayer {
    override init() { super.init(); contentsGravity = .resizeAspectFill; masksToBounds = true; speed = 0 }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { nil }

    func fit(_ rect: CGRect) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        bounds = CGRect(origin: .zero, size: rect.size)
        position = CGPoint(x: rect.midX, y: rect.midY)
        cornerRadius = rect.width / 2
        CATransaction.commit()
    }

    func show(_ image: CGImage?, turning: Bool, turn: Double) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        contents = image
        CATransaction.commit()
        if turning, animation(forKey: "turn") == nil {
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = 0; a.toValue = turn; a.duration = 10
            a.repeatCount = .infinity; a.isRemovedOnCompletion = false
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            add(a, forKey: "turn")
        }
        // Stops where it is, and carries on from there.
        if turning, speed == 0 {
            let at = timeOffset
            speed = 1; timeOffset = 0; beginTime = 0
            beginTime = convertTime(CACurrentMediaTime(), from: nil) - at
        } else if !turning, speed != 0 {
            let at = convertTime(CACurrentMediaTime(), from: nil)
            speed = 0; timeOffset = at
        }
    }
}

// MARK: the logo and the sleeves

/// The app's logo: a record with an M on its label.
struct LogoMark: View {
    let size: CGFloat

    var body: some View {
        Canvas { g, box in
            let k = box.width / 100
            func ring(_ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: (50 - r) * k, y: (50 - r) * k, width: 2 * r * k, height: 2 * r * k)) }
            let paper = Color(red: 0.949, green: 0.918, blue: 0.851), groove = Color(red: 0.227, green: 0.216, blue: 0.2)
            g.fill(Path(CGRect(origin: .zero, size: box)), with: .color(paper))
            g.fill(ring(36), with: .color(Color(red: 0.114, green: 0.106, blue: 0.098)))
            for r in [29.0, 24.5] { g.stroke(ring(r), with: .color(groove), lineWidth: 1.6 * k) }
            g.fill(ring(17.5), with: .color(Color(red: 0.894, green: 0.314, blue: 0.18)))
            var m = Path()
            m.move(to: CGPoint(x: 41.5 * k, y: 57 * k))
            for p in [(41.5, 43.5), (50.0, 52.5), (58.5, 43.5), (58.5, 57.0)] { m.addLine(to: CGPoint(x: p.0 * k, y: p.1 * k)) }
            g.stroke(m, with: .color(paper), style: StrokeStyle(lineWidth: 4.6 * k, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// A mix as a record sleeve: its color, a record looking out with the first song's cover, and its name.
struct MixSleeve: View {
    let name: String
    let line: String
    let artID: String?
    let index: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Spacer(minLength: 0)
            Text(name).font(.headline.weight(.heavy)).lineLimit(2).multilineTextAlignment(.leading)
            Text(line).font(.caption2.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            GeometryReader { geo in
                let s = geo.size.width
                LinearGradient(colors: Theme.sleeves[index % Theme.sleeves.count], startPoint: .topLeading, endPoint: .bottomTrailing)
                Disc { ArtworkView(id: artID, radius: 0) }
                    .frame(width: s * 0.71, height: s * 0.71)
                    .position(x: s * 0.81, y: s * 0.19)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .aspectRatio(1, contentMode: .fit)
        .shadow(color: .black.opacity(0.35), radius: 7, y: 5)
        .contentShape(Rectangle())
    }
}
