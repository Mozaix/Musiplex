import AppKit
import AuthenticationServices
import CryptoKit
import SwiftUI

/// Settings: playlist version history, remote access (Tailscale) and power.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Text("Settings").font(.system(size: 26, weight: .bold))
                Spacer()
                Button { model.showWalkthrough = true } label: {
                    Label("Walkthrough", systemImage: "questionmark.circle")
                }
            }
            .frame(maxWidth: 760)
            SettingsCard(title: "Server", symbol: "antenna.radiowaves.left.and.right") { DevicesCard() }
            PhoneAppCard()
            SettingsCard(title: "Look & Logo", symbol: "paintpalette.fill") {
                LookPicker()
                Text("The logo shows inside Musiplex, and in the Dock while Musiplex is open.").font(.caption).foregroundStyle(Theme.dim)
            }
            SettingsCard(title: "Home Page", symbol: "rectangle.3.group") { HomeLayoutEditor() }
            FocusCard()
            PlaybackCard()
            LyricsCard()
            LastFMCard()
            TasteCard()
            FloatingCard()
            OnlineCard()
            SecurityCard()
            ServerCard().id("server")
            LinkedServerCard()
            WorkloadCard()
            UpdatesCard()
            AppleMusicCard()
            RemoteAccessCard()
            VersionHistoryCard(history: model.library.history)
            SpotifyCard()
            YourDevicesCard()
            Text(AppVersion.line).font(.caption).foregroundStyle(Theme.dim).textSelection(.enabled)
                .frame(maxWidth: 760, alignment: .center).padding(.top, 4)
        }
    }
}

/// Autoplay and Smart Shuffle (the rest is in the player's ⋯ menu).
struct PlaybackCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let state = model.session.state
        SettingsCard(title: "Playback", symbol: "play.circle") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Autoplay similar songs when the queue ends", isOn: Binding(
                    get: { state.autoplay ?? true }, set: { _ in model.send("autoplay") }))
                    .toggleStyle(.switch)
                Text("Shuffle has a third setting, Smart Shuffle (✨): click the shuffle button twice and every few songs it adds one you don't have in that list but that fits. The ⋯ button by the volume has the sleep timer, speed, song radio, Listen Together and the visualizer. Volume leveling, headphone curves and crossfeed are in Sound.")
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Scrobbling to Last.fm with your own free API key.
struct LastFMCard: View {
    @Environment(AppModel.self) private var model
    @State private var key = ""
    @State private var secret = ""

    var body: some View {
        let fm = model.lastfm
        SettingsCard(title: "Last.fm", symbol: "dot.radiowaves.up.forward") {
            VStack(alignment: .leading, spacing: 10) {
                if let user = fm.user {
                    HStack {
                        Text("Scrobbling as \(user)").fontWeight(.semibold)
                        Spacer()
                        Button("Disconnect") { fm.disconnect() }
                    }
                    Text("Songs played from any of your devices are logged once you've heard half (or 4 minutes). Ones played offline are sent later.")
                        .font(.caption).foregroundStyle(Theme.dim)
                } else {
                    Text("Log what you play to your Last.fm profile. Make a free API account at last.fm/api/account/create, then paste its key and shared secret here. They're kept in this Mac's Keychain.")
                        .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    if !fm.hasKeys {
                        HStack {
                            TextField("API key", text: $key).textFieldStyle(.roundedBorder)
                            SecureField("Shared secret", text: $secret).textFieldStyle(.roundedBorder)
                            Button("Save") { fm.setKeys(key: key, secret: secret); key = ""; secret = "" }
                                .disabled(key.count < 20 || secret.count < 20)
                        }
                    } else {
                        HStack {
                            Button(fm.waitingForApproval ? "Open Last.fm Again" : "Connect Account") { fm.connect() }
                            if fm.waitingForApproval { Button("Finish") { fm.finish() }.buttonStyle(.borderedProminent) }
                        }
                    }
                }
                if !fm.status.isEmpty { Text(fm.status).font(.caption).foregroundStyle(Theme.dim) }
            }
        }
    }
}

/// Playlist versions, newest first. Click one to see exactly what changed.
struct VersionHistoryCard: View {
    let history: [PlaylistVersion]
    @State private var open: Set<Int> = []
    /// Only the newest few show until you ask for the rest (3.3.9), so the page stays short.
    @State private var showAll = false
    private var shown: [PlaylistVersion] { showAll ? history : Array(history.prefix(5)) }

    var body: some View {
        SettingsCard(title: "Playlist Versions", symbol: "clock.arrow.circlepath") {
            if history.isEmpty {
                Text("Every change to your playlists — from this Mac, your iPhone, your iPad or Apple Music — shows up here as a new version.")
                    .font(.callout).foregroundStyle(Theme.dim)
            } else {
                VStack(spacing: 0) {
                    ForEach(shown) { version in
                        VersionRow(version: version, open: open.contains(version.number)) {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                if open.contains(version.number) { open.remove(version.number) } else { open.insert(version.number) }
                            }
                        }
                        if version.number != shown.last?.number { Divider().overlay(Theme.text.opacity(0.06)) }
                    }
                    if history.count > 5 {
                        Divider().overlay(Theme.text.opacity(0.06))
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { showAll.toggle() }
                        } label: {
                            Label(showAll ? "Show fewer" : "Show \(history.count - 5) older version\(history.count == 6 ? "" : "s")",
                                  systemImage: showAll ? "chevron.up" : "chevron.down")
                                .font(.callout.weight(.semibold))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.accent)
                    }
                }
            }
        }
    }
}

