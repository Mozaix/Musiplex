import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var still
    private var covered: Bool { model.showPlayer && model.shownTrack != nil }

    var body: some View {
        VStack(spacing: 0) {
            if Theme.topTabs { TopTabs() }
            HStack(spacing: Theme.floats ? 8 : 0) {
                if !Theme.topTabs { Sidebar() }
                MainView()
                if model.showQueue { QueuePanel() }
            }
            .padding(.horizontal, Theme.floats ? 5 : 0)
            .padding(.top, Theme.floats ? 5 : 0)
            PlayerBar()
        }
        // Under the full-screen player, nothing here can be clicked or read out.
        .allowsHitTesting(!covered)
        .accessibilityHidden(covered)
        .foregroundStyle(Theme.text)
        .background(GlowView(id: model.onlineHere ? model.online.live.localArtID : model.session.state.currentID))
        .overlay {
            if covered { FullPlayer().transition(.genie(to: 0.04, still: still)) }
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.88), value: model.showPlayer)
        .overlay { ArcLayer() }
        .edgeGlow(model.library.scanning || model.online.running, corner: 12)
        .ignoresSafeArea()
        .dropDestination(for: URL.self) { urls, _ in
            model.library.add(urls)
            return true
        }
        .sheet(item: Binding(get: { model.editing }, set: { model.editing = $0 })) { track in
            EditInfoSheet(track: track, save: { model.library.edit(track.id, $0) }, close: { model.editing = nil })
        }
        .sheet(item: Binding(get: { model.sharing }, set: { model.sharing = $0 })) { track in
            ShareCardSheet(track: track) { model.sharing = nil }
        }
        .sheet(isPresented: Binding(get: { model.showTogether }, set: { model.showTogether = $0 })) {
            TogetherSheet(state: model.session.state, link: { model.jamLink($0) },
                          send: { a, v, t in model.session.perform(Command(action: a, value: v, text: t)) },
                          close: { model.showTogether = false })
        }
        .sheet(item: Binding(get: { model.serverGuide }, set: { model.serverGuide = $0 })) { kind in
            ServerGuideView(kind: kind) { model.serverGuide = nil }
        }
        .sheet(isPresented: Binding(get: { model.showWalkthrough }, set: { model.showWalkthrough = $0; if !$0 { Walkthrough.markSeen(); Looks.shared.done() } })) {
            WalkthroughView(pages: Walkthrough.shown(Walkthrough.pages)) { model.showWalkthrough = false }
                .frame(width: 660, height: 620)
        }
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                MorphText(toast)
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 104)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onTapGesture { model.toast = nil }
            }
        }
        .animation(.spring(duration: 0.35), value: model.toast)
        .alert(model.playlistPrompt?.renaming == nil ? "New Playlist" : "Rename Playlist",
               isPresented: Binding(get: { model.playlistPrompt != nil }, set: { if !$0 { model.playlistPrompt = nil } })) {
            TextField("Playlist name", text: Binding(get: { model.playlistPrompt?.name ?? "" },
                                                     set: { model.playlistPrompt?.name = $0 }))
            Button(model.playlistPrompt?.renaming == nil ? "Create" : "Rename") { model.finishPlaylistPrompt() }
            Button("Cancel", role: .cancel) { model.playlistPrompt = nil }
        }
    }
}

