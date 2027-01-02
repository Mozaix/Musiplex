import AppKit
import Observation
import SwiftUI

enum Route: Hashable {
    case home, songs, albums, artists
    case album(String)
    case artist(String)
    case playlist(String)
    case settings
    case sound
}

@MainActor @Observable
final class AppModel {
    let library = LibraryStore()
    let session = SessionController(device: "mac")
    let server: Server
    var route: Route = .home
    var search = ""
    var showQueue = false
    /// The song over the whole window (4.4).
    var showPlayer = false
    func openPlayer() { if shownTrack != nil { showPlayer = true } }
    /// The feature tour: shown once per release, and from Help → Musiplex Walkthrough.
    var showWalkthrough = Walkthrough.isDue || Looks.shared.isDue
    /// The Android or Linux server guide, when it's open.
    var serverGuide: ServerKind?
    /// A part of Settings to scroll to when it opens ("server": Your Own Server).
    var settingsFocus: String?
    /// The "name this playlist" prompt (new or rename).
    var playlistPrompt: PlaylistPrompt?
    /// Short status message shown at the bottom of the window.
    var toast: String?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    let shelf = Shelf()
    let clipboard = ClipboardHistory()
    let notes = NotesStore()
    let money = Money()
    let remote = RemoteAccess()
    let battery = Battery()
    @ObservationIgnored private(set) var notch: NotchController!
    /// The notch overlay at the top of the screen (on by default).
    var notchEnabled = UserDefaults.standard.object(forKey: "notchEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(notchEnabled, forKey: "notchEnabled")
            notchEnabled ? notch.start() : notch.stop()
        }
    }
    @ObservationIgnored private var nowPlaying: NowPlayingBridge?

    /// Learns from what you play; powers Surprise and Guess. Runs on this Mac only.
    let recommender = Recommender()
    let loudness = LoudnessScanner()
    let lastfm = LastFM()
    /// Sheets opened from the player's ⋯ menu.
    var editing: Track?
    var sharing: Track?
    var showTogether = false
    @ObservationIgnored private var lastSeenID: String?
    @ObservationIgnored private var sinceSmart = 0
    @ObservationIgnored private var autoplayFor: String?
    let genreLookup = GenreLookup()
    let energy = EnergyScanner()
    /// The built-in browser (only exists while its window is open).
    let browser = Browser()
    /// A Linux (or other) Musiplex server whose Floaters are copied here.
    let linked = LinkedServer()
    /// Musiplex Online: your always-on server; this Mac sends it your library.
    let online = OnlineSync()
    /// Workload's school tasks (from the linked Linux server), for the notch calendar.
    @ObservationIgnored lazy var workload = WorkloadTasks(linked: linked)
    let spotify = SpotifyLink()
    let discover = Discover()
    /// The Mac's sound outputs (speakers, AirPods, Bluetooth speakers, AirPlay).
    let outputs = AudioOutputs()
    @ObservationIgnored private(set) var recorder: ListeningRecorder!
    @ObservationIgnored private var guessHour = -1
    @ObservationIgnored private var guessTimer: Timer?

    /// Re-send your playlists to the Music app whenever they change.
    var autoPushToAppleMusic = UserDefaults.standard.bool(forKey: "autoPushAppleMusic") {
        didSet { UserDefaults.standard.set(autoPushToAppleMusic, forKey: "autoPushAppleMusic") }
    }
    @ObservationIgnored private var pushQueue = Set<String>()
    @ObservationIgnored private var pushTask: Task<Void, Never>?

    init() {
        server = Server(library: library, session: session)
        let library = library, session = session, server = server

        session.state.volume = UserDefaults.standard.object(forKey: "volume") as? Double ?? 0.8
        session.resolveURL = { library.url(for: $0) }
        session.durationOf = { library.track($0)?.duration ?? 0 }
        session.state.crossfade = UserDefaults.standard.object(forKey: "crossfade") as? Double ?? 0
        session.state.autoplay = UserDefaults.standard.object(forKey: "autoplay") as? Bool
        // Volume leveling: each song's measured gain, when the switch is on.
        session.gainOf = { id in SoundTuning.shared.settings.level ? (library.track(id)?.gain ?? 0) : 0 }
        // AirPods or a speaker came or went: pause instead of carrying on through another speaker.
        outputs.onSwap = {
            guard session.state.isPlaying, session.state.activeDevice == "mac" else { return }
            session.perform(Command(action: "pause"))
        }
        library.setGains(loudness.gains)
        loudness.onUpdate = { gains in library.setGains(gains); session.refreshGain() }
        SoundTuning.shared.onLevel = { [weak self] in session.refreshGain(); self?.measureLibrary() }
        session.custom = { [weak self] c in self?.custom(c) ?? false }
        SoundTuning.shared.pauseMusic = { session.perform(Command(action: "pause")) }
        let artDir = library.artDir
        ArtCache.shared.loader = { id in ArtCache.decode(file: artDir.appendingPathComponent("\(id).jpg")) }

        // Starting up takes far more memory than running does: what's left of it goes back.
        Task { try? await Task.sleep(for: .seconds(45)); Memory.giveBack() }

        let bridge = NowPlayingBridge { [weak self] c in self?.control(c) }
        nowPlaying = bridge
        session.onChange = { server.broadcast($0) }
        recorder = ListeningRecorder(recommender)
        session.onApplied = { [weak self] in
            self?.notch?.refresh()
            self?.listened()
            self?.playlistPlayed()
            self?.linked.playbackChanged("\(session.state.currentID ?? "")|\(session.state.isPlaying)")
            self?.showPlaying()
            UserDefaults.standard.set(session.state.volume, forKey: "volume")
            UserDefaults.standard.set(session.state.crossfade, forKey: "crossfade")
            if let a = session.state.autoplay { UserDefaults.standard.set(a, forKey: "autoplay") }
            self?.publishJam()
            self?.lastfm.observe(library.track(session.state.currentID), playing: session.state.isPlaying)
            self?.rememberPlaying()
            self?.mirrorOnline()                       // your phone shows the same song (one sound at a time)
        }
        server.http.onJamCommand = { c in session.perform(c) }
        server.http.onBlendExport = { [weak self] in self?.blendExport() ?? Data() }
        server.http.onStats = { [weak self] in self?.recommender.statsJSON(library.tracks) ?? Data() }
        server.http.onSuggested = { [weak self] internet in
            guard let self else { return Data("{}".utf8) }
            if internet { self.discover.suggestOnce { Discover.Taste(library.tracks, self.recommender) } }
            return self.discover.json(library: self.recommender.suggested(library.tracks).map(\.id), internet: internet)
        }
        server.http.onBlendImport = { [weak self] data in self?.blendImport(data) }
        server.onEditTrack = { id, edit in library.edit(id, edit) }
        library.onChange = { [weak self] in
            server.libraryChanged()
            self?.ownCopies = nil
            self?.online.soon()                          // your playlists online match within a minute
        }
        server.onExport = { [weak self] id in
            guard let self, let list = self.library.playlists.first(where: { $0.id == id }) else { return }
            self.sendToAppleMusic(list)
        }
        // You left with your phone: the Mac's music pauses (nothing plays to an empty house).
        server.home.playsHere = { [weak self] in
            guard let self else { return false }
            return (session.state.isPlaying && session.state.activeDevice == "mac") || (self.online.live.isPlaying && self.online.live.isAudibleHere)
        }
        server.home.left = { [weak self] in
            guard let self else { return }
            if session.state.isPlaying, session.state.activeDevice == "mac" { session.perform(Command(action: "pause")) }
            else if self.online.live.isPlaying, self.online.live.isAudibleHere { self.online.live.send("pause") }
        }
        server.home.start()
        server.start()
        library.setUpSongsFolders()
        // This Mac always keeps the full list (Workload here syncs with it, even when the
        // linked server is off), and replicates it with the linked server, so both are one.
        let publishHub = { [weak self] in
            guard let self else { return }
            var hub = self.server.selfHub
            if let linked = self.linked.hub { hub["replica"] = linked["name"] }
            self.server.setWorkloadHub(hub, taskKeys: Set([self.linked.key].compactMap { $0 }))
        }
        publishHub()
        Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in MainActor.assumeIsolated { publishHub() } }
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.replicateTasks() }
        }
        TaskHub.shared.onChange = { [weak self] in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1))
                self?.replicateTasks()
            }
        }
        linked.nowPlaying = { [weak self] in
            guard let self, let t = self.library.track(self.session.state.currentID) else { return nil }
            return ["title": t.title, "artist": t.artist, "album": t.album, "duration": t.duration,
                    "position": self.session.livePosition, "isPlaying": self.session.state.isPlaying]
        }
        linked.chainToken = { [server] in server.chainToken }
        linked.onCommand = { [weak self] c in
            guard let self, let action = c["action"] as? String else { return }
            switch action {
            case "toggle", "next", "prev": self.session.perform(Command(action: action))
            case "surprise": self.startSurprise()
            case "play":
                let key = songKey(title: c["title"] as? String ?? "", artist: c["artist"] as? String ?? "")
                if let t = self.library.tracks.first(where: { songKey(title: $0.title, artist: $0.artist) == key }) {
                    self.session.perform(Command(action: "play", ids: [t.id], index: 0))
                }
            default: break
            }
        }
        server.onSurprise = { [weak self] in self?.startSurprise() }
        server.onTaste = { [weak self] data in self?.recommender.merge(data) }
        server.tasteData = { [weak self] in self?.recommender.export() ?? Data() }
        FocusController.shared.onChange = { [weak self] state in self?.server.sendFocus(state) }
        FocusController.shared.start()
        server.sendFocus(FocusController.shared.state)
        library.lookedUp = { [genreLookup] in genreLookup.genre(for: $0) }
        library.energies = energy.energies
        library.detailsChanged()
        genreLookup.songs = { [library] in library.withoutGenre }
        genreLookup.onUpdate = { [weak self] in
            self?.library.detailsChanged()
            self?.refreshGuess(force: true)
        }
        energy.onUpdate = { [weak self] _ in
            guard let self else { return }
            self.library.energies = self.energy.energies
            self.library.detailsChanged()
            self.refreshGuess(force: true)
        }
        // Startup: only what the first screen needs runs now. The rest (remote access, USB
        // and Bluetooth links, the linked server, Toddle, genre lookups, the hourly guess)
        // starts a moment later, so the window shows sooner.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            self.remote.start()
            USBLink.shared.start()
            if self.linked.isLinked { self.linked.start() }
            self.online.songs = { [weak self] in self?.library.onlineSongs() ?? [] }
            self.online.playlists = { [weak self] in self?.library.onlinePlaylists() ?? [] }
            self.online.mixes = { [weak self] in self?.library.onlineMixes() ?? [] }
            self.online.details = { [weak self] in self?.library.onlineDetails() ?? [:] }
            self.online.applyChanges = { [weak self] in self?.library.applyOnline($0) ?? 0 }
            self.online.lacking = { [weak self] in self?.library.lacking($0) ?? [] }
            self.online.has = { [weak self] in self?.library.has($0, $1) ?? true }
            self.online.takeIn = { [weak self] in await self?.library.takeIn() }
            // Your phone's music on this Mac (3.3.8): your own copy of a song when it's here.
            self.online.live.localID = { [weak self] song in self?.ownCopy(song.title, song.artist) }
            self.online.live.localSong = { [weak self] in self?.currentTrack.map { ($0.title, $0.artist) } }
            self.online.live.showLocal = { [weak self] in self?.mirrorOnline() }
            self.online.live.player.onApplied = { [weak self] in self?.showPlaying() }     // a song streamed from your server
            self.online.live.localFile = { [weak self] id in self?.library.url(for: id) }
            self.online.live.onLibrary = { [weak self] in self?.online.soon() }
            // The Mac's own music in your online session (3.3.9): your phone shows it and can control it.
            self.online.live.localNow = { [weak self] in
                guard let s = self?.session else { return (false, 0, 0.8) }
                return (s.state.isPlaying, s.livePosition, s.state.volume)
            }
            self.online.live.onRemote = { [weak self] c in self?.server.home.used(); self?.session.perform(c) }
            self.online.live.onRemotePlay = { [weak self] id, list in
                guard let self else { return }
                self.server.home.used()
                if list.count > 1 {
                    self.session.perform(Command(action: "play", ids: list, index: list.firstIndex(of: id) ?? 0))
                } else if let i = self.session.state.queue.firstIndex(of: id) {
                    self.session.perform(Command(action: "jump", index: i))
                } else {
                    self.session.perform(Command(action: "play", ids: [id], index: 0))
                }
            }
            self.online.live.onAudible = { [weak self] in
                if self?.session.state.isPlaying == true { self?.session.perform(Command(action: "pause")) }
            }
            self.restorePlaying()
            self.online.start()
            // Workload: this Mac keeps tasks (and checks Toddle) when it's the hub; Workload on
            // this Mac asks /local/workload where to sync. Refreshed as the link changes.
            TaskHub.shared.startToddle()
            self.taskBluetooth = TaskBluetooth(accepts: self.server.taskKeyCheck)   // Workload sync with nearby phones
            self.replicateTasks()
            self.learnSongs()
            self.refreshGuess(force: true)
            self.measureLibrary()
            self.lastfm.flush()
        }
        // Re-guess at the top of each hour (one cheap timer, ±1 min tolerance).
        guessTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshGuess(); self?.keepPhoneApp()
                if self?.session.state.isPlaying == true { self?.rememberPlaying() }
            }
        }
        guessTimer?.tolerance = 60
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rememberPlaying() }
        }
        library.onPlaylistsEdited = { [weak self] ids in self?.queueAutoPush(ids) }
        notch = NotchController(model: self)
        if let report = UserDefaults.standard.string(forKey: "browserTest") {
            // Hidden test switch: open the browser off-screen, load a page and a
            // download, write what happened to `report`, then quit.
            DispatchQueue.main.async { [weak self] in self?.browser.selfTest(report: report, model: self!) }
        } else if let folder = UserDefaults.standard.string(forKey: "notchSnapshot") {
            DispatchQueue.main.async { [weak self] in self?.notch.snapshot(to: folder) }
        } else if notchEnabled {
            DispatchQueue.main.async { [weak self] in self?.notch.start() }
        }
    }

    var currentTrack: Track? { library.track(session.state.currentID) }

    // MARK: What the player bar shows, for the notch, the mini player, the menu bar and the media keys (4.1)

    /// The player bar has your online session's song (one only your server has, streamed here, or your
    /// phone's), not the Mac's own.
    var onlineHere: Bool { online.live.attached && online.live.nowPlaying != nil }
    var shownTrack: Track? {
        guard onlineHere, let song = online.live.nowPlaying?.song else { return currentTrack }
        return Track(id: online.live.localArtID ?? song.id, title: song.title, artist: song.artist, album: song.album,
                     duration: song.duration, ext: song.ext, size: 0, addedAt: 0)
    }
    var shownState: SessionState {
        guard onlineHere, var s = online.live.state else { return session.state }
        if online.live.isAudibleHere { s.activeDevice = "mac" }
        return s
    }
    var shownPosition: Double { onlineHere ? online.live.livePosition : session.livePosition }

    /// A button or a media key: it acts on the song that's shown.
    func control(_ c: Command) {
        if c.action == "shuffle", c.value == nil {
            shownState.shufflePressed.forEach(control)
            return
        }
        guard onlineHere, ["toggle", "pause", "resume", "next", "prev", "seek", "volume", "shuffle", "repeat"].contains(c.action)
        else { session.perform(c); return }
        if c.action == "volume", let v = c.value { online.live.setVolume(v) } else { online.live.send(c.action, value: c.value) }
    }

    /// The notch and the Mac's own Now Playing, when the song or its place changed.
    private func showPlaying() {
        let track = shownTrack, playing = shownState.isPlaying, position = shownPosition
        // Shown here, but played by your phone: a Mac that says it's playing gets the AirPods, and the phone stops.
        let elsewhere = onlineHere && !online.live.isAudibleHere
        let expected = shown.position + (shown.playing ? Date().timeIntervalSince(shown.at) : 0)
        guard !onlineHere || track?.id != shown.id || elsewhere != shown.elsewhere || playing != shown.playing || abs(position - expected) > 2 else { return }
        shown = (track?.id, playing, position, Date(), elsewhere)
        notch?.refresh()
        nowPlaying?.update(track: elsewhere ? nil : track, position: position, playing: playing)
    }
    @ObservationIgnored private var shown: (id: String?, playing: Bool, position: Double, at: Date, elsewhere: Bool) = (nil, false, 0, .distantPast, false)

    /// Your own copy of a song, by title and artist (looked up often, so it's kept until the library changes).
    private func ownCopy(_ title: String, _ artist: String) -> String? {
        if ownCopies == nil {
            ownCopies = Dictionary(library.tracks.map { ("\($0.title)\u{1F}\($0.artist)".lowercased(), $0.id) }, uniquingKeysWith: { a, _ in a })
        }
        return ownCopies?["\(title)\u{1F}\(artist)".lowercased()]
    }
    @ObservationIgnored private var ownCopies: [String: String]?

    var searchResults: [Track] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return library.tracks.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.artist.localizedCaseInsensitiveContains(q)
                || $0.album.localizedCaseInsensitiveContains(q)
        }
    }

    func play(_ tracks: [Track], at index: Int = 0) {
        session.perform(Command(action: "play", ids: tracks.map(\.id), index: index))
    }

    /// Play and Shuffle at the top of Songs (4.6): all of these, in this order or mixed.
    func playAll(_ tracks: [Track], shuffled: Bool) {
        guard !tracks.isEmpty else { return }
        if session.state.shuffle != shuffled { session.state.shuffle(to: shuffled ? 1 : 0).forEach(session.perform) }
        play(tracks, at: shuffled ? Int.random(in: tracks.indices) : 0)
    }

    func smartShuffle() { shownState.smartPressed.forEach(control) }

    func send(_ action: String, value: Double? = nil, text: String? = nil) {
        control(Command(action: action, value: value, text: text))
    }

    @ObservationIgnored private var lastQueue: [String] = []

    /// A playlist you start playing (here or from a phone) moves to the top.
    private func playlistPlayed() {
        let queue = session.state.queue
        guard queue != lastQueue else { return }
        lastQueue = queue
        guard queue.count > 1 else { return }
        let set = Set(queue)
        if let list = library.playlists.first(where: { $0.tracks.count == set.count && Set($0.tracks.map(\.id)) == set }),
           library.playlists.first?.id != list.id {
            library.movePlaylist(list.id, before: library.playlists.first?.id)
        }
    }

    // MARK: Genre playlists

    /// Your songs in a genre (as grouped in Your Taste).
    @ObservationIgnored private var replicating = false
    @ObservationIgnored private var taskBluetooth: TaskBluetooth?

    /// Sends this Mac's tasks to the linked server and takes back its list (newest change wins
    /// per task, so running this both ways keeps the two identical).
    func replicateTasks() {
        guard linked.isLinked, !replicating else { return }
        replicating = true
        let mine = TaskHub.shared.allTasks()
        Task { @MainActor in
            defer { replicating = false }
            guard let data = await linked.post("tasks", ["tasks": mine]),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let theirs = obj["tasks"] as? [[String: Any]] else { return }
            TaskHub.shared.merge(theirs, notify: false)
        }
    }

    func tracks(inGenre genre: String) -> [Track] {
        let map = recommender.genres(library.tracks)
        return library.tracks.filter { map[$0.id] == genre }
    }

    /// A Musiplex playlist of your songs in this genre (topped up if it already exists).
    func makeGenrePlaylist(_ genre: String) {
        let ids = tracks(inGenre: genre).map(\.id)
        guard !ids.isEmpty else { return }
        if let existing = library.playlists.first(where: { $0.editable && $0.name == genre }) {
            library.add(ids, toPlaylist: existing.id)
        } else {
            library.createPlaylist(named: genre, with: ids)
        }
    }

    /// New songs in this genre on Spotify (not ones you have), in their own Spotify playlist.
    func makeSpotifyPlaylist(_ genre: String) {
        let mine = tracks(inGenre: genre)
        // Search with the genres your songs actually carry first ("Indie Pop", "Alternative"…).
        var counts: [String: Int] = [:]
        for t in mine { if let g = t.genre { counts[g, default: 0] += 1 } }
        var terms = counts.sorted { $0.value > $1.value }.prefix(3).flatMap { Self.spotifyTerms($0.key) }
        terms += Self.spotifyTerms(genre)
        terms = terms.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        let have = Set(library.tracks.map { songKey(title: $0.title, artist: $0.artist) })
        Task { await spotify.makePlaylist(genre: genre, searchTerms: terms, have: have) }
    }

    /// New songs like yours in a genre (Apple's free search; no Spotify needed).
    func discoverGenre(_ genre: String) {
        var counts: [String: Int] = [:]
        for t in tracks(inGenre: genre) { counts[t.artist, default: 0] += 1 }
        let artists = counts.sorted { $0.value > $1.value }.map(\.key)
        let have = Set(library.tracks.map { songKey(title: $0.title, artist: $0.artist) })
        Task { await discover.find(genre: genre, artists: artists, have: have) }
    }

    /// "Hip-Hop/Rap" → ["hip hop", "rap"]; "R&B/Soul" → ["r&b", "soul"].
    static func spotifyTerms(_ genre: String) -> [String] {
        genre.lowercased().split(separator: "/").map {
            $0.replacingOccurrences(of: "-", with: " ").trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty && $0 != "score" }
    }

    // MARK: Playlists

    func newPlaylist(with ids: [String] = []) {
        playlistPrompt = PlaylistPrompt(renaming: nil, ids: ids, name: "")
    }

    func renamePlaylist(_ list: LibraryPlaylist) {
        playlistPrompt = PlaylistPrompt(renaming: list.id, ids: [], name: list.name)
    }

    func finishPlaylistPrompt() {
        guard let prompt = playlistPrompt else { return }
        playlistPrompt = nil
        if let id = prompt.renaming {
            library.renamePlaylist(id, to: prompt.name)
        } else {
            let id = library.createPlaylist(named: prompt.name, with: prompt.ids)
            if prompt.ids.isEmpty {
                search = ""
                route = .playlist(id)
            } else {
                show("Added \(prompt.ids.count) song\(prompt.ids.count == 1 ? "" : "s") to \(prompt.name.isEmpty ? "New Playlist" : prompt.name)")
            }
        }
    }

    /// Creates (or refreshes) the playlist in the Music app, so it syncs to your iPhone.
    func sendToAppleMusic(_ list: LibraryPlaylist, quiet: Bool = false) {
        let songs = list.tracks.compactMap { t in
            library.url(for: t.id).map { AppleMusicExport.Song(path: $0.path, musicID: library.musicIDs[t.id]) }
        }
        if !quiet { show("Adding “\(list.name)” to Apple Music…", sticky: true) }
        Task {
            switch await AppleMusicExport.send(name: list.name, songs: songs) {
            case .done(let n):
                if !quiet { show("“\(list.name)” is in Apple Music with \(n) song\(n == 1 ? "" : "s").") }
            case .failed(let why): show("Couldn't update Apple Music: \(why)")
            }
        }
    }

    /// Auto-push: collects edited playlists and sends them to Apple Music a
    /// few seconds after the edits stop (one update per burst of changes).
    private func queueAutoPush(_ ids: [String]) {
        guard autoPushToAppleMusic else { return }
        pushQueue.formUnion(ids)
        pushTask?.cancel()
        pushTask = Task {
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            let ids = pushQueue
            pushQueue = []
            for list in library.playlists where ids.contains(list.id) && list.editable {
                sendToAppleMusic(list, quiet: true)
            }
        }
    }

    // MARK: Surprise & Guess

    /// Tells the recorder about play/pause/song changes, and keeps Surprise topped up.
    private func listened() {
        let state = session.state
        recorder.observe(id: state.currentID, playing: state.isPlaying) { [library] in library.track($0)?.duration ?? 0 }
        if state.currentID != lastSeenID {
            lastSeenID = state.currentID
            songChanged(state)
        }
        // Autoplay: on the last song in the queue, add one that fits so the music keeps going.
        if state.radio != "surprise", state.autoplay ?? true, state.repeatMode == .off, state.isPlaying,
           !state.queue.isEmpty, state.index == state.queue.count - 1, let id = state.currentID, autoplayFor != id {
            autoplayFor = id
            if let next = recommender.surpriseNext(after: id, recent: recorder.recent + state.queue.suffix(60), tracks: library.tracks) {
                session.perform(Command(action: "enqueue", ids: [next]))
            }
        }
        guard state.radio == "surprise", state.queue.count - state.index <= 2 else { return }
        if let next = recommender.surpriseNext(after: state.queue.last, recent: recorder.recent + state.queue,
                                               tracks: library.tracks) {
            session.perform(Command(action: "enqueue", ids: [next]))
        }
    }

    /// A new song started: measure its loudness if needed, and let Smart Shuffle add a pick.
    private func songChanged(_ state: SessionState) {
        if SoundTuning.shared.settings.level, let id = state.currentID, let url = library.url(for: id) {
            loudness.want(id, url, first: true)
        }
        // Smart Shuffle: after every three songs, one you don't have in this list but that fits.
        guard state.shuffle, state.smart == true, let id = state.currentID else { sinceSmart = 0; return }
        sinceSmart += 1
        guard sinceSmart >= 3 else { return }
        sinceSmart = 0
        let inList = Set(state.queue)
        if let pick = recommender.surpriseNext(after: id, recent: recorder.recent,
                                               tracks: library.tracks.filter { !inList.contains($0.id) }) {
            session.perform(Command(action: "playNext", ids: [pick]))
        }
    }

    /// New songs: finds their genres (if that's on) and measures how energetic they sound (4.1.1).
    func learnSongs() {
        genreLookup.start()
        energy.wantAll(library.tracks.compactMap { t in library.url(for: t.id).map { (t.id, $0) } })
    }

    /// Volume leveling on: measure the songs not measured yet, slowly, in the background.
    func measureLibrary() {
        guard SoundTuning.shared.settings.level else { return }
        loudness.wantAll(library.tracks.compactMap { t in library.url(for: t.id).map { (t.id, $0) } })
    }

    /// Song and artist radio ("song:<id>" or "artist:<name>"), from any device.
    private func custom(_ c: Command) -> Bool {
        if ["toggle", "resume"].contains(c.action), session.state.currentID == nil, !library.tracks.isEmpty {
            startSurprise()                              // nothing to carry on with: something rather than nothing (4.4)
            return true
        }
        guard c.action == "radio", let text = c.text else { return false }
        let ids = text.hasPrefix("artist:")
            ? recommender.artistRadio(String(text.dropFirst(7)), tracks: library.tracks)
            : recommender.radio(seed: text.hasPrefix("song:") ? String(text.dropFirst(5)) : text, tracks: library.tracks)
        if !ids.isEmpty { session.perform(Command(action: "play", ids: ids, index: 0, text: "radio")) }
        return true
    }

    func startRadio(song id: String) { session.perform(Command(action: "radio", text: "song:\(id)")) }
    func startRadio(artist: String) { session.perform(Command(action: "radio", text: "artist:\(artist)")) }

    // MARK: Listen Together

    /// The link friends open: your Musiplex Online address when the Mac's music is shared there (it works
    /// anywhere), else this Mac's address on the home network.
    func jamLink(_ code: String) -> String? {
        if let anywhere = online.live.jamLink(code) { return anywhere }
        let ip = Server.localIPs().first { !Server.isTailscale($0) && $0.contains(".") } ?? Server.localIPs().first
        return ip.map { "http://\($0):\(Net.httpPort)/jam?c=\(code)" }
    }

    /// The Mac's own song, for your online session (3.3.9).
    // MARK: What was playing, for the next time Musiplex opens (4.4)

    @ObservationIgnored private var restored = false

    private func rememberPlaying() {
        guard restored, let id = session.state.currentID else { return }
        let s = session.state, d = UserDefaults.standard
        let from = max(0, s.index - 50)
        d.set(["queue": Array(s.queue[from...].prefix(500)), "index": s.index - from, "id": id, "position": session.core.position],
              forKey: "lastPlaying")
    }

    private func restorePlaying() {
        defer { restored = true }
        guard let last = UserDefaults.standard.dictionary(forKey: "lastPlaying"), let id = last["id"] as? String,
              let was = last["queue"] as? [String], let i = last["index"] as? Int, was.indices.contains(i), library.track(id) != nil else { return }
        let before = was[..<i].filter { library.track($0) != nil }           // songs may be gone since
        session.restore(queue: before + was[i...].filter { library.track($0) != nil }, index: before.count,
                        position: last["position"] as? Double ?? 0)
    }

    private func mirrorOnline() {
        let library = self.library
        online.live.localChanged(queue: session.state.queue, index: session.state.index) { id in
            library.track(id).map { ($0.title, $0.artist) }
        }
    }

    private func publishJam() {
        let s = session.state
        online.live.share(jam: s.jam)
        guard let code = s.jam else { server.http.setJam(code: nil, state: Data()); return }
        let now = library.track(s.currentID)
        let next = s.queue.dropFirst(s.index + 1).prefix(5).compactMap { library.track($0) }
        let obj: [String: Any] = [
            "name": Host.current().localizedName ?? "Musiplex", "playing": s.isPlaying,
            "now": now.map { ["id": $0.id, "title": $0.title, "artist": $0.artist, "duration": $0.duration] } as Any,
            "position": session.livePosition, "stamp": Date().timeIntervalSince1970,
            "next": next.map { ["id": $0.id, "title": $0.title, "artist": $0.artist] },
            "rate": s.rate ?? 1,
        ]
        server.http.setJam(code: code, state: (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8))
    }

    // MARK: Blend

    func blendExport() -> Data {
        Blend.export(recommender, tracks: library.tracks, name: NSFullUserName().split(separator: " ").first.map(String.init) ?? "")
    }

    @discardableResult
    func blendImport(_ data: Data) -> String? {
        guard let r = Blend.make(recommender, tracks: library.tracks, friend: data) else { return nil }
        library.createPlaylist(named: r.name, with: r.ids)
        return r.name
    }

    /// Starts Surprise: one song now, more picked as it plays.
    func startSurprise() {
        guard let first = recommender.surpriseNext(after: session.state.currentID, recent: recorder.recent,
                                                   tracks: library.tracks) else { return }
        session.perform(Command(action: "play", ids: [first], index: 0, text: "surprise"))
    }

    /// The iPhone app's 7 days (4.2): renews it when that's on and nothing is playing.
    func keepPhoneApp() {
        PhoneInstaller.shared.automaticCheck(quiet: !session.state.isPlaying && !online.live.isPlaying)
    }

    /// Rebuilds Guess when the hour changes (or the library first loads).
    func refreshGuess(force: Bool = false) {
        let hour = Int((Date().timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT())) / 3600)     // of any day
        guard force || hour != guessHour || library.forYou.isEmpty else { return }
        if hour != guessHour { learnSongs() }          // songs added since
        guessHour = hour
        library.setForYou(guess: recommender.guess(tracks: library.tracks), moment: Recommender.moment(),
                          mixes: recommender.mixes(tracks: library.tracks))
    }

    // MARK: Mini player

    /// Hides the big window and shows the small floating player.
    func showMiniPlayer(_ openWindow: OpenWindowAction) {
        openWindow(id: "mini")
        for window in NSApp.windows where window.identifier?.rawValue.hasPrefix("main") == true { window.orderOut(nil) }
    }

    /// Back to the full window.
    func showFullWindow(_ openWindow: OpenWindowAction) {
        if let main = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) {
            main.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where window.identifier?.rawValue.hasPrefix("mini") == true { window.close() }
    }

    func show(_ message: String, sticky: Bool = false) {
        toast = message
        toastTask?.cancel()
        guard !sticky else { return }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { toast = nil }
        }
    }

    func connectAppleMusic() {
        if let folder = LibraryStore.appleMusicFolder {
            library.add([folder])
        } else {
            importPanel()
        }
    }

    func importPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Import"
        panel.message = "Choose music files or folders to add to Musiplex"
        if panel.runModal() == .OK { library.add(panel.urls) }
    }
}