private struct VersionRow: View {
    @Environment(AppModel.self) private var model
    let version: PlaylistVersion
    let open: Bool
    let toggle: () -> Void
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: toggle) {
                HStack(spacing: 12) {
                    Text(version.label)
                        .font(.system(size: 13, weight: .bold, design: .rounded)).monospacedDigit()
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Theme.accent.opacity(0.2), in: Capsule())
                        .foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(version.summary).font(.callout.weight(.semibold)).lineLimit(1)
                        HStack(spacing: 5) {
                            Image(systemName: icon(version.source)).font(.system(size: 10))
                            Text("\(version.source) · \(version.date.formatted(date: .abbreviated, time: .shortened))")
                        }
                        .font(.caption).foregroundStyle(Theme.dim)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                        .rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(Theme.dim)
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if open {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(version.changes.enumerated()), id: \.offset) { _, change in
                        ChangeDetail(change: change)
                    }
                }
                .padding(.leading, 56)
                .transition(.opacity)
                Button { confirm = true } label: {
                    Label("Revert this version", systemImage: "arrow.uturn.backward")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Theme.accent)
                .padding(.leading, 56).padding(.bottom, 12)
                .confirmationDialog("Revert version \(version.label)?", isPresented: $confirm) {
                    Button("Revert") {
                        if model.library.revert(version.number) {
                            model.show("Reverted \(version.label)")
                        } else {
                            model.show("Nothing to revert: \(version.label) is already undone.")
                        }
                    }
                } message: {
                    Text("Undoes exactly what changed in \(version.label). Your other edits stay. The undo is saved as a new version, so you can revert it too.")
                }
            }
        }
    }

    private func icon(_ source: String) -> String {
        if source.hasPrefix("Apple Music") { return "applelogo" }
        if source == "This Mac" { return "laptopcomputer" }
        if source.localizedCaseInsensitiveContains("ipad") { return "ipad" }
        return "iphone"
    }
}

private struct ChangeDetail: View {
    let change: PlaylistChange

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(color).frame(width: 14)
                Text(headline).font(.callout.weight(.semibold))
            }
            ForEach(Array(change.songs.prefix(60).enumerated()), id: \.offset) { _, song in
                HStack(spacing: 6) {
                    Text(change.kind == .removed || change.kind == .deleted ? "−" : "+")
                        .font(.caption.weight(.bold).monospaced()).foregroundStyle(color).frame(width: 14)
                    Text(song).font(.caption).foregroundStyle(Theme.text.opacity(0.85)).lineLimit(1)
                }
            }
            if change.songs.count > 60 {
                Text("and \(change.songs.count - 60) more").font(.caption).foregroundStyle(Theme.dim).padding(.leading, 20)
            }
        }
    }

    private var headline: String {
        switch change.kind {
        case .created: "Created “\(change.playlist)”"
        case .renamed: "Renamed “\(change.detail ?? "")” to “\(change.playlist)”"
        case .deleted: "Deleted “\(change.playlist)”"
        case .added: "Added \(change.songs.count) to “\(change.playlist)”"
        case .removed: "Removed \(change.songs.count) from “\(change.playlist)”"
        }
    }

    private var symbol: String {
        switch change.kind {
        case .created: "plus.rectangle.on.rectangle"
        case .renamed: "pencil"
        case .deleted: "trash"
        case .added: "plus.circle.fill"
        case .removed: "minus.circle.fill"
        }
    }

    private var color: Color {
        switch change.kind {
        case .removed, .deleted: .red
        case .renamed: .orange
        default: .green
        }
    }
}

/// Tailscale status plus the switches that keep this Mac reachable.
struct RemoteAccessCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var remote = model.remote
        SettingsCard(title: "Listen From Anywhere", symbol: "globe") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Circle().fill(dotColor).frame(width: 9, height: 9)
                    Text(statusText).font(.callout.weight(.semibold))
                    Spacer()
                    if let ip = remote.tailscaleIP {
                        Text(ip).font(.callout.monospacedDigit()).textSelection(.enabled).foregroundStyle(Theme.dim)
                    } else if remote.status == .off {
                        Button("Turn On Tailscale") { remote.turnOn() }
                    } else if remote.status == .notInstalled {
                        Button("Get Tailscale") { NSWorkspace.shared.open(URL(string: "https://tailscale.com/download/mac")!) }
                    }
                }
                if let error = remote.lastError, remote.status != .connected {
                    Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Toggle("Turn Tailscale back on if it switches off", isOn: $remote.keepTailscaleOn)
                Toggle("Keep this Mac awake while Musiplex is open", isOn: $remote.keepAwake)
                Text("Closing the lid of a MacBook still puts it to sleep unless it's plugged in with an external display. To serve music with the lid closed, run “sudo pmset -a disablesleep 1” in Terminal once (undo with 0).")
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                Divider().overlay(Theme.text.opacity(0.06))
                HStack {
                    Text("Pairing PIN").foregroundStyle(Theme.dim)
                    Spacer()
                    Text(model.server.pin).monospacedDigit().textSelection(.enabled)
                }
                .font(.callout)
            }
            .toggleStyle(.switch)
        }
    }

    private var statusText: String {
        switch model.remote.status {
        case .connected: "Tailscale is on — your devices can reach this Mac from anywhere"
        case .turningOn: "Turning Tailscale on…"
        case .off: "Tailscale is off — devices can only connect at home"
        case .notInstalled: "Tailscale isn't installed"
        }
    }

    private var dotColor: Color {
        switch model.remote.status {
        case .connected: .green
        case .turningOn: .yellow
        default: .orange
        }
    }
}

