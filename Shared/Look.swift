import SwiftUI

// Musiplex's six looks, and the three logos. You pick one the first time Musiplex opens, and any time in
// Settings; each device keeps its own. A look is colors, corners and type, and a few parts that differ:
// what the player shows, how mixes are drawn, what stands behind it all. Client/musiplex.html has the same six.

enum LookID: String, CaseIterable, Identifiable {
    case glass, quiet, daylight, studio, poster, shelf
    var id: String { rawValue }

    var name: String {
        switch self {
        case .glass: "Glass"
        case .quiet: "Quiet Dark"
        case .daylight: "Daylight"
        case .studio: "Studio"
        case .poster: "Poster"
        case .shelf: "Record Shelf"
        }
    }

    var line: String {
        switch self {
        case .glass: "See-through panels over the colors of the song that's playing."
        case .quiet: "Calm graphite with one accent. The covers bring the color."
        case .daylight: "Bright and clean. Goes dark when your device does."
        case .studio: "Dense lists and a meter for a progress bar, like audio gear."
        case .poster: "Big type on one flat color from the cover."
        case .shelf: "Covers on a wooden shelf, and a record that spins."
        }
    }

    var style: LookStyle { LookStyle.all[self]! }
}

enum LogoID: String, CaseIterable, Identifiable {
    case record, bars, pulse
    var id: String { rawValue }
    var name: String { self == .record ? "Record" : self == .bars ? "Bars" : "Pulse" }
}

/// Colors as 0xRRGGBB with an opacity; `day` is Daylight's bright half.
struct LookStyle {
    struct Ink { var hex: Int, a = 1.0, day: Int? = nil, dayA = 1.0
        var color: Color {
            guard let day else { return Color(hex: hex).opacity(a) }
            return Color.dayNight(day: day, dayA, night: hex, a)
        }
    }
    let bg, solid, glass, edge, raised, text, dim, accent, accent2, ink: Color
    /// Corners of covers and of panels.
    let cover, corner: CGFloat
    /// Panels float with space around them, or fill the window edge to edge.
    var floats = false

    private init(_ bg: Ink, _ solid: Ink, glass: Ink, edge: Ink, raised: Ink, text: Ink, dim: Ink,
                 accent: Ink, _ accent2: Ink, ink: Ink, cover: CGFloat, corner: CGFloat, floats: Bool = false) {
        self.bg = bg.color; self.solid = solid.color; self.glass = glass.color; self.edge = edge.color; self.raised = raised.color
        self.text = text.color; self.dim = dim.color; self.accent = accent.color; self.accent2 = accent2.color; self.ink = ink.color
        self.cover = cover; self.corner = corner; self.floats = floats
    }