// MARK: Sidebar

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @AppStorage(ServerLinks.key) private var serverLinks = true
    @Environment(\.openWindow) private var openWindow
    @AppStorage("sidebarWidth") private var width: Double = 236
    @AppStorage("sidebarCollapsed") private var collapsed = false
    @State private var dragStart: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if !collapsed {
                    LogoMark(size: 32)
                    Text("Musiplex").font(.system(size: 19, weight: .bold)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                Button { withAnimation(.snappy(duration: 0.25)) { collapsed.toggle() } } label: {
                    Image(systemName: "sidebar.left").font(.system(size: 14, weight: .semibold))
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.dim)
                .help(collapsed ? "Show the sidebar" : "Collapse the sidebar to icons")
            }
            .frame(maxWidth: .infinity, alignment: collapsed ? .center : .leading)
            .padding(.top, 34)
            .padding(.bottom, 18)
            .padding(.horizontal, collapsed ? 0 : 8)

            nav("Home", "house.fill", .home)
            nav("Songs", "music.note", .songs)
            nav("Albums", "square.stack.fill", .albums)
            nav("Artists", "music.mic", .artists)
            nav("Sound", "slider.vertical.3", .sound)
            nav("Settings", "gearshape.fill", .settings)
            Button { openWindow(id: "browser") } label: {
                HStack(spacing: 12) {
                    Image(systemName: "safari").frame(width: 20)
                    if !collapsed {
                        Text("Browser").fontWeight(.semibold).lineLimit(1)
                        Spacer()
                    }
                }
                .frame(maxWidth: .infinity, alignment: collapsed ? .center : .leading)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .foregroundStyle(Theme.dim)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open the browser — downloads go to Floating")
            action(model.online.account.map { "Online · \($0.user)" } ?? "Musiplex Online", "cloud.fill") {
                model.search = ""; model.route = .settings
            }
            if ServerLinks.visible(on: serverLinks, owner: model.online.account?.owner == true) {
                ForEach(ServerKind.allCases) { kind in
                    action(kind.title, icon: { ServerIcon(kind: kind, size: 18) }) {
                        model.search = ""; model.settingsFocus = "server"; model.route = .settings
                    }
                }
            }

            if collapsed {
                Divider().padding(.vertical, 10)
            } else {
                Text("LIBRARY").font(.caption2.weight(.semibold)).foregroundStyle(Theme.dim)
                    .padding(.top, 22).padding(.horizontal, 10).padding(.bottom, 4)
            }

            if !model.library.appleMusicConnected {
                action("Connect Apple Music", "applelogo") { model.connectAppleMusic() }
            }
            action("Import Files or Folder…", "plus") { model.importPanel() }

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    do {
                        if !collapsed {
                            Text("FOR YOU").font(.caption2.weight(.semibold)).foregroundStyle(Theme.dim)
                                .padding(.top, 12).padding(.horizontal, 10).padding(.bottom, 4)
                        }
                        forYouRow("Surprise", "sparkles", "Picks as it plays", id: "auto-surprise") { model.startSurprise() }
                        forYouRow("Guess", "wand.and.stars", model.library.guessMoment.capitalizedFirst, id: "auto-guess") {}
                        forYouRow("Made for You", "square.grid.2x2.fill",
                                  model.library.mixes.isEmpty ? "Mixes from your taste" : "\(model.library.mixes.count) mixes · Blend",
                                  id: "auto-made") {}
                        // December 1 – January 1 this is Wrapped; the rest of the year, Your Stats.
                        if Wrapped.isOpen() {
                            forYouRow("Wrapped \(String(Wrapped.year()))", "gift.fill", "Your year in music", id: "auto-stats") {}
                        } else {
                            forYouRow("Your Stats", "chart.bar.fill", "Top songs, artists, genres", id: "auto-stats") {}
                        }
                        if collapsed { Divider().padding(.vertical, 8) } else {
                        HStack {
                            Text("PLAYLISTS").font(.caption2.weight(.semibold)).foregroundStyle(Theme.dim)
                            Spacer()
                            Button { model.newPlaylist() } label: {
                                Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.dim)
                            .help("New Playlist")
                        }
                        .padding(.top, 12).padding(.horizontal, 10).padding(.bottom, 4)
                        }
                        if !collapsed, !model.library.playlists.contains(where: \.editable) {
                            Button { model.newPlaylist() } label: {
                                Label("Create Playlist", systemImage: "plus.rectangle.on.rectangle")
                                    .font(.callout).padding(.horizontal, 10).padding(.vertical, 4)
                                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.accent)
                        }
                        ForEach(model.library.playlists) { list in
                            let selected = model.route == .playlist(list.id) && model.search.isEmpty
                            Button {
                                model.search = ""
                                model.route = .playlist(list.id)
                            } label: {
                                HStack(spacing: 10) {
                                    ArtworkView(id: list.artID, radius: collapsed ? 6 : 4)
                                        .frame(width: collapsed ? 34 : 26, height: collapsed ? 34 : 26)
                                    if !collapsed {
                                        Text(list.name).lineLimit(1).font(.callout)
                                        Spacer(minLength: 0)
                                        if !list.editable {
                                            Image(systemName: list.id.hasPrefix("am-") ? "applelogo" : "doc.text")
                                                .font(.system(size: 9)).foregroundStyle(Theme.dim.opacity(0.6))
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: collapsed ? .center : .leading)
                                .help(list.name)
                                .padding(.horizontal, collapsed ? 0 : 8).padding(.vertical, 4)
                                .foregroundStyle(selected ? Theme.text : Theme.dim)
                                .background(selected ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu { PlaylistMenu(list: list) }
                            // Drag a playlist onto another to put it there.
                            .draggable(PlaylistDrag(id: list.id)) {
                                Text(list.name).padding(6).background(Theme.raised, in: RoundedRectangle(cornerRadius: 6))
                            }
                            .dropDestination(for: PlaylistDrag.self) { items, _ in
                                guard let moved = items.first, moved.id != list.id else { return false }
                                withAnimation(.snappy) { model.library.movePlaylist(moved.id, before: list.id) }
                                return true
                            }
                        }
                        if !collapsed {
                            Text("FOLDERS").font(.caption2.weight(.semibold)).foregroundStyle(Theme.dim)
                                .padding(.top, 12).padding(.horizontal, 10).padding(.bottom, 4)
                        }
                    }
                    ForEach(collapsed ? [] : model.library.sources, id: \.self) { source in
                        HStack(spacing: 8) {
                            Image(systemName: "folder.fill").font(.caption).foregroundStyle(Theme.accent)
                            Text((source as NSString).lastPathComponent).lineLimit(1).font(.callout)
                                .foregroundStyle(Theme.dim)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .help(source)
                        .contextMenu {
                            Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: source) }
                            Button("Remove from Library") { model.library.remove(source: source) }
                        }
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(collapsed ? 6 : 10)
        .frame(width: collapsed ? 68 : CGFloat(width))
        .side(.trailing, 17)
        // Drag the edge to make it any width; drag it far left to fold it down to icons.
        .overlay(alignment: .trailing) {
            Color.clear.frame(width: 8).contentShape(Rectangle())
                .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { v in
                        let start = dragStart ?? (collapsed ? 68 : width)
                        if dragStart == nil { dragStart = start }
                        let w = start + v.translation.width
                        if w < 130 { if !collapsed { withAnimation(.snappy(duration: 0.2)) { collapsed = true } } }
                        else {
                            if collapsed { withAnimation(.snappy(duration: 0.2)) { collapsed = false } }
                            width = min(max(w, 180), 460)
                        }
                    }
                    .onEnded { _ in dragStart = nil })
                .offset(x: 4)
        }
    }

    private func nav(_ title: String, _ icon: String, _ route: Route) -> some View {
        let selected = model.route == route && model.search.isEmpty
        return Button {
            model.search = ""
            model.route = route
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 20)
                if !collapsed {
                    Text(title).fontWeight(.semibold).lineLimit(1)
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, alignment: collapsed ? .center : .leading)
            .help(title)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .foregroundStyle(selected ? Theme.text : Theme.dim)
            .background(selected ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: min(11, Theme.style.corner), style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func forYouRow(_ title: String, _ icon: String, _ subtitle: String, id: String,
                           tap: @escaping () -> Void) -> some View {
        let selected = model.route == .playlist(id) && model.search.isEmpty
        return Button {
            model.search = ""
            model.route = .playlist(id)
            tap()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.ink)
                    .frame(width: collapsed ? 34 : 26, height: collapsed ? 34 : 26)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                if !collapsed {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title).font(.callout).lineLimit(1)
                        Text(subtitle).font(.caption2).foregroundStyle(Theme.dim).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: collapsed ? .center : .leading)
            .help(title)
            .padding(.horizontal, collapsed ? 0 : 8).padding(.vertical, 4)
            .foregroundStyle(selected ? Theme.text : Theme.dim)
            .background(selected ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func action(_ title: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
        action(title, icon: { Image(systemName: icon) }, run)
    }

    private func action(_ title: String, @ViewBuilder icon: () -> some View, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 12) {
                icon().frame(width: 20)
                if !collapsed {
                    Text(title).lineLimit(1)
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, alignment: collapsed ? .center : .leading)
            .help(title)
            .font(.callout)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .foregroundStyle(Theme.dim)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Daylight and Poster: the sidebar's pages as tabs along the top, with your playlists and the rest in menus.
struct TopTabs: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @AppStorage(ServerLinks.key) private var serverLinks = true

    var body: some View {
        let library = model.library
        HStack(spacing: 4) {
            LogoMark(size: 26).padding(.trailing, 8)
            tab("Home", .home); tab("Songs", .songs); tab("Albums", .albums); tab("Artists", .artists)
            menu("For You") {
                Button("Surprise", systemImage: "sparkles") { go(.playlist("auto-surprise")); model.startSurprise() }
                Button("Guess", systemImage: "wand.and.stars") { go(.playlist("auto-guess")) }
                Button("Made for You", systemImage: "square.grid.2x2.fill") { go(.playlist("auto-made")) }
                Button(Wrapped.isOpen() ? "Wrapped \(String(Wrapped.year()))" : "Your Stats", systemImage: "chart.bar.fill") { go(.playlist("auto-stats")) }
            }
            menu("Playlists") {
                Button("New Playlist…", systemImage: "plus") { model.newPlaylist() }
                Divider()
                ForEach(library.playlists) { list in Button(list.name) { go(.playlist(list.id)) } }
            }
            Spacer(minLength: 12)
            icon("slider.vertical.3", "Sound") { go(.sound) }
            icon("safari", "Open the browser") { openWindow(id: "browser") }
            icon("gearshape.fill", "Settings") { go(.settings) }
            Menu {
                Button(model.online.account.map { "Musiplex Online · \($0.user)" } ?? "Musiplex Online", systemImage: "cloud.fill") { go(.settings) }
                if ServerLinks.visible(on: serverLinks, owner: model.online.account?.owner == true) {
                    ForEach(ServerKind.allCases) { kind in Button(kind.title) { model.settingsFocus = "server"; go(.settings) } }
                }
                Divider()
                if !library.appleMusicConnected { Button("Connect Apple Music", systemImage: "applelogo") { model.connectAppleMusic() } }
                Button("Import Files or Folder…", systemImage: "plus") { model.importPanel() }
                ForEach(library.sources, id: \.self) { source in
                    Menu((source as NSString).lastPathComponent) {
                        Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: source) }
                        Button("Remove from Library") { library.remove(source: source) }
                    }
                }
            } label: { Image(systemName: "ellipsis").frame(width: 30, height: 30) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Servers, imports and folders")
        }
        .padding(.leading, 88).padding(.trailing, 16).frame(height: 52)
        .side(.bottom, 0)
    }

    private func go(_ route: Route) { model.search = ""; model.route = route }

    private func tab(_ title: String, _ route: Route) -> some View {
        let on = model.route == route && model.search.isEmpty
        return Button { go(route) } label: {
            Text(title).fontWeight(on ? .bold : .semibold).foregroundStyle(on ? Theme.accent : Theme.dim)
                .padding(.horizontal, 11).padding(.vertical, 8).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func menu(_ title: String, @ViewBuilder _ items: () -> some View) -> some View {
        Menu(content: items) { Text(title).fontWeight(.semibold) }
            .menuStyle(.borderlessButton).fixedSize().tint(Theme.dim).padding(.horizontal, 8)
    }

    private func icon(_ name: String, _ help: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: name).frame(width: 30, height: 30).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(Theme.dim).help(help).accessibilityLabel(help)
    }
}

struct DevicesCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let server = model.server
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(server.error == nil ? Color.green : Color.red).frame(width: 7, height: 7)
                Text(server.error == nil ? "Server running" : "Server error").font(.caption.weight(.semibold))
            }
            if let error = server.error {
                Text(error).font(.caption2).foregroundStyle(Theme.dim)
            } else {
                row("Wi‑Fi", server.address)
                tailscaleRow
                row("Pairing PIN", server.pin)
            }
            ForEach(server.listeners) { phone in
                let audible = model.session.state.activeDevice == phone.deviceID
                HStack(spacing: 8) {
                    Image(systemName: phone.info.symbol).foregroundStyle(Theme.accent).frame(width: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(phone.name).font(.caption.weight(.semibold)).lineLimit(1)
                        Text((audible ? "Playing out loud" : "Mirroring · muted") + (phone.nearby ? " · Bluetooth" : ""))
                            .font(.caption2).foregroundStyle(Theme.dim).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Button { model.server.push(nil, to: phone.deviceID) } label: {
                        Image(systemName: "arrow.down.circle.fill").font(.system(size: 15))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.accent)
                    .help("Download all music to \(phone.name)")
                }
            }
            if let nearbyError = server.nearbyError {
                Label(nearbyError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if server.listeners.isEmpty, server.error == nil {
                Text("Open Musiplex on your iPhone or iPad to connect — over Wi‑Fi, Tailscale or Bluetooth.")
                    .font(.caption2).foregroundStyle(Theme.dim)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder private var tailscaleRow: some View {
        let remote = model.remote
        Button { model.search = ""; model.route = .settings } label: {
            HStack {
                Text("Tailscale").foregroundStyle(Theme.dim)
                Spacer()
                if let ip = remote.tailscaleIP {
                    Text(ip).monospacedDigit()
                } else {
                    Label(remote.status == .turningOn ? "Turning on…" : remote.status == .notInstalled ? "Not installed" : "Off",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            .font(.caption)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Remote access settings")
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Theme.dim)
            Spacer()
            Text(value).monospacedDigit().textSelection(.enabled)
        }
        .font(.caption)
    }
}

// MARK: Main area

struct MainView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("songSort") private var songSort = SongSort.title.rawValue
    @AppStorage("songGenre") private var songGenre = ""
    @State private var searching = false

    var body: some View {
        @Bindable var model = model
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    if case .album = model.route { back(.albums) }
                    if case .artist = model.route { back(.artists) }
                    if case .playlist = model.route { back(.home) }
                    SearchPill(text: $model.search, open: $searching, prompt: "Search songs, artists, albums", size: 34, widest: 380)
                    Spacer()
                    BusyCheck(busy: model.library.scanning)
                    if model.library.scanning { Text(model.library.scanStatus).font(.caption).foregroundStyle(Theme.dim) }
                }
                .padding(.horizontal, 24).padding(.vertical, 14)

                ScrollViewReader { proxy in
                    ScrollView {
                        content.padding(.horizontal, 24).padding(.bottom, 24)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // A server shortcut opens Settings at Your Own Server, not at the top.
                    .onChange(of: model.settingsFocus) { _, focus in
                        guard let focus else { return }
                        Task {
                            try? await Task.sleep(for: .milliseconds(150))
                            withAnimation { proxy.scrollTo(focus, anchor: .top) }
                            model.settingsFocus = nil
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func back(_ route: Route) -> some View {
        Button { model.route = route } label: {
            Image(systemName: "chevron.left").font(.system(size: 13, weight: .bold))
                .frame(width: 30, height: 30).background(Theme.raised, in: Circle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var content: some View {
        let library = model.library
        if !model.search.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text("Results").pageTitle()
                if model.searchResults.isEmpty {
                    Text("Nothing matches “\(model.search)”.").foregroundStyle(Theme.dim)
                } else {
                    TrackList(tracks: model.searchResults)
                }
            }
        } else {
            switch model.route {
            case .home:
                HomeView()
            case .songs:
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Songs").pageTitle()
                        Text("\(library.tracks.count)").odometer(library.tracks.count).font(.title3).foregroundStyle(Theme.dim)
                        Spacer()
                        DuplicateButtons()
                    }
                    if library.tracks.isEmpty { EmptyLibrary() } else {
                        let genres = model.recommender.genreList(library.tracks), genre = genres.contains(songGenre) ? songGenre : ""
                        let tracks = SongSort.list(library.tracks, sort: songSort, genre: genre, model.recommender)
                        SongsBar(sort: $songSort, genre: $songGenre, genres: genres, count: tracks.count) { model.playAll(tracks, shuffled: $0) }
                        TrackList(tracks: tracks, sort: $songSort)
                    }
                }
            case .albums:
                VStack(alignment: .leading, spacing: 14) {
                    Text("Albums").pageTitle()
                    if library.albums.isEmpty { EmptyLibrary() } else { AlbumGrid(albums: library.albums) }
                }
            case .artists:
                VStack(alignment: .leading, spacing: 14) {
                    Text("Artists").pageTitle()
                    if library.artists.isEmpty { EmptyLibrary() } else { ArtistGrid(artists: library.artists) }
                }
            case .album(let id):
                if let album = library.albums.first(where: { $0.id == id }) {
                    CollectionView(kind: "Album", title: album.title, subtitle: album.artist,
                                   artID: album.artID, tracks: album.tracks, round: false)
                }
            case .artist(let name):
                if let artist = library.artists.first(where: { $0.name == name }) {
                    CollectionView(kind: "Artist", title: artist.name, subtitle: nil,
                                   artID: artist.artID, tracks: artist.tracks, round: true)
                }
            case .settings:
                SettingsView()
            case .sound:
                SoundView()
            case .playlist("auto-surprise"):
                SurpriseView()
            case .playlist("auto-stats"):
                StatsView(recommender: model.recommender, tracks: library.tracks,
                          play: { ids in model.session.perform(Command(action: "play", ids: ids, index: 0)) },
                          scrolls: false)
            case .playlist("auto-made"):
                MadeForYouView()
            case .playlist("auto-guess"):
                if let guess = library.forYou.first(where: { $0.id == "auto-guess" }) {
                    CollectionView(kind: "Guess · made for this moment", title: "Guess",
                                   subtitle: library.guessMoment.capitalizedFirst,
                                   artID: guess.artID, tracks: guess.tracks, round: false)
                }
            case .playlist(let id):
                if let list = library.playlists.first(where: { $0.id == id }) {
                    CollectionView(playlist: list, kind: "Playlist", title: list.name, subtitle: nil,
                                   artID: list.artID, tracks: list.tracks, round: false)
                } else if let mix = library.mixes.first(where: { $0.id == id }),
                          let list = library.forYou.first(where: { $0.id == id }) {
                    CollectionView(kind: "Made for You", title: mix.name, subtitle: mix.subtitle,
                                   artID: list.artID, tracks: list.tracks, round: false)
                }
            }
        }
    }
}

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(HomeLayout.key) private var layout = HomeLayout.standard
    @State private var editing = false
    @State private var open = false

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            if Theme.look == .poster {
                let track = model.shownTrack
                PosterHero(title: track?.title ?? greeting, line: track?.artist ?? "Pick a song to start",
                           artID: model.onlineHere ? model.online.live.localArtID : track?.id, playing: model.shownState.isPlaying,
                           toggle: { model.send("toggle") }, next: { model.send("next") }, open: { model.openPlayer() })
                    .padding(.top, 6)
            }
            HStack {
                if Theme.look != .poster { Text(greeting).pageTitle(30) }
                Spacer()
                Button { editing = true } label: { Label("Edit Home", systemImage: "rectangle.3.group") }
                    .buttonStyle(.borderless).foregroundStyle(Theme.dim).help("Choose what Home shows and in which order")
                    .popover(isPresented: $editing, arrowEdge: .bottom) { HomeLayoutEditor().padding(18).frame(width: 560) }
            }
            PhoneAppBanner()
            if model.library.tracks.isEmpty {
                EmptyLibrary()
            } else {
                ForEach(Array(layout.shown.enumerated()), id: \.element.id) { i, item in
                    // One view for each part, so it comes in whole.
                    VStack(alignment: .leading, spacing: 26) { part(item) }.stagger(i, open)
                }
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.88), value: layout)
        .onAppear { open = true }
    }

    @ViewBuilder private func part(_ part: HomePart) -> some View {
        let library = model.library
        switch part {
        case .surprise:
            HStack(spacing: 12) {
                starter("Surprise", "sparkles", "Picks as it plays") { model.startSurprise() }
                starter("Guess", "wand.and.stars", library.guessMoment.capitalizedFirst) { model.route = .playlist("auto-guess") }
            }
        case .mixes:
            if !library.mixes.isEmpty {
                section("Made for You") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: MixSleeve.width + 10, maximum: MixSleeve.width + 80), spacing: 16)], alignment: .leading, spacing: 24) {
                        ForEach(Array(library.mixes.enumerated()), id: \.element.id) { i, mix in
                            MixCard(mix: mix, index: i) { model.route = .playlist(mix.id) } play: {
                                if let list = library.forYou.first(where: { $0.id == mix.id }) { model.play(list.tracks) }
                            }
                        }
                    }
                }
            }
        case .suggested: songs("Suggested from your library", model.recommender.suggested(library.tracks))
        case .internet:
            SuggestedRow(discover: model.discover, playing: model.shownState.isPlaying, size: 156) {
                Discover.Taste(library.tracks, model.recommender)
            } quiet: {
                if model.shownState.isPlaying { model.send("pause") }
            }
        case .albums:
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                ForEach(library.recentAlbums.prefix(6)) { QuickTile(album: $0) }
            }
        case .again: songs("Play again", model.recommender.playedLately(library.tracks))
        case .top: songs("Most played", model.recommender.mostPlayed(library.tracks))
        case .playlists:
            if !library.playlists.isEmpty {
                section("Your playlists") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 8)], spacing: 8) {
                        ForEach(library.playlists) { list in
                            Card(title: list.name, subtitle: "\(list.tracks.count) songs", artID: list.artID, round: false,
                                 play: { model.play(list.tracks) }, open: { model.route = .playlist(list.id) })
                        }
                    }
                    .padding(.horizontal, -10)
                }
            }
        case .added:
            section("Recently added") { AlbumGrid(albums: Array(library.recentAlbums.prefix(24))) }
        case .artists:
            section("Your artists") {
                ArtistGrid(artists: model.recommender.favoriteArtists(library.tracks).map { Artist(name: $0.name, tracks: $0.tracks) })
            }
        }
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).sectionTitle(20)
            content()
        }
    }

    /// Songs side by side; a click plays from there.
    @ViewBuilder private func songs(_ title: String, _ tracks: [Track]) -> some View {
        if !tracks.isEmpty {
            section(title) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 0) {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                            Card(title: t.title, subtitle: t.artist, artID: t.id, round: false,
                                 play: { model.play(tracks, at: i) }, open: { model.play(tracks, at: i) }, gap: 20)
                                .frame(width: 156)
                        }
                    }
                }
                .padding(.horizontal, -10)
            }
        }
    }

    private func starter(_ title: String, _ symbol: String, _ line: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.title2.weight(.bold)).foregroundStyle(Theme.accent)
                    .frame(width: 44, height: 44).background(Theme.raised, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(line).font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .glass(20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct EmptyLibrary: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "music.note.list").font(.system(size: 44)).foregroundStyle(Theme.gradient)
            Text("Your library is empty").font(.title2.bold())
            Text("Connect your Apple Music folder, import files, or drop them anywhere on this window.")
                .foregroundStyle(Theme.dim).multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button("Connect Apple Music") { model.connectAppleMusic() }.buttonStyle(PillButton(filled: true))
                Button("Import…") { model.importPanel() }.buttonStyle(PillButton(filled: false))
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 70)
    }
}

