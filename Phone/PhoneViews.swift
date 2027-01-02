import AuthenticationServices
import AVKit
import SwiftUI

@main
struct MusiplexPhoneApp: App {
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var delegate
    @State private var model = PhoneModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            PhoneRoot()
                .environment(model)
                .looked()
                .toggleStyle(BouncySwitch())
        }
        .onChange(of: phase) { _, new in
            model.setActive(new == .active)
            // A banner or Control Center over the app (inactive) changes nothing in StandBy.
            if new != .inactive { StandBy.shared.setActive(new == .active) }
        }
    }
}

enum PhoneTab: String, CaseIterable, Identifiable {
    case home = "Home", songs = "Songs", albums = "Albums", artists = "Artists", playlists = "Playlists", downloaded = "Downloaded", floaters = "Floaters",
         history = "History", focus = "Focus", sound = "Sound", settings = "Settings"
    var id: String { rawValue }

    /// The iPhone's pages are in the sidebar; the iPad shows them as tabs.
    static var usesSidebar: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    var label: String {
        if Self.usesSidebar {
            if self == .downloaded { return "Offline" }
            if self == .sound { return "Sound & EQ" }
        }
        return rawValue
    }

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .songs: "music.note"
        case .albums: "square.stack.fill"
        case .artists: "music.mic"
        case .playlists: "music.note.list"
        case .downloaded: "arrow.down.circle.fill"
        case .floaters: "tray.and.arrow.down.fill"
        case .history: "clock.arrow.circlepath"
        case .focus: "scope"
        case .sound: "slider.vertical.3"
        case .settings: "gearshape.fill"
        }
    }

    /// Home's title, like the Mac's and the web player's.
    static var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }

    /// Tabs without the search field and the download banner.
    var isTool: Bool { self == .history || self == .focus || self == .sound || self == .floaters || self == .settings }
}

enum PhoneRoute: Hashable {
    case album(String)
    case playlist(String)
    case artist(String)
}

