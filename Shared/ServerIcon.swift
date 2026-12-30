import SwiftUI

/// The kinds of home server: an Android device, a Linux computer, a Windows PC or a Mac (4.4), each with a
/// small server in its corner.
enum ServerKind: String, CaseIterable, Identifiable {
    case android, linux, windows, mac
    var id: String { rawValue }

    var title: String {
        switch self {
        case .android: "Android Server"
        case .linux: "Linux Server"
        case .windows: "Windows Server"
        case .mac: "Mac Server"
        }
    }
    var detail: String {
        switch self {
        case .android: "An Android phone, tablet or TV box at home, set up with a few commands."
        case .linux: "A Linux computer at home (a spare PC or a Raspberry Pi): one download that sets it all up."
        case .windows: "A Windows PC at home: the Musiplex installer, then a window that sets it all up."
        case .mac: "A Mac at home that stays on: the Musiplex Server app sets it all up."
        }
    }
    /// Under the guide's title.
    var place: String {
        switch self {
        case .android: "Musiplex Online on an Android device at home"
        case .linux: "Musiplex Online on a Linux computer at home"
        case .windows: "Musiplex Online on a Windows PC at home"
        case .mac: "Musiplex Online on a Mac at home"
        }
    }
    var steps: [GuideStep] {
        switch self {
        case .android: ServerGuide.android
        case .linux: ServerGuide.linux
        case .windows: ServerGuide.windows
        case .mac: ServerGuide.mac
        }
    }
    /// A download from Musiplex's releases (Android's is set up with commands instead).
    var download: URL? { self == .android ? nil : URL(string: "https://github.com/Mozaix/Musiplex/releases/latest") }
}

/// Where the server shortcuts in the sidebar go, and when they show.
enum ServerLinks {
    /// Settings › Your Own Server › Show in the sidebar.
    static let key = "showServerLinks"
    /// Shown until a server is set up (signed in as its owner) or turned off in Settings.
    static func visible(on: Bool, owner: Bool) -> Bool { on && !owner }
}

/// Drawn on a 24-point grid, filled even-odd, so the holes (the penguin's belly, the phone's
/// screen, the server's lights) show what's behind.
struct ServerIconShape: Shape {
    var kind: ServerKind

    func path(in rect: CGRect) -> Path {
        var p = Path()
        if kind == .linux {
            p.move(to: .init(x: 8, y: 2))
            p.addCurve(to: .init(x: 4.5, y: 6), control1: .init(x: 5.8, y: 2), control2: .init(x: 4.5, y: 3.8))
            p.addCurve(to: .init(x: 3.3, y: 9.1), control1: .init(x: 4.5, y: 7.1), control2: .init(x: 4, y: 8.1))
            p.addCurve(to: .init(x: 2, y: 14), control1: .init(x: 2.4, y: 10.6), control2: .init(x: 2, y: 12.4))
            p.addCurve(to: .init(x: 8, y: 21), control1: .init(x: 2, y: 17.5), control2: .init(x: 4.7, y: 21))
            p.addCurve(to: .init(x: 14, y: 14), control1: .init(x: 11.3, y: 21), control2: .init(x: 14, y: 17.5))
            p.addCurve(to: .init(x: 12.7, y: 9.1), control1: .init(x: 14, y: 12.4), control2: .init(x: 13.6, y: 10.6))
            p.addCurve(to: .init(x: 11.5, y: 6), control1: .init(x: 12, y: 8.1), control2: .init(x: 11.5, y: 7.1))
            p.addCurve(to: .init(x: 8, y: 2), control1: .init(x: 11.5, y: 3.8), control2: .init(x: 10.2, y: 2))
            p.closeSubpath()
            p.addEllipse(in: CGRect(x: 4.6, y: 9.5, width: 6.8, height: 10))            // belly
            p.addEllipse(in: CGRect(x: 5.9, y: 4.8, width: 1.6, height: 1.6))           // eyes
            p.addEllipse(in: CGRect(x: 8.5, y: 4.8, width: 1.6, height: 1.6))
            p.move(to: .init(x: 7, y: 7.1))                                              // beak
            p.addLine(to: .init(x: 9, y: 7.1))
            p.addLine(to: .init(x: 8, y: 8.4))
            p.closeSubpath()
            p.addEllipse(in: CGRect(x: 4.6, y: 21.1, width: 3, height: 1.6))            // feet
            p.addEllipse(in: CGRect(x: 8.4, y: 21.1, width: 3, height: 1.6))
        } else if kind == .windows || kind == .mac {
            p.addRoundedRect(in: CGRect(x: 1, y: 3, width: 13, height: 10), cornerSize: .init(width: 1.4, height: 1.4))   // a PC's screen
            p.addRect(CGRect(x: 2.6, y: 4.6, width: 9.8, height: 6.8))
            p.addRect(CGRect(x: 6.6, y: 13, width: 1.8, height: 3.5))                                                   // its stand
            p.addRoundedRect(in: CGRect(x: 4, y: 16.5, width: 7, height: 1.6), cornerSize: .init(width: 0.8, height: 0.8))
        } else {
            p.addRoundedRect(in: CGRect(x: 3, y: 2, width: 10, height: 20), cornerSize: .init(width: 2, height: 2))
            p.addRect(CGRect(x: 4.6, y: 4.2, width: 6.8, height: 14))                    // screen
            p.addEllipse(in: CGRect(x: 7.2, y: 19.1, width: 1.6, height: 1.6))          // button
        }
        // The small server in the corner: two units, each with a light.
        for y in [13.5, 18.75] {
            p.addRoundedRect(in: CGRect(x: 15, y: y, width: 8, height: 4.25), cornerSize: .init(width: 0.8, height: 0.8))
            p.addEllipse(in: CGRect(x: 16.3, y: y + 1.4, width: 1.4, height: 1.4))
        }
        let scale = min(rect.width, rect.height) / 24
        return p.applying(CGAffineTransform(scaleX: scale, y: scale)
            .translatedBy(x: rect.minX / scale + (rect.width / scale - 24) / 2, y: rect.minY / scale + (rect.height / scale - 24) / 2))
    }
}

struct ServerIcon: View {
    var kind: ServerKind
    var size: CGFloat = 20

    var body: some View {
        ServerIconShape(kind: kind)
            .fill(style: FillStyle(eoFill: true))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