/// "Remove Duplicates" hides extra copies of the same song from Musiplex.
/// Nothing is deleted from disk or from the Music app.
struct DuplicateButtons: View {
    @Environment(AppModel.self) private var model
    @State private var found: [String: String]?

    var body: some View {
        let library = model.library
        HStack(spacing: 10) {
            if !library.hidden.isEmpty {
                Button("Show \(library.hidden.count) Hidden") { library.restoreHidden() }
                    .buttonStyle(PillButton(filled: false))
                    .help("Bring back the duplicates you removed")
            }
            Button {
                found = library.findDuplicates()
            } label: {
                Label("Remove Duplicates", systemImage: "square.on.square.dashed")
            }
            .buttonStyle(PillButton(filled: false))
            .disabled(library.tracks.isEmpty)
        }
        .alert(alertTitle, isPresented: Binding(get: { found != nil }, set: { if !$0 { found = nil } })) {
            if let found, !found.isEmpty {
                Button("Remove \(found.count)") { library.hideDuplicates(found) }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: {
            if let found, !found.isEmpty {
                Text("The best-quality copy of each song is kept. The others are only removed from Musiplex — your files and Apple Music library aren't touched, and you can bring them back any time.")
            } else {
                Text("Every song in your library is unique.")
            }
        }
    }

    private var alertTitle: String {
        guard let found, !found.isEmpty else { return "No duplicates found" }
        return found.count == 1 ? "Found 1 duplicate song" : "Found \(found.count) duplicate songs"
    }
}

struct PillButton: ButtonStyle {
    let filled: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .padding(.horizontal, 20).padding(.vertical, 10)
            .foregroundStyle(filled ? Theme.ink : Theme.text)
            .background(filled ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.raised), in: Theme.pill)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
    }
}