struct PhoneRoot: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var searching = false
    @Environment(PhoneModel.self) private var model
    /// The mini player's artwork grows into the full player's (like Apple Music).
    @Namespace private var playerSpace
    @State private var dragDown: CGFloat = 0
    @State private var tab = PhoneTab.home
    @State private var search = ""
    @State private var showLink = false
    @State private var path: [PhoneRoute] = []
    @State private var newPlaylistName = ""
    @State private var confirmDeleteAll = false
    @State private var syncResult: (removed: Int, added: Int)?
    @State private var reordering = false
    @State private var showWalkthrough = Walkthrough.isDue || Looks.shared.isDue
    @State private var menuOpen = false
    @AppStorage("sidebarRail") private var railOn = false
    @State private var showBrowser = false
    @State private var showWrapped = false
    @State private var showOnline = false
    @State private var showServer = false
    @AppStorage(ServerLinks.key) private var serverLinks = true
    @AppStorage("songSort") private var songSort = SongSort.title.rawValue
    @AppStorage("songGenre") private var songGenre = ""
    @GestureState(resetTransaction: Transaction(animation: .spring(response: 0.35, dampingFraction: 0.85)))
    private var menuDrag: CGFloat = 0

    /// How far the iPhone's sidebar is out: 0 closed … 1 open.
    private var menuProgress: CGFloat {
        min(max((menuOpen ? 1 : 0) + menuDrag / PhoneSidebar.width, 0), 1)
    }

    /// Swipe in from the left edge to open the sidebar, swipe left to close it.
    private var menuSwipe: some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .global)
            .updating($menuDrag) { g, drag, _ in
                if swipesMenu(g) { drag = g.translation.width }
            }
            .onEnded { g in
                guard swipesMenu(g) else { return }
                let end = g.predictedEndTranslation.width
                let w = PhoneSidebar.width
                // Three sizes: hidden, a narrow strip beside the page, or all the way out.
                if menuOpen {
                    setMenu(end < -w * 0.75 ? .hidden : end < -w / 4 ? .rail : .full)
                } else if railShown {
                    setMenu(end > w / 4 ? .full : end < -PhoneRail.width / 2 ? .hidden : .rail)
                } else {
                    setMenu(end > w * 0.6 ? .full : end > 30 ? .rail : .hidden)
                }
            }
    }

    private func swipesMenu(_ g: DragGesture.Value) -> Bool {
        guard PhoneTab.usesSidebar, path.isEmpty, abs(g.translation.width) > abs(g.translation.height) else { return false }
        let edge: CGFloat = railShown ? PhoneRail.width + 26 : 26
        return menuOpen || (g.startLocation.x < edge && (g.translation.width > 0 || railShown))
    }

    /// The sidebar's three sizes (3.3.6).
    enum MenuSize { case hidden, rail, full }

    /// The narrow strip shows beside the page (the full menu covers it).
    private var railShown: Bool { PhoneTab.usesSidebar && railOn && !menuOpen }

    private func setMenu(_ size: MenuSize) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            menuOpen = size == .full
            if size != .full { railOn = size == .rail }
        }
    }

    private func openPlaylist(_ id: String) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            if menuOpen { menuOpen = false }
            tab = .playlists
        }
        path = [.playlist(id)]
    }

    private var syncTitle: String {
        guard let r = syncResult else { return "" }
        return r.removed == 0 && r.added == 0 ? "Already in sync" : "Syncing with \(model.macName)"
    }

    private var syncMessage: String {
        guard let r = syncResult else { return "" }
        var parts: [String] = []
        if r.added > 0 { parts.append("Downloading \(r.added) new song\(r.added == 1 ? "" : "s").") }
        if r.removed > 0 { parts.append("Removed \(r.removed) duplicate cop\(r.removed == 1 ? "y" : "ies") from this \(model.deviceWord).") }
        if parts.isEmpty { parts.append("Every song on your Mac is on this \(model.deviceWord), with no duplicates.") }
        return parts.joined(separator: " ")
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
            if PhoneTab.usesSidebar { header }       // stays while the page scrolls under it
            if tab == .settings {
                // Settings is a page of its own on iPhone (3.3.6), like on the Mac.
                LinkSheet(asPage: true)
            } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !PhoneTab.usesSidebar {
                        header
                        Picker("", selection: $tab) {
                            ForEach(PhoneTab.allCases.filter { $0 != .settings }) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 16).padding(.bottom, 12)
                    }

                    if tab != .downloaded, tab != .home, !tab.isTool { DownloadAllBanner() }

                    content
                }
                .padding(.bottom, 100)
            }
            .id(PhoneTab.usesSidebar ? tab : .songs)   // a page picked in the sidebar starts at its top
            .scrollDismissesKeyboard(.immediately)
            }
            }
            .background(GlowView(id: model.currentTrack?.id))
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: PhoneRoute.self) { route in
                switch route {
                case .album(let id):
                    if let album = model.albums.first(where: { $0.id == id }) {
                        CollectionScreen(list: album, kind: "Album")
                    }
                case .playlist(let id):
                    if let list = model.shownPlaylists.first(where: { $0.id == id }) ?? model.forYou.first(where: { $0.id == id }) {
                        CollectionScreen(list: list, kind: "Playlist")
                    }
                case .artist(let name):
                    let tracks = model.songs.filter { $0.artist == name }
                    if !tracks.isEmpty {
                        CollectionScreen(list: Playlist(id: "artist-\(name)", name: name, subtitle: nil, trackIDs: tracks.map(\.id)), kind: "Artist")
                    }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if model.currentTrack != nil, !model.showPlayer {
                MiniPlayer(space: playerSpace).onTapGesture { model.showPlayer = true }
            }
        }
        .padding(.leading, railShown ? PhoneRail.width : 0)
        .offset(x: 46 * menuProgress)
        .simultaneousGesture(menuSwipe, including: menuOpen ? .subviews : .all)
        .accessibilityHidden(menuOpen)
        .overlay(alignment: .leading) {
            if railShown {
                PhoneRail(tab: $tab, expand: { setMenu(.full) }, hide: { setMenu(.hidden) },
                          openPlaylist: openPlaylist)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    .simultaneousGesture(menuSwipe)
            }
        }
        .overlay {
            if PhoneTab.usesSidebar {
                PhoneSidebar(tab: $tab, isOpen: $menuOpen, progress: menuProgress,
                             showLink: { tab = .settings }, showWalkthrough: { showWalkthrough = true },
                             showBrowser: { showBrowser = true }, showWrapped: { showWrapped = true },
                             showOnline: { showOnline = true }, showServer: { showServer = true },
                             openPlaylist: openPlaylist, shrink: { setMenu(.rail) }, hide: { setMenu(.hidden) })
                    .simultaneousGesture(menuSwipe, including: menuOpen ? .all : .subviews)
            }
        }
        .background(GlowView(id: model.currentTrack?.id))        // behind the menu strip's corners
        .sensoryFeedback(.selection, trigger: tab)
        .accessibilityHidden(model.showPlayer)                   // VoiceOver stays on the player over it
        .overlay {
            if model.showPlayer {
                NowPlayingView(space: playerSpace) { model.showPlayer = false }
                    .offset(y: dragDown)
                    .gesture(DragGesture(minimumDistance: 12)
                        .onChanged { dragDown = max(0, $0.translation.height) }
                        .onEnded { g in
                            if g.translation.height > 140 || g.predictedEndTranslation.height > 380 {
                                model.showPlayer = false
                            }
                            withAnimation(.spring(duration: 0.35)) { dragDown = 0 }
                        })
                    .transition(.genie(to: 0.5, still: still))
                    .zIndex(1)
            }
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: model.showPlayer)
        .overlay { ArcLayer() }
        .edgeGlow(model.link == .connecting || model.link == .searching, corner: UIDevice.current.userInterfaceIdiom == .pad ? 18 : 54)
        .alert("New Playlist", isPresented: Binding(get: { model.newPlaylistIDs != nil }, set: { if !$0 { model.newPlaylistIDs = nil } })) {
            TextField("Playlist name", text: $newPlaylistName)
            Button("Create") {
                model.createPlaylist(named: newPlaylistName.isEmpty ? "New Playlist" : newPlaylistName, with: model.newPlaylistIDs ?? [])
                model.newPlaylistIDs = nil
                newPlaylistName = ""
            }
            Button("Cancel", role: .cancel) { newPlaylistName = "" }
        } message: {
            Text(model.isLinked ? "It's saved on your server and shows up on all your devices."
                 : "It's saved on this \(model.deviceWord), and goes to your other devices when you're connected again.")
        }
        .sheet(isPresented: $showWalkthrough) {
            WalkthroughView(pages: Walkthrough.shown(Walkthrough.pages(device: model.deviceWord))) { showWalkthrough = false }
                .interactiveDismissDisabled()
        }
        .sheet(isPresented: $reordering) {
            ReorderPlaylistsSheet()
        }
        .sheet(isPresented: $showLink) {
            LinkSheet().presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showOnline) {
            LinkSheet(onlineOnly: true).presentationDetents([.large])
        }
        .sheet(isPresented: $showServer) {
            LinkSheet(focusServer: true).presentationDetents([.large])
        }
        .fullScreenCover(isPresented: Binding(get: { PhoneFocus.shared.bounced },
                                              set: { PhoneFocus.shared.bounced = $0 })) {
            FocusBounceView()
        }
        .fullScreenCover(isPresented: $showWrapped) {
            StatsView(recommender: model.recommender, tracks: model.songs,
                      play: { ids in
                          let tracks = ids.compactMap { model.track($0) }
                          if !tracks.isEmpty { model.play(tracks, at: 0) }
                          showWrapped = false
                      },
                      close: { showWrapped = false })
        }
        .sheet(item: Binding(get: { model.editing }, set: { model.editing = $0 })) { track in
            EditInfoSheet(track: track, save: { model.editTrack(track.id, $0) }, close: { model.editing = nil })
        }
        .sheet(item: Binding(get: { model.sharing }, set: { model.sharing = $0 })) { track in
            ShareCardSheet(track: track) { model.sharing = nil }.presentationDetents([.large])
        }
        .sheet(isPresented: Binding(get: { model.showTogether }, set: { model.showTogether = $0 })) {
            TogetherSheet(state: model.session.state, link: { model.jamLink($0) },
                          send: { a, v, t in model.send(Command(action: a, value: v, text: t)) },
                          close: { model.showTogether = false })
                .presentationDetents([.large])
        }
        .fullScreenCover(isPresented: $showBrowser) {
            PhoneBrowserView()
                .onAppear { StandBy.shared.browsing = true }
                .onDisappear { StandBy.shared.browsing = false }
        }
        .onChange(of: model.link) { _, link in
            if link == .needsPIN || link == .signIn { showLink = true }
            if !model.isLinked, model.macTracks.isEmpty, !model.downloads.tracks.isEmpty { tab = .downloaded }
        }
    }

    private func matches(_ t: Track) -> Bool {
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || t.title.localizedCaseInsensitiveContains(q) || t.artist.localizedCaseInsensitiveContains(q)
            || t.album.localizedCaseInsensitiveContains(q)
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .home:
            if search.trimmingCharacters(in: .whitespaces).isEmpty {
                PhoneHome(openTab: { t in withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { tab = t } })
            } else {
                let tracks = model.songs.filter(matches)
                if tracks.isEmpty { EmptyState(tab: .songs) }
                TrackRows(tracks: tracks)
            }
        case .songs:
            DuplicatesRow()
            let genres = model.recommender.genreList(model.songs), genre = genres.contains(songGenre) ? songGenre : ""
            let tracks = SongSort.list(model.songs.filter(matches), sort: songSort, genre: genre, model.recommender)
            SongsBar(sort: $songSort, genre: $songGenre, genres: genres, count: tracks.count, edge: 16) { model.playAll(tracks, shuffled: $0) }
                .padding(.bottom, 8)
            if tracks.isEmpty { EmptyState(tab: tab) }
            TrackRows(tracks: tracks)
        case .albums:
            let q = search.trimmingCharacters(in: .whitespaces)
            let albums = model.albums.filter {
                q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) || ($0.subtitle ?? "").localizedCaseInsensitiveContains(q)
            }
            if albums.isEmpty { EmptyState(tab: tab) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 14)], spacing: 18) {
                ForEach(albums) { album in
                    NavigationLink(value: PhoneRoute.album(album.id)) {
                        AlbumTile(list: album)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        case .artists:
            let q = search.trimmingCharacters(in: .whitespaces)
            let artists = Dictionary(grouping: model.songs, by: \.artist)
                .filter { q.isEmpty || $0.key.localizedCaseInsensitiveContains(q) }
                .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            if artists.isEmpty { EmptyState(tab: tab) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 14, alignment: .top)], spacing: 18) {
                ForEach(artists, id: \.key) { name, tracks in
                    NavigationLink(value: PhoneRoute.artist(name)) {
                        VStack(spacing: 6) {
                            ArtworkView(id: tracks.first?.id, radius: 80).aspectRatio(1, contentMode: .fit)
                            Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text("\(tracks.count) song\(tracks.count == 1 ? "" : "s")").font(.caption).foregroundStyle(Theme.dim)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        case .playlists:
            ForYouCards()
            MadeForYouRow()
            if model.isLinked || !model.playlists.isEmpty {
                HStack(spacing: 10) {
                    Button { model.newPlaylistIDs = [] } label: {
                        Label("New Playlist", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 11)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(Theme.text)
                    }
                    Button { reordering = true } label: {
                        Label("Rearrange", systemImage: "arrow.up.arrow.down")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 11)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(Theme.text)
                    }
                    .disabled(model.playlists.count < 2 || !model.isLinked)
                }
                .padding(.horizontal, 16).padding(.bottom, 10)
            }
            if model.shownPlaylists.isEmpty { EmptyState(tab: tab) }
            ForEach(model.shownPlaylists) { list in
                NavigationLink(value: PhoneRoute.playlist(list.id)) {
                    PlaylistRow(list: list)
                }
                .buttonStyle(.plain)
            }
        case .downloaded:
            let tracks = model.downloads.tracks.filter(matches)
            if !model.downloads.tracks.isEmpty {
                HStack {
                    Text("\(model.downloads.tracks.count) songs · \(ByteCountFormatter.string(fromByteCount: model.downloads.totalBytes, countStyle: .file)) on this \(model.deviceWord)")
                        .font(.footnote).foregroundStyle(Theme.dim)
                    Spacer()
                    if model.isLinked {
                        Button { syncResult = model.sync() } label: {
                            Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                                .font(.footnote.weight(.semibold))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(Theme.accent.opacity(0.18), in: Capsule())
                                .foregroundStyle(Theme.accent)
                        }
                        .buttonStyle(.plain)
                    }
                    Button(role: .destructive) { confirmDeleteAll = true } label: {
                        Label("Delete All", systemImage: "trash")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Color.red.opacity(0.15), in: Capsule())
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16).padding(.bottom, 8)
                .confirmationDialog("Delete all \(model.downloads.tracks.count) downloaded songs from this \(model.deviceWord)?",
                                    isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                    Button("Delete All Songs", role: .destructive) { model.deleteAllDownloads() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("They stay on your Mac, so you can download them again any time.")
                }
                .alert(syncTitle, isPresented: Binding(get: { syncResult != nil }, set: { if !$0 { syncResult = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(syncMessage)
                }
            }
            if tracks.isEmpty { EmptyState(tab: tab) }
            TrackRows(tracks: tracks)
        case .floaters:
            FloatersPanel()
        case .history:
            HistoryList()
        case .focus:
            FocusPanel()
        case .sound:
            SoundView(showsTitle: false).padding(.horizontal, 16)
        case .settings:
            EmptyView()
        }
    }

    private var header: some View {
        HStack(spacing: PhoneTab.usesSidebar ? 12 : 8) {
            if PhoneTab.usesSidebar {
                Button {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { menuOpen = true }
                } label: {
                    Image(systemName: "line.3.horizontal").font(.system(size: 18, weight: .semibold))
                        .frame(width: 42, height: 42)
                        .background(Theme.raised, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Menu")
                if !wideSearch {
                    MorphText(tab.label).font(.title.bold()).lineLimit(1).minimumScaleFactor(0.7).layoutPriority(1).transition(.opacity)
                    Spacer(minLength: 4)
                }
                if canSearch { SearchPill(text: $search, open: $searching) }
            } else {
                Text("Musiplex").font(.largeTitle.bold())
                Spacer()
                if canSearch { SearchPill(text: $search, open: $searching, widest: 300).padding(.trailing, 4) }
                if StandBy.shared.settings.on {
                    Button { StandBy.shared.show() } label: {
                        Image(systemName: StandBy.symbol).font(.title3).foregroundStyle(Theme.accent)
                    }
                    .accessibilityLabel("StandBy")
                }
                Button { showBrowser = true } label: {
                    Image(systemName: "globe").font(.title3).foregroundStyle(Theme.dim)
                }
                .accessibilityLabel("Browser")
                Button { showOnline = true } label: {
                    Image(systemName: "cloud").font(.title3).foregroundStyle(Theme.dim)
                }
                .accessibilityLabel("Musiplex Online")
                if ServerLinks.visible(on: serverLinks, owner: model.online?.owner == true) {
                    ForEach([ServerKind.android, .linux]) { kind in     // room for two; both open the same list
                        Button { showServer = true } label: {
                            ServerIcon(kind: kind, size: 24).foregroundStyle(Theme.dim)
                        }
                        .accessibilityLabel(kind.title)
                    }
                }
                Button { showWalkthrough = true } label: {
                    Image(systemName: "questionmark.circle").font(.title3).foregroundStyle(Theme.dim)
                }
                .accessibilityLabel("Walkthrough")
            }
            Button { showLink = true } label: {
                HStack(spacing: 6) {
                    if model.link == .nearby {
                        Image(systemName: "dot.radiowaves.left.and.right").font(.caption).foregroundStyle(Theme.accent)
                    } else {
                        Circle().fill(model.link == .wifi ? Color.green : Color.gray).frame(width: 8, height: 8)
                    }
                    if !(PhoneTab.usesSidebar && wideSearch) { MorphText(linkLabel).font(.footnote.weight(.semibold)).lineLimit(1) }     // just the dot beside an open search
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Theme.raised, in: Capsule())
                .foregroundStyle(Theme.text)
            }
            .accessibilityLabel(linkLabel)
            .layoutPriority(0.5)            // the name before the empty room beside it
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, PhoneTab.usesSidebar ? 10 : 14)
    }

    private var canSearch: Bool { tab != .playlists && !tab.isTool && tab != .settings }
    /// The search field has the header to itself (4.6).
    private var wideSearch: Bool { canSearch && (searching || !search.isEmpty) }

    private var linkLabel: String {
        switch model.link {
        case .wifi: model.viaUSB ? "\(model.macName) · USB" : model.macName
        case .nearby: "\(model.macName) · Bluetooth"
        case .connecting: "Connecting…"
        case .searching: "Searching…"
        case .needsPIN: "Enter PIN"
        case .signIn: "Sign in"
        case .offline: "Offline"
        }
    }
}

/// The Floaters page: this device's Floaters folder (songs on their way to the Mac)
/// and the Mac's Floating list (songs not yet put in a playlist).
struct FloatersPanel: View {
    @Environment(PhoneModel.self) private var model

    var body: some View {
        let floaters = model.floaters
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Floaters folder", systemImage: "folder.fill").font(.headline)
                Text("Put songs in **Files › On My \(model.deviceWord) › Musiplex › Floaters**, or download them in the Browser. They're sent to \(model.macName) on Wi‑Fi, join your library on every device, and stay on this \(model.deviceWord) for offline.")
                    .font(.subheadline).foregroundStyle(Theme.dim)
                HStack(spacing: 10) {
                    pill("Open in Files", "folder") { PhoneFloaters.openInFiles() }
                    if floaters.items.contains(where: { $0.status == .failed }) {
                        pill("Retry", "arrow.clockwise") { floaters.retry() }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 16).padding(.bottom, 14)

            if !floaters.items.isEmpty {
                heading("On this \(model.deviceWord)")
                ForEach(floaters.items) { item in
                    HStack(spacing: 12) {
                        Image(systemName: "music.note").foregroundStyle(Theme.accent)
                            .frame(width: 48, height: 48)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text((item.name as NSString).deletingPathExtension).lineLimit(1)
                            Text(status(item)).font(.footnote).foregroundStyle(item.status == .failed ? .orange : Theme.dim).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if let p = sending(item) { RingCheck(progress: p, done: item.status == .sent) }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 7)
                }
                .padding(.bottom, 14)
            }

            heading("Floating on \(model.macName)")
            if model.floating.isEmpty {
                Text(model.isLinked ? "Nothing floating. New songs in Floaters show up here until you add them to a playlist."
                                    : "Connect to \(model.macName) to see its Floating songs.")
                    .font(.subheadline).foregroundStyle(Theme.dim)
                    .padding(.horizontal, 16).padding(.vertical, 8)
            } else {
                HStack(spacing: 10) {
                    pill("Play All", "play.fill") { model.play(model.floating, at: 0) }
                    PhoneAddToPlaylistMenu(ids: model.floating.map(\.id), title: "Add All to Playlist")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(Theme.accent.opacity(0.18), in: Capsule())
                        .foregroundStyle(Theme.accent)
                }
                .padding(.horizontal, 16).padding(.bottom, 6)
                TrackRows(tracks: model.floating)
            }
        }
    }

    /// How far it is on its way; 1 once it's there.
    private func sending(_ item: PhoneFloaters.Item) -> Double? {
        if case .sending(let p) = item.status { return p }
        return item.status == .sent ? 1 : nil
    }

    private func status(_ item: PhoneFloaters.Item) -> String {
        let size = ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
        switch item.status {
        case .waiting: return model.link == .wifi ? "Waiting to send · \(size)" : "Sends when you're on Wi‑Fi with \(model.macName) · \(size)"
        case .sending(let p): return "Sending to \(model.macName)… \(Int(p * 100))%"
        case .sent: return "Sent · adding to your library…"
        case .failed: return "Couldn't send · tap Retry"
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text.uppercased()).font(.caption.weight(.bold)).kerning(0.6).foregroundStyle(Theme.dim)
            .padding(.horizontal, 16).padding(.bottom, 6)
    }

    private func pill(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Theme.accent.opacity(0.18), in: Capsule())
                .foregroundStyle(Theme.accent)
        }
        .buttonStyle(.plain)
    }
}

/// Playlist versions (1.1, 1.2, …) from the Mac. Tap one to see which songs
/// changed in which playlist, and on which device.
struct HistoryList: View {
    @Environment(PhoneModel.self) private var model
    @State private var open: Set<Int> = []
    @State private var reverting: PlaylistVersion?
    /// Only the newest few show until you ask for the rest (3.3.9), so the page stays short.
    @State private var showAll = false

    var body: some View {
        if model.history.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 40)).foregroundStyle(Theme.gradient)
                Text("No playlist changes yet").font(.headline)
                Text("Every change to your playlists — on your Mac, iPhone, iPad or in Apple Music — is saved here as a new version.")
                    .font(.subheadline).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 32).padding(.vertical, 60)
        }
        Color.clear.frame(height: 0)
            .confirmationDialog("Revert version \(reverting?.label ?? "")?",
                                isPresented: Binding(get: { reverting != nil }, set: { if !$0 { reverting = nil } }),
                                titleVisibility: .visible) {
                Button("Revert") { if let v = reverting { model.revert(v) } }
            } message: {
                Text("Undoes exactly what changed in that version, on your Mac and all your devices. It's saved as a new version, so you can undo the revert too.")
            }
        ForEach(showAll ? model.history : Array(model.history.prefix(5))) { version in
            let isOpen = open.contains(version.number)
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if isOpen { open.remove(version.number) } else { open.insert(version.number) }
                    }
                } label: {
                    HStack(spacing: 12) {
                        Text(version.label)
                            .font(.subheadline.weight(.bold)).monospacedDigit()
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Theme.accent.opacity(0.2), in: Capsule())
                            .foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(version.summary).font(.subheadline.weight(.semibold)).lineLimit(2)
                            Text("\(version.source) · \(version.date.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.caption.weight(.bold))
                            .rotationEffect(.degrees(isOpen ? 90 : 0)).foregroundStyle(Theme.dim)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if isOpen {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(version.changes.enumerated()), id: \.offset) { _, change in
                            VersionChangeView(change: change)
                        }
                    }
                    .padding(.leading, 8)
                    if model.isLinked {
                        Button { reverting = version } label: {
                            Label("Revert this version", systemImage: "arrow.uturn.backward")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(Theme.accent.opacity(0.18), in: Capsule())
                                .foregroundStyle(Theme.accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 16).padding(.bottom, 8)
        }
        if model.history.count > 5 {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showAll.toggle() }
            } label: {
                Label(showAll ? "Show fewer" : "Show \(model.history.count - 5) older version\(model.history.count == 6 ? "" : "s")",
                      systemImage: showAll ? "chevron.up" : "chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(Theme.accent)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16).padding(.bottom, 8)
        }
    }
}

struct VersionChangeView: View {
    let change: PlaylistChange

    var body: some View {
        let minus = change.kind == .removed || change.kind == .deleted
        let color: Color = minus ? .red : change.kind == .renamed ? .orange : .green
        VStack(alignment: .leading, spacing: 4) {
            Text(headline).font(.subheadline.weight(.semibold)).foregroundStyle(color)
            ForEach(Array(change.songs.prefix(50).enumerated()), id: \.offset) { _, song in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(minus ? "−" : "+").font(.caption.weight(.bold).monospaced()).foregroundStyle(color)
                    Text(song).font(.caption).lineLimit(1)
                }
            }
            if change.songs.count > 50 {
                Text("and \(change.songs.count - 50) more").font(.caption).foregroundStyle(Theme.dim)
            }
        }
    }

    private var headline: String {
        switch change.kind {
        case .created: "Created “\(change.playlist)”"
        case .renamed: "Renamed “\(change.detail ?? "")” → “\(change.playlist)”"
        case .deleted: "Deleted “\(change.playlist)”"
        case .added: "Added \(change.songs.count) to “\(change.playlist)”"
        case .removed: "Removed \(change.songs.count) from “\(change.playlist)”"
        }
    }
}

struct EmptyState: View {
    @Environment(PhoneModel.self) private var model
    let tab: PhoneTab

    var body: some View {
        let (icon, title, text): (String, String, String) = switch tab {
        case .downloaded:
            ("arrow.down.circle", "Nothing downloaded yet",
             "Tap the arrow next to a song, album or playlist — or Download Everything — to keep music on this \(model.deviceWord).")
        case .playlists:
            ("music.note.list", model.isLinked ? "No playlists" : "No playlists offline",
             model.isLinked ? "Playlists from Apple Music on your Mac, and .m3u files in imported folders, show up here."
                 : "Offline, playlists show the songs downloaded to this \(model.deviceWord). Download a playlist while connected to keep it here.")
        default:
            model.isLinked
                ? ("music.note", "Nothing here", "No songs match.")
                : ("laptopcomputer.and.iphone", "Not connected to your Mac",
                   "Open Musiplex on your Mac. It connects by itself over home Wi‑Fi or Bluetooth; away from home, turn on Tailscale.")
        }
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 40)).foregroundStyle(Theme.gradient)
            Text(title).font(.headline)
            Text(text).font(.subheadline).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32).padding(.vertical, 60)
    }
}