    static let all: [LookID: LookStyle] = [
        .glass: .init(.init(hex: 0x16202B), .init(hex: 0x22303D), glass: .init(hex: 0xFFFFFF, a: 0.13), edge: .init(hex: 0xFFFFFF, a: 0.2),
                      raised: .init(hex: 0xFFFFFF, a: 0.14), text: .init(hex: 0xFFFFFF), dim: .init(hex: 0xFFFFFF, a: 0.74),
                      accent: .init(hex: 0xA6E3FF), .init(hex: 0xD9C8FF), ink: .init(hex: 0x06202E), cover: 14, corner: 24, floats: true),
        .quiet: .init(.init(hex: 0x101113), .init(hex: 0x1A1B1E), glass: .init(hex: 0x0B0C0D), edge: .init(hex: 0xFFFFFF, a: 0.07),
                      raised: .init(hex: 0xFFFFFF, a: 0.09), text: .init(hex: 0xF3F3F4), dim: .init(hex: 0xA5A7AE),
                      accent: .init(hex: 0xFF6A5E), .init(hex: 0xFF8A6B), ink: .init(hex: 0x160504), cover: 8, corner: 10),
        .daylight: .init(.init(hex: 0x12141A, day: 0xFFFFFF), .init(hex: 0x1C1F28, day: 0xFFFFFF), glass: .init(hex: 0x181B23, day: 0xFFFFFF),
                         edge: .init(hex: 0xFFFFFF, a: 0.1, day: 0xDFE3EB), raised: .init(hex: 0xFFFFFF, a: 0.09, day: 0x1B2A55, dayA: 0.07),
                         text: .init(hex: 0xF2F4F8, day: 0x12151C), dim: .init(hex: 0xA4AABB, day: 0x5A6070),
                         accent: .init(hex: 0x8EA2FF, day: 0x1539E6), .init(hex: 0xB49BFF, day: 0x5B3DF0), ink: .init(hex: 0x0A0F2A, day: 0xFFFFFF),
                         cover: 12, corner: 14),
        .studio: .init(.init(hex: 0x181A19), .init(hex: 0x1D201E), glass: .init(hex: 0x141615), edge: .init(hex: 0x343835),
                       raised: .init(hex: 0x2B2F2C), text: .init(hex: 0xE6E9E6), dim: .init(hex: 0xA2A8A3),
                       accent: .init(hex: 0xD6FF62), .init(hex: 0x9FD12A), ink: .init(hex: 0x151A05), cover: 3, corner: 6),
        .poster: .init(.init(hex: 0x0F3D5C), .init(hex: 0x0B2C42), glass: .init(hex: 0x000000, a: 0.2), edge: .init(hex: 0xFFFFFF, a: 0.0),
                       raised: .init(hex: 0xF7E8D2, a: 0.14), text: .init(hex: 0xFBEFDC), dim: .init(hex: 0xFBEFDC, a: 0.76),
                       accent: .init(hex: 0xFF9166), .init(hex: 0xF2B36B), ink: .init(hex: 0x1B0D06), cover: 0, corner: 0),
        .shelf: .init(.init(hex: 0x1F1611), .init(hex: 0x2C201A), glass: .init(hex: 0xFFF4E4, a: 0.085), edge: .init(hex: 0xFFF0DC, a: 0.15),
                      raised: .init(hex: 0xFFF4E4, a: 0.1), text: .init(hex: 0xFBF3E6), dim: .init(hex: 0xFBF3E6, a: 0.68),
                      accent: .init(hex: 0xF2B23C), .init(hex: 0xE8633A), ink: .init(hex: 0x20140B), cover: 4, corner: 17, floats: true),
    ]
}

/// The accent: the look's own, or one you like better in every look (4.5).
enum AccentID: String, CaseIterable, Identifiable {
    case look, red, orange, yellow, green, mint, blue, purple, pink
    var id: String { rawValue }
    var name: String { self == .look ? "The look's own" : rawValue.capitalized }

    /// The color, the one it fades into, and words on it. Light ones for the dark looks, strong ones for Daylight's day.
    private static let all: [AccentID: (Color, Color)] = [
        .red: pair(0xFF7B72, 0xFF9E80, 0xC9251B, 0xE0532B), .orange: pair(0xFFA657, 0xFFC46B, 0xB65000, 0xD97706),
        .yellow: pair(0xFFD84D, 0xFFB84D, 0x8A6100, 0xB45309), .green: pair(0x7EE08A, 0xB6E36A, 0x1B7A34, 0x4D7C0F),
        .mint: pair(0x6FE3CF, 0x8FD3FF, 0x0F766E, 0x0369A1), .blue: pair(0x7FB8FF, 0xA5A3FF, 0x1D4FD7, 0x5B3DF0),
        .purple: pair(0xC4A3FF, 0xF0A6FF, 0x6D28D9, 0xA21CAF), .pink: pair(0xFF9AC6, 0xFFB09A, 0xBE185D, 0xDB4B2F),
    ]
    private static func pair(_ a: Int, _ b: Int, _ dayA: Int, _ dayB: Int) -> (Color, Color) {
        (.dayNight(day: dayA, 1, night: a, 1), .dayNight(day: dayB, 1, night: b, 1))
    }
    var colors: (Color, Color)? { Self.all[self] }
    static let ink = Color.dayNight(day: 0xFFFFFF, 1, night: 0x14100C, 1)
}

/// The look and logo in use. Views that read it (through Theme) redraw by themselves when it changes.
@Observable final class Looks: @unchecked Sendable {
    static let shared = Looks()
    private(set) var look: LookID
    private(set) var logo: LogoID
    private(set) var accent: AccentID
    /// Nobody has picked a look on this device yet: the picker opens by itself.
    private(set) var isDue: Bool