/// What Musiplex has learned: your genres, and songs you haven't played that fit them.
struct TasteCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let tracks = model.library.tracks
        let taste = Array(model.recommender.taste(tracks).prefix(6))
        let suggestions = model.recommender.discover(tracks: tracks, count: 8).compactMap { model.library.track($0) }
        SettingsCard(title: "Your Taste", symbol: "sparkles") {
            VStack(alignment: .leading, spacing: 12) {
                @Bindable var lookup = model.genreLookup
                Toggle("Find genres online", isOn: $lookup.enabled).toggleStyle(.switch)
                Text(lookup.running
                     ? "Looking up \(lookup.remaining) song\(lookup.remaining == 1 ? "" : "s")… (about 20 a minute, in the background)"
                     : "For songs with no genre in their file, Musiplex can look up each one once on Apple's public music search. Only song titles and artist names are sent, never what you play. Your mixes, Surprise and Guess get better with it, and everything else stays on your devices.")
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                if taste.isEmpty {
                    Text("No genres yet.").font(.callout).foregroundStyle(Theme.dim)
                } else {
                    ForEach(taste, id: \.genre) { item in
                        HStack(spacing: 10) {
                            Text(item.genre).font(.callout).frame(width: 150, alignment: .leading)
                            GeometryReader { geo in
                                Capsule().fill(Theme.gradient).frame(width: max(6, geo.size.width * item.share / max(taste[0].share, 0.01)))
                            }
                            .frame(height: 8)
                            Text("\(Int((item.share * 100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(Theme.dim)
                                .frame(width: 40, alignment: .trailing)
                            GenreActions(genre: item.genre)
                        }
                        if let result = model.spotify.results[item.genre] {
                            Text(result).font(.caption).foregroundStyle(Theme.dim).padding(.leading, 160)
                        }
                    }
                    Text("Next to each genre: make a playlist of your songs in it, or discover new songs like them (preview them, and turn them into a Spotify playlist with a free account).")
                        .font(.caption).foregroundStyle(Theme.dim)
                }
                Text("Learned from \(model.recommender.playedCount) songs you've played. Everything stays on your devices.")
                    .font(.caption).foregroundStyle(Theme.dim)
                if !suggestions.isEmpty {
                    HStack {
                        Text("Suggested for you").font(.headline)
                        Spacer()
                        Button { model.play(suggestions) } label: { Label("Play All", systemImage: "play.fill") }
                    }
                    .padding(.top, 4)
                    Text("Songs in your library you haven't played yet, in the genres you play most.")
                        .font(.caption).foregroundStyle(Theme.dim)
                    TrackList(tracks: suggestions)
                }
            }
        }
    }
}

/// Make a playlist from a genre: your own songs here, or new ones on Spotify.
private struct GenreActions: View {
    @Environment(AppModel.self) private var model
    let genre: String
    @State private var showDiscover = false

    var body: some View {
        let spotify = model.spotify
        HStack(spacing: 6) {
            Button { model.makeGenrePlaylist(genre) } label: { Image(systemName: "text.badge.plus") }
                .help("Make a Musiplex playlist of your \(genre) songs")
            Button {
                if model.discover.lists[genre] == nil { model.discoverGenre(genre) }
                showDiscover = true
            } label: { Image(systemName: "sparkle.magnifyingglass") }
                .help("Discover new \(genre) songs like yours (preview them, send them to Spotify)")
                .sheet(isPresented: $showDiscover) { DiscoverSheet(genre: genre) }
            if spotify.connected {
                if spotify.working == genre {
                    ProgressView().controlSize(.small).frame(width: 24)
                } else {
                    Button { model.makeSpotifyPlaylist(genre) } label: { Image(systemName: "music.note.house") }
                        .disabled(spotify.working != nil)
                        .help("Add new \(genre) songs like yours straight to a Spotify playlist")
                }
            }
            if let url = spotify.playlistURL(for: genre) {
                Button { NSWorkspace.shared.open(url) } label: { Image(systemName: "arrow.up.right.square") }
                    .help("Open the Spotify playlist")
            }
        }
        .buttonStyle(.borderless)
    }
}