/// "Remove Duplicates": hides extra copies of the same song on this device and
/// makes sure only one copy is ever downloaded. Nothing on the Mac changes.
struct DuplicatesRow: View {
    @Environment(PhoneModel.self) private var model
    @State private var confirm = false

    var body: some View {
        let count = model.duplicates.count
        if model.isLinked, count > 0 {
            HStack(spacing: 10) {
                Image(systemName: "square.on.square.dashed").foregroundStyle(Theme.accent)
                Text(model.hideDuplicates ? "\(count) duplicate\(count == 1 ? "" : "s") removed" : "\(count) duplicate song\(count == 1 ? "" : "s")")
                    .font(.subheadline)
                Spacer()
                Button(model.hideDuplicates ? "Show" : "Remove Duplicates") {
                    if model.hideDuplicates { model.setHideDuplicates(false) } else { confirm = true }
                }
                .font(.subheadline.weight(.semibold))
            }
            .padding(12)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16).padding(.bottom, 10)
            .alert("Remove \(count) duplicate\(count == 1 ? "" : "s")?", isPresented: $confirm) {
                Button("Remove") { model.setHideDuplicates(true) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The best-quality copy of each song stays, and duplicates won't be downloaded. Nothing is deleted from your Mac, and you can show them again any time.")
            }
        }
    }
}