struct QuickTile: View {
    @Environment(AppModel.self) private var model
    let album: Album
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(id: album.artID, radius: 0).frame(width: 56, height: 56)
            Text(album.title).font(.callout.weight(.semibold)).lineLimit(2)
            Spacer(minLength: 0)
            if hover {
                PlayCircle(size: 36) { model.play(album.tracks) }.padding(.trailing, 10)
            }
        }
        .background(hover ? Theme.raised : .clear)
        .clipShape(RoundedRectangle(cornerRadius: Theme.corner(12), style: .continuous))
        .glass(12)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.route = .album(album.id) }
    }
}

struct PlayCircle: View {
    let size: CGFloat
    var icon = "play.fill"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.4, weight: .bold))
                .foregroundStyle(Theme.playInk)
                .frame(width: size, height: size)
                .background(Theme.play, in: Theme.round(size))
                .shadow(color: .black.opacity(0.28), radius: 6, y: 3)
        }
        .buttonStyle(.plain)
    }
}

struct AlbumGrid: View {
    @Environment(AppModel.self) private var model
    let albums: [Album]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 8)], spacing: 8) {
            ForEach(albums) { album in
                Card(title: album.title, subtitle: album.artist, artID: album.artID, round: false,
                     play: { model.play(album.tracks) }, open: { model.route = .album(album.id) })
            }
        }
        .padding(.horizontal, -10)
    }
}