/// Connects your own Spotify developer app (needed for Spotify playlists).
struct SpotifyCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var spotify = model.spotify
        SettingsCard(title: "Spotify Direct (needs Premium)", symbol: "music.note.house") {
            VStack(alignment: .leading, spacing: 10) {
                if spotify.connected {
                    HStack {
                        Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Spacer()
                        Button("Disconnect") { spotify.disconnect() }
                    }
                    Text("In Your Taste, the sparkle button next to a genre adds about 30 new songs in that genre (none you already have) to a private Spotify playlist called “Musiplex · Genre”. Press it again to add more.")
                        .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("""
                    Optional: lets Musiplex add songs straight into Spotify playlists. You don't need this for Discover (it works with a free account through TuneMyMusic). Spotify only allows this through a developer app of your own, whose owner must have Premium. One-time setup:
                    1. Go to developer.spotify.com/dashboard and create an app (any name). This needs Spotify Premium.
                    2. Add the redirect URI \(SpotifyLink.redirect) and tick Web API.
                    3. Copy its Client ID here, then press Connect and sign in in your browser.
                    """)
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    HStack {
                        TextField("Client ID", text: $spotify.clientID).textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                        Button("Connect") { spotify.connect() }.disabled(spotify.clientID.trimmingCharacters(in: .whitespaces).isEmpty)
                        Button("Open Dashboard") { NSWorkspace.shared.open(URL(string: "https://developer.spotify.com/dashboard")!) }
                    }
                }
                if !spotify.status.isEmpty {
                    Text(spotify.status).font(.caption).foregroundStyle(Theme.dim)
                }
                Text("Only genre searches and the playlists you make are sent to Spotify. The sign-in is kept in your Keychain.")
                    .font(.caption2).foregroundStyle(Theme.dim)
            }
        }
    }
}

/// The Floating playlist: songs that landed in Documents/Songs/Floaters and
/// haven't been put into a playlist yet.
struct FloatingCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let floaters = model.library.floaters
        SettingsCard(title: "Floating", symbol: "tray.and.arrow.down.fill") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Put music files in **Documents › Songs › Floaters** and they appear here. Each stays until you move it into a playlist.")
                        .font(.callout).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Open Browser") { openWindow(id: "browser") }
                    Button("Open Folder") { NSWorkspace.shared.open(LibraryStore.floatersFolder) }
                }
                if floaters.isEmpty {
                    Text("Nothing floating right now.").font(.callout).foregroundStyle(Theme.dim)
                } else {
                    HStack {
                        Button { model.play(floaters) } label: { Label("Play All", systemImage: "play.fill") }
                        Menu("Move All to…") {
                            ForEach(model.library.playlists.filter(\.editable)) { list in
                                Button(list.name) { model.library.settle(floaters.map(\.id), into: list.id) }
                            }
                            Divider()
                            Button("New Playlist…") { model.newPlaylist(with: floaters.map(\.id)); settleAfterPrompt(floaters.map(\.id)) }
                        }
                        .fixedSize()
                    }
                    ForEach(floaters) { track in
                        HStack(spacing: 10) {
                            ArtworkView(id: track.id, radius: 4).frame(width: 34, height: 34)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(track.title).font(.callout).lineLimit(1)
                                Text(track.artist).font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
                            }
                            Spacer()
                            Button { model.play([track]) } label: { Image(systemName: "play.circle.fill").font(.title3) }
                                .buttonStyle(.plain).foregroundStyle(Theme.accent)
                            Menu {
                                ForEach(model.library.playlists.filter(\.editable)) { list in
                                    Button(list.name) { model.library.settle([track.id], into: list.id) }
                                }
                                Divider()
                                Button("Remove from Floating") { model.library.dismissFloater(track.id) }
                            } label: {
                                Label("Move to", systemImage: "arrow.right.circle")
                            }
                            .fixedSize()
                        }
                    }
                }
            }
        }
    }

    /// A song moved via "New Playlist…" leaves Floating once the playlist exists.
    private func settleAfterPrompt(_ ids: [String]) {
        Task {
            while model.playlistPrompt != nil { try? await Task.sleep(for: .milliseconds(300)) }
            for id in ids where model.library.playlists.contains(where: { $0.editable && $0.tracks.contains { $0.id == id } }) {
                model.library.dismissFloater(id)
            }
        }
    }
}

/// Pair with the laptop's Musiplex server so its Floaters are copied to this Mac.
struct LinkedServerCard: View {
    @Environment(AppModel.self) private var model
    @State private var address = ""
    @State private var pin = ""

    var body: some View {
        let linked = model.linked
        SettingsCard(title: "Linked Server", symbol: "server.rack") {
            VStack(alignment: .leading, spacing: 10) {
                if linked.isLinked {
                    HStack {
                        Circle().fill(Color.green).frame(width: 8, height: 8)
                        Text("Linked to \(linked.name ?? "server")").font(.callout.weight(.semibold))
                        Spacer()
                        Button("Check Now") { Task { await linked.check() } }
                        Button("Unlink") { linked.unlink() }
                    }
                    Text("New Floaters on \(linked.name ?? "the server") are copied to this Mac every minute (\(linked.hosts.joined(separator: ", "))).")
                        .font(.caption).foregroundStyle(Theme.dim)
                } else {
                    Text("Copy Floaters from another Musiplex server (like your Linux laptop) to this Mac. Enter its address and the PIN it shows.")
                        .font(.callout).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        TextField("Address, e.g. 192.168.1.20 or 100.x.y.z", text: $address).textFieldStyle(.roundedBorder)
                        TextField("PIN", text: $pin).textFieldStyle(.roundedBorder).frame(width: 90)
                        Button("Link") { Task { await linked.link(address: address, pin: pin) } }
                            .disabled(address.isEmpty || pin.count < 6)
                    }
                }
                if !linked.status.isEmpty {
                    Text(linked.status + (linked.lastCheck.map { " · \($0.formatted(date: .omitted, time: .shortened))" } ?? ""))
                        .font(.caption).foregroundStyle(Theme.dim)
                }
            }
        }
    }
}