    private init() {
        let d = UserDefaults.standard
        look = LookID(rawValue: d.string(forKey: "look") ?? "") ?? .glass
        logo = LogoID(rawValue: d.string(forKey: "logo") ?? "") ?? .record
        accent = AccentID(rawValue: d.string(forKey: "accent") ?? "") ?? .look
        isDue = d.string(forKey: "look") == nil
    }

    func pick(_ new: LookID) { look = new; UserDefaults.standard.set(new.rawValue, forKey: "look") }

    func pick(_ new: AccentID) { accent = new; UserDefaults.standard.set(new.rawValue, forKey: "accent") }

    @MainActor func pick(_ new: LogoID) {
        logo = new; UserDefaults.standard.set(new.rawValue, forKey: "logo")
        applyLogo()
    }

    func done() { isDue = false; UserDefaults.standard.set(look.rawValue, forKey: "look") }

    /// The app's icon: on the iPhone it stays; a Mac app can only change its own in the Dock while it runs.
    @MainActor func applyLogo() {
        #if os(macOS)
        guard logo != .record else { NSApp.applicationIconImage = nil; return }
        let draw = ImageRenderer(content: LogoMark(size: 412, logo: logo).padding(50))     // the margin Mac icons have
        draw.scale = 2
        NSApp.applicationIconImage = draw.nsImage
        #else
        let name = logo == .record ? nil : "Icon-\(logo.rawValue)"
        guard UIApplication.shared.supportsAlternateIcons, UIApplication.shared.alternateIconName != name else { return }
        UIApplication.shared.setAlternateIconName(name)
        #endif
    }
}

enum Theme {
    static var look: LookID { Looks.shared.look }
    static var style: LookStyle { look.style }
    static var bg: Color { style.bg }
    /// Behind sheets, popovers and bars.
    static var panel: Color { style.solid }
    static var glass: Color { style.glass }
    static var edge: Color { style.edge }
    static var raised: Color { style.raised }
    static var text: Color { style.text }
    static var dim: Color { style.dim }
    static var accent: Color { Looks.shared.accent.colors?.0 ?? style.accent }
    static var accent2: Color { Looks.shared.accent.colors?.1 ?? style.accent2 }
    /// Words and symbols on the accent color.
    static var ink: Color { Looks.shared.accent == .look ? style.ink : AccentID.ink }
    /// The play button: white in the looks where the covers bring the color.
    static var play: Color { look == .glass || look == .quiet ? .white : accent }
    static var playInk: Color { look == .glass || look == .quiet ? Color(hex: 0x112233) : ink }
    static var cover: CGFloat { style.cover }
    static var floats: Bool { style.floats }
    /// Daylight and Poster have their pages in tabs along the top, instead of a sidebar (Mac).
    static var topTabs: Bool { look == .daylight || look == .poster }
    static func round(_ size: CGFloat) -> AnyShape {
        look == .studio ? AnyShape(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous)) : AnyShape(Circle())
    }
    /// A panel's corner, `r` in Record Shelf's sizes, as round as this look likes it.
    static func corner(_ r: CGFloat) -> CGFloat { min(r * (style.corner / 17), max(r, style.corner)) }
    static var pill: AnyShape {
        switch look {
        case .studio: AnyShape(RoundedRectangle(cornerRadius: 5))
        case .poster: AnyShape(Rectangle())
        default: AnyShape(Capsule())
        }
    }
    static var gradient: LinearGradient { LinearGradient(colors: [accent, accent2], startPoint: .topLeading, endPoint: .bottomTrailing) }
    /// Daylight follows the device; the others are always dark.
    static var scheme: ColorScheme? { look == .daylight ? nil : .dark }
    static let wood = LinearGradient(stops: [
        .init(color: Color(red: 0.81, green: 0.60, blue: 0.41), location: 0),
        .init(color: Color(red: 0.66, green: 0.435, blue: 0.263), location: 0.18),
        .init(color: Color(red: 0.49, green: 0.31, blue: 0.18), location: 1)], startPoint: .top, endPoint: .bottom)
    /// The colors of Made for You, in turn.
    static let sleeves: [[Color]] = [
        [Color(red: 0.89, green: 0.604, blue: 0.11), Color(red: 0.698, green: 0.247, blue: 0.133)],
        [Color(red: 0.184, green: 0.576, blue: 0.518), Color(red: 0.07, green: 0.25, blue: 0.31)],
        [Color(red: 0.81, green: 0.29, blue: 0.376), Color(red: 0.373, green: 0.102, blue: 0.235)],
        [Color(red: 0.29, green: 0.44, blue: 0.72), Color(red: 0.145, green: 0.141, blue: 0.302)],
        [Color(red: 0.498, green: 0.608, blue: 0.212), Color(red: 0.157, green: 0.322, blue: 0.227)],
        [Color(red: 0.76, green: 0.482, blue: 0.267), Color(red: 0.33, green: 0.16, blue: 0.1)],
    ]
    /// Daylight's soft cards, and the same at night.
    static let pastels: [Color] = [(0xFFF0C2, 0x3A3216), (0xD8EAF8, 0x1B3346), (0xF9DDE3, 0x432430), (0xD6EFEE, 0x173A39), (0xE6E0FA, 0x2E2850), (0xE3F0D3, 0x2A3A1C)]
        .map { Color.dayNight(day: $0.0, 1, night: $0.1, 1) }
}