struct ArtistGrid: View {
    @Environment(AppModel.self) private var model
    let artists: [Artist]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 8)], spacing: 8) {
            ForEach(artists) { artist in
                Card(title: artist.name, subtitle: "\(artist.tracks.count) songs", artID: artist.artID, round: true,
                     play: { model.play(artist.tracks) }, open: { model.route = .artist(artist.name) })
            }
        }
        .padding(.horizontal, -10)
    }
}

struct Card: View {
    let title: String
    let subtitle: String
    let artID: String?
    let round: Bool
    let play: () -> Void
    let open: () -> Void
    /// Between this card and the next, for the shelf they stand on.
    var gap: CGFloat = 28
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ArtworkView(id: artID, radius: round ? 400 : Theme.cover)
                .coverShadow()
                .overlay(alignment: .bottomTrailing) {
                    PlayCircle(size: 44, action: play)
                        .padding(8)
                        .opacity(hover ? 1 : 0)
                        .offset(y: hover ? 0 : 8)
                }
                .offset(y: hover ? -3 : 0)
            if !round { ShelfBoard(gap: gap) }
            Text(title).font(.callout.weight(.semibold)).lineLimit(1).padding(.top, 10)
            Text(subtitle).font(.caption).foregroundStyle(Theme.dim).lineLimit(1).padding(.top, 2)
        }
        .padding(10)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.18), value: hover)
        .onHover { hover = $0 }
        .onTapGesture(perform: open)
    }
}

