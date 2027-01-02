import SwiftUI

/// The iPhone's menu: a panel that slides in from the left, with every page in it.
/// (The iPad has room for tabs, so it keeps them.)
struct PhoneSidebar: View {
    @Environment(\.accessibilityReduceMotion) private var still
    static let width: CGFloat = 296

    @Environment(PhoneModel.self) private var model
    @Binding var tab: PhoneTab
    @Binding var isOpen: Bool
    /// 0 closed … 1 open; follows the finger during a swipe.
    let progress: CGFloat
    let showLink: () -> Void
    let showWalkthrough: () -> Void
    let showBrowser: () -> Void
    var showWrapped: () -> Void = {}
    var showOnline: () -> Void = {}
    /// Settings, at Your Own Server.
    var showServer: () -> Void = {}
    /// Opens one of your playlists (3.3.6).
    var openPlaylist: (String) -> Void = { _ in }
    /// Down to the narrow strip, or all the way in.
    var shrink: () -> Void = {}
    var hide: () -> Void = {}
    @AppStorage(ServerLinks.key) private var serverLinks = true
    @Namespace private var highlight

    var body: some View {
        ZStack(alignment: .leading) {
            Color.black.opacity(0.6 * progress)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { close() }
                .allowsHitTesting(isOpen)
                .accessibilityLabel("Close menu")
                .accessibilityAddTraits(.isButton)
            panel
                .frame(width: Self.width)
                .offset(x: (progress - 1) * (Self.width + 40))
        }
        .accessibilityHidden(!isOpen)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                LogoMark(size: 42)
                Text("Musiplex").font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 4)
                // Smaller: the strip beside the page, or hidden.
                Button { if settled { shrink() } } label: {
                    Image(systemName: "sidebar.left").font(.system(size: 16, weight: .semibold))
                        .frame(width: 36, height: 36).background(Theme.raised, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Make the menu narrow")
                Button { if settled { hide() } } label: {
                    Image(systemName: "chevron.left.2").font(.system(size: 14, weight: .bold))
                        .frame(width: 36, height: 36).background(Theme.raised, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide the menu")
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 18)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    section("Library")
                    ForEach(Array([PhoneTab.home, .songs, .albums, .artists, .playlists, .downloaded, .floaters].enumerated()), id: \.element) { i, t in row(t).offset(x: late(i)) }
                    section("Tools").padding(.top, 16)
                    ForEach(Array([PhoneTab.sound, .focus, .history, .settings].enumerated()), id: \.element) { i, t in row(t).offset(x: late(i + 7)) }
                    if StandBy.shared.settings.on { actionRow(StandBy.symbol, "StandBy") { StandBy.shared.show() } }
                    actionRow("globe", "Browser", action: showBrowser)
                    // December 1 – January 1 only.
                    actionRow(Wrapped.isOpen() ? "gift.fill" : "chart.bar.fill",
                              Wrapped.isOpen() ? "Wrapped \(String(Wrapped.year()))" : "Your Stats", action: showWrapped)
                    let lists = model.shownPlaylists
                    if !lists.isEmpty, progress > 0 {
                        section("Your Playlists").padding(.top, 16)
                        ForEach(lists.prefix(60)) { list in
                            Button {
                                guard settled else { return }
                                openPlaylist(list.id)
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkView(id: list.trackIDs.first, radius: 6).frame(width: 30, height: 30)
                                    Text(list.name).font(.body.weight(.medium)).lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text("\(list.trackIDs.count)").font(.caption.weight(.semibold)).monospacedDigit()
                                        .foregroundStyle(Theme.dim)
                                }
                                .padding(.horizontal, 12).frame(height: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if ServerLinks.visible(on: serverLinks, owner: model.online?.owner == true) {
                        section("Your Own Server").padding(.top, 16)
                        ForEach(ServerKind.allCases) { kind in
                            actionRow(kind.title, action: showServer) {
                                ServerIcon(kind: kind, size: 22).foregroundStyle(Theme.accent)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
            }
            .scrollBounceBehavior(.basedOnSize)

            VStack(spacing: 8) {
                footer(action: showLink) {
                    Image(systemName: model.link == .nearby ? "dot.radiowaves.left.and.right" : "desktopcomputer")
                        .foregroundStyle(model.isLinked ? Theme.accent : Theme.dim).frame(width: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.isLinked ? model.macName : "Not connected").font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(status).font(.caption).foregroundStyle(Theme.dim)
                    }
                    Spacer(minLength: 0)
                    Circle().fill(model.isLinked ? Color.green : Color.gray).frame(width: 8, height: 8)
                }
                footer(action: showOnline) {
                    let signedIn = model.online != nil && model.link != .signIn
                    Image(systemName: "cloud.fill").foregroundStyle(signedIn ? Theme.accent : Theme.dim).frame(width: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Musiplex Online").font(.subheadline.weight(.semibold))
                        Text(signedIn ? "Signed in as \(model.online?.user ?? "")" : "Your music from anywhere")
                            .font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                footer(action: showWalkthrough) {
                    Image(systemName: "questionmark.circle").foregroundStyle(Theme.dim).frame(width: 26)
                    Text("Walkthrough").font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 12)
        }
        .foregroundStyle(Theme.text)
        .frame(maxHeight: .infinity, alignment: .top)
        .background {
            UnevenRoundedRectangle(bottomTrailingRadius: 34, topTrailingRadius: 34, style: .continuous)
                .fill(Theme.panel)
                .overlay(alignment: .topLeading) {
                    // A soft glow behind the logo.
                    Circle().fill(Theme.gradient).frame(width: 260, height: 260).blur(radius: 80)
                        .opacity(0.28).offset(x: -70, y: -90)
                }
                .clipShape(UnevenRoundedRectangle(bottomTrailingRadius: 34, topTrailingRadius: 34, style: .continuous))
                .overlay(UnevenRoundedRectangle(bottomTrailingRadius: 34, topTrailingRadius: 34, style: .continuous)
                    .strokeBorder(Theme.text.opacity(0.08)))
                .shadow(color: .black.opacity(0.5 * progress), radius: 24, x: 8)
                .ignoresSafeArea()
        }
    }

    /// Rows further down come in later (4.6). It follows your finger, like the menu itself.
    private func late(_ i: Int) -> CGFloat { still ? 0 : -CGFloat(i + 1) * 9 * (1 - progress) }

    private func section(_ title: String) -> some View {
        Text(title.uppercased()).font(.caption2.weight(.bold)).kerning(0.8).foregroundStyle(Theme.dim)
            .padding(.horizontal, 12).padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ t: PhoneTab) -> some View {
        let on = t == tab
        return Button {
            guard settled else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { tab = t; isOpen = false }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: t.symbol).font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.accent).frame(width: 26)
                Text(t.label).font(.body.weight(on ? .bold : .medium))
                Spacer(minLength: 4)
                if let b = badge(t) {
                    Text(b).font(.caption.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(on ? Theme.text.opacity(0.85) : Theme.dim)
                }
            }
            .padding(.horizontal, 12).frame(height: 48)
            .background {
                if on {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.raised)
                        .matchedGeometryEffect(id: "on", in: highlight)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// A row that opens something over the app (not a page of it).
    private func actionRow(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        actionRow(label, action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.accent)
        }
    }

    private func actionRow(_ label: String, action: @escaping () -> Void, @ViewBuilder icon: () -> some View) -> some View {
        Button {
            guard settled else { return }
            close()
            action()
        } label: {
            HStack(spacing: 14) {
                icon().frame(width: 26)
                Text(label).font(.body.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.forward").font(.caption.weight(.semibold)).foregroundStyle(Theme.dim)
            }
            .padding(.horizontal, 12).frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Only worked out while the menu shows.
    private func badge(_ t: PhoneTab) -> String? {
        guard progress > 0 else { return nil }
        func count(_ n: Int) -> String? { n > 0 ? n.formatted() : nil }
        switch t {
        case .songs: return count(model.songs.count)
        case .albums: return count(model.albums.count)
        case .artists: return count(Set(model.songs.map(\.artist)).count)
        case .playlists: return count(model.shownPlaylists.count)
        case .downloaded: return count(model.downloads.tracks.count)
        case .focus: return PhoneFocus.shared.state.on ? "On" : nil
        case .sound: return SoundTuning.shared.settings.enabled ? "On" : nil
        case .floaters: return count(model.floaters.pending + model.floating.count)
        case .home, .history, .settings: return nil
        }
    }

    private var status: String {
        switch model.link {
        case .wifi: model.viaUSB ? "Connected by USB" : "Connected"
        case .nearby: "Connected by Bluetooth"
        case .connecting: "Connecting…"
        case .searching: "Searching…"
        case .needsPIN: "Tap to enter the PIN"
        case .signIn: "Tap to sign in"
        case .offline: "Tap to connect"
        }
    }

    private func footer(action: @escaping () -> Void, @ViewBuilder _ label: () -> some View) -> some View {
        Button { if settled { close(); action() } } label: {
            HStack(spacing: 12, content: label)
                .padding(.horizontal, 12).frame(minHeight: 50)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Fully open: a swipe that closes the menu doesn't also press the row it started on.
    private var settled: Bool { isOpen && progress > 0.98 }

    private func close() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { isOpen = false }
    }
}

/// The sidebar's middle size (3.3.6): a narrow strip beside the page with the main pages and
/// your playlists' covers. Swipe right (or tap ›) for the full menu, left to hide it.
struct PhoneRail: View {
    static let width: CGFloat = 72

    @Environment(PhoneModel.self) private var model
    @Binding var tab: PhoneTab
    let expand: () -> Void
    let hide: () -> Void
    let openPlaylist: (String) -> Void

    var body: some View {
        VStack(spacing: 6) {
            Button(action: expand) {
                Image(systemName: "sidebar.right").font(.system(size: 17, weight: .semibold))
                    .frame(width: 46, height: 46).background(Theme.raised, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open the full menu")
            .padding(.top, 8)
            ForEach([PhoneTab.home, .songs, .albums, .artists, .playlists, .downloaded, .settings]) { t in
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { tab = t }
                } label: {
                    Image(systemName: t.symbol).font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 50, height: 44)
                        .background {
                            if t == tab {
                                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.raised)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t.label)
                .accessibilityAddTraits(t == tab ? .isSelected : [])
            }
            Divider().overlay(Theme.text.opacity(0.1)).padding(.horizontal, 14).padding(.vertical, 4)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(model.shownPlaylists) { list in
                        Button { openPlaylist(list.id) } label: {
                            ArtworkView(id: list.trackIDs.first, radius: 9).frame(width: 48, height: 48)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(list.name)
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
            Button(action: hide) {
                Image(systemName: "chevron.left.2").font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.dim)
                    .frame(width: 46, height: 40)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide the menu")
            .padding(.bottom, 6)
        }
        .foregroundStyle(Theme.text)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .background {
            UnevenRoundedRectangle(bottomTrailingRadius: 22, topTrailingRadius: 22, style: .continuous)
                .fill(Theme.glass)
                .overlay(UnevenRoundedRectangle(bottomTrailingRadius: 22, topTrailingRadius: 22, style: .continuous)
                    .strokeBorder(Theme.edge))
                .ignoresSafeArea()
        }
    }
}