/// "Download Everything": pulls every song on the Mac that isn't on this device yet.
struct DownloadAllBanner: View {
    @Environment(PhoneModel.self) private var model

    var body: some View {
        let busy = model.downloads.progress.count
        let missing = model.isLinked ? model.missing.count : 0
        if busy > 0 {
            HStack(spacing: 12) {
                ProgressView().tint(Theme.text)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Downloading \(busy) song\(busy == 1 ? "" : "s")…").odometer(busy).font(.subheadline.weight(.semibold))
                    Group {
                        if model.link == .nearby {
                            Text("Over Bluetooth — keep the devices close")
                        } else if model.downloads.speed > 0 {
                            Text("\(ByteCountFormatter.string(fromByteCount: Int64(model.downloads.speed), countStyle: .file))/s · keep Musiplex open for full speed")
                        } else {
                            Text("Keep Musiplex open for full speed")
                        }
                    }
                    .font(.caption).foregroundStyle(Theme.dim)
                }
                Spacer()
                Button("Stop") { model.stopDownloads() }.font(.subheadline.weight(.semibold))
            }
            .padding(12)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16).padding(.bottom, 10)
        } else if missing > 0 {
            Button { model.sync() } label: {
                Label("Sync with Mac · \(missing) new song\(missing == 1 ? "" : "s")", systemImage: "arrow.triangle.2.circlepath")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 11)
                    .background(Theme.gradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(Theme.ink)
            }
            .padding(.horizontal, 16).padding(.bottom, 10)
        }
    }
}

struct TrackRows: View {
    @Environment(PhoneModel.self) private var model
    let tracks: [Track]
    /// Set when showing one of your playlists, so songs can be removed from it.
    var playlistID: String? = nil

    var body: some View {
        let state = model.session.state
        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
            PhoneRow(track: track, current: state.currentID == track.id, playing: state.isPlaying, playlistID: playlistID)
                .contentShape(Rectangle())
                .onTapGesture { model.play(tracks, at: index) }
        }
    }
}

struct AlbumTile: View {
    @Environment(PhoneModel.self) private var model
    let list: Playlist

    var body: some View {
        let tracks = model.tracks(list)
        let done = !tracks.isEmpty && tracks.allSatisfy { model.isDownloaded($0.id) }
        VStack(alignment: .leading, spacing: 0) {
            ArtworkView(id: list.trackIDs.first, radius: Theme.cover)
                .coverShadow()
                .overlay(alignment: .bottomTrailing) {
                    if done {
                        Image(systemName: "checkmark.circle.fill").font(.title3)
                            .foregroundStyle(Theme.ink, Theme.accent).padding(6)
                    }
                }
            ShelfBoard()
            Text(list.name).font(.subheadline.weight(.semibold)).lineLimit(1).padding(.top, 9).padding(.bottom, 2)
            Text(list.subtitle ?? "").font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
        }
    }
}