/// Musiplex Online: sign in to your always-on server and send it your library.
struct OnlineCard: View {
    @Environment(AppModel.self) private var model
    @State private var address = OnlineAccount.load()?.origin ?? ""
    @State private var user = OnlineAccount.load()?.user ?? ""
    @State private var password = ""
    @State private var error: String?
    @State private var busy = false
    @State private var code = ""
    @State private var askCode = false
    @State private var googleOn = false
    @Environment(\.webAuthenticationSession) private var webAuth

    var body: some View {
        @Bindable var online = model.online
        SettingsCard(title: "Musiplex Online", symbol: "globe") {
            VStack(alignment: .leading, spacing: 10) {
                if let account = online.account {
                    HStack {
                        Circle().fill(Color.green).frame(width: 8, height: 8)
                        Text("Signed in to \(account.name) as \(account.user)").font(.callout.weight(.semibold))
                        Spacer()
                        if online.running {
                            Button("Stop") { online.stop() }
                        } else {
                            Button("Send My Library") { Task { await online.send() } }
                        }
                        Button("Sign Out") { online.signOut() }
                    }
                    if online.running, online.toSend > 0 {
                        ProgressView(value: Double(online.sent), total: Double(online.toSend))
                    }
                    if !online.status.isEmpty {
                        Text(online.status).font(.caption).foregroundStyle(Theme.dim).lineLimit(2)
                    }
                    Toggle("Keep sending new songs and playlists", isOn: $online.keepSending)
                    Text("Your songs and playlists go to the server so your phones and browsers have them without this Mac, from anywhere. Songs already there are skipped\(online.lastRun.map { " · last checked \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""). Change a playlist here and the change goes there too; changes made on your phone stay.")
                        .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Have your own Musiplex server online (Linux/cloud in the download)? Sign in to send it your library, so your music is there from anywhere, even when this Mac is off.")
                        .font(.callout).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        TextField("Server, e.g. music.example.com", text: $address).textFieldStyle(.roundedBorder)
                        TextField("Name or email", text: $user).textFieldStyle(.roundedBorder).frame(width: 140)
                        SecureField("Password", text: $password).textFieldStyle(.roundedBorder).frame(width: 140)
                        if askCode { TextField("Code", text: $code).textFieldStyle(.roundedBorder).frame(width: 90).textContentType(.oneTimeCode) }
                        Button("Sign In") {
                            busy = true
                            Task {
                                let failed = await online.signIn(address: address, user: user, password: password, code: askCode ? code : nil)
                                busy = false
                                // Two-step sign-in: the password was right, now the code.
                                error = failed?.twoStep == true && !askCode ? "Type the code from your authenticator app, or one of your recovery codes." : failed?.message
                                if failed?.twoStep == true { askCode = true; code = "" }
                                if failed == nil { password = ""; code = ""; askCode = false }
                            }
                        }
                        .disabled(busy || address.isEmpty || user.isEmpty || password.isEmpty)
                        .keyboardShortcut(askCode ? .defaultAction : nil)
                    }
                    if googleOn {
                        Button {
                            busy = true
                            Task {
                                error = await online.signInWithGoogle(address: address) { url in
                                    try await webAuth.authenticate(using: url, callbackURLScheme: "musiplex")
                                }
                                busy = false
                            }
                        } label: {
                            Label("Continue with Google", systemImage: "g.circle.fill")
                        }
                        .disabled(busy)
                    }
                    if let error, !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
                }
            }
            .task(id: address) {
                googleOn = false
                try? await Task.sleep(for: .milliseconds(600))
                if let origin = OnlineAccount.origin(from: address) { googleOn = await OnlineAccount.googleOn(origin: origin) }
            }
        }
    }
}

/// Security (4.4.1): who tried to get in to your online server, and two-step sign-in.
struct SecurityCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let security = model.online.security {
            SettingsCard(title: "Security", symbol: "lock.shield") { SecurityView(link: security, word: "Mac") }
        }
    }
}

/// Your Own Server (3.2): the Android, Linux and Windows guides, and the sidebar shortcuts' switch.
struct ServerCard: View {
    @Environment(AppModel.self) private var model
    @AppStorage(ServerLinks.key) private var serverLinks = true

    var body: some View {
        SettingsCard(title: "Your Own Server", symbol: "server.rack") {
            Text("Make a device at home your always-on Musiplex server, for you and people you invite. Each guide plays like a video, with a voice that reads each step. Set up two and, if one is off, the other takes over by itself.")
                .font(.callout).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            ForEach(ServerKind.allCases) { kind in
                HStack(spacing: 12) {
                    ServerIcon(kind: kind, size: 26).foregroundStyle(Theme.accent).frame(width: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(kind.title).font(.callout.weight(.semibold))
                        Text(kind.detail).font(.caption).foregroundStyle(Theme.dim)
                    }
                    Spacer()
                    if let url = kind.download { Link("Download", destination: url) }
                    Button { model.serverGuide = kind } label: { Label("Watch How", systemImage: "play.rectangle.fill") }
                        .help("A step-by-step video that talks you through it")
                }
            }
            Toggle("Show in the sidebar", isOn: $serverLinks)
            Text("The shortcuts go away by themselves once you've signed in as your server's owner.")
                .font(.caption).foregroundStyle(Theme.dim)
        }
    }
}