struct CollectionView: View {
    @Environment(AppModel.self) private var model
    var playlist: LibraryPlaylist? = nil
    let kind: String
    let title: String
    let subtitle: String?
    let artID: String?
    let tracks: [Track]
    let round: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .bottom, spacing: 22) {
                ArtworkView(id: artID, radius: round ? 400 : Theme.cover)
                    .frame(width: 200, height: 200)
                    .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                VStack(alignment: .leading, spacing: 8) {
                    Text(kind).font(.caption.weight(.semibold))
                    Text(title).pageTitle(44).lineLimit(2).minimumScaleFactor(0.5)
                    HStack(spacing: 6) {
                        if let subtitle { Text(subtitle).fontWeight(.semibold) }
                        Text("\(subtitle == nil ? "" : "· ")\(tracks.count) songs · \(timeString(tracks.reduce(0) { $0 + $1.duration }))")
                            .foregroundStyle(Theme.dim)
                    }
                    .font(.callout)
                }
            }
            HStack(spacing: 18) {
                PlayCircle(size: 52) { model.play(tracks) }
                if kind == "Artist" {
                    Button { model.startRadio(artist: title) } label: {
                        Label("Radio", systemImage: "dot.radiowaves.left.and.right")
                    }
                    .buttonStyle(PillButton(filled: false))
                    .help("Songs like \(title), from your library")
                }
                Button {
                    if !model.session.state.shuffle { model.send("shuffle") }
                    model.play(tracks, at: Int.random(in: 0..<max(tracks.count, 1)))
                } label: {
                    Image(systemName: "shuffle").font(.title2).foregroundStyle(Theme.dim)
                }
                .buttonStyle(.plain)
                if !model.server.listeners.isEmpty {
                    Menu {
                        ForEach(model.server.listeners) { phone in
                            Button("Download to \(phone.name)", systemImage: phone.info.symbol) {
                                model.server.push(tracks.map(\.id), to: phone.deviceID)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.down.circle").font(.title2).foregroundStyle(Theme.dim)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Download to a device")
                }
                Menu {
                    if let playlist {
                        PlaylistMenu(list: playlist)
                        Divider()
                    }
                    AddToPlaylistMenu(ids: tracks.map(\.id), title: "Add All to Playlist")
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title2).foregroundStyle(Theme.dim)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                if let playlist, !playlist.id.hasPrefix("am-"), !playlist.tracks.isEmpty {
                    Button { model.sendToAppleMusic(playlist) } label: {
                        Label("Add to Apple Music", systemImage: "applelogo")
                    }
                    .buttonStyle(PillButton(filled: false))
                }
            }
            if let playlist, playlist.editable, tracks.isEmpty {
                Text("This playlist is empty. Right-click any song and choose Add to Playlist → \(playlist.name).")
                    .foregroundStyle(Theme.dim)
            }
            TrackList(tracks: tracks, playlistID: playlist?.editable == true ? playlist?.id : nil)
            if kind == "Artist" { SimilarArtists(artist: title) }
        }
    }
}