extension Color {
    init(hex: Int) { self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) }

    static func dayNight(day: Int, _ dayA: Double, night: Int, _ nightA: Double) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .aqua ? NSColor(Color(hex: day).opacity(dayA)) : NSColor(Color(hex: night).opacity(nightA)) })
        #else
        Color(uiColor: UIColor { $0.userInterfaceStyle == .light ? UIColor(Color(hex: day).opacity(dayA)) : UIColor(Color(hex: night).opacity(nightA)) })
        #endif
    }
}

extension View {
    /// A panel in the look's own manner: see-through with a light edge, solid, or a flat block.
    func glass(_ radius: CGFloat) -> some View {
        let style = Theme.style
        let shape = RoundedRectangle(cornerRadius: Theme.corner(radius), style: .continuous)
        return background(style.glass, in: shape).overlay(shape.strokeBorder(style.edge).allowsHitTesting(false))
    }

    /// A panel along one side of the window: floating, or against the edge with a line beside it.
    @ViewBuilder func side(_ edge: Edge, _ radius: CGFloat) -> some View {
        if Theme.floats { glass(radius) } else {
            background(Theme.glass).overlay(alignment: edge == .top ? .top : edge == .bottom ? .bottom : edge == .leading ? .leading : .trailing) {
                Rectangle().fill(Theme.edge)
                    .frame(width: edge == .leading || edge == .trailing ? 1 : nil, height: edge == .top || edge == .bottom ? 1 : nil)
                    .allowsHitTesting(false)
            }
        }
    }

    /// A window, sheet or cover in the chosen look.
    func looked() -> some View { modifier(Looked()) }

    /// A page's title, and a section's.
    func pageTitle(_ size: CGFloat = 26) -> some View { modifier(LookTitle(size: size, page: true)) }
    func sectionTitle(_ size: CGFloat = 20) -> some View { modifier(LookTitle(size: size, page: false)) }

    /// How covers lift off the page.
    func coverShadow() -> some View {
        let flat = [.poster, .studio, .quiet].contains(Theme.look)
        return shadow(color: .black.opacity(flat ? 0 : Theme.look == .daylight ? 0.16 : 0.34), radius: flat ? 0 : 7, y: flat ? 0 : 5)
    }
}

private struct Looked: ViewModifier {
    func body(content: Content) -> some View {
        content.foregroundStyle(Theme.text).tint(Theme.accent).preferredColorScheme(Theme.scheme)
    }
}

private struct LookTitle: ViewModifier {
    let size: CGFloat, page: Bool
    func body(content: Content) -> some View {
        switch Theme.look {
        case .poster: content.font(.system(size: size * (page ? 1.75 : 1.3), weight: .black)).tracking(page ? -2 : -0.8)
        case .studio: content.font(.system(size: size * 0.8, weight: .bold))
        case .glass: content.font(.system(size: size, weight: .bold)).tracking(-0.4)
        default: content.font(.system(size: size, weight: .bold))
        }
    }
}