struct PlaylistRow: View {
    @Environment(PhoneModel.self) private var model
    let list: Playlist

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(id: list.trackIDs.first, radius: 8).frame(width: 60, height: 60)
            VStack(alignment: .leading, spacing: 3) {
                Text(list.name).font(.body.weight(.semibold)).lineLimit(1)
                Text("\(list.trackIDs.count) songs").font(.footnote).foregroundStyle(Theme.dim)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.dim)
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

/// An album or playlist page, with Play, Shuffle and Download buttons.
struct CollectionScreen: View {
    @Environment(PhoneModel.self) private var model
    let list: Playlist
    let kind: String
    @State private var sentToMusic = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let tracks = model.tracks(list)
        let editable = kind == "Playlist" && model.isEditable(list)
        let missing = model.missing(in: tracks)
        let busy = tracks.contains { model.downloads.isBusy($0.id) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 14) {
                    ArtworkView(id: list.trackIDs.first, radius: 12)
                        .frame(maxWidth: 260)
                        .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                    VStack(spacing: 4) {
                        Text(list.name).font(.title2.bold()).multilineTextAlignment(.center)
                        Text([list.subtitle.map { $0.replacingOccurrences(of: "auto · ", with: "").replacingOccurrences(of: "auto", with: "").capitalizedFirst }
                              .flatMap { $0.isEmpty ? nil : $0 }, "\(tracks.count) songs"].compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(Theme.dim)
                    }
                    HStack(spacing: 12) {
                        Button { model.play(tracks, at: 0) } label: {
                            Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity).padding(.vertical, 11)
                                .background(Theme.gradient, in: Capsule()).foregroundStyle(Theme.ink)
                        }
                        Button {
                            if !model.session.state.shuffle { model.send("shuffle") }
                            model.play(tracks, at: Int.random(in: 0..<max(tracks.count, 1)))
                        } label: {
                            Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity).padding(.vertical, 11)
                                .background(Theme.raised, in: Capsule()).foregroundStyle(Theme.text)
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: 420)

                    Group {
                        if busy {
                            Label("Downloading…", systemImage: "arrow.down.circle.dotted").foregroundStyle(Theme.dim)
                        } else if missing.isEmpty {
                            Label("On this \(model.deviceWord)", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                        } else if model.isLinked {
                            Button { model.download(missing) } label: {
                                Label(missing.count == tracks.count ? "Download \(kind)" : "Download \(missing.count) More",
                                      systemImage: "arrow.down.circle")
                            }
                        }
                    }
                    .font(.subheadline.weight(.semibold))

                    do {
                        HStack(spacing: 18) {
                            Menu {
                                PhoneAddToPlaylistMenu(ids: list.trackIDs, title: "Add All to Playlist")
                            } label: {
                                Label("Add to Playlist", systemImage: "text.badge.plus")
                            }
                            if model.isLinked, kind == "Playlist", !list.id.hasPrefix("am-"), !list.trackIDs.isEmpty {
                                Button {
                                    model.sendToAppleMusic(list.id)
                                    sentToMusic = true
                                } label: {
                                    Label(sentToMusic ? "Sent to Apple Music" : "Add to Apple Music",
                                          systemImage: sentToMusic ? "checkmark" : "applelogo")
                                }
                                .disabled(sentToMusic)
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 18)

                TrackRows(tracks: tracks, playlistID: editable ? list.id : nil)
            }
            .padding(.bottom, 100)
        }
        .background(
            GlowView(id: list.trackIDs.first)
        )
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if editable {
                Menu {
                    Button("Rename", systemImage: "pencil") { newName = list.name; renaming = true }
                    Button("Delete Playlist", systemImage: "trash", role: .destructive) { confirmDelete = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .alert("Rename Playlist", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { model.renamePlaylist(list.id, to: newName) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete “\(list.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) {
                model.deletePlaylist(list.id)
                dismiss()
            }
        } message: {
            Text("The songs stay in your library. This is saved as a new version you can see in History.")
        }
    }
}

struct PhoneRow: View {
    @Environment(PhoneModel.self) private var model
    let track: Track
    let current: Bool
    let playing: Bool
    var playlistID: String? = nil

    var body: some View {
        let downloaded = model.isDownloaded(track.id)
        let progress = model.downloads.progress[track.id]
        let playable = downloaded || model.isLinked
        HStack(spacing: 12) {
            ArtworkView(id: track.id, radius: 6).frame(width: 48, height: 48).arcStart(track.id)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if current, playing {
                        Image(systemName: "waveform").symbolEffect(.variableColor.iterative)
                            .font(.caption).foregroundStyle(Theme.accent)
                    }
                    Text(track.title).lineLimit(1).foregroundStyle(current ? Theme.accent : Theme.text)
                }
                Text(track.artist).font(.footnote).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Spacer(minLength: 8)
            Group {
                if downloaded || progress != nil {
                    RingCheck(progress: progress ?? 1, done: downloaded)
                } else if model.isLinked {
                    Button { model.download(track) } label: {
                        Image(systemName: "arrow.down.circle").foregroundStyle(Theme.dim)
                    }
                    .buttonStyle(.plain)
                }
            }
            .font(.title3)
            .frame(width: 32, height: 32)
        }
        .padding(.horizontal, 16).padding(.vertical, 7)
        .geometryGroup()                // a new download ring moves along with its row
        .opacity(playable ? 1 : 0.4)
        .contextMenu {
            if downloaded {
                Button("Remove Download", systemImage: "trash", role: .destructive) { model.downloads.remove(track.id) }
            } else if model.isLinked {
                Button("Download", systemImage: "arrow.down.circle") { model.download(track) }
            }
            if model.isLinked {
                Button("Play Next", systemImage: "text.insert") { model.send(Command(action: "playNext", ids: [track.id])); Arc.shared.fly(track.id) }
                Button("Add to Queue", systemImage: "text.append") { model.send(Command(action: "enqueue", ids: [track.id])); Arc.shared.fly(track.id) }
                Button("Start Song Radio", systemImage: "dot.radiowaves.left.and.right") { model.startRadio(song: track.id) }
                Button("Artist Radio", systemImage: "music.mic") { model.startRadio(artist: track.artist) }
            }
            PhoneAddToPlaylistMenu(ids: [track.id])
            if let playlistID {
                Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive) {
                    model.removeFromPlaylist([track.id], playlistID: playlistID)
                }
            }
            if model.isLinked {
                Button("Edit Info…", systemImage: "pencil") { model.editing = track }
            }
            Button("Share Song Card…", systemImage: "square.and.arrow.up") { model.sharing = track }
        }
    }
}

struct MiniPlayer: View {
    @Environment(PhoneModel.self) private var model
    var space: Namespace.ID

    var body: some View {
        let state = model.session.state
        let track = model.currentTrack
        let audible = model.isLinked ? state.activeDevice : model.deviceID
        HStack(spacing: 12) {
            RecordView(id: track?.id, playing: state.isPlaying, small: true)
                .matchedGeometryEffect(id: "art", in: space)
                .frame(width: 48, height: 48)
                .arcTarget()
            VStack(alignment: .leading, spacing: 2) {
                MorphText(track?.title ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                Label(audible == model.deviceID ? "On this \(model.deviceWord)" : "On \(model.deviceName(audible))",
                      systemImage: audible == "mac" ? "laptopcomputer" : (audible == model.deviceID ? model.kind == "ipad" ? "ipad" : "iphone" : "iphone"))
                    .font(.caption2.weight(.medium)).foregroundStyle(Theme.accent).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button { model.send("toggle") } label: {
                SwapIcon(state.isPlaying ? "pause.fill" : "play.fill").font(.title3).frame(width: 40, height: 40)
            }
            Button { model.send("next") } label: {
                Image(systemName: "forward.fill").frame(width: 36, height: 40)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.text)
        .padding(.leading, 8).padding(.trailing, 14).padding(.vertical, 8)
        .modifier(MiniPlayerPanel())
        .frame(maxWidth: 640)
        .padding(.horizontal, 10).padding(.bottom, 6)
        .contentShape(Rectangle())
    }
}

/// The mini player's panel: a see-through pill where panels float, else a solid card.
private struct MiniPlayerPanel: ViewModifier {
    func body(content: Content) -> some View {
        if Theme.floats {
            content.background(.ultraThinMaterial, in: Capsule()).overlay(Capsule().strokeBorder(Theme.edge))
                .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
        } else {
            let shape = RoundedRectangle(cornerRadius: Theme.style.corner, style: .continuous)
            content.background(Theme.panel, in: shape).overlay(shape.strokeBorder(Theme.edge))
                .shadow(color: .black.opacity(0.22), radius: 12, y: 5)
        }
    }
}

/// Surprise (picks as it plays) and Guess (for this time of day), side by side.
struct ForYouCards: View {
    @Environment(PhoneModel.self) private var model

    var body: some View {
        let guess = model.forYou.first { $0.id == "auto-guess" }
        HStack(spacing: 10) {
            Button {
                model.startSurprise()
                model.showPlayer = true
            } label: {
                card("Surprise", "sparkles", "Picks as it plays")
            }
            .buttonStyle(.plain)
            .disabled(!model.isLinked && model.downloads.tracks.isEmpty)
            if let guess {
                NavigationLink(value: PhoneRoute.playlist(guess.id)) {
                    card("Guess", "wand.and.stars",
                         (guess.subtitle ?? "").replacingOccurrences(of: "auto · ", with: "").capitalizedFirst)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 12)
    }

    private func card(_ title: String, _ icon: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon).font(.title3.weight(.bold)).foregroundStyle(Theme.accent)
            Spacer(minLength: 0)
            Text(title).font(.headline)
            Text(subtitle).font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 110, alignment: .leading)
        .glass(20)
    }
}

/// Home (4.0), like the Mac's and Windows': Made for You at the top, then your recent albums,
/// your playlists and what you added lately.
struct PhoneHome: View {
    @Environment(PhoneModel.self) private var model
    @AppStorage(HomeLayout.key) private var layout = HomeLayout.standard
    @State private var editing = false
    @State private var open = false
    let openTab: (PhoneTab) -> Void

    /// Albums, newest first (by the newest song in each).
    private var recentAlbums: [Playlist] {
        let added = Dictionary(model.songs.map { ($0.id, $0.addedAt) }, uniquingKeysWith: max)
        return model.albums
            .map { ($0, $0.trackIDs.compactMap { added[$0] }.max() ?? 0) }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    var body: some View {
        if Theme.look == .poster, let track = model.currentTrack {
            PosterHero(title: track.title, line: track.artist, artID: track.id, playing: model.session.state.isPlaying,
                       toggle: { model.send("toggle") }, next: { model.send("next") }, size: 58, open: { model.showPlayer = true })
                .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 20)
        } else {
            Text(PhoneTab.greeting).pageTitle(22).padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 12)
        }
        Color.clear.frame(height: 0).onAppear { open = true }
        if let ends = AppExpiry.mine, ends.timeIntervalSinceNow < 2 * 86400 {
            // Put on with a free Apple account: it stops opening after 7 days (4.2).
            Label("Musiplex stops opening on \(AppExpiry.line(ends)). On your Mac, open Musiplex and press Refresh.", systemImage: "clock.badge.exclamationmark")
                .font(.footnote).foregroundStyle(.orange).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16).padding(.bottom, 14)
        }
        if model.songs.isEmpty {
            EmptyState(tab: .songs)
        } else {
            let albums = recentAlbums
            ForEach(Array(layout.shown.enumerated()), id: \.element.id) { i, item in
                VStack(alignment: .leading, spacing: 0) { part(item, albums) }.stagger(i, open)
            }
            Button { editing = true } label: {
                Label("Edit Home", systemImage: "rectangle.3.group").font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).padding(.vertical, 11).background(Theme.raised, in: Capsule())
            }
            .buttonStyle(.plain).frame(maxWidth: .infinity).padding(.top, 8).padding(.bottom, 16)
            .sheet(isPresented: $editing) { HomeLayoutSheet() }
        }
    }

    @ViewBuilder private func part(_ part: HomePart, _ albums: [Playlist]) -> some View {
        switch part {
        case .surprise: ForYouCards().padding(.bottom, 6)
        case .mixes: MadeForYouRow().padding(.bottom, 6)
        case .suggested: songs("Suggested from your library", model.recommender.suggested(model.songs))
        case .internet:
            SuggestedRow(discover: model.discover, playing: model.session.state.isPlaying, edge: 16, ready: model.isLinked) {
                Discover.Taste(model.songs, model.recommender)
            } quiet: { model.quietForPreview() }
            .padding(.bottom, 22)
        case .albums:
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(albums.prefix(6)) { album in
                    NavigationLink(value: PhoneRoute.album(album.id)) {
                        HStack(spacing: 10) {
                            ArtworkView(id: album.trackIDs.first, radius: 0).frame(width: 52, height: 52)
                            Text(album.name).font(.footnote.weight(.semibold)).lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: Theme.corner(12), style: .continuous))
                        .glass(12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 22)
        case .again: songs("Play again", model.recommender.playedLately(model.songs))
        case .top: songs("Most played", model.recommender.mostPlayed(model.songs))
        case .playlists:
            let lists = model.shownPlaylists
            if !lists.isEmpty {
                heading("Your playlists", .playlists)
                row {
                    ForEach(lists) { list in
                        NavigationLink(value: PhoneRoute.playlist(list.id)) {
                            cover(list.trackIDs.first, list.name, "\(list.trackIDs.count) songs")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        case .added:
            heading("Recently added", .albums)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top),
                                     count: UIDevice.current.userInterfaceIdiom == .pad ? 4 : 2), spacing: 18) {
                ForEach(albums.prefix(12)) { album in
                    NavigationLink(value: PhoneRoute.album(album.id)) { AlbumTile(list: album) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 22)
        case .artists:
            heading("Your artists", .artists)
            row {
                ForEach(model.recommender.favoriteArtists(model.songs), id: \.name) { a in
                    NavigationLink(value: PhoneRoute.artist(a.name)) {
                        VStack(spacing: 6) {
                            ArtworkView(id: a.tracks.first?.id, radius: 60).frame(width: 112, height: 112)
                            Text(a.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        }
                        .frame(width: 112)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private func songs(_ title: String, _ tracks: [Track]) -> some View {
        if !tracks.isEmpty {
            heading(title, nil)
            row {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                    Button { model.play(tracks, at: i) } label: { cover(t.id, t.title, t.artist) }.buttonStyle(.plain)
                }
            }
        }
    }

    private func row(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) { content() }.padding(.horizontal, 16)
        }
        .padding(.bottom, 22)
    }

    private func cover(_ id: String?, _ title: String, _ line: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ArtworkView(id: id, radius: Theme.cover).frame(width: 140, height: 140)
                .coverShadow()
            ShelfBoard()
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).padding(.top, 9).padding(.bottom, 2)
            Text(line).font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
        }
        .frame(width: 140, alignment: .leading)
    }

    private func heading(_ title: String, _ tab: PhoneTab?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).sectionTitle(20)
            Spacer()
            if let tab {
                Button("See All") { openTab(tab) }.font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 10)
    }
}

/// Edit Home, from the bottom of Home and from Settings.
struct HomeLayoutSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HomeLayoutEditor().navigationTitle("Edit Home").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
        }
        .preferredColorScheme(Theme.scheme)
    }
}

/// Daily Mixes, Discover, moods and Forgotten Favorites, then Blend, in one swipeable row.
struct MadeForYouRow: View {
    @Environment(PhoneModel.self) private var model
    @State private var importing = false
    @State private var note: String?

    var body: some View {
        let mixes = model.forYou.filter { $0.id != "auto-surprise" && $0.id != "auto-guess" }
        if model.isLinked || !mixes.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Made for you").sectionTitle(20).padding(.horizontal, 16)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(Array(mixes.enumerated()), id: \.element.id) { i, mix in
                            NavigationLink(value: PhoneRoute.playlist(mix.id)) {
                                VStack(spacing: 0) {
                                    MixSleeve(name: mix.name, line: (mix.subtitle ?? "").replacingOccurrences(of: "auto · ", with: ""),
                                              artID: mix.trackIDs.first, index: i)
                                    ShelfBoard()
                                }
                                .frame(width: MixSleeve.width - 4)
                            }
                            .buttonStyle(.plain)
                        }
                        if model.isLinked {
                            Menu {
                                if let url = model.blendExport() {
                                    ShareLink(item: url) { Label("Share My Taste", systemImage: "square.and.arrow.up") }
                                }
                                Button { importing = true } label: { Label("Blend With a Friend…", systemImage: "plus.circle") }
                            } label: {
                                VStack(spacing: 0) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Image(systemName: "person.2.fill").font(.title3).foregroundStyle(Theme.accent)
                                        Spacer(minLength: 0)
                                        Text("Blend").font(.headline.weight(.heavy))
                                        Text("One playlist from you and a friend").font(.caption2.weight(.semibold)).lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                    }
                                    .foregroundStyle(Theme.text)
                                    .padding(12)
                                    .frame(width: 156, alignment: .leading)
                                    .frame(height: Theme.look == .shelf || Theme.look == .poster ? 156 : nil)
                                    .frame(maxHeight: Theme.look == .shelf || Theme.look == .poster ? nil : .infinity)
                                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.look == .shelf ? 4 : Theme.style.corner, style: .continuous))
                                    ShelfBoard()
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 12)
                }
            }
            .padding(.bottom, 8)
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url), let name = model.blendImport(data) { note = "Made “\(name)” in your playlists." }
                else { note = "That isn't a Musiplex taste file, or you have none of the same music." }
            }
            .alert(note ?? "", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) {
                Button("OK", role: .cancel) {}
            }
        }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Drag playlists into the order you want; saved on your Mac for every device.