/// Artists in your library that sound like this one.
struct SimilarArtists: View {
    @Environment(AppModel.self) private var model
    let artist: String

    var body: some View {
        let names = model.recommender.similarArtists(artist, tracks: model.library.tracks)
        let artists = names.compactMap { n in model.library.artists.first { $0.name == n } }
        if !artists.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Similar Artists").font(.title3.bold())
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        ForEach(artists) { a in
                            Button { model.route = .artist(a.name) } label: {
                                VStack(spacing: 8) {
                                    ArtworkView(id: a.artID, radius: 400).frame(width: 110, height: 110)
                                    Text(a.name).font(.callout.weight(.semibold)).lineLimit(1).frame(width: 120)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.top, 10)
        }
    }
}

// MARK: Track list

struct TrackList: View {
    @Environment(AppModel.self) private var model
    let tracks: [Track]
    /// Set when showing one of your playlists, so rows can be removed from it.
    var playlistID: String? = nil

    /// Studio's columns, when the page can be sorted by them.
    var sort: Binding<String>? = nil

    var body: some View {
        let state = model.session.state
        LazyVStack(spacing: 0) {
            if Theme.look == .studio, let sort { columns(sort) }
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                TrackRow(index: index, track: track, current: state.currentID == track.id,
                         playing: state.isPlaying, playlistID: playlistID) {
                    model.play(tracks, at: index)
                }
            }
        }
        .padding(.horizontal, -12)
    }

    private func columns(_ sort: Binding<String>) -> some View {
        func column(_ by: SongSort, _ title: String) -> some View {
            Button { sort.wrappedValue = by.rawValue } label: {
                HStack(spacing: 4) {
                    Text(title)
                    if sort.wrappedValue == by.rawValue { Image(systemName: "chevron.down").font(.system(size: 8, weight: .heavy)) }
                }
                .foregroundStyle(sort.wrappedValue == by.rawValue ? Theme.accent : Theme.dim)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Sort by \(title.lowercased())")
        }
        return HStack(spacing: 14) {
            Color.clear.frame(width: 72, height: 1)
            column(.title, "Title").frame(maxWidth: .infinity, alignment: .leading)
            column(.artist, "Artist").frame(maxWidth: .infinity, alignment: .leading)
            column(.album, "Album").frame(maxWidth: .infinity, alignment: .leading)
            column(.length, "Time").frame(width: 56, alignment: .trailing)
        }
        .font(.caption.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.edge).frame(height: 1) }
    }
}

struct TrackRow: View {
    @Environment(AppModel.self) private var model
    let index: Int
    let track: Track
    let current: Bool
    let playing: Bool
    var playlistID: String? = nil
    let play: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                if hover {
                    Button { current ? model.send("toggle") : play() } label: {
                        SwapIcon(current && playing ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(.plain)
                } else if current && playing {
                    Image(systemName: "waveform").symbolEffect(.variableColor.iterative).foregroundStyle(Theme.accent)
                } else {
                    Text("\(index + 1)").monospacedDigit().foregroundStyle(current ? Theme.accent : Theme.dim)
                }
            }
            .frame(width: 30)
            let dense = Theme.look == .studio
            ArtworkView(id: track.id, radius: 4).frame(width: dense ? 28 : 40, height: dense ? 28 : 40).arcStart(track.id)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).foregroundStyle(current ? Theme.accent : Theme.text).lineLimit(1)
                if !dense { Text(track.artist).font(.caption).foregroundStyle(Theme.dim).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if dense { Text(track.artist).font(.callout).foregroundStyle(Theme.dim).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }
            Text(track.album).font(.callout).foregroundStyle(Theme.dim).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(timeString(track.duration)).font(.callout.monospacedDigit()).foregroundStyle(Theme.dim)
                .frame(width: 56, alignment: .trailing)
        }
        .padding(.horizontal, 12).padding(.vertical, Theme.look == .studio ? 3 : 6)
        .background(hover || (current && Theme.look == .studio) ? Theme.raised : Theme.look == .studio && index % 2 == 1 ? Theme.text.opacity(0.025) : .clear,
                    in: RoundedRectangle(cornerRadius: min(6, Theme.style.corner), style: .continuous))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2, perform: play)
        .contextMenu {
            Button("Play") { play() }
            Button("Play Next") { model.session.perform(Command(action: "playNext", ids: [track.id])); Arc.shared.fly(track.id) }
            Button("Add to Queue") { model.session.perform(Command(action: "enqueue", ids: [track.id])); Arc.shared.fly(track.id) }
            Button("Start Song Radio") { model.startRadio(song: track.id) }
            AddToPlaylistMenu(ids: [track.id])
            if let playlistID {
                Button("Remove from This Playlist") { model.library.remove(track.id, fromPlaylist: playlistID) }
            }
            Divider()
            Button("Edit Info…") { model.editing = track }
            Button("Share Song Card…") { model.sharing = track }
            Button("Show in Finder") {
                if let url = model.library.url(for: track.id) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
    }
}