/// What's behind everything: the cover's colors as soft light (Glass, Record Shelf), one flat color of it
/// (Poster), or a plain page. The light is made once per song (nothing is blurred live), and held dark enough
/// that words over it stay readable.
struct GlowView: View {
    let id: String?
    @State private var glow: PlatformImage?
    @State private var flat: Color?

    var body: some View {
        let look = Theme.look
        ZStack {
            Theme.bg
            switch look {
            case .glass:
                RadialGradient(colors: [Color(hex: 0x35506B), .clear], center: .topLeading, startRadius: 0, endRadius: 800)
                RadialGradient(colors: [Color(hex: 0x4A3A66), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 800)
            case .shelf:
                RadialGradient(colors: [Color(red: 0.30, green: 0.196, blue: 0.133), .clear], center: .topLeading, startRadius: 0, endRadius: 700)
            case .poster: flat ?? Theme.bg
            default: EmptyView()
            }
            if let glow, look == .glass || look == .shelf {
                Image(platform: glow).resizable().interpolation(.high).transition(.opacity).id(ObjectIdentifier(glow))
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: "\(id ?? "") \(look.rawValue)") {
            switch look {
            case .glass, .shelf:
                let next = await ArtCache.shared.glow(id, warm: look == .shelf)
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.8)) { glow = next }
            case .poster:
                let next = await ArtCache.shared.poster(id)
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.5)) { flat = next }
            default: glow = nil; flat = nil
            }
        }
    }
}

extension ArtCache {
    func glow(_ id: String?, warm: Bool) async -> PlatformImage? {
        guard let id, let cg = await image(id)?.cg else { return nil }
        return await Task.detached(priority: .utility) { Self.glow(of: cg, wood: warm) }.value
    }