struct ReorderPlaylistsSheet: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var lists: [Playlist] = []

    var body: some View {
        NavigationStack {
            List {
                ForEach(lists) { list in
                    HStack(spacing: 12) {
                        ArtworkView(id: list.trackIDs.first, radius: 5).frame(width: 40, height: 40)
                        Text(list.name).lineLimit(1)
                    }
                }
                .onMove { lists.move(fromOffsets: $0, toOffset: $1) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Rearrange Playlists")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        model.reorderPlaylists(lists.map(\.id))
                        dismiss()
                    }
                }
            }
        }
        .onAppear { lists = model.playlists }
    }
}

/// What's playing and what's next. Tap a song to jump to it.
struct PhoneQueueView: View {
    @Environment(PhoneModel.self) private var model

    var body: some View {
        let state = model.session.state
        let upcoming = Array(state.queue.enumerated().dropFirst(state.index + 1).prefix(100))
        NavigationStack {
            List {
                if let track = model.currentTrack {
                    Section("Now Playing") {
                        row(track, highlight: true)
                    }
                }
                Section(upcoming.isEmpty ? "Nothing next" : "Next Up") {
                    ForEach(upcoming, id: \.offset) { index, id in
                        if let track = model.track(id) {
                            Button { model.send(Command(action: "jump", index: index)) } label: { row(track, highlight: false) }
                                .buttonStyle(.plain)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("Queue")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func row(_ track: Track, highlight: Bool) -> some View {
        HStack(spacing: 12) {
            ArtworkView(id: track.id, radius: 6).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).lineLimit(1).foregroundStyle(highlight ? Theme.accent : Theme.text)
                Text(track.artist).font(.footnote).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Spacer(minLength: 0)
            if highlight, model.session.state.isPlaying {
                Image(systemName: "waveform").foregroundStyle(Theme.accent)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Last.fm on your online server (4.2). Shown once the server answers.
struct LastFMSection: View {
    @Environment(PhoneModel.self) private var model
    @State private var key = ""
    @State private var secret = ""

    var body: some View {
        Section {
            if let s = model.lastfm, model.isOnline {
                if let user = s.user {
                    LabeledContent("Logging as", value: user)
                    Button("Disconnect", role: .destructive) { model.askLastFM("disconnect") }
                } else if !s.keys {
                    TextField("API key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Shared secret", text: $secret)
                    Button("Save") { model.askLastFM("keys", key: key, secret: secret); key = ""; secret = "" }
                        .disabled(key.isEmpty || secret.isEmpty)
                    Link("Make an API Account", destination: URL(string: "https://www.last.fm/api/account/create")!)
                } else {
                    Button(s.waiting ? "Open Last.fm Again" : "Connect Account") { model.askLastFM("connect") }
                    if s.waiting { Button("Finish") { model.askLastFM("finish") } }
                    Button("Remove Key", role: .destructive) { model.askLastFM("disconnect") }
                }
            }
        } header: {
            if model.lastfm != nil, model.isOnline { Text("Last.fm") }
        } footer: {
            if let s = model.lastfm, model.isOnline {
                Text(!s.note.isEmpty ? s.note : s.user != nil
                     ? "Songs you hear on any device using your server count after half the song or 4 minutes."
                     : "Logs what you play to your Last.fm profile, with your own free API key. It stays on your server.")
            }
        }
        .onAppear { if model.isOnline, model.isLinked { model.askLastFM("status") } }
    }
}

/// iOS's own speaker and headphone picker.
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = UIColor(Theme.accent)
        v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}

struct NowPlayingView: View {
    @Environment(PhoneModel.self) private var model
    var space: Namespace.ID
    var close: () -> Void
    @State private var showQueue = false
    /// Lyrics next to a smaller cover (the button by the song's name switches it).
    @AppStorage("showLyrics") private var showLyrics = true
    @AppStorage("visualizer") private var visualizer = false

    var body: some View {
        GeometryReader { geo in
            // The iPad has room for the lyrics in big type (4.4); a narrow window beside another app is like a phone.
            if geo.size.width >= 700, UIDevice.current.userInterfaceIdiom == .pad { stage } else { column }
        }
        .sheet(isPresented: $showQueue) {
            PhoneQueueView().presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
    }

    private var stage: some View {
        let session = model.session, state = session.state, track = model.currentTrack
        return StagePlayer(track: track, state: state, position: { session.livePosition },
                           send: { $0 == "smart" ? model.smartShuffle() : model.send($0, value: $1) }, close: close, top: 8) {
            RecordView(id: track?.id, playing: state.isPlaying)
                .matchedGeometryEffect(id: "art", in: space)
                .aspectRatio(1, contentMode: .fit)
        } bar: {
            if StandBy.shared.settings.on { StageButton(symbol: StandBy.symbol, label: "StandBy") { StandBy.shared.show() } }
            StageButton(symbol: "list.bullet", label: "Up next") { showQueue = true }
        } buttons: {
            songButtons
        } foot: {
            if visualizer, track != nil { VisualizerView(playing: state.isPlaying).frame(height: 36) }
            speakers
        }
        .background(GlowView(id: state.currentID))
    }

    /// Add to a playlist, sleep timer and the rest; Split; and the download.
    @ViewBuilder private var songButtons: some View {
        let state = model.session.state, track = model.currentTrack, linked = model.isLinked
        Menu {
            if let track {                                  // 3.3.8
                PhoneAddToPlaylistMenu(ids: [track.id])
            }
            PlayerMenuItems(state: state, track: track,
                            send: { a, v, t in model.send(Command(action: a, value: v, text: t)) },
                            radio: { if let track { model.startRadio(song: track.id) } },
                            share: { model.sharing = track },
                            together: { model.showTogether = true },
                            edit: model.isLinked ? { model.editing = track } : nil,
                            visualizer: $visualizer)
        } label: {
            Image(systemName: "ellipsis.circle").font(.title2)
                .foregroundStyle(state.sleepAt != nil || state.jam != nil ? Theme.accent : Theme.text)
        }
        .accessibilityLabel("More")
        .padding(.trailing, 6)
        if model.isOnline, let mac = model.devices.first(where: { $0.kind == "mac" }) {
            // Split (3.3.8): your Mac leaves, so it and this phone each play their own music.
            Button { model.splitFromMac() } label: {
                Image(systemName: "rectangle.split.2x1").font(.title2).foregroundStyle(Theme.text)
            }
            .accessibilityLabel("Split from \(mac.name)")
            .padding(.trailing, 6)
        }
        if let track {
            if model.isDownloaded(track.id) || model.downloads.isBusy(track.id) {
                RingCheck(progress: model.downloads.progress[track.id], done: model.isDownloaded(track.id), size: 24).id(track.id)
            } else if linked {
                Button { model.download(track) } label: {
                    Image(systemName: "arrow.down.circle").font(.title2).foregroundStyle(Theme.text)
                }
            }
        }
    }

    private var speakers: some View {
        let state = model.session.state, track = model.currentTrack, linked = model.isLinked
        let audible = linked ? state.activeDevice : model.deviceID
        // Which device is audible. Every other one mirrors silently.
        return VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.pickableDevices) { device in
                        chip(device, selected: audible == device.id) { model.send("device", text: device.id) }
                    }
                }
                .padding(4)
            }
            .glass(24)

            if linked, audible == "mac" {
                HStack(spacing: 10) {
                    Image(systemName: "speaker.fill")
                    Slider(value: Binding(get: { state.volume }, set: { model.send("volume", value: $0) }))
                        .tint(Theme.accent)
                    Image(systemName: "speaker.wave.3.fill")
                }
                .font(.footnote).foregroundStyle(Theme.dim)
            }
            // How loud it is at your ears, when the sound is on this phone, and where it plays: AirPlay
            // speakers, headphones, the TV (4.2).
            if audible == model.deviceID || !linked {
                HStack(spacing: 14) {
                    HearingBadge(app: 1)
                    RoutePicker().frame(width: 36, height: 36).accessibilityLabel("AirPlay and headphones")
                }
            }
            Text(hint(audible: audible, track: track))
                .font(.caption2).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
        }
    }

    private var column: some View {
        let session = model.session
        let state = session.state
        let track = model.currentTrack
        // A song without lyrics gives their room to the record.
        let words = showLyrics && track != nil && !([.none, .offline].contains(LyricsStore.shared.status) && LyricsStore.shared.trackID == track?.id)
        return ZStack {
            GlowView(id: state.currentID)
            VStack(spacing: 22) {
                // Grabber: tap it (or swipe down anywhere) to shrink back to the mini player.
                Button(action: close) {
                    Capsule().fill(Theme.text.opacity(0.35)).frame(width: 40, height: 5)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close player")
                if words {
                    // Lyrics: the record on the left with the scrub bar under it, the words beside it.
                    HStack(alignment: .top, spacing: 16) {
                        VStack(spacing: 12) {
                            RecordView(id: track?.id, playing: state.isPlaying)
                                .matchedGeometryEffect(id: "art", in: space)
                                .aspectRatio(1, contentMode: .fit)
                                .shadow(color: .black.opacity(0.5), radius: 14, y: 8)
                            ScrubBar(duration: track?.duration ?? 0, position: { session.livePosition },
                                     onSeek: { model.send("seek", value: $0) }, showTimes: false, playing: state.isPlaying)
                        }
                        .frame(width: 136)
                        LyricsView(track: track, position: { session.livePosition }, playing: state.isPlaying,
                                   onSeek: { model.send("seek", value: $0) }, fontSize: 19)
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    Spacer(minLength: 4)
                    RecordView(id: track?.id, playing: state.isPlaying)
                        .matchedGeometryEffect(id: "art", in: space)
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: 440)
                        .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
                        .padding(.horizontal, 8)
                        .task(id: track?.id) { if showLyrics, LyricsStore.shared.trackID != track?.id { LyricsStore.shared.load(track) } }
                }

                HStack {
                    // Tap the song to see what's coming up.
                    Button { showQueue = true } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            MorphText(track?.title ?? "—").font(.title2.bold()).lineLimit(1)
                            MorphText(track?.artist ?? "").font(.body).foregroundStyle(Theme.dim).lineLimit(1)
                            if let track {
                                HStack(spacing: 6) {
                                    QualityBadge(track: track)
                                    if state.sleepAt != nil {
                                        Label(PlayerMenuItems.sleepText(state), systemImage: "moon.zzz.fill")
                                            .font(.caption2.weight(.semibold)).foregroundStyle(Theme.accent).lineLimit(1)
                                    }
                                    if let r = state.rate { Text(PlayerMenuItems.rateText(r)).font(.caption2.bold()).foregroundStyle(Theme.accent) }
                                }
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Button { withAnimation(.spring(duration: 0.4)) { showLyrics.toggle() } } label: {
                        Image(systemName: "music.mic").font(.title2)
                            .foregroundStyle(showLyrics ? Theme.accent : Theme.text)
                    }
                    .accessibilityLabel(showLyrics ? "Hide lyrics" : "Show lyrics")
                    .padding(.trailing, 6)
                    if StandBy.available, StandBy.shared.settings.on {          // no charger needed (4.5)
                        Button { StandBy.shared.show() } label: {
                            Image(systemName: StandBy.symbol).font(.title2).foregroundStyle(Theme.text)
                        }
                        .accessibilityLabel("StandBy")
                        .padding(.trailing, 6)
                    }
                    songButtons
                }

                if !words {
                    ScrubBar(duration: track?.duration ?? 0, position: { session.livePosition },
                             onSeek: { model.send("seek", value: $0) }, playing: state.isPlaying)
                }

                if visualizer, track != nil {
                    VisualizerView(playing: state.isPlaying).frame(height: 40)
                }

                HStack(spacing: 6) {
                    // Shuffle and Smart Shuffle side by side (4.6); Play stays in the middle.
                    HStack(spacing: 0) {
                        side("shuffle", "Shuffle", on: state.shuffle) { model.send("shuffle") }
                        side("sparkles", "Smart Shuffle", on: state.smart == true) { model.smartShuffle() }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity)
                    control("backward.fill", size: 28) { model.send("prev") }
                    Button { model.send("toggle") } label: {
                        SwapIcon(state.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 28, weight: .bold)).foregroundStyle(Theme.playInk)
                            .frame(width: 72, height: 72).background(Theme.play, in: Theme.round(72))
                    }
                    control("forward.fill", size: 28) { model.send("next") }
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        side(state.repeatMode == .one ? "repeat.1" : "repeat", "Repeat", on: state.repeatMode != .off) { model.send("repeat") }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)

                speakers
                Spacer(minLength: 8)
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 26)
        }
    }

    private func hint(audible: String, track: Track?) -> String {
        guard model.isLinked else { return "Offline · playing downloads" }
        if model.link == .nearby, let track, !model.isDownloaded(track.id) {
            return "Over Bluetooth only downloaded songs play on this \(model.deviceWord)"
        }
        if audible == model.deviceID { return "Sound is on this \(model.deviceWord) · other devices mirror, muted" }
        return "Sound is on \(model.deviceName(audible)) · this \(model.deviceWord) is mirroring, muted"
    }

    private func control(_ name: String, size: CGFloat, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: size, weight: .semibold))
                .foregroundStyle(active ? Theme.accent : Theme.text)
                .frame(width: 48, height: 48).contentShape(Rectangle())
        }
    }

    /// The smaller buttons beside Back and Next.
    private func side(_ name: String, _ label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SwapIcon(name).font(.system(size: 19, weight: .semibold))
                .foregroundStyle(on ? Theme.accent : Theme.text)
                .frame(minWidth: 30, maxWidth: 46).frame(height: 48).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func chip(_ device: DeviceInfo, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(device.id == model.deviceID ? "This \(model.deviceWord)" : device.name, systemImage: device.symbol)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .foregroundStyle(selected ? Theme.ink : Theme.text)
                .background(selected ? Theme.accent : .clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct LinkSheet: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @State private var address = OnlineAccount.load()?.origin ?? ""
    @State private var user = OnlineAccount.load()?.user ?? ""
    @State private var password = ""
    @State private var invite = ""
    @State private var hasInvite = false
    @State private var signingIn = false
    @State private var editingHome = false
    @State private var signInError: String?
    @State private var code = ""
    @State private var askCode = false
    @FocusState private var onCode: Bool
    @State private var googleOn = false
    @State private var guide: ServerKind?
    @AppStorage(ServerLinks.key) private var serverLinks = true
    @Environment(\.webAuthenticationSession) private var webAuth
    /// Just the Musiplex Online sign-in (menu › Musiplex Online), not all of Settings.
    var onlineOnly = false
    /// Opened from a server shortcut: scrolled to Your Own Server.
    var focusServer = false
    /// The Settings page in the iPhone's menu (3.3.6), rather than a sheet.
    var asPage = false

    var body: some View {
        if asPage {
            form.scrollContentBackground(.hidden)
        } else {
            NavigationStack {
                form
                    .navigationTitle(onlineOnly ? "Musiplex Online" : "Settings")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { dismiss() } }
            }
        }
    }

    @ViewBuilder private var form: some View {
        @Bindable var model = model
            ScrollViewReader { proxy in
            Form {
                Section("Status") {
                    HStack {
                        Circle().fill(model.isLinked ? Color.green : Color.gray).frame(width: 9, height: 9)
                        Text(status)
                        Spacer()
                        if let host = model.host, model.link == .wifi {
                            Text(host).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
                if !onlineOnly, !focusServer, StandBy.available { StandBySection() }
                onlineSection
                serverSection
                if !onlineOnly {
                if model.link == .needsPIN {
                    Section {
                        TextField("6‑digit PIN", text: $pin)
                            .keyboardType(.numberPad)
                            .onChange(of: pin) { _, new in
                                let digits = String(new.filter(\.isNumber).prefix(6))
                                if digits != new { pin = digits }
                            }
                        Button("Pair") { model.submit(pin: pin) }.disabled(pin.count < 6)
                    } header: {
                        Text("Pair with your Mac")
                    } footer: {
                        Text("The PIN is shown in the bottom‑left corner of Musiplex on your Mac. You only need it once.")
                    }
                }
                LastFMSection()
                Section {
                    LookPicker().listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                } header: {
                    Text("Look & Logo")
                } footer: {
                    Text("The logo is also the icon on your Home Screen.")
                }
                Section {
                    Button { editingHome = true } label: { Label("Edit Home", systemImage: "rectangle.3.group") }
                        .sheet(isPresented: $editingHome) { HomeLayoutSheet() }
                } header: {
                    Text("Home Page")
                } footer: {
                    Text("Choose what Home shows and in which order.")
                }
                if let ends = AppExpiry.mine {
                    Section {
                        LabeledContent("Works until", value: AppExpiry.line(ends))
                    } header: {
                        Text("This App")
                    } footer: {
                        Text("Apps put on with a free Apple account stop opening after 7 days. To renew it, open Musiplex on your Mac: Settings › iPhone App › Refresh. Your downloads and sign-in stay.")
                    }
                }
                Section {
                    Toggle("Sync with Apple Music", isOn: Binding(get: { model.appleMusic.enabled },
                                                                  set: { model.appleMusic.enabled = $0 }))
                    if model.appleMusic.enabled {
                        if model.appleMusic.denied {
                            Button("Allow access in Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                            }
                        } else if let last = model.appleMusic.lastSync {
                            LabeledContent("Last synced", value: last.formatted(date: .omitted, time: .shortened))
                            LabeledContent("Linked playlists", value: "\(model.appleMusic.linkedCount)")
                            if model.appleMusic.notInAppleMusic > 0 {
                                Text("\(model.appleMusic.notInAppleMusic) song\(model.appleMusic.notInAppleMusic == 1 ? " isn't" : "s aren't") in Apple Music on this \(model.deviceWord), so they're only in Musiplex.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        Button("Sync Now") { model.appleMusic.syncNow() }.disabled(!model.isLinked)
                    }
                } header: {
                    Text("Apple Music")
                } footer: {
                    Text("Playlists you make or change in Apple Music on this \(model.deviceWord) show up in Musiplex, and songs you add to a Musiplex playlist are added in Apple Music too. Apple doesn't let apps remove songs from Apple Music playlists, so removals only go one way (Apple Music → Musiplex).")
                }
                if !model.isOnline {
                Section {
                    Toggle("Bluetooth backup link", isOn: $model.bluetoothBackup)
                    if model.bluetoothBackup, model.link == .wifi {
                        LabeledContent("Standby", value: model.hasBackup ? "Connected" : "Looking for your Mac…")
                    }
                } header: {
                    Text("Connection")
                } footer: {
                    Text("Keeps a Bluetooth link to your Mac open next to Wi‑Fi. Play, pause and skip are sent over both, and if Wi‑Fi drops, control switches over instantly. Off by default: keeping Bluetooth and peer-to-peer Wi‑Fi busy uses more battery and can cause the odd stutter while streaming.")
                }
                Section {
                    TextField("100.x.y.z or mac-name.tailnet.ts.net", text: $model.remoteHost)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Connect") { model.reconnect() }
                        .disabled(model.link == .wifi || model.link == .needsPIN)
                    if !model.tailscaleHosts.isEmpty {
                        LabeledContent("Found automatically") {
                            Text(model.tailscaleHosts.joined(separator: "\n"))
                                .font(.footnote.monospacedDigit()).multilineTextAlignment(.trailing)
                        }
                    }
                } header: {
                    Text("Away from home (Tailscale)")
                } footer: {
                    Text(model.tailscaleHosts.isEmpty
                         ? "Turn on Tailscale on your Mac and this \(model.deviceWord), then connect once at home — Musiplex learns the Mac's Tailscale address by itself. Or type it here."
                         : "Away from home, just turn on Tailscale on this \(model.deviceWord) and open Musiplex. Leave the box empty unless you want to use a different address.")
                }
                }
                Section {
                    Picker("Crossfade", selection: Binding(get: { model.session.state.crossfade },
                                                           set: { model.send("crossfade", value: $0) })) {
                        Text("Off").tag(0.0)
                        ForEach([2.0, 4, 6, 8, 12], id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                    }
                    Toggle("Autoplay when the queue ends", isOn: Binding(get: { model.session.state.autoplay ?? true },
                                                                       set: { _ in model.send("autoplay") }))
                    Toggle("Cache upcoming songs", isOn: Binding(get: { model.upcoming.enabled },
                                                                 set: { model.upcoming.enabled = $0 }))
                    if model.upcoming.enabled {
                        Stepper("Keep next \(model.upcoming.count) songs ready", value: Binding(
                            get: { model.upcoming.count }, set: { model.upcoming.count = $0 }), in: 1...10)
                    }
                } header: {
                    Text("Playback")
                } footer: {
                    Text("Crossfade blends each song into the next, on every device. Caching quietly saves the next few songs while streaming from your Mac, so songs change instantly even on weak Wi‑Fi. Cached songs don't count as downloads.")
                }
                Section {
                    Picker("Streaming quality", selection: Binding(get: { model.streamQuality }, set: { model.streamQuality = $0 })) {
                        Text("Original").tag("original")
                        Text("Save data on mobile").tag("cellular")
                        Text("Always save data").tag("always")
                    }
                    Toggle("Smart downloads", isOn: Binding(get: { model.smartDownloads }, set: { model.smartDownloads = $0 }))
                    Picker("Storage limit", selection: Binding(get: { model.storageLimit }, set: { model.storageLimit = $0 })) {
                        Text("No limit").tag(0)
                        ForEach([1, 2, 5, 10, 20], id: \.self) { Text("\($0) GB").tag($0) }
                    }
                } header: {
                    Text("Streaming & Downloads")
                } footer: {
                    Text("Saving data streams a smaller copy (96 kbps) your Mac makes. Smart downloads keeps your 50 most played songs on this \(model.deviceWord), on Wi‑Fi only. Over the limit, the downloads you haven't played for longest are removed (your Mac keeps them).")
                }
                Section {
                    Label("Home Wi‑Fi — found automatically", systemImage: "wifi")
                    Label("Bluetooth — when there's no Wi‑Fi, if your Mac is nearby", systemImage: "dot.radiowaves.left.and.right")
                } header: {
                    Text("Other ways to connect")
                } footer: {
                    Text("Over Bluetooth you can control playback and download songs (keep the devices close — it's slower than Wi‑Fi). Songs that aren't downloaded can only stream over Wi‑Fi or Tailscale. Signed in to Musiplex Online with no internet? Musiplex uses your Mac instead (Wi‑Fi, USB cable or Bluetooth), and goes back online by itself.")
                }
                Section {
                    DeviceStatusRows(items: model.deviceStatus)
                    if model.pendingEditCount > 0 {
                        Label("\(model.pendingEditCount) playlist change\(model.pendingEditCount == 1 ? "" : "s") waiting to be sent", systemImage: "clock.arrow.2.circlepath")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Your Devices")
                } footer: {
                    Text(model.online == nil
                         ? "Your Mac shows as online when it's on the same Wi‑Fi, plugged in or connected. Sign in to Musiplex Online to see your servers and all your devices."
                         : "Updated every minute. Server 1 is your main server and Server 2 its backup. A device is online when it's used Musiplex in the last few minutes.")
                }
                .task {
                    while !Task.isCancelled {
                        model.refreshDevices(force: true)
                        try? await Task.sleep(for: .seconds(60))
                    }
                }
                }
            }
            .fullScreenCover(item: $guide) { kind in
                ServerGuideView(kind: kind) { guide = nil }
            }
            .task {
                guard focusServer else { return }
                try? await Task.sleep(for: .milliseconds(350))
                withAnimation { proxy.scrollTo("server", anchor: .top) }
            }
            }
            .safeAreaInset(edge: .bottom) {
                if !onlineOnly {
                    Text(AppVersion.line).font(.caption).foregroundStyle(Theme.dim).padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                }
            }
            .onChange(of: model.link) { _, link in
                if model.isLinked, !pin.isEmpty, !asPage { dismiss() }
            }
    }

    /// Settings › Your Own Server: the Android, Linux and Windows guides, and the menu shortcuts' switch.
    private var serverSection: some View {
        Section {
            ForEach(ServerKind.allCases) { kind in
                Button { guide = kind } label: {
                    HStack(spacing: 12) {
                        ServerIcon(kind: kind, size: 26).foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kind.title).foregroundStyle(.primary)
                            Text(kind.detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Toggle(PhoneTab.usesSidebar ? "Show in the menu" : "Show at the top", isOn: $serverLinks)
        } header: {
            Text("Your Own Server")
        } footer: {
            Text("Make a device at home your always-on Musiplex server, for you and people you invite: step-by-step guides that play like a video, with a voice that reads each step. Set up two, and if one is off the other takes over. The shortcuts go away once you've signed in as your server's owner.")
        }
        .id("server")
    }

    private var canSignIn: Bool { !(signingIn || address.isEmpty || user.isEmpty || password.isEmpty || (hasInvite && invite.isEmpty)) }

    private func signIn() {
        guard canSignIn else { return }
        signingIn = true
        signInError = nil
        Task {
            let failed = await model.signIn(address: address, user: user, password: password, code: askCode ? code : nil,
                                            invite: hasInvite ? invite : nil)
            signingIn = false
            // Two-step sign-in: the password was right, now the code.
            signInError = failed?.twoStep == true && !askCode ? "Type the code from your authenticator app, or one of your recovery codes." : failed?.message
            if failed?.twoStep == true { askCode = true; code = ""; onCode = true }
            if failed == nil { password = ""; invite = ""; hasInvite = false; askCode = false; code = "" }
        }
    }

    @ViewBuilder private var onlineSection: some View {
        if let online = model.online, model.link != .signIn {
            Section {
                LabeledContent("Server", value: online.name)
                LabeledContent("Signed in as", value: online.user)
                Button("Sign Out", role: .destructive) { model.signOut() }
            } header: {
                Text("Musiplex Online")
            } footer: {
                Text("Your music, playlists and history are on this server, so they're the same on every device you sign in on, from anywhere. Signing out goes back to your Mac at home. Downloads stay on this \(model.deviceWord).")
            }
            if let security = model.security {
                Section("Security") { SecurityView(link: security, word: model.deviceWord) }.id("security")
            }
        } else {
            Section {
                TextField("Server, e.g. music.example.com", text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                if googleOn {
                    Button {
                        signingIn = true
                        signInError = nil
                        Task {
                            signInError = await model.signInWithGoogle(address: address, invite: hasInvite ? invite : nil) { url in
                                try await webAuth.authenticate(using: url, callbackURLScheme: "musiplex")
                            }
                            signingIn = false
                            if signInError == nil { invite = ""; hasInvite = false }
                        }
                    } label: {
                        Label("Continue with Google", systemImage: "g.circle.fill")
                    }
                    .disabled(signingIn || (hasInvite && invite.isEmpty))
                }
                TextField(hasInvite ? "Pick a name" : "Name or email", text: $user)
                    .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField(hasInvite ? "Password (10 or more characters)" : "Password", text: $password)
                    .textContentType(hasInvite ? .newPassword : .password)
                    .submitLabel(.go).onSubmit(signIn)
                if askCode {
                    if let signInError, !signInError.isEmpty { Text(signInError).font(.footnote).foregroundStyle(.red) }
                    TextField("6-digit code", text: $code)
                        .textContentType(.oneTimeCode).keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .focused($onCode).submitLabel(.go).onSubmit(signIn)
                }
                Toggle("I have an invite code", isOn: $hasInvite)
                if hasInvite {
                    TextField("Invite code", text: $invite)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                }
                Button {
                    signIn()
                } label: {
                    HStack {
                        Text(hasInvite ? "Create Account" : "Sign In")
                        if signingIn { Spacer(); ProgressView() }
                    }
                }
                .disabled(!canSignIn)
                if !askCode, let signInError, !signInError.isEmpty {
                    Text(signInError).font(.footnote).foregroundStyle(.red)
                }
                if model.online != nil {
                    Button("Use My Mac Instead") { model.signOut() }
                }
            } header: {
                Text("Musiplex Online")
            } footer: {
                Text("Type your Musiplex Online address (like yourname.duckdns.org) and sign in to reach your music from anywhere, without your Mac. Someone invited you? Turn on \"I have an invite code\". No server yet? See Your Own Server below.")
            }
            .task(id: address) {
                googleOn = false
                try? await Task.sleep(for: .milliseconds(600))
                if let origin = OnlineAccount.origin(from: address) { googleOn = await OnlineAccount.googleOn(origin: origin) }
            }
        }
    }

    private var status: String {
        switch model.link {
        case .signIn: "Signed out of \(model.online?.name ?? "Musiplex Online")"
        case .wifi where model.isOnline: "Connected to \(model.online?.name ?? model.macName)"
        case .wifi: model.viaUSB ? "Connected to \(model.macName) over USB" : "Connected to \(model.macName)"
        case .nearby: "Connected to \(model.macName) over Bluetooth"
        case .connecting: "Connecting…"
        case .searching: model.isOnline ? "Connecting…" : "Looking for your Mac…"
        case .needsPIN: "Waiting for PIN"
        case .signIn: "Signed out"
        case .offline: "Offline"
        }
    }
}

/// "Add to Playlist": a new playlist, or one you made. Saved on the Mac.
struct PhoneAddToPlaylistMenu: View {
    @Environment(PhoneModel.self) private var model
    let ids: [String]
    var title = "Add to Playlist"

    // Works offline too (3.3.6): the change is kept and sent when it connects.
    var body: some View {
        do {
            Menu {
                Button("New Playlist…", systemImage: "plus") { model.newPlaylistIDs = ids }
                ForEach(model.editablePlaylists) { list in
                    Button(list.name) { model.addToPlaylist(ids, playlistID: list.id) }
                }
            } label: {
                Label(title, systemImage: "text.badge.plus")
            }
        }
    }
}
