#if os(macOS) || os(iOS)
import SwiftUI

/// Pick one of the six looks and three logos: shown the first time Musiplex opens, and in Settings.
/// A click changes the whole app right away.
struct LookPicker: View {
    #if os(macOS)
    private let columns = [GridItem(.adaptive(minimum: 168, maximum: 260), spacing: 12)]
    #else
    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 260), spacing: 12)]
    #endif

    var body: some View {
        let looks = Looks.shared
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(LookID.allCases) { look in
                    let on = looks.look == look
                    Button { withAnimation(.easeInOut(duration: 0.3)) { looks.pick(look) } } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            LookPreview(look: look).frame(height: 96)
                                .environment(\.colorScheme, look == .daylight ? .light : .dark)      // Daylight shows its bright side
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.text.opacity(0.14)))
                            HStack(spacing: 5) {
                                Text(look.name).font(.callout.weight(.bold))
                                Spacer(minLength: 0)
                                if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent) }
                            }
                            Text(look.line).font(.caption).foregroundStyle(Theme.dim).lineLimit(3, reservesSpace: true).multilineTextAlignment(.leading)
                        }
                        .padding(9)
                        .background(on ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(on ? Theme.accent : Theme.text.opacity(0.1), lineWidth: on ? 2 : 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(look.name). \(look.line)").accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Accent color").font(.callout.weight(.bold))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 38, maximum: 44), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(AccentID.allCases) { a in
                        let on = looks.accent == a, c = a.colors ?? (Theme.style.accent, Theme.style.accent2)
                        Button { withAnimation(.easeInOut(duration: 0.3)) { looks.pick(a) } } label: {
                            Circle().fill(LinearGradient(colors: [c.0, c.1], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .overlay { if a == .look { Image(systemName: "paintpalette.fill").font(.system(size: 12)).foregroundStyle(Theme.style.ink) } }
                                .frame(width: 28, height: 28).padding(4)
                                .overlay(Circle().strokeBorder(on ? Theme.text : .clear, lineWidth: 2))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(a.name).accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            .padding(.leading, 4)
            HStack(spacing: 14) {
                Text("Logo").font(.callout.weight(.bold))
                ForEach(LogoID.allCases) { logo in
                    let on = looks.logo == logo
                    Button { looks.pick(logo) } label: {
                        VStack(spacing: 5) {
                            LogoMark(size: 46, logo: logo).padding(4)
                                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(on ? Theme.accent : .clear, lineWidth: 2))
                            Text(logo.name).font(.caption).foregroundStyle(on ? Theme.text : Theme.dim)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(logo.name) logo").accessibilityAddTraits(on ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 4)
        }
    }
}

/// The app in miniature, in one look.
private struct LookPreview: View {
    let look: LookID
    private static let covers: [(Int, Int)] = [(0x0F3D5C, 0xF2A65A), (0xF7BE28, 0x24262B), (0x5C0F2E, 0xF6C6C6), (0x0C4F55, 0x9AD5E8)]

    var body: some View {
        let s = look.style, top = look == .daylight || look == .poster
        VStack(spacing: 0) {
            if top {
                HStack(spacing: 6) { ForEach(0..<4) { i in Capsule().fill(i == 0 ? s.accent : s.dim.opacity(0.5)).frame(width: 14, height: 3) }; Spacer() }
                    .padding(.horizontal, 9).frame(height: 13)
            }
            HStack(spacing: s.floats ? 5 : 0) {
                if !top {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(0..<5) { i in Capsule().fill(i == 0 ? s.accent : s.dim.opacity(0.5)).frame(width: 18, height: 3) }
                        Spacer(minLength: 0)
                    }
                    .padding(6).background(s.glass, in: RoundedRectangle(cornerRadius: s.floats ? 6 : 0))
                }
                page(s).padding(.horizontal, 7).padding(.top, 6)
            }
            .padding(s.floats ? 4 : 0)
            HStack(spacing: 5) {
                cover(0, look == .glass || look == .shelf ? 9 : min(s.cover, 3)).frame(width: 12, height: 12)
                Capsule().fill(s.text.opacity(0.2)).frame(height: 2.5).overlay(alignment: .leading) { Capsule().fill(s.accent).frame(width: 40) }
                RoundedRectangle(cornerRadius: look == .studio ? 2 : 6).fill(look == .glass || look == .quiet ? .white : s.accent).frame(width: 11, height: 11)
            }
            .padding(.horizontal, 7).frame(height: 18)
            .background(s.glass, in: RoundedRectangle(cornerRadius: s.floats ? 9 : 0))
            .padding(s.floats ? 4 : 0)
        }
        .background {
            ZStack {
                s.bg
                if look == .glass {
                    RadialGradient(colors: [Color(hex: 0xB0793F), .clear], center: .topLeading, startRadius: 0, endRadius: 110)
                    RadialGradient(colors: [Color(hex: 0x3B6FA8), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 150)
                }
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func page(_ s: LookStyle) -> some View {
        switch look {
        case .studio:
            VStack(spacing: 3) {
                ForEach(0..<5) { i in
                    HStack(spacing: 4) {
                        cover(i, 1).frame(width: 7, height: 7)
                        Capsule().fill(i == 1 ? s.accent : s.text.opacity(0.8)).frame(width: 34, height: 2.5)
                        Spacer(minLength: 0)
                        Capsule().fill(s.dim.opacity(0.6)).frame(width: 12, height: 2.5)
                    }
                    .padding(.horizontal, 3).frame(height: 10).background(i == 1 ? s.raised : .clear)
                }
                Spacer(minLength: 0)
            }
        case .poster:
            VStack(alignment: .leading, spacing: 4) {
                Text("Slow Harbor").font(.system(size: 19, weight: .black)).tracking(-1).foregroundStyle(s.text)
                HStack(spacing: 0) { ForEach(0..<4) { i in Color(hex: Self.covers[(i + 1) % 4].0).overlay(alignment: .bottomTrailing) { Circle().fill(Color(hex: Self.covers[(i + 1) % 4].1)).frame(width: 16) } } }
                    .clipped()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            VStack(alignment: .leading, spacing: 0) {
                Capsule().fill(s.text).frame(width: 38, height: 4).padding(.bottom, 6)
                HStack(spacing: 6) { ForEach(0..<4) { i in cover(i, min(s.cover * 0.4, 5)).aspectRatio(1, contentMode: .fit) } }
                if look == .shelf { Rectangle().fill(Theme.wood).frame(height: 4).padding(.horizontal, -4) }
                Spacer(minLength: 0)
            }
        }
    }

    private func cover(_ i: Int, _ radius: CGFloat) -> some View {
        let c = Self.covers[i % 4]
        return Color(hex: c.0).overlay { Circle().fill(Color(hex: c.1)).scaleEffect(0.55) }.clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// The picker as the first thing you see.
struct LookWelcome: View {
    let done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Pick your look").font(.title.bold())
                        Text("Six designs and three logos. You can change them any time in Settings.").font(.callout).foregroundStyle(Theme.dim)
                    }
                    LookPicker()
                }
                .padding(22)
            }
            HStack {
                Spacer()
                Button { Looks.shared.done(); done() } label: {
                    Text("Use \(Looks.shared.look.name)").font(.headline).foregroundStyle(Theme.ink)
                        .padding(.horizontal, 26).padding(.vertical, 11).background(Theme.accent, in: Theme.pill)
                }
                .buttonStyle(.plain).keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 22).padding(.vertical, 14)
        }
    }
}
#endif