    /// Poster's page: the cover's own color, strong, and dark enough for light words.
    func poster(_ id: String?) async -> Color? {
        guard let id, let cg = await image(id)?.cg else { return nil }
        return await Task.detached(priority: .utility) { () -> Color? in
            var px = [UInt8](repeating: 0, count: 256)
            let ok = px.withUnsafeMutableBytes { buf -> Bool in
                guard let c = CGContext(data: buf.baseAddress, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                c.interpolationQuality = .medium
                c.draw(cg, in: CGRect(x: 0, y: 0, width: 8, height: 8))
                return true
            }
            guard ok else { return nil }
            // The spots with the most color count most.
            var sum = (0.0, 0.0, 0.0), all = 0.0
            for i in stride(from: 0, to: 256, by: 4) {
                let c = (Double(px[i]), Double(px[i + 1]), Double(px[i + 2]))
                let top = max(c.0, c.1, c.2), w = 0.02 + (top - min(c.0, c.1, c.2)) / 255
                sum.0 += c.0 * w; sum.1 += c.1 * w; sum.2 += c.2 * w; all += w
            }
            var c = [sum.0 / all, sum.1 / all, sum.2 / all]
            let mean = 0.3 * c[0] + 0.59 * c[1] + 0.11 * c[2]
            c = c.map { max(0, mean + ($0 - mean) * 1.6) }
            let light = max(1, 0.3 * c[0] + 0.59 * c[1] + 0.11 * c[2]), k = 58 / light
            return Color(red: min(0.6, c[0] * k / 255), green: min(0.6, c[1] * k / 255), blue: min(0.6, c[2] * k / 255))
        }.value
    }

    /// Five by five spots of the cover, evened out, then melted together.
    private nonisolated static func glow(of cover: CGImage, wood warmth: Bool) -> PlatformImage? {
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
            let light = 0.3 * rgb[0] + 0.59 * rgb[1] + 0.11 * rgb[2], k = min(1, (warmth ? 70 : 84) / max(light, 1))
            // A gray spot (a black-and-white cover) takes the wood's warmth instead of a cold gray.
            let top = max(rgb.max() ?? 0, 1), warm = 0.75 * (1 - min(1, (top - (rgb.min() ?? 0)) / top * 4))
            for j in 0..<3 {
                let own = min(150, max(0, (light + (rgb[j] - light) * 1.35) * k)), wood = light * k * [1.3, 0.93, 0.68][j]
                let v = warmth ? (own + (wood - own) * warm) * 0.86 + [31.0, 22, 17][j] * 0.14 : own * 0.88 + [22.0, 32, 43][j] * 0.12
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

/// Record Shelf only: the board a row of covers stands on. Each cover brings its own piece, `gap` wide of it, so the pieces meet.
struct ShelfBoard: View {
    var gap: CGFloat = 14

    var body: some View {
        if Theme.look == .shelf {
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

/// The cover in the player: a record that turns in Record Shelf, else the cover itself.
struct RecordView: View {
    let id: String?
    let playing: Bool
    /// Glass shows it round in a small player.
    var small = false
    /// A turning record in every look (StandBy).
    var vinyl = false

    var body: some View {
        if vinyl || Theme.look == .shelf { SpinningRecord(id: id, playing: playing) }
        else if small, Theme.look == .glass { ArtworkView(id: id, radius: 400).overlay(Circle().strokeBorder(Theme.edge)) }
        else { ArtworkView(id: id, radius: small ? min(Theme.cover, 8) : Theme.cover * 1.4) }
    }
}

/// The record that plays: its label is the song's cover, and it turns while music plays. The system turns
/// it (Core Animation), so it takes the app no work. It keeps still with Reduce Motion and Low Power Mode.
private struct SpinningRecord: View {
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

/// Poster's Home opens with what's playing, as big as it goes.
struct PosterHero: View {
    let title: String, line: String
    let artID: String?
    let playing: Bool
    let toggle: () -> Void, next: () -> Void
    var size: CGFloat = 84
    /// The song was clicked: over the whole screen (4.4).
    var open: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: size * 0.22) {
            Text(title).font(.system(size: size, weight: .black)).tracking(-size * 0.045).lineSpacing(-size * 0.16)
                .lineLimit(3).minimumScaleFactor(0.4).fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle()).onTapGesture(perform: open)
            HStack(spacing: 14) {
                Button(action: toggle) {
                    Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 20, weight: .bold)).foregroundStyle(Theme.ink)
                        .frame(width: 54, height: 54).background(Theme.accent, in: Circle())
                }
                .accessibilityLabel(playing ? "Pause" : "Play")
                Button(action: next) { Image(systemName: "forward.end.fill").font(.system(size: 18, weight: .bold)).frame(width: 36, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("Next song")
                Text(line).font(.callout.weight(.bold)).lineLimit(1)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottomTrailing) {
            if artID != nil { ArtworkView(id: artID, radius: 400).frame(width: size * 1.5, height: size * 1.5).onTapGesture(perform: open) }
        }
    }
}

// MARK: the logo and the sleeves

/// The app's logo: the one picked in Settings, or a given one.
struct LogoMark: View {
    let size: CGFloat
    var logo: LogoID? = nil

    var body: some View {
        let logo = logo ?? Looks.shared.logo
        Canvas { g, box in
            let k = box.width / 100
            func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * k, y: y * k) }
            func fill(_ hex: Int) { g.fill(Path(CGRect(origin: .zero, size: box)), with: .color(Color(hex: hex))) }
            switch logo {
            case .record:
                func ring(_ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: (50 - r) * k, y: (50 - r) * k, width: 2 * r * k, height: 2 * r * k)) }
                fill(0xF2EAD9)
                g.fill(ring(36), with: .color(Color(hex: 0x1D1B19)))
                for r in [29.0, 24.5] { g.stroke(ring(r), with: .color(Color(hex: 0x3A3733)), lineWidth: 1.6 * k) }
                g.fill(ring(17.5), with: .color(Color(hex: 0xE4502E)))
                var m = Path()
                m.move(to: at(41.5, 57)); m.addLine(to: at(41.5, 43.5)); m.addLine(to: at(50, 52.5)); m.addLine(to: at(58.5, 43.5)); m.addLine(to: at(58.5, 57))
                g.stroke(m, with: .color(Color(hex: 0xF2EAD9)), style: StrokeStyle(lineWidth: 4.6 * k, lineCap: .round, lineJoin: .round))
            case .bars:
                fill(0x101014)
                for (x, y, h, hex) in [(15.5, 24.0, 52.0, 0xFF5A4E), (30, 36, 40, 0xFF8A3D), (44.5, 50, 26, 0xFFC53D), (59, 36, 40, 0xFF8A3D), (73.5, 24, 52, 0xFF5A4E)] {
                    g.fill(Path(roundedRect: CGRect(x: x * k, y: y * k, width: 11 * k, height: h * k), cornerRadius: 5.5 * k), with: .color(Color(hex: hex)))
                }
            case .pulse:
                fill(0x0B5D4A)
                var p = Path()
                p.move(to: at(14, 60)); p.addLine(to: at(24, 60)); p.addQuadCurve(to: at(31, 52), control: at(29, 60))
                p.addLine(to: at(37, 31)); p.addQuadCurve(to: at(42, 31), control: at(39.5, 24)); p.addLine(to: at(47.5, 58))
                p.addQuadCurve(to: at(52.5, 58), control: at(50, 67)); p.addLine(to: at(58, 31)); p.addQuadCurve(to: at(63, 31), control: at(60.5, 24))
                p.addLine(to: at(69, 52)); p.addQuadCurve(to: at(76, 60), control: at(71, 60)); p.addLine(to: at(86, 60))
                g.stroke(p, with: .color(Color(hex: 0xD6FF62)), style: StrokeStyle(lineWidth: 8.5 * k, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// A mix: a record sleeve on the shelf, a glass card, a soft card, a compact row or a flat block, by the look.
struct MixSleeve: View {
    let name: String
    let line: String
    let artID: String?
    let index: Int

    var body: some View {
        switch Theme.look {
        case .shelf: sleeve
        case .poster: block
        case .studio:
            HStack(spacing: 10) {
                ArtworkView(id: artID, radius: 3).frame(width: 46, height: 46)
                words(.callout.weight(.semibold), .caption2)
                Spacer(minLength: 0)
            }
            .padding(8).background(Theme.panel, in: RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.edge))
            .contentShape(Rectangle())
        case .glass:
            VStack(alignment: .leading, spacing: 10) {
                ArtworkView(id: artID, radius: 14)
                words(.headline, .caption).padding(.horizontal, 4).padding(.bottom, 4)
            }
            .padding(9).glass(17).contentShape(Rectangle())
        case .daylight:
            HStack(spacing: 14) {
                ArtworkView(id: artID, radius: 8).frame(width: 66, height: 66)
                words(.headline, .caption)
            }
            .padding(13).background(Theme.pastels[index % Theme.pastels.count], in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        case .quiet:
            VStack(alignment: .leading, spacing: 9) {
                ArtworkView(id: artID, radius: 8)
                words(.callout.weight(.semibold), .caption)
            }
            .contentShape(Rectangle())
        }
    }

    /// Two lines kept for the name's line, so cards beside each other are as tall.
    private func words(_ big: Font, _ small: Font) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(big).lineLimit(1)
            Text(line).font(small).foregroundStyle(Theme.dim).lineLimit(Theme.look == .studio ? 1 : 2, reservesSpace: Theme.look != .studio)
        }
        .foregroundStyle(Theme.text)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// How wide a mix is in this look, in a row that scrolls and at least in a grid.
    static var width: CGFloat { switch Theme.look { case .daylight: 270; case .studio: 210; default: 160 } }

    private var block: some View {
        GeometryReader { geo in
            let s = geo.size.width
            ZStack(alignment: .topLeading) {
                Theme.sleeves[index % Theme.sleeves.count][1]
                ArtworkView(id: artID, radius: 400).frame(width: s * 0.78, height: s * 0.78).position(x: s * 0.76, y: s * 0.8)
                Text(name.replacingOccurrences(of: " ", with: "\n")).font(.system(size: s * 0.165, weight: .black)).tracking(-1.2)
                    .lineSpacing(-4).lineLimit(3).minimumScaleFactor(0.5).foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 5).padding(s * 0.07)
            }
        }
        .aspectRatio(1, contentMode: .fit).clipped().contentShape(Rectangle())
        .accessibilityElement(children: .ignore).accessibilityLabel("\(name), \(line)")
    }

    private var sleeve: some View {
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