/// Workload: where its tasks live (the hub) and Toddle's calendar link. When this Mac is
/// linked to a Linux server, that server is the hub and checks Toddle; otherwise this Mac does.
struct WorkloadCard: View {
    @Environment(AppModel.self) private var model
    @State private var link = ""
    @State private var info: [String: Any] = [:]
    @State private var busy = false

    var body: some View {
        let linked = model.linked
        SettingsCard(title: "Workload", symbol: "checklist") {
            VStack(alignment: .leading, spacing: 10) {
                if !WorkloadTasks.installed {
                    Text("Workload keeps your school tasks and Toddle deadlines, and shows them in the notch's Calendar tab. It isn't on this Mac yet.")
                        .font(.callout).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    Button("Get Workload") { NSWorkspace.shared.open(WorkloadTasks.download) }
                } else if linked.isLinked {
                    Label("Workload on this Mac syncs with \(linked.name ?? "your linked server"), no PIN needed.", systemImage: "checkmark.circle.fill")
                        .font(.callout)
                    Text("Your tasks live on \(linked.name ?? "the linked server"), which checks Toddle every 15 minutes. The link you paste here is saved there.")
                        .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                } else {
                    Label("This Mac keeps your Workload tasks. Workload here connects by itself; phones pair with this Mac's PIN.", systemImage: "checkmark.circle.fill")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    Text("Toddle is checked every 15 minutes, and the link stays on this Mac.")
                        .font(.caption).foregroundStyle(Theme.dim)
                }
                if WorkloadTasks.installed {
                    Text("Toddle calendar link (Toddle on the web → Calendar → Subscribe → Others):").font(.caption).foregroundStyle(Theme.dim)
                    HStack {
                        TextField(info["set"] as? Bool == true ? "Saved: \(info["link"] as? String ?? "")" : "Paste the link", text: $link)
                            .textFieldStyle(.roundedBorder)
                        Button("Save") { save(link) }.disabled(link.isEmpty || busy)
                        if info["set"] as? Bool == true {
                            Button("Remove") { save("") }.disabled(busy)
                        }
                    }
                    if let error = info["error"] as? String {
                        Text(error).font(.caption).foregroundStyle(.red)
                    } else if let status = info["status"] as? [String: Any], let checked = status["checked"] as? Double {
                        Text(status["ok"] as? Bool == true
                             ? "Checked \(Date(timeIntervalSince1970: checked).formatted(date: .omitted, time: .shortened)): \(status["found"] as? Int ?? 0) upcoming deadlines, \(status["added"] as? Int ?? 0) new, \(status["removed"] as? Int ?? 0) removed."
                             : "Last check failed: \(status["error"] as? String ?? "") — is the link still valid?")
                            .font(.caption).foregroundStyle(Theme.dim)
                    } else if info["set"] as? Bool == true {
                        Text("Checking…").font(.caption).foregroundStyle(Theme.dim)
                    }
                }
            }
        }
        .task { await load() }
    }

    /// Where the link lives: the linked server (the hub) when linked, otherwise this Mac.
    private func load() async {
        if model.linked.isLinked {
            if let data = await model.linked.get("toddle"),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { info = obj }
            else { info = ["error": "Couldn't reach \(model.linked.name ?? "the linked server"). Is it on, and updated to Musiplex 2.4.1?"] }
        } else {
            info = TaskHub.shared.toddleInfo()
        }
    }

    private func save(_ value: String) {
        busy = true
        Task {
            if model.linked.isLinked {
                if let data = await model.linked.post("toddle", ["url": value]),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { info = obj }
                else { info = ["error": "Couldn't save it on \(model.linked.name ?? "the linked server")."] }
            } else {
                TaskHub.shared.setToddle(value)
            }
            link = ""
            try? await Task.sleep(for: .seconds(4))
            await load()
            busy = false
        }
    }
}