struct PlaylistPrompt: Identifiable {
    let id = UUID()
    var renaming: String?
    var ids: [String]
    var name: String
}

@main
struct MusiplexApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        // One main window only (a window group let extra, stale copies appear that wouldn't close).
        Window("Musiplex", id: "main") {
            WindowRest { RootView() }
                .environment(model)
                .task { Looks.shared.applyLogo() }
                .frame(minWidth: 980, minHeight: 640)
                .looked()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1240, height: 800)
        .commands {
            CommandMenu("Playback") {
                Button("Play / Pause") { model.send("toggle") }.keyboardShortcut("p")
                Button("Next") { model.send("next") }.keyboardShortcut(.rightArrow)
                Button("Previous") { model.send("prev") }.keyboardShortcut(.leftArrow)
                Divider()
                Button("Import…") { model.importPanel() }.keyboardShortcut("o")
                Button("Rescan Library") { model.library.rescan() }.keyboardShortcut("r")
                Picker("Crossfade", selection: Binding(get: { model.session.state.crossfade },
                                                       set: { model.send("crossfade", value: $0) })) {
                    Text("Off").tag(0.0)
                    ForEach([2.0, 4, 6, 8, 12], id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                }
                Divider()
                Toggle("Show Notch", isOn: Binding(get: { model.notchEnabled }, set: { model.notchEnabled = $0 }))
            }
            CommandGroup(replacing: .help) {
                Button("Musiplex Walkthrough") { model.showWalkthrough = true }
                Button("Android Server Guide…") { model.serverGuide = .android }
                Button("Linux Server Guide…") { model.serverGuide = .linux }
            }
        }

        Window("Browser", id: "browser") {
            BrowserView()
                .environment(model)
                .looked()
        }
        .defaultSize(width: 1100, height: 760)

        Window("Now Playing", id: "mini") {
            MiniPlayerView()
                .environment(model)
                .looked()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.topTrailing)

        MenuBarExtra {
            MenuBarPlayer().environment(model)
        } label: {
            MenuBarIcon().environment(model)
        }
        .menuBarExtraStyle(.window)
    }
}