// MARK: Queue

struct QueuePanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let state = model.session.state
        let upcoming = Array(state.queue.enumerated().dropFirst(state.index + 1).prefix(60))
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let track = model.currentTrack {
                        VStack(spacing: 3) {
                            RecordView(id: track.id, playing: state.isPlaying).frame(width: 196, height: 196)
                                .onTapGesture { model.openPlayer() }.help("Full screen")
                                .shadow(color: .black.opacity(0.4), radius: 14, y: 8).padding(.bottom, 12)
                            Text(track.title).font(.headline).lineLimit(1)
                            Text(track.artist).font(.callout).foregroundStyle(Theme.dim).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity).padding(.top, 34).padding(.bottom, 8)
                    }
                    if !upcoming.isEmpty { label("Next up") }
                    ForEach(upcoming, id: \.offset) { index, id in
                        if let track = model.library.track(id) {
                            row(track, highlight: false) {
                                model.session.perform(Command(action: "jump", index: index))
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
        }
        .frame(width: 280)
        .frame(maxHeight: .infinity)
        .side(.leading, 17)
        .transition(.move(edge: .trailing))
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(Theme.dim)
            .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 4)
    }

    private func row(_ track: Track, highlight: Bool, tap: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            ArtworkView(id: track.id, radius: 4).frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).font(.callout).foregroundStyle(highlight ? Theme.accent : Theme.text).lineLimit(1)
                Text(track.artist).font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(6)
        .contentShape(Rectangle())
        .onTapGesture(perform: tap)
    }
}

// MARK: Playlist menus

/// "Add to Playlist" submenu: a new playlist, or any of yours.
struct AddToPlaylistMenu: View {
    @Environment(AppModel.self) private var model
    let ids: [String]
    var title = "Add to Playlist"

    var body: some View {
        Menu(title) {
            Button("New Playlist…") { model.newPlaylist(with: ids) }
            let mine = model.library.playlists.filter(\.editable)
            if !mine.isEmpty { Divider() }
            ForEach(mine) { list in
                Button(list.name) { model.library.add(ids, toPlaylist: list.id) }
            }
        }
    }
}

/// Rename / Delete / Add to Apple Music for one playlist.
struct PlaylistMenu: View {
    @Environment(AppModel.self) private var model
    let list: LibraryPlaylist

    var body: some View {
        if !list.id.hasPrefix("am-"), !list.tracks.isEmpty {
            Button("Add to Apple Music") { model.sendToAppleMusic(list) }
        }
        if list.editable {
            Button("Rename…") { model.renamePlaylist(list) }
            Button("Delete Playlist", role: .destructive) {
                if model.route == .playlist(list.id) { model.route = .home }
                model.library.deletePlaylist(list.id)
            }
        }
    }
}


/// A playlist being dragged to a new spot in the sidebar.
struct PlaylistDrag: Codable, Transferable {
    var id: String
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .data)
    }
}


extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Surprise: a playlist with no songs. It picks the next one as it plays,
/// from what you listen to, the genre, and the time of day.
struct SurpriseView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let state = model.session.state
        let on = state.radio == "surprise"
        let upcoming = on ? Array(state.queue.dropFirst(state.index + 1)).compactMap { model.library.track($0) } : []
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .bottom, spacing: 22) {
                Image(systemName: "sparkles")
                    .font(.system(size: 64, weight: .bold)).foregroundStyle(Theme.ink)
                    .frame(width: 180, height: 180)
                    .background(Theme.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
                VStack(alignment: .leading, spacing: 8) {
                    Text("PLAYLIST · PICKS AS IT PLAYS").font(.caption.weight(.semibold)).foregroundStyle(Theme.dim)
                    Text("Surprise").font(.system(size: 44, weight: .heavy))
                    Text(model.recommender.hasHistory
                         ? "Learns from the \(model.recommender.playedCount) songs you've played: what you play next, the genre, and what you like at this time of day."
                         : "Starts with your favourite genres and gets better the more you listen.")
                        .font(.callout).foregroundStyle(Theme.dim).frame(maxWidth: 460, alignment: .leading)
                    Button { model.startSurprise() } label: {
                        Label(on ? "Shuffle Again" : "Play Surprise", systemImage: on ? "arrow.triangle.2.circlepath" : "play.fill")
                    }
                    .buttonStyle(PillButton(filled: true))
                    .padding(.top, 4)
                }
            }
            if on, let current = model.currentTrack {
                Text("Now: \(current.title) — \(current.artist)").font(.callout.weight(.semibold))
                if !upcoming.isEmpty {
                    Text("Up next").font(.headline).padding(.top, 6)
                    TrackList(tracks: upcoming)
                }
            }
        }
    }
}