/// Updates from GitHub: checks the latest release and, with one click, downloads the Mac
/// installer and opens it (it updates Musiplex and Workload together; tick what you want).
/// Only GitHub is contacted, and nothing about you is sent.
struct UpdatesCard: View {
    @State private var latest: String?
    @State private var pkg: URL?
    @State private var digest = ""          // GitHub's fingerprint of that file
    @State private var page: URL?
    @State private var status = "Checking GitHub…"
    @State private var busy = false
    private let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    var body: some View {
        SettingsCard(title: "Updates", symbol: "arrow.down.circle") {
            VStack(alignment: .leading, spacing: 10) {
                Text(status).font(.callout).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if let latest, pkg != nil, Self.newer(latest, than: current) {
                        Button(busy ? "Downloading…" : "Download and Install \(latest)") { install() }
                            .buttonStyle(.borderedProminent).tint(Theme.accent).disabled(busy)
                    }
                    if let page { Button("What's New") { NSWorkspace.shared.open(page) } }
                    Button("Check Now") { Task { await check() } }.disabled(busy)
                }
            }
        }
        .task { await check() }
    }

    nonisolated static func newer(_ a: String, than b: String) -> Bool {
        let p = { (v: String) in v.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) } }
        return p(a).lexicographicallyPrecedes(p(b)) == false && p(a) != p(b)
    }

    private func check() async {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/Mozaix/Musiplex/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Musiplex-Updater", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let rel = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = rel["tag_name"] as? String else { status = "Couldn't reach GitHub."; return }
        let version = tag.trimmingCharacters(in: CharacterSet(charactersIn: "v"))
        latest = version
        page = (rel["html_url"] as? String).flatMap(URL.init)
        let asset = (rel["assets"] as? [[String: Any]])?.first { ($0["name"] as? String)?.hasSuffix("-Mac.pkg") == true }
        pkg = (asset?["browser_download_url"] as? String).flatMap {
            $0.hasPrefix("https://github.com/Mozaix/Musiplex/releases/download/") ? URL(string: $0) : nil }
        digest = asset?["digest"] as? String ?? ""
        status = Self.newer(version, than: current)
            ? "Musiplex \(version) is available (you have \(current)). The installer updates Musiplex and Workload together."
            : "You have the latest version (\(current))."
    }

    private func install() {
        guard let pkg else { return }
        busy = true
        status = "Downloading the update…"
        Task {
            defer { busy = false }
            guard let (file, _) = try? await URLSession.shared.download(from: pkg) else { status = "Download failed."; return }
            // A damaged or swapped download is never opened (4.2).
            if digest.hasPrefix("sha256:"), await Self.sha256(file) != digest.dropFirst(7).lowercased() {
                try? FileManager.default.removeItem(at: file)
                status = "The download doesn't match what GitHub listed, so it wasn't opened. Try again in a few minutes."
                return
            }
            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            let target = downloads.appendingPathComponent(pkg.lastPathComponent)
            try? FileManager.default.removeItem(at: target)
            guard (try? FileManager.default.moveItem(at: file, to: target)) != nil else { status = "Couldn't save the update."; return }
            // The installer puts Musiplex in Applications. Running from anywhere else, this copy is
            // updated where it is instead, so there's never a second Musiplex.
            let running = Bundle.main.bundleURL.resolvingSymlinksInPath()
            if running.path != "/Applications/Musiplex.app" {
                status = "Updating this copy of Musiplex…"
                if let message = await Self.replaceInPlace(running, from: target) {
                    status = message
                } else {
                    try? FileManager.default.removeItem(at: target)
                    status = "Updated. Musiplex is reopening…"
                    Self.relaunch(running)
                }
                return
            }
            status = "The installer is open: it replaces Musiplex in Applications (and Workload, if you tick it). Then reopen Musiplex."
            NSWorkspace.shared.open(target)
        }
    }

    nonisolated static func sha256(_ file: URL) async -> String? {
        await Task.detached {
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }.value
    }

    /// Unpacks Musiplex from the installer and puts it where `app` is. Answers what went wrong, or nil.
    nonisolated static func replaceInPlace(_ app: URL, from pkg: URL) async -> String? {
        await Task.detached { () -> String? in
            let fm = FileManager.default
            let work = fm.temporaryDirectory.appendingPathComponent("musiplex-update-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: work) }
            let unpacked = work.appendingPathComponent("pkg")
            guard run("/usr/sbin/pkgutil", ["--expand-full", pkg.path, unpacked.path]) else { return "Couldn't open the update." }
            let fresh = unpacked.appendingPathComponent("musiplex.pkg/Payload/Musiplex.app")
            guard fm.fileExists(atPath: fresh.appendingPathComponent("Contents/MacOS/Musiplex").path) else { return "The update has no Musiplex in it." }
            let staged = app.deletingLastPathComponent().appendingPathComponent(".Musiplex-update.app")
            let old = work.appendingPathComponent("old.app")
            try? fm.removeItem(at: staged)
            guard run("/usr/bin/ditto", [fresh.path, staged.path]) else { return "Couldn't write the update next to Musiplex." }
            do {
                try fm.moveItem(at: app, to: old)
            } catch {
                try? fm.removeItem(at: staged)
                return "Couldn't replace Musiplex where it is (\(app.deletingLastPathComponent().path)). Use the installer in Downloads instead."
            }
            do {
                try fm.moveItem(at: staged, to: app)
            } catch {
                try? fm.moveItem(at: old, to: app)      // put the old one back
                return "Couldn't finish the update. Musiplex is unchanged."
            }
            return nil
        }.value
    }

    nonisolated private static func run(_ tool: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// Quits, and opens the updated copy a moment later.
    private static func relaunch(_ app: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1.5; /usr/bin/open \"$0\"", app.path]
        try? p.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
    }
}

struct AppleMusicCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        SettingsCard(title: "Apple Music", symbol: "applelogo") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Push playlist changes to Apple Music automatically", isOn: $model.autoPushToAppleMusic)
                    .toggleStyle(.switch)
                Text("When you change one of your Musiplex playlists, it's updated in the Music app a few seconds later, so it reaches your iPhone through iCloud.")
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingsCard<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: symbol).font(.headline)
            content
        }
        .padding(18)
        .frame(maxWidth: 760, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Focus mode: turn it on or off and edit what it blocks (also in the notch's Focus tab).
struct FocusCard: View {
    @State private var focus = FocusController.shared
    @State private var newDomain = ""
    @State private var badDomain = false

    var body: some View {
        let s = focus.state
        SettingsCard(title: "Focus", symbol: "scope") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Circle().fill(s.on ? Color.green : Color.gray).frame(width: 9, height: 9)
                    Text(statusText).font(.callout.weight(.semibold))
                    Spacer()
                    if !s.on {
                        Button("Turn On") { focus.turnOn() }
                    } else if focus.canTurnOff {
                        Button("Turn Off") { focus.turnOff() }
                    } else {
                        Label("Only \(s.ownerName) can turn it off", systemImage: "lock.fill")
                            .font(.caption).foregroundStyle(Theme.dim)
                    }
                }

                Text("Websites & IP addresses").font(.subheadline.weight(.semibold))
                HStack {
                    TextField("youtube.com, animewave.to or 1.2.3.4", text: $newDomain).onSubmit(add)
                    Button("Add", action: add).disabled(newDomain.isEmpty)
                }
                if badDomain {
                    Text("That isn't a website or an IP address.").font(.caption).foregroundStyle(.orange)
                }
                ForEach(s.domains, id: \.self) { d in
                    item(Image(systemName: FocusMode.isIP(d) ? "number" : "globe"), d) { focus.removeDomain(d) }
                }

                Divider().overlay(Theme.text.opacity(0.06))
                HStack {
                    Text("Apps").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("Add App…", action: chooseApp)
                }
                if s.macApps.isEmpty {
                    Text("No apps yet").font(.callout).foregroundStyle(Theme.dim)
                }
                ForEach(s.macApps) { app in
                    item(Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable(), app.name) {
                        focus.removeApp(app)
                    }
                }

                Divider().overlay(Theme.text.opacity(0.06))
                HStack {
                    Text(focus.helperInstalled
                         ? "Website blocker installed. It also keeps blocked apps closed if Musiplex quits."
                         : focus.helperOutdated
                            ? "The website blocker needs an update (blocks subdomains and sites that get past it)."
                            : "Websites are only blocked once the website blocker is installed.")
                        .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if !focus.helperInstalled {
                        Button(focus.installing ? "Installing…" : focus.helperOutdated ? "Update…" : "Install…") {
                            focus.installHelper()
                        }
                        .disabled(focus.installing)
                    } else if !s.on {
                        Button("Remove Blocker…") { focus.uninstallHelper() }.disabled(focus.installing)
                    }
                }
                if let error = focus.installError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
                Text("While Focus is on, only the device that turned it on can turn it off or take things off the lists.")
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var statusText: String {
        let s = focus.state
        guard s.on else { return "Focus is off" }
        let time = Date(timeIntervalSince1970: s.since).formatted(date: .omitted, time: .shortened)
        return "Focus is on since \(time), from \(s.owner == "mac" ? "this Mac" : s.ownerName)"
    }

    private func item(_ icon: Image, _ text: String, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            icon.frame(width: 16, height: 16).foregroundStyle(Theme.dim)
            Text(text).lineLimit(1)
            Spacer()
            if focus.canRemove {
                Button(action: remove) { Image(systemName: "minus.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(Theme.dim).help("Remove")
            }
        }
        .contextMenu {
            if focus.canRemove { Button("Remove", action: remove) }
        }
    }

    private func add() {
        badDomain = !focus.addDomain(newDomain)
        if !badDomain { newDomain = "" }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { panel.urls.forEach(focus.addApp) }
    }
}

/// Live lyrics in the notch, beside the cover.
struct LyricsCard: View {
    @AppStorage("notchLyrics") private var on = true

    var body: some View {
        SettingsCard(title: "Lyrics", symbol: "music.mic") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Show lyrics in the notch", isOn: $on).toggleStyle(.switch)
                Text("The words scroll line by line beside the cover while a song plays. They come free from LRCLIB (lrclib.net): only the song's name, artist, album and length are sent, and only on Wi-Fi or a cable. Lyrics found are kept on this Mac.")
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Your Devices (3.3.6), at the very bottom: Musiplex Online's servers and every device of yours,
/// each online or offline. Phones linked to this Mac (Wi‑Fi, USB or Bluetooth) count as online
/// even without the internet.
struct YourDevicesCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let here = DeviceStatus(id: "here", name: Host.current().localizedName ?? "This Mac", kind: .mac, online: true,
                                detail: "This Mac · running the Musiplex server", here: true)
        let linked = model.server.listeners.map { phone in
            DeviceStatus(id: "local-" + phone.deviceID, name: phone.name,
                         kind: DeviceStatus.kind(phone.info.kind, name: phone.name), online: true,
                         detail: phone.nearby ? "Connected to this Mac by Bluetooth" : "Connected to this Mac")
        }
        let items = YourDevices.merge(model.online.devices, local: [here] + linked)
        SettingsCard(title: "Your Devices", symbol: "point.3.connected.trianglepath.dotted") {
            VStack(alignment: .leading, spacing: 10) {
                DeviceStatusRows(items: items)
                Text(model.online.account == nil
                     ? "Sign in to Musiplex Online (above) to see your servers and every device signed in to it."
                     : "Updated every minute. A device is online when it's used Musiplex in the last few minutes.")
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            .task { await model.online.refreshDevices() }
        }
    }
}
