import ActivityKit
import AVFoundation
import Network
import Observation
import SwiftUI
import UIKit

@MainActor @Observable
final class PhoneModel {
    /// The one model, shared with Siri commands.
    static let shared = PhoneModel()

    /// wifi = home network or Tailscale (streams audio); nearby = Bluetooth /
    /// peer-to-peer (control + downloads, downloaded songs only for audio).
    enum Link: Equatable { case searching, connecting, needsPIN, signIn, wifi, nearby, offline }

    private(set) var link: Link = .searching {
        didSet { if link != oldValue { updateRadios() } }
    }
    private(set) var macName = "Mac"
    private(set) var macTracks: [Track] = []
    private(set) var macAlbums: [Playlist] = []
    private(set) var playlists: [Playlist] = []
    private(set) var devices: [DeviceInfo] = []
    private(set) var host: String?
    var showPlayer = false
    /// Hide extra copies of the same song, and never download them.
    private(set) var hideDuplicates = UserDefaults.standard.bool(forKey: "hideDuplicates")
    /// Duplicate track ID → the copy that's kept (always computed, applied when hiding).
    private(set) var duplicates: [String: String] = [:]
    /// Address used away from home, e.g. the Mac's Tailscale IP or MagicDNS name.
    /// The Mac's Tailscale address(es), learned automatically while connected at home.
    private(set) var tailscaleHosts = UserDefaults.standard.stringArray(forKey: "autoHosts") ?? []
    var remoteHost = UserDefaults.standard.string(forKey: "remoteHost") ?? "" {
        didSet { UserDefaults.standard.set(remoteHost, forKey: "remoteHost") }
    }

    /// Musiplex Online: signed in to an always-on server, used instead of the Mac (see PhoneOnline.swift).
    private(set) var online = OnlineAccount.load()
    /// Signed in to Musiplex Online, and using it (not the Mac while it can't be reached).
    var isOnline: Bool { online != nil && !macFallback }
    /// Musiplex Online didn't answer, so this device is using your Mac instead (Wi‑Fi, USB cable or
    /// Bluetooth, no internet needed). It goes back online when the Mac's link ends, or while nothing plays (3.3.6).
    private(set) var macFallback = false
    @ObservationIgnored private var onlineToken = OnlineKey.read()
    /// The key for the server in use: the online sign-in, or the Mac's pairing key.
    private var activeToken: String? { isOnline ? onlineToken : token }

    let deviceID: String
    let kind = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
    var deviceWord: String { kind == "ipad" ? "iPad" : "iPhone" }
    let session: SessionController
    let downloads = DownloadStore()
    let upcoming = UpcomingCache()
    /// Files → Musiplex → Floaters: songs put there are sent to the Mac's Floaters.
    let floaters = PhoneFloaters()
    /// The Mac's Floating list: songs in its Floaters folder not yet put in a playlist.
    private(set) var floating: [Track] = []
    let appleMusic: AppleMusicSync
    /// On-device taste model (shared with the Mac when connected). Powers Surprise and Guess offline.
    let recommender = Recommender()
    @ObservationIgnored private lazy var recorder = ListeningRecorder(recommender)
    /// Playlist change history from the Mac, newest first.
    private(set) var history: [PlaylistVersion] = []
    /// Keep a Bluetooth link to the Mac open next to Wi‑Fi: commands go over
    /// both, and if Wi‑Fi drops, playback control carries on instantly.
    var bluetoothBackup = UserDefaults.standard.object(forKey: "bluetoothBackup") as? Bool ?? false {
        didSet {
            UserDefaults.standard.set(bluetoothBackup, forKey: "bluetoothBackup")
            updateRadios()
            if bluetoothBackup {
                if link == .wifi { nearby.connect() }
            } else if !viaNearby {
                nearby.disconnect()
                hasBackup = false
            }
            // Tell the Mac (it only advertises over Bluetooth when needed).
            if link == .wifi { hello(pin: nil) }
        }
    }
    /// The Bluetooth standby link is up.
    private(set) var hasBackup = false

    var isLinked: Bool { link == .wifi || link == .nearby }

    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private let socketSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.networkServiceType = .responsiveAV
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var lanHost: String?
    @ObservationIgnored private var token = UserDefaults.standard.string(forKey: "token")
    @ObservationIgnored private var byID: [String: Track] = [:]
    @ObservationIgnored private var nowPlaying: NowPlayingBridge?
    @ObservationIgnored private let live = LiveActivityManager()
    @ObservationIgnored private let watch = WatchBridge()
    @ObservationIgnored private let nearby: NearbyClient
    @ObservationIgnored private var viaNearby = false
    @ObservationIgnored private var commandSeq = Int.random(in: 1...1_000_000)
    @ObservationIgnored private var active = true
    @ObservationIgnored private var probing = false
    @ObservationIgnored private var retrying = false
    /// StandBy is on screen (4.5): the server is asked and heard less, and Bluetooth rests, so the battery lasts.
    @ObservationIgnored var quiet = false {
        didSet {
            guard quiet != oldValue else { return }
            PlaybackLog.add(quiet ? "StandBy on" : "StandBy off")
            tellQuiet()
            updateRadios()
            misses = 0
            if !quiet { if isLinked { checkLink() } else if active { reconnect() } }
        }
    }
    /// Tries in a row that found no server.
    @ObservationIgnored private var misses = 0

    /// The server says where the song is every 3 seconds, and each time wakes the radio. Every 30 is plenty here: the
    /// clock runs on by itself, and a new song, a pause or a jump is told at once anyway. Older servers don't know this.
    private func tellQuiet() { if isLinked { transmit(Message(type: "quiet", seq: quiet ? 1 : 0)) } }
    @ObservationIgnored private let artDir: URL
    @ObservationIgnored private var artWaiters: [String: [CheckedContinuation<Data?, Never>]] = [:]
    @ObservationIgnored private var nearbyQueue: [Track] = []
    @ObservationIgnored private var nearbyInflight: [String: Track] = [:]
    @ObservationIgnored private var rawCatalog = Catalog(tracks: [], albums: [], playlists: [])
    /// Counts new catalogs, so Home shows new mixes even when the songs are the same (4.1).
    private var catalogCount = 0
    /// Kept song ID → every copy of it (kept + duplicates).
    @ObservationIgnored private var copies: [String: [String]] = [:]
    /// Any copy of a song → the copy that's kept.
    @ObservationIgnored private var canonical: [String: String] = [:]

    init() {
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: "deviceID") {
            deviceID = saved
        } else {
            deviceID = UUID().uuidString
            defaults.set(deviceID, forKey: "deviceID")
        }
        session = SessionController(device: deviceID)
        appleMusic = AppleMusicSync(defaultOn: UIDevice.current.userInterfaceIdiom == .phone)
        nearby = NearbyClient(name: UIDevice.current.name)

        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        artDir = support.appendingPathComponent("art")
        try? FileManager.default.createDirectory(at: artDir, withIntermediateDirectories: true)

        audio.playsHere = { [unowned self] in playsHere }
        audio.hold = { [unowned self] in session.held = $0 }
        audio.pause = { [unowned self] in PlaybackLog.add("paused by the sound watch"); send(Command(action: "pause")) }
        audio.resume = { [unowned self] in PlaybackLog.add("resumed by the sound watch"); send(Command(action: "resume")) }
        audio.restart = { [unowned self] in session.reload() }
        audio.start()
        session.state.activeDevice = deviceID
        PhoneFocus.shared.send = { [weak self] focus in
            self?.transmit(Message(type: "focus", text: focus.json))
        }
        session.resolveURL = { [unowned self] id in
            localCopy(id) ?? upcoming.url(for: id) ?? (link == .wifi || !session.isFollower ? streamURL(id) : nil)
        }
        // Without the server: the songs that are here (downloaded, or fetched ahead) come first.
        session.canPlay = { [unowned self] id in isLinked || localCopy(id) != nil || upcoming.url(for: id) != nil }
        session.playsAlong = { [unowned self] in
            guard kind == "iphone", session.state.isPlaying, UIApplication.shared.applicationState == .background else { return false }
            audio.playAlong()
            return true
        }
        session.gainOf = { [unowned self] id in SoundTuning.shared.settings.level ? (track(id)?.gain ?? 0) : 0 }
        SoundTuning.shared.onLevel = { [unowned self] in session.refreshGain() }
        // Offline song and artist radio, from what's downloaded (the Mac answers when connected).
        session.custom = { [unowned self] c in
            guard c.action == "radio", let text = c.text else { return false }
            let local = downloads.tracks
            let ids = text.hasPrefix("artist:") ? recommender.artistRadio(String(text.dropFirst(7)), tracks: local)
                : recommender.radio(seed: text.hasPrefix("song:") ? String(text.dropFirst(5)) : text, tracks: local)
            if !ids.isEmpty { session.perform(Command(action: "play", ids: ids, index: 0, text: "radio")) }
            return true
        }
        session.onApplied = { [unowned self] in
            rememberLast()
            publish()
            prefetchUpcoming()
            listenedOffline()
        }
        session.durationOf = { [unowned self] in track($0)?.duration ?? 0 }
        session.onBehind = { [unowned self] at in
            if isLinked { transmit(Message(type: "command", command: Command(action: "seek", value: at))) }
        }
        nowPlaying = NowPlayingBridge { [unowned self] in tapped($0) }
        LiveControl.handler = { [unowned self] in tapped(Command(action: $0)) }
        SoundTuning.shared.pauseMusic = { [unowned self] in send(Command(action: "pause")) }
        WidgetPlay.handler = { [unowned self] mode in
            _ = await playForSiri { mode == "last" ? self.playLastAlbum() : self.startSurprise() }
        }
        watch.onCommand = { [unowned self] in tapped($0) }
        watch.onResend = { [unowned self] in publish() }

        let artDir = artDir
        ArtCache.shared.loader = { [weak self] id in
            // A cover changed by hand has a new number (4.2), so it's asked for once more.
            let version = await self?.byID[id]?.artV
            let file = artDir.appendingPathComponent(version.map { "\(id)-\($0).jpg" } ?? "\(id).jpg")
            if let image = ArtCache.decode(file: file) { return image }
            guard let data = await self?.artData(id), let image = ArtCache.decode(data: data) else { return nil }
            try? data.write(to: file)
            return image
        }

        // A downloaded song keeps its cover on this device, so it shows offline too.
        downloads.onAdopted = { id in
            Task { @MainActor in _ = await ArtCache.shared.image(id) }
        }

        // Floaters go up over Wi‑Fi (or USB), never over mobile data.
        floaters.uploadURL = { [unowned self] name in
            guard link == .wifi, LyricsStore.shared.onWiFi || viaUSB,
                  let url = remoteURL("floaters/add"),
                  var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            c.queryItems = (c.queryItems ?? []) + [URLQueryItem(name: "name", value: name)]
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            return c.url
        }
        floaters.adopt = { [unowned self] id, file in
            guard let track = byID[id] else { return false }
            if downloads.has(id) { try? FileManager.default.removeItem(at: file) } else { downloads.adopt(track, file: file) }
            return true
        }

        loadSavedCatalog()

        appleMusic.source = { [unowned self] in
            guard link == .wifi || link == .nearby, !rawCatalog.tracks.isEmpty else { return nil }
            return (rawCatalog.tracks, rawCatalog.playlists, UIDevice.current.name)
        }
        appleMusic.send = { [unowned self] in transmit($0) }

        setUpNearby()
        startBrowsing()
        watchNetwork()
        reconnect()
    }

    // MARK: Lookups

    func track(_ id: String?) -> Track? {
        guard let id else { return nil }
        return byID[id] ?? downloads.track(id)
    }

    func tracks(_ list: Playlist) -> [Track] { list.trackIDs.compactMap { track($0) } }

    var currentTrack: Track? { track(session.state.currentID) }

    /// Songs to browse: the Mac's library when linked, otherwise what's on this device.
    var songs: [Track] { isLinked ? macTracks : downloads.tracks }

    /// Playlists to show. Offline: the saved ones, trimmed to the songs on this device.
    var shownPlaylists: [Playlist] {
        if isLinked { return playlists }
        return playlists.compactMap { list in
            var copy = list
            copy.trackIDs = list.trackIDs.filter { isDownloaded($0) }
            return copy.trackIDs.isEmpty && !isEditable(list) ? nil : copy
        }
    }

    var albums: [Playlist] {
        if isLinked { return macAlbums }
        return Dictionary(grouping: downloads.tracks) { $0.album.lowercased() }
            .map { Playlist(id: $0.key, name: $0.value[0].album, subtitle: $0.value[0].artist, trackIDs: $0.value.map(\.id)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func deviceName(_ id: String) -> String {
        if id == deviceID { return "This \(deviceWord)" }
        return devices.first { $0.id == id }?.name ?? (id == "mac" ? macName : "another device")
    }

    var pickableDevices: [DeviceInfo] {
        isLinked ? devices : [DeviceInfo(id: deviceID, name: UIDevice.current.name, kind: kind)]
    }

    // MARK: New in the player: data saver, edits, Listen Together, radio, Blend, smart downloads

    @ObservationIgnored private var autoplayFor: String?
    @ObservationIgnored private var smartSeen: String?
    @ObservationIgnored private var smartCount = 0
    var editing: Track?
    private(set) var lastfm: LastFMStatus?
    var sharing: Track?
    var showTogether = false
    var showStats = false

    /// "original", "cellular" (save data on mobile data) or "always".
    var streamQuality = UserDefaults.standard.string(forKey: "streamQuality") ?? "original" {
        didSet { UserDefaults.standard.set(streamQuality, forKey: "streamQuality") }
    }
    /// Keep your most played songs downloaded automatically (on Wi‑Fi).
    var smartDownloads = UserDefaults.standard.bool(forKey: "smartDownloads") {
        didSet { UserDefaults.standard.set(smartDownloads, forKey: "smartDownloads"); runSmartDownloads() }
    }
    /// Most space downloads may use, in GB (0 = no limit).
    var storageLimit = UserDefaults.standard.integer(forKey: "storageLimitGB") {
        didSet { UserDefaults.standard.set(storageLimit, forKey: "storageLimitGB"); enforceStorageLimit() }
    }

    private func streamURL(_ id: String) -> URL? {
        guard var url = remoteURL("file/\(id).\(track(id)?.ext ?? "m4a")", playing: true) else { return nil }
        let save = streamQuality == "always" || (streamQuality == "cellular" && !LyricsStore.shared.onWiFi)
        if save, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            c.queryItems = (c.queryItems ?? []) + [URLQueryItem(name: "q", value: "low")]
            url = c.url ?? url
        }
        return url
    }

    func startRadio(song id: String) { activateAudio(); send(Command(action: "radio", text: "song:\(id)")) }
    func startRadio(artist: String) { activateAudio(); send(Command(action: "radio", text: "artist:\(artist)")) }

    func editTrack(_ id: String, _ edit: TrackEdit) {
        guard let data = try? JSONEncoder().encode(edit) else { return }
        transmit(Message(type: "editTrack", ids: [id], text: String(decoding: data, as: UTF8.self)))
    }

    /// The link friends open (through the Mac, on the home network).
    func jamLink(_ code: String) -> String? {
        guard isLinked, link == .wifi, let host else { return nil }
        if isOnline { return "\(host)/jam?c=\(code)" }
        return "http://\(host):\(Net.httpPort)/jam?c=\(code)"
    }

    func blendExport() -> URL? {
        let data = Blend.export(recommender, tracks: songs, name: "")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Musiplex taste.json")
        return (try? data.write(to: url)) != nil ? url : nil
    }

    func blendImport(_ data: Data) -> String? {
        guard isLinked, let r = Blend.make(recommender, tracks: songs, friend: data) else { return nil }
        createPlaylist(named: r.name, with: r.ids)
        return r.name
    }

    /// Downloads your 50 most played songs that aren't here yet (Wi‑Fi only, within the storage limit).
    func runSmartDownloads() {
        guard smartDownloads, isLinked, link == .wifi, LyricsStore.shared.onWiFi else { return }
        let top = songs.filter { (recommender.stat($0.id)?.p ?? 0) > 0 }
            .sorted { (recommender.stat($0.id)?.p ?? 0) > (recommender.stat($1.id)?.p ?? 0) }.prefix(50)
        var budget = storageLimit > 0 ? Int64(storageLimit) * 1_000_000_000 - downloads.totalBytes : .max
        for t in top where !isDownloaded(t.id) && !downloads.isBusy(t.id) {
            guard budget - t.size > 0 else { break }
            budget -= t.size
            download(t)
        }
    }

    /// Over the limit: remove the downloads you play least (never the one playing).
    func enforceStorageLimit() {
        guard storageLimit > 0 else { return }
        let limit = Int64(storageLimit) * 1_000_000_000
        var total = downloads.totalBytes
        guard total > limit else { return }
        let order = downloads.tracks.filter { $0.id != session.state.currentID }
            .sorted { (recommender.stat($0.id)?.l ?? 0) < (recommender.stat($1.id)?.l ?? 0) }
        var gone: [String] = []
        for t in order where total > limit { gone.append(t.id); total -= t.size }
        downloads.remove(gone)
    }

    @ObservationIgnored private let tickets = MediaTicket()

    /// (Fetch it with ServerKey.request, which moves an online server's key to a header. `playing`: the player can't
    /// do that, so it gets the short-lived one.)
    private func remoteURL(_ path: String, playing: Bool = false) -> URL? {
        guard let host, var token = activeToken else { return nil }
        if playing, isOnline { token = tickets.key(for: host, else: token) }
        if host.hasPrefix("http"), var comps = URLComponents(string: host + "/" + path) {     // online
            comps.queryItems = (comps.queryItems ?? []) + [URLQueryItem(name: "t", value: token)]
            return comps.url
        }
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = host
        comps.port = Net.httpPort
        comps.path = "/" + path
        comps.queryItems = [URLQueryItem(name: "t", value: token)]
        return comps.url
    }

    // MARK: Wi‑Fi / Tailscale link

    private func startBrowsing() {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Net.service, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let ip = results.lazy.compactMap { result -> String? in
                if case .bonjour(let txt) = result.metadata, let ip = txt["ip"], !ip.isEmpty { return ip }
                return nil
            }.first
            Task { @MainActor in
                guard let self, let ip else { return }
                self.lanHost = ip
                self.tellHome()
                self.reconnect()
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    /// True while talking to the Mac through the USB cable.
    var viaUSB: Bool { link == .wifi && host == USBLink.host }

    func setActive(_ on: Bool) {
        active = on
        session.lookAgain()
        if on {
            checkLink()
            tellHome()
            USBLink.shared.onAvailable = { [weak self] in self?.reconnect() }
            USBLink.shared.start()
            reconnect()
            appleMusic.schedule()
        }
    }

    /// Probe every known address (home Wi‑Fi first, then the remote/Tailscale
    /// one) and connect to the first that answers. If none do, fall back to
    /// Bluetooth. While on Bluetooth it keeps trying to upgrade to Wi‑Fi.
    func reconnect() {
        guard link != .wifi, link != .needsPIN, !probing else { return }
        guard socket == nil else { return }
        if let online {
            // The key can't be read before the iPhone is first unlocked after a restart, and iOS may start
            // the app before that (4.1.1): look again rather than ask to sign in.
            if onlineToken == nil { onlineToken = OnlineKey.read() }
            guard let key = onlineToken else {
                if OnlineKey.locked { link = .searching; retryLater() } else { link = .signIn }
                return
            }
            probing = true
            if link != .signIn, link != .nearby { link = .connecting }
            Task {
                // The main server, or its backup when the main one doesn't answer.
                var up = await OnlineAccount.reachable(online)
                // One server just turned the key down: use one that knows it (4.1.1).
                if up != nil, refusedSince != nil, let knows = await OnlineAccount.accepting(online, token: key).yes { up = knows }
                probing = false
                guard self.online == online, self.link != .wifi, self.socket == nil else { return }
                if let up {
                    if macFallback { macFallback = false; updateRadios() }
                    open(up)
                } else if token != nil, !playsHere {
                    // No internet, or both servers are off: your Mac instead, over Wi‑Fi, the USB
                    // cable or Bluetooth (3.3.6). Online is asked again each time.
                    if !macFallback { macFallback = true; updateRadios() }
                    if link != .nearby { reconnectToMac() } else { retryLater() }
                } else {
                    link = .offline
                    retryLater()
                }
            }
            return
        }
        reconnectToMac()
    }

    /// Your Mac: home Wi‑Fi, the USB cable, Tailscale, then Bluetooth.
    private func reconnectToMac() {
        guard link != .wifi, socket == nil, !probing else { return }
        // Test switch (launch with `-nearbyOnly YES`): skip Wi‑Fi to exercise Bluetooth.
        if UserDefaults.standard.bool(forKey: "nearbyOnly") {
            if link != .nearby { link = .connecting }
            nearby.connect()
            return
        }
        // Plugged into the Mac with a cable: that comes first.
        var candidates: [String] = USBLink.shared.available ? [USBLink.host] : []
        let auto = UserDefaults.standard.stringArray(forKey: "autoHosts") ?? []
        for h in [lanHost, UserDefaults.standard.string(forKey: "lastHost"), remoteHost.trimmingCharacters(in: .whitespaces)] + auto {
            if let h, !h.isEmpty, !candidates.contains(h) { candidates.append(h) }
        }
        // Skip addresses that just hung, unless there's nothing else to try.
        let fresh = candidates.filter { Date().timeIntervalSince(stalled[$0] ?? .distantPast) > 60 }
        if !fresh.isEmpty { candidates = fresh }
        guard !candidates.isEmpty else {
            if link != .nearby { link = nearby.hasMacNearby ? .connecting : .searching }
            nearby.connect()
            if online != nil { retryLater() }      // and ask Musiplex Online again soon
            return
        }
        probing = true
        if link != .nearby { link = .connecting }
        Task {
            // Try every address at once (home Wi‑Fi answers in milliseconds,
            // Tailscale over cellular can take a few seconds) and use the first.
            if let found = await firstReachable(candidates) {
                probing = false
                open(found)
                return
            }
            probing = false
            if link != .nearby {
                link = .offline
                nearby.connect()
            }
            retryLater()
        }
    }

    private func retryLater() {
        guard !retrying else { return }
        retrying = true
        retry = Task {
            // In StandBy each try waits longer than the last, up to a minute. (When the network changes, and when the
            // music stops for want of it, it's tried at once.)
            let wait: Double = link == .nearby ? 15 : 6
            misses += 1
            let calm = quiet && !(playsHere && !session.core.isSounding)
            try? await Task.sleep(for: .seconds(calm ? min(wait * pow(2, Double(min(misses, 5) - 1)), 60) : wait))
            retrying = false
            // (Locked, too, while it plays: before, a locked iPhone that lost Wi‑Fi never came back.)
            if active || playsHere, link == .offline || link == .nearby || link == .searching { reconnect() }
        }
    }

    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var hurriedAt = Date.distantPast
    /// The music ran out while StandBy's long wait was on: look for the server now.
    private func hurry() {
        guard retrying, Date().timeIntervalSince(hurriedAt) > 12 else { return }
        hurriedAt = Date()
        misses = 0
        retry?.cancel()                 // (ends the wait, not the try)
    }

    private func firstReachable(_ hosts: [String]) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            for (i, host) in hosts.enumerated() {
                group.addTask {
                    // Give earlier (home) addresses a head start so they win ties.
                    if i > 0 { try? await Task.sleep(for: .milliseconds(150 * i)) }
                    return await Self.ping(host) ? host : nil
                }
            }
            for await result in group {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            return nil
        }
    }

    nonisolated private static func ping(_ host: String) async -> Bool {
        let bracketed = host.contains(":") ? "[\(host)]" : host
        guard let url = URL(string: host.hasPrefix("http") ? host + "/ping" : "http://\(bracketed):\(Net.httpPort)/ping") else { return false }
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return false }
        return String(decoding: data, as: UTF8.self) == "musiplex"
    }

    private func open(_ host: String) {
        socket?.cancel()
        let address = host.hasPrefix("http") ? host.replacingOccurrences(of: "http", with: "ws", options: .anchored) + "/ws"
                                             : "ws://\(host):\(Net.wsPort)"
        guard let url = URL(string: address) else { return }
        if viaNearby {
            // Upgrading from Bluetooth to Wi‑Fi.
            abandonNearbyDownloads()
            nearby.disconnect()
            viaNearby = false
        }
        self.host = host
        var request = URLRequest(url: url)
        request.networkServiceType = .responsiveAV
        let task = socketSession.webSocketTask(with: request)
        task.maximumMessageSize = 8 << 20
        socket = task
        task.resume()
        hello(pin: nil)
        receive(task)
        // An address can answer /ping and still never finish the live link (a network that lets
        // short requests through but holds long ones). Don't wait on it forever: give up after
        // 12 s, skip that address for a minute and try the others.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard let self, self.socket === task, self.link == .connecting else { return }
            self.stalled[host] = Date()
            self.dropped()
        }
    }

    /// Addresses whose live link hung recently, and when.
    @ObservationIgnored private var stalled: [String: Date] = [:]

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.socket === task else { return }
                self.heardAt = Date()
                switch result {
                case .failure:
                    self.dropped()
                case .success(let frame):
                    let data: Data? = switch frame {
                    case .data(let d): d
                    case .string(let s): Data(s.utf8)
                    @unknown default: nil
                    }
                    if let data, let message = try? JSONDecoder().decode(Message.self, from: data) {
                        self.handle(message)
                    }
                    self.receive(task)
                }
            }
        }
    }

    // MARK: Nearby (Bluetooth) link

    private func setUpNearby() {
        nearby.onFound = { [weak self] in
            guard let self else { return }
            if self.link == .wifi {
                if self.bluetoothBackup { self.nearby.connect() }   // standby next to Wi‑Fi
                return
            }
            guard !self.isLinked, self.socket == nil, !self.probing else { return }
            self.nearby.connect()
        }
        nearby.onConnect = { [weak self] in
            guard let self else { return }
            guard self.link != .wifi, self.socket == nil else {
                // Already on Wi‑Fi: keep this as a standby link (or drop it).
                if self.bluetoothBackup, self.link == .wifi {
                    self.sendNearby(Message(type: "hello", token: self.token, name: UIDevice.current.name,
                                            deviceID: self.deviceID, kind: self.kind, text: "backup"))
                } else {
                    self.nearby.disconnect()
                }
                return
            }
            if self.online != nil, !self.macFallback {
                guard self.token != nil else { self.nearby.disconnect(); return }
                self.macFallback = true          // Musiplex Online is out of reach; your Mac is right here
            }
            self.viaNearby = true
            self.link = .connecting
            self.hello(pin: nil)
        }
        nearby.onDisconnect = { [weak self] in
            guard let self else { return }
            self.hasBackup = false
            guard self.viaNearby else { return }
            self.viaNearby = false
            self.abandonNearbyDownloads()
            if self.link != .wifi { self.dropped() }
        }
        nearby.onData = { [weak self] data in
            guard let self, let message = try? JSONDecoder().decode(Message.self, from: data) else { return }
            if !self.viaNearby {
                // Standby link chatter only.
                if message.type == "backupReady" { self.hasBackup = true }
                if message.type == "promoted" { self.promoteBackup(state: message.state, devices: message.devices) }
                return
            }
            self.handle(message)
        }
        nearby.onProgress = { [weak self] name, value in
            guard let self, name.hasPrefix("file|") else { return }
            self.downloads.setProgress(String(name.dropFirst(5)), value)
        }
        nearby.onResource = { [weak self] name, url in
            self?.received(resource: name, at: url)
        }
    }

    private func received(resource name: String, at url: URL?) {
        if name == "catalog" {
            if let url, let data = try? Data(contentsOf: url), let catalog = try? JSONDecoder().decode(Catalog.self, from: data) {
                apply(catalog)
            }
        } else if name.hasPrefix("art|") {
            let id = String(name.dropFirst(4))
            resolveArt(id, url.flatMap { try? Data(contentsOf: $0) })
        } else if name.hasPrefix("file|") {
            let id = String(name.dropFirst(5))
            if let track = nearbyInflight.removeValue(forKey: id) {
                if let url { downloads.adopt(track, file: url) } else { downloads.cancel(id) }
            }
            pumpNearby()
            return
        }
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    private func pumpNearby() {
        while nearbyInflight.count < 2, !nearbyQueue.isEmpty {
            let track = nearbyQueue.removeFirst()
            guard !isDownloaded(track.id) else {
                downloads.cancel(track.id)
                continue
            }
            nearbyInflight[track.id] = track
            transmit(Message(type: "fetch", ids: [track.id], text: "file"))
        }
    }

    private func abandonNearbyDownloads() {
        for t in nearbyQueue { downloads.cancel(t.id) }
        for id in nearbyInflight.keys { downloads.cancel(id) }
        nearbyQueue = []
        nearbyInflight = [:]
        for id in Array(artWaiters.keys) { resolveArt(id, nil) }
    }

    // MARK: Messages

    private func hello(pin: String?) {
        // seq = 1 tells the Mac this device wants a Bluetooth standby link.
        transmit(Message(type: "hello", token: activeToken, pin: isOnline ? nil : pin, name: UIDevice.current.name, deviceID: deviceID, kind: kind,
                         seq: bluetoothBackup && !isOnline ? 1 : 0,
                         ends: isOnline ? nil : AppExpiry.mine?.timeIntervalSince1970))
    }

    /// Bluetooth / peer-to-peer scanning only while it can help: not connected
    /// yet, or keeping a standby link. On Wi‑Fi without standby it's off, so it
    /// can't interfere with streaming.
    private func updateRadios() {
        nearby.setBrowsing(!isOnline && (link != .wifi || bluetoothBackup && !quiet))
    }

    func submit(pin: String) {
        guard socket != nil || nearby.isConnected else { return reconnect() }
        hello(pin: pin)
    }

    /// Last.fm on your online server (4.2). It answers with its state; an older server says nothing.
    struct LastFMStatus: Decodable { var user: String?; var keys = false; var waiting = false; var note = ""; var left = 0; var url: String? }
    func askLastFM(_ what: String, key: String = "", secret: String = "") {
        guard let data = try? JSONEncoder().encode(["do": what, "key": key, "secret": secret]) else { return }
        transmit(Message(type: "lastfm", text: String(decoding: data, as: UTF8.self)))
    }

    private func transmit(_ message: Message) {
        var message = message
        if message.type == "command" {
            commandSeq += 1
            message.seq = commandSeq
        }
        guard let data = try? JSONEncoder().encode(message) else { return }
        if viaNearby {
            nearby.send(data)
        } else {
            socket?.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
            // Belt and braces: commands also go over the Bluetooth standby link
            // (the Mac runs each one once), so a Wi‑Fi hiccup doesn't eat a tap.
            if message.type == "command", hasBackup { nearby.send(data) }
        }
    }

    private func sendNearby(_ message: Message) {
        if let data = try? JSONEncoder().encode(message) { nearby.send(data) }
    }

    /// Wi‑Fi dropped but the Bluetooth standby is up: switch to it without a gap.
    private func promoteBackup(state: SessionState?, devices: [DeviceInfo]?) {
        guard !viaNearby, nearby.isConnected else { return }
        socket?.cancel()
        socket = nil
        viaNearby = true
        hasBackup = false
        link = .nearby
        if let devices { self.devices = devices }
        if let state { session.follow(state) }
        // Make it the main link on the Mac too.
        hello(pin: nil)
        publish()
        retryLater()
    }

    private func handle(_ m: Message) {
        switch m.type {
        case "welcome":
            refusedSince = nil
            if !isOnline {
                token = m.token
                UserDefaults.standard.set(m.token, forKey: "token")
                if !viaNearby, host != USBLink.host { UserDefaults.standard.set(host, forKey: "lastHost") }
            }
            if isOnline, let host { tickets.take(m.ticket, until: m.ticketUntil, from: host) }
            if isOnline, let hosts = m.hosts, hosts.count > 1, var account = online, account.servers != hosts {
                account.servers = hosts                     // main and backup: switch between them
                online = account
                OnlineAccount.save(account)
            }
            if !isOnline, let hosts = m.hosts, !hosts.isEmpty {
                UserDefaults.standard.set(hosts, forKey: "autoHosts")
                tailscaleHosts = hosts
            }
            macName = m.name ?? "Mac"
            devices = m.devices ?? []
            if !isOnline { lastMacName = macName; UserDefaults.standard.set(macName, forKey: "lastMacName") }
            link = viaNearby ? .nearby : .wifi
            misses = 0
            if quiet { tellQuiet() }
            if macFallback { watchForOnline() }
            watchForMain()
            refreshDevices()
            ArtCache.shared.resetMisses()
            if let state = m.state { join(state) }
            tellHome()
            fetchCatalog()
            // Swap listening history with the Mac (plays made offline go up, the Mac's come down).
            recommender.saveNow()
            transmit(Message(type: "taste", text: String(decoding: recommender.export(), as: UTF8.self)))
            PhoneFocus.shared.connected()
            if !viaNearby { floaters.retry(); floaters.scan() }
            if viaNearby {
                retryLater()
            } else if isOnline {
                nearby.disconnect()
            } else if bluetoothBackup {
                if nearby.isConnected {
                    sendNearby(Message(type: "hello", token: token, name: UIDevice.current.name,
                                       deviceID: deviceID, kind: kind, text: "backup"))
                } else {
                    nearby.connect()
                }
            } else {
                nearby.disconnect()
            }
        case "lastfm":
            guard let text = m.text, let s = try? JSONDecoder().decode(LastFMStatus.self, from: Data(text.utf8)) else { return }
            lastfm = s
            if let url = s.url.flatMap(URL.init), url.scheme == "https", url.host == "www.last.fm" { UIApplication.shared.open(url) }
        case "focus":
            if let text = m.text, let focus = FocusMode(json: text) { PhoneFocus.shared.received(focus) }
        case "taste":
            if let text = m.text { recommender.merge(Data(text.utf8)) }
        case "denied":
            if isOnline {
                socket?.cancel()
                socket = nil
                link = .searching
                // "Busy" is a server that's still starting. It isn't signed out: try again.
                if m.busy == true { retryLater() } else { refused() }
            } else if viaNearby, playsHere {
                // Some Mac close by doesn't know this iPhone. That's no reason to stop looking for the
                // server that does while the music plays (4.4.1).
                nearby.disconnect()
                viaNearby = false
                link = .offline
                retryLater()
            } else {
                link = .needsPIN
            }
        case "state":
            if isLinked, let state = m.state, !handing(state) {
                if state.isPlaying != session.state.isPlaying || state.activeDevice != session.state.activeDevice {
                    PlaybackLog.add("server: \(state.isPlaying ? "playing" : "paused") \(state.activeDevice == deviceID ? "here" : "on another device")")
                }
                session.follow(state)
            }
        case "tick":
            if isLinked, handover == nil { session.tick(position: m.position ?? 0, isPlaying: m.isPlaying ?? false) }
        case "devices":
            devices = m.devices ?? devices
            publish()
        case "library":
            fetchCatalog()
        case "download":
            if let ids = m.ids {
                ids.compactMap { byID[$0] }.forEach(download)
            } else {
                downloadAllMissing()
            }
        case "noArt":
            m.ids?.forEach { resolveArt($0, nil) }
        case "noFile":
            for id in m.ids ?? [] {
                nearbyInflight[id] = nil
                downloads.cancel(id)
            }
            pumpNearby()
        default:
            break
        }
    }

    /// When your online server first said it doesn't know this iPhone's key (nil: it does).
    @ObservationIgnored private var refusedSince: Date?

    /// A server said it doesn't know this key (4.1.1). With a main server and backups that can be one that
    /// hasn't heard about the sign-in yet, so ask them all: signed out only when every server that answers
    /// says so, and still does a minute later (ten, if one of them is off). Before, one "no" threw the key away.
    private func refused() {
        guard let account = online, let key = onlineToken else { link = .signIn; return }
        let since = refusedSince ?? Date()
        refusedSince = since
        Task {
            let (yes, no, all) = await OnlineAccount.accepting(account, token: key)
            guard online == account, onlineToken == key, socket == nil else { return }
            if yes == nil, no, Date().timeIntervalSince(since) > (all ? 60 : 600) {
                refusedSince = nil
                onlineToken = nil
                OnlineKey.write(nil)
                link = .signIn
            } else {
                retryLater()
            }
        }
    }

    private func dropped() {
        PlaybackLog.add("connection lost, \(playsHere ? "playing here" : "not playing here")")
        if !viaNearby, hasBackup, nearby.isConnected {
            promoteBackup(state: nil, devices: nil)
            return
        }
        socket?.cancel()
        socket = nil
        hasBackup = false
        if viaNearby {
            nearby.disconnect()
            viaNearby = false
        }
        abandonNearbyDownloads()
        handover = nil
        if playsHere, session.core.loadedID != nil {
            // Out of Wi‑Fi's reach with the music on: it goes on by itself, and finds the server again (4.4.1).
            if session.isFollower { lostQueue = session.state.queue }
            stayAwake()
            session.carryOn()
        } else {
            if session.isFollower { lostQueue = session.state.queue }
            session.detach()
        }
        link = .offline
        publish()
        if active || playsHere {
            if !isOnline { nearby.connect() }
            retryLater()
        }
    }

    // MARK: The music goes on (4.4.1)

    /// This device is the speaker, and the music is on.
    private var playsHere: Bool { session.isAudibleHere && session.state.isPlaying && session.state.currentID != nil }
    @ObservationIgnored private let audio = AudioWatch()
    /// The server's queue when the connection was lost.
    @ObservationIgnored private var lostQueue: [String]?
    /// The server's last word.
    @ObservationIgnored private var heardAt = Date()
    @ObservationIgnored private var checkingLink = false
    /// The song list in use is the online server's (else your Mac's): a song has another ID on each.
    @ObservationIgnored private var catalogOnline = UserDefaults.standard.object(forKey: "catalogOnline") as? Bool {
        didSet { UserDefaults.standard.set(catalogOnline, forKey: "catalogOnline") }
    }

    /// Just reconnected and telling the server what plays here; its answers from before that don't count.
    private struct Handover { let id = UUID(); var latest: SessionState }
    @ObservationIgnored private var handover: Handover?

    /// Connected: do as the server says, or tell it what went on here meanwhile.
    private func join(_ s: SessionState) {
        handover = nil
        guard !session.isFollower, catalogOnline == isOnline, let id = session.state.currentID, byID[id] != nil else { return session.follow(s) }
        let mine = session.snapshot
        let plan = Handoff.plan(mine: mine, server: s, known: lostQueue, device: deviceID)
        guard !plan.isEmpty else { return session.follow(s) }
        let now = Handover(latest: s)
        handover = now
        session.follow(mine)
        for c in plan { transmit(Message(type: "command", command: c)) }
        Task {
            // A slow connection can take longer to answer. Before, the music stopped here after four seconds, because
            // the server's last word was still "paused".
            for _ in 0..<4 {
                try? await Task.sleep(for: .seconds(4))
                guard let h = handover, h.id == now.id, isLinked else { return }
                if playsHere, !h.latest.isPlaying { continue }
                handover = nil
                return session.follow(h.latest)
            }
            guard handover?.id == now.id else { return }
            PlaybackLog.add("no answer to what plays here")
            dropped()                               // and again, while the music goes on
        }
    }

    /// True while the server's answer isn't what was just handed to it.
    private func handing(_ s: SessionState) -> Bool {
        guard handover != nil else { return false }
        handover?.latest = s
        var mine = session.state
        mine.position = session.livePosition
        guard Handoff.arrived(s, mine: mine, device: deviceID) else { return true }
        handover = nil
        return false
    }

    /// The network changed (out of the garage, onto mobile data): check the connection at once, instead of
    /// waiting for it to time out.
    private func watchNetwork() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self, self.active || self.playsHere else { return }
                self.networkChange?.cancel()
                self.networkChange = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(700))
                    guard let self, !Task.isCancelled else { return }
                    if self.socket != nil { self.checkLink(now: true) } else if !self.isLinked { self.reconnect() }
                    self.tellHome()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "musiplex.path", qos: .utility))
        network = monitor
    }
    @ObservationIgnored private var network: NWPathMonitor?
    @ObservationIgnored private var networkChange: Task<Void, Never>?

    /// A connection can die without a word. When the server has been quiet, ask whether it's there.
    private func checkLink(now: Bool = false) {
        guard link == .wifi, let socket, !checkingLink, now || Date().timeIntervalSince(heardAt) > (quiet && session.core.isSounding ? 45 : 10) else { return }
        checkingLink = true
        Task {
            let fine = await Self.answers(socket)
            checkingLink = false
            if fine { heardAt = Date() } else if self.socket === socket { dropped() }
        }
    }

    @ObservationIgnored private var soundTimer: Timer?
    @ObservationIgnored private var quietSince: Date?
    @ObservationIgnored private var reloadedAt = Date.distantPast
    @ObservationIgnored private var night: Night?

    /// iOS puts an app that makes no sound to sleep: ask for the time to get the music going again.
    private func stayAwake() { if night == nil { night = Night("music") } }

    /// While the music should play here, looks every few seconds whether it does.
    private func watchSound() {
        guard playsHere else {
            soundTimer?.invalidate(); soundTimer = nil
            quietSince = nil
            night?.over(); night = nil
            return
        }
        guard soundTimer == nil else { return }
        soundTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.lookAtSound() }
        }
        soundTimer?.tolerance = 1
    }

    private func lookAtSound() {
        guard playsHere, !audio.busy else { quietSince = nil; if !playsHere { watchSound() }; return }
        checkLink()
        if session.core.isSounding {
            quietSince = nil
            if isLinked { night?.over(); night = nil }
            return
        }
        let since = quietSince ?? Date()
        quietSince = since
        stayAwake()
        guard Date().timeIntervalSince(since) > 7 else { return }
        if isLinked {
            // Connected, but the song's own stream broke off with the old network: start it again where it was.
            guard Date().timeIntervalSince(reloadedAt) > 15 else { return }
            reloadedAt = Date()
            let at = session.core.position
            if session.reload(), at > 0, abs(session.serverPosition - at) > 3 {
                transmit(Message(type: "command", command: Command(action: "seek", value: at)))
            }
        } else {
            // No connection yet, and nothing left of this song: on to the next one that's on this device.
            hurry()
            let s = session.state
            guard let i = s.queue.indices.first(where: { $0 > s.index && session.canPlay(s.queue[$0]) }) else { return }
            quietSince = nil
            session.perform(Command(action: "jump", index: i))
        }
    }

    /// A button on the lock screen, in the car, on the Watch. Pressing pause yourself means it: it stays paused.
    private func tapped(_ command: Command) {
        if command.action == "pause" || command.action == "toggle" && playsHere { audio.stay() }
        send(command)
    }

    /// Tells your Mac, over home Wi‑Fi, that this iPhone is home. When it's gone from there for a few minutes the
    /// Mac pauses its music. It proves itself with the pairing key, without sending the key.
    private func tellHome() {
        guard kind == "iphone", let lanHost, let token, LyricsStore.shared.onWiFi, Date().timeIntervalSince(toldHome) > 30 else { return }
        toldHome = Date()
        var c = URLComponents()
        c.scheme = "http"; c.host = lanHost; c.port = Net.httpPort; c.path = "/home"
        c.queryItems = [URLQueryItem(name: "id", value: deviceID), URLQueryItem(name: "k", value: Net.homeProof(token: token, device: deviceID))]
        guard let url = c.url else { return }
        URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 5)).resume()
    }
    @ObservationIgnored private var toldHome = Date.distantPast

    // MARK: Your Devices (3.3.6)

    /// Settings › Your Devices: servers and devices, and which are on.
    private(set) var deviceStatus: [DeviceStatus] = []
    @ObservationIgnored private var onlineDevices: [DeviceStatus] = []
    @ObservationIgnored private var lastMacName = UserDefaults.standard.string(forKey: "lastMacName")
    @ObservationIgnored private var devicesAsked = Date.distantPast

    /// Asks Musiplex Online (at most once every 20 s) and adds what this device sees by itself.
    func refreshDevices(force: Bool = false) {
        rebuildDeviceStatus()
        guard let online, let onlineToken, force || Date().timeIntervalSince(devicesAsked) > 20 else { return }
        devicesAsked = Date()
        Task {
            onlineDevices = await YourDevices.online(online, token: onlineToken, kind: kind)
            rebuildDeviceStatus()
        }
    }

    private func rebuildDeviceStatus() {
        var local = [DeviceStatus(id: "here", name: UIDevice.current.name, kind: kind == "ipad" ? .ipad : .iphone,
                                  online: true, detail: "This \(deviceWord)", here: true)]
        let onMac = isLinked && !isOnline
        if onMac || lastMacName != nil || USBLink.shared.available || lanHost != nil {
            let name = onMac ? macName : (lastMacName ?? "Your Mac")
            let near = USBLink.shared.available || lanHost != nil
            let detail = onMac ? (viaUSB ? "Connected by USB cable" : link == .nearby ? "Connected by Bluetooth" : "Connected on Wi‑Fi")
                : USBLink.shared.available ? "Plugged in by USB" : lanHost != nil ? "On this Wi‑Fi" : "Not nearby"
            local.append(DeviceStatus(id: "mac", name: name, kind: .mac, online: onMac || near, detail: detail))
        }
        for d in devices where d.id != deviceID && d.kind != "mac" {
            local.append(DeviceStatus(id: "linked-" + d.id, name: d.name, kind: DeviceStatus.kind(d.kind, name: d.name),
                                      online: true, detail: "Connected"))
        }
        deviceStatus = YourDevices.merge(onlineDevices, local: local)
    }

    /// While on the Mac instead of Musiplex Online: goes back online once it answers and nothing is playing.
    private func watchForOnline() {
        Task { [weak self] in
            while let self, self.macFallback, self.active {
                try? await Task.sleep(for: .seconds(20))
                guard self.macFallback, let online = self.online, !self.session.state.isPlaying else { continue }
                if await OnlineAccount.reachable(online) != nil, self.macFallback, !self.session.state.isPlaying {
                    self.switchServer {}
                    return
                }
            }
        }
    }

    /// On the backup server: goes to the main one as soon as it answers, where your other devices are (4.6). What plays
    /// here plays on, and the main server hears about it.
    private func watchForMain() {
        mainWatch?.cancel()
        guard isOnline, let host, let account = online, account.addresses.contains(host), host != account.main else { return }
        mainWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(self?.quiet == true ? 60 : 15))
                guard let self, !Task.isCancelled, self.isOnline, self.host == host, self.socket != nil else { return }
                guard self.active || self.playsHere, let online = self.online, let key = self.onlineToken,
                      await OnlineAccount.mainIsBack(online, token: key, using: host),
                      !Task.isCancelled, self.host == host, self.socket != nil, self.online == online else { continue }
                self.dropped()
                self.reconnect()
                return
            }
        }
    }
    @ObservationIgnored private var mainWatch: Task<Void, Never>?

    // MARK: Musiplex Online

    /// Signs in (or makes an account with an invite) and switches to the online server.
    func signIn(address: String, user: String, password: String, code: String?, invite: String?) async -> OnlineError? {
        guard let origin = OnlineAccount.origin(from: address) else { return OnlineError("Type the server's address, like music.example.com.") }
        return finishSignIn(await OnlineAccount.signIn(origin: origin, user: user.trimmingCharacters(in: .whitespaces), password: password,
                                                       invite: invite?.trimmingCharacters(in: .whitespaces), code: code, device: UIDevice.current.name))
    }

    /// Continue with Google (`open` is the sign-in sheet; see OnlineAccount.signInWithGoogle).
    func signInWithGoogle(address: String, invite: String?, open: (URL) async throws -> URL) async -> String? {
        guard let origin = OnlineAccount.origin(from: address) else { return "Type the server's address, like music.example.com." }
        return finishSignIn(await OnlineAccount.signInWithGoogle(origin: origin, invite: invite?.trimmingCharacters(in: .whitespaces),
                                                                 device: UIDevice.current.name, open: open))?.message
    }

    private func finishSignIn(_ result: Result<(String, OnlineAccount), OnlineError>) -> OnlineError? {
        switch result {
        case .failure(let e):
            return e
        case .success(let (key, account)):
            refusedSince = nil
            switchServer {
                onlineToken = key
                OnlineKey.write(key)
                online = account
                OnlineAccount.save(account)
            }
            return nil
        }
    }

    /// For Settings › Security (4.4.1).
    var security: SecurityLink? { online.flatMap { a in onlineToken.map { SecurityLink(account: a, token: $0) } } }

    /// Split (3.3.8): your Mac leaves your online session, so it and this phone each play their own
    /// music. The Mac joins again from its speaker button.
    func splitFromMac() {
        transmit(Message(type: "split"))
    }

    /// Signs this device out of Musiplex Online and goes back to looking for your Mac.
    func signOut() {
        if let online, let onlineToken {
            Task { await OnlineAccount.signOut(origin: online.origin, token: onlineToken) }
        }
        switchServer {
            onlineToken = nil
            OnlineKey.write(nil)
            online = nil
            OnlineAccount.save(nil)
        }
    }

    private func switchServer(_ change: () -> Void) {
        socket?.cancel()
        socket = nil
        if viaNearby { nearby.disconnect(); viaNearby = false }
        session.detach()
        macFallback = false
        change()
        host = nil
        link = .searching
        publish()
        reconnect()
    }

    private func fetchCatalog() {
        if viaNearby {
            transmit(Message(type: "fetch", text: "catalog"))
            return
        }
        guard let url = remoteURL("catalog") else { return }
        Task {
            // Downloaded (gzip-compressed by the Mac) and decoded off the main thread.
            let catalog = await Task.detached(priority: .userInitiated) { () -> Catalog? in
                guard let (data, _) = try? await URLSession.shared.data(for: ServerKey.request(url)) else { return nil }
                return try? JSONDecoder().decode(Catalog.self, from: data)
            }.value
            guard let catalog else { return }
            apply(catalog)
        }
    }

    /// The last catalog from the Mac, kept so playlists are there offline too.
    private var catalogFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("catalog.json")
    }

    /// Read and decoded off the main thread, so the app's first screen isn't held up by it.
    private func loadSavedCatalog() {
        let file = catalogFile
        Task {
            let catalog = await Task.detached(priority: .userInitiated) { () -> Catalog? in
                guard let data = try? Data(contentsOf: file) else { return nil }
                return try? JSONDecoder().decode(Catalog.self, from: data)
            }.value
            // Something newer may have arrived from the Mac meanwhile.
            guard let catalog, rawCatalog.tracks.isEmpty else { return }
            apply(catalog, save: false)
        }
    }

    private func apply(_ catalog: Catalog, save: Bool = true) {
        if save {
            let file = catalogFile
            Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(catalog) { try? data.write(to: file, options: .atomic) }
            }
        }
        // New songs from the Mac: covers that were missing get another try.
        if save, catalog.tracks.count != rawCatalog.tracks.count { ArtCache.shared.resetMisses() }
        learnGenres(rawCatalog.tracks + downloads.tracks + catalog.tracks)
        rawCatalog = catalog
        catalogCount += 1
        history = catalog.history ?? history
        if save { DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.runSmartDownloads(); self?.enforceStorageLimit() } }
        appleMusic.schedule()
        if save { catalogOnline = isOnline }
        byID = Dictionary(catalog.tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        floating = (catalog.floating ?? []).compactMap { byID[$0] }
        floaters.takeIn()
        duplicates = findDuplicates(in: catalog.tracks)
        rebuildCopies()
        rebuildLists()
        publish()
        if save, isLinked { flushPending() }
        keepCoversOffline()
    }

    /// Applies (or lifts) duplicate hiding to songs, albums and playlists.
    /// Surprise and Guess. From the Mac while connected; worked out on this device offline.
    /// The Made for You mixes from this device's songs while it isn't connected (4.0), like the
    /// Mac's. Worked out once a day, or when the downloads change.
    @ObservationIgnored private var mixCache: (key: String, lists: [Playlist])?
    private func offlineMixes(_ local: [Track]) -> [Playlist] {
        let key = "\(Recommender.day())|\(local.count)"
        if let c = mixCache, c.key == key { return c.lists }
        let lists = recommender.mixes(tracks: local).map {
            Playlist(id: $0.id, name: $0.name, subtitle: "auto · " + $0.subtitle, trackIDs: $0.trackIDs)
        }
        mixCache = (key, lists)
        return lists
    }

    /// The Made for You mixes a server didn't make (4.1): an online server only knows the genres in the
    /// songs' own tags, and many have none. This device makes the missing ones from the server's songs,
    /// with each artist's genre as your Mac listed it.
    @ObservationIgnored private var linkedMixCache: (key: String, lists: [Playlist])?
    @ObservationIgnored private var artistGenres: [String: String] =
        UserDefaults.standard.dictionary(forKey: "artistGenres") as? [String: String] ?? [:]
    private func mixesMadeHere(besides listed: [Playlist]) -> [Playlist] {
        guard !listed.contains(where: { $0.id.hasPrefix("auto-mix-") }), !rawCatalog.tracks.isEmpty else { return [] }
        let have = Set(listed.map(\.id))
        let tagged = rawCatalog.tracks.reduce(0) { $0 + ($1.genre == nil ? 0 : 1) }
        let key = "\(Recommender.day())|\(catalogCount)|\(rawCatalog.tracks.count)|\(tagged)|\(artistGenres.count)|\(have.sorted().joined(separator: ","))"
        if let c = linkedMixCache, c.key == key { return c.lists }
        let tracks = rawCatalog.tracks.map { t -> Track in
            guard t.genre?.isEmpty ?? true, let g = artistGenres[t.artist.lowercased()] else { return t }
            var t = t
            t.genre = g
            return t
        }
        let lists = recommender.mixes(tracks: tracks).filter { !have.contains($0.id) }.map {
            Playlist(id: $0.id, name: $0.name, subtitle: "auto · " + $0.subtitle, trackIDs: $0.trackIDs)
        }
        linkedMixCache = (key, lists)
        return lists
    }

    /// The mixes change every day (4.6). The ones a server got from your Mac stay the same while that Mac is off or
    /// asleep: after a day of the same ones, this device makes its own.
    @ObservationIgnored private var mixesPrint: (count: Int, print: String)?
    private func isOld(_ mixes: [Playlist]) -> Bool {
        guard !mixes.isEmpty else { return false }
        if mixesPrint?.count != catalogCount {
            var sum: UInt64 = 14_695_981_039_346_656_037
            for b in mixes.map({ $0.id + $0.trackIDs.joined() }).joined().utf8 { sum = (sum ^ UInt64(b)) &* 1_099_511_628_211 }
            mixesPrint = (catalogCount, String(sum))
        }
        let kept = UserDefaults.standard, print = mixesPrint?.print, now = Date().timeIntervalSince1970
        if kept.string(forKey: "mixesSeen") != print {
            kept.set(print, forKey: "mixesSeen")
            kept.set(now, forKey: "mixesSeenAt")
        }
        return now - kept.double(forKey: "mixesSeenAt") > 86400
    }

    /// Remembers each artist's genre from songs that have one (your Mac's list, or songs downloaded from it).
    private func learnGenres(_ tracks: [Track]) {
        // Songs have their own genres now (4.1.1): an artist's is the one most of their songs have.
        var counts: [String: [String: Int]] = [:]
        for t in tracks { if let g = t.genre, !g.isEmpty, !t.artist.isEmpty { counts[t.artist.lowercased(), default: [:]][g, default: 0] += 1 } }
        var all = artistGenres
        for (artist, c) in counts { all[artist] = c.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key }
        guard all != artistGenres else { return }
        artistGenres = all
        UserDefaults.standard.set(all, forKey: "artistGenres")
    }

    var forYou: [Playlist] {
        _ = catalogCount
        if isLinked {
            var listed = rawCatalog.playlists.filter { $0.subtitle?.hasPrefix("auto") == true }
            let mixes = listed.filter { $0.id != "auto-surprise" && $0.id != "auto-guess" }
            if isOld(mixes) { listed.removeAll { l in mixes.contains { $0.id == l.id } } }
            let made = mixesMadeHere(besides: listed)
            guard !made.isEmpty else { return listed.contains { $0.id != "auto-surprise" && $0.id != "auto-guess" } ? listed : listed + mixes }
            // In the same order as on the Mac.
            let order = ["auto-surprise", "auto-guess", "auto-mix-", "auto-discover", "auto-mood-", "auto-forgotten"]
            func place(_ p: Playlist) -> Int { order.firstIndex { p.id.hasPrefix($0) } ?? order.count }
            return (listed + made).enumerated().sorted { (place($0.element), $0.offset) < (place($1.element), $1.offset) }.map(\.element)
        }
        let local = downloads.tracks
        return [
            Playlist(id: "auto-surprise", name: "Surprise", subtitle: "auto", trackIDs: []),
            Playlist(id: "auto-guess", name: "Guess", subtitle: "auto · \(Recommender.moment())",
                     trackIDs: recommender.guess(tracks: local)),
        ] + offlineMixes(local)
    }

    // MARK: Siri

    /// Siri, Shortcuts and the widgets: connect, start the music, and stay awake until it really plays. iOS puts
    /// an app that makes no sound back to sleep, before a server far away has answered. Tells whether it plays.
    func playForSiri(_ start: () -> Void) async -> Bool {
        let night = UIApplication.shared.beginBackgroundTask(withName: "siri")
        defer { UIApplication.shared.endBackgroundTask(night) }
        await readyForSiri()
        // You asked this device: with nothing playing, the sound comes from here, not from a Mac somewhere else.
        if isLinked, isOnline, !macFallback, !session.state.isPlaying, !session.isAudibleHere {
            send(Command(action: "device", text: deviceID))
        }
        activateAudio()
        start()
        if await plays(within: 8) { return true }
        // The server didn't get to it: what's on this device plays without it.
        guard isLinked, session.isAudibleHere || !session.state.isPlaying, !downloads.tracks.isEmpty else { return false }
        dropped()
        start()
        return await plays(within: 3)
    }

    private func plays(within seconds: Double) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if session.state.isPlaying, session.state.currentID != nil, !session.isAudibleHere || session.core.isSounding { return true }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return false
    }

    /// Siri may start the app in the background, or wake it with a connection that died in its sleep.
    func readyForSiri() async {
        if link == .wifi, let socket, await !Self.answers(socket) { dropped() }
        if !isLinked { reconnect() }
        // With songs on this device there's something to play without the server, so wait less for it.
        let end = Date().addingTimeInterval(downloads.tracks.isEmpty ? 12 : 6)
        while !isLinked, link != .needsPIN, link != .signIn, Date() < end {
            try? await Task.sleep(for: .milliseconds(100))
            if link == .offline, !probing { reconnect() }
        }
    }

    /// Whether the other end of a connection still answers, within two seconds.
    private static func answers(_ socket: URLSessionWebSocketTask) async -> Bool {
        await withCheckedContinuation { done in
            let once = Once()
            socket.sendPing { error in if once.first() { done.resume(returning: error == nil) } }
            Task { try? await Task.sleep(for: .seconds(2)); if once.first() { done.resume(returning: false) } }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func first() -> Bool { lock.withLock { defer { used = true }; return !used } }
    }

    /// Why nothing plays, for Siri to say.
    var siriTrouble: String {
        if link == .signIn { return "Open Musiplex and sign in to your server first." }
        if link == .needsPIN { return "Open Musiplex and connect it to your Mac first." }
        if !isLinked { return "Musiplex can't reach your server, and there are no downloaded songs to play on this \(deviceWord)." }
        return "Musiplex is connected, but the music didn't start. Open Musiplex and try again."
    }

    private var lastSaved: String?

    /// Remembers what's playing now — the whole queue (your playlist or album) and the
    /// song you're on — for "Play music" and the Continue widget.
    private func rememberLast() {
        guard let t = currentTrack, t.id != lastSaved else { return }
        lastSaved = t.id
        let d = UserDefaults.standard
        d.set(t.id, forKey: "lastTrackID")
        d.set(t.album, forKey: "lastAlbum")
        d.set(t.artist, forKey: "lastArtist")
        let state = session.state
        if state.radio == nil, state.queue.count > 1 {     // Surprise picks as it goes: nothing to resume
            d.set(Array(state.queue.prefix(2000)), forKey: "lastQueue")
        }
    }

    /// Continue: picks up exactly where you were — the same playlist (or album, or queue),
    /// from the song you were on. Something paused just resumes. Surprise if there's nothing yet.
    func playLastAlbum() {
        let d = UserDefaults.standard
        if currentTrack != nil, !session.state.isPlaying, !session.state.queue.isEmpty {
            activateAudio()
            return send(Command(action: "resume"))
        }
        guard let lastID = d.string(forKey: "lastTrackID") else { return startSurprise() }
        if let ids = d.stringArray(forKey: "lastQueue"), ids.contains(lastID) {
            let songs = ids.compactMap { track($0) }.filter { isLinked || isDownloaded($0.id) }
            if songs.count > 1 {
                return play(songs, at: songs.firstIndex { $0.id == lastID } ?? 0)
            }
        }
        let name = d.string(forKey: "lastAlbum")?.lowercased()
        let list = albums.first { $0.trackIDs.contains(lastID) }
            ?? albums.first { $0.name.lowercased() == name && name != nil }
        guard let list else { return startSurprise() }
        let songs = isLinked ? tracks(list) : tracks(list).filter { isDownloaded($0.id) }
        guard !songs.isEmpty else { return startSurprise() }
        play(songs, at: songs.firstIndex { $0.id == lastID } ?? 0)
    }

    /// Stops everything: this device, and the Mac too when connected.
    func stopForSiri() {
        send(Command(action: "pause"))
        session.core.setPlaying(false)
    }

    /// Starts Surprise: on the Mac when connected, otherwise from this device's downloads.
    func startSurprise() {
        activateAudio()
        if isLinked {
            send(Command(action: "surprise"))
        } else if let first = recommender.surpriseNext(after: session.state.currentID, recent: recorder.recent,
                                                         tracks: downloads.tracks) {
            session.perform(Command(action: "play", ids: [first], index: 0, text: "surprise"))
        }
    }

    /// Offline (this device is in charge): learn from what plays and keep Surprise topped up.
    private func listenedOffline() {
        guard !session.isFollower else { return }
        let state = session.state
        recorder.observe(id: state.currentID, playing: state.isPlaying) { [unowned self] in track($0)?.duration ?? 0 }
        let local = downloads.tracks
        // Autoplay: keep going with a downloaded song that fits when the queue runs out.
        if state.radio != "surprise", state.autoplay ?? true, state.repeatMode == .off, state.isPlaying,
           !state.queue.isEmpty, state.index == state.queue.count - 1, let id = state.currentID, autoplayFor != id {
            autoplayFor = id
            if let next = recommender.surpriseNext(after: id, recent: recorder.recent + state.queue.suffix(60), tracks: local) {
                session.perform(Command(action: "enqueue", ids: [next]))
            }
        }
        // Smart Shuffle: every three songs, one that fits but isn't in the list.
        if state.currentID != smartSeen {
            smartSeen = state.currentID
            if state.shuffle, state.smart == true, let id = state.currentID {
                smartCount += 1
                let inList = Set(state.queue)
                if smartCount >= 3, let pick = recommender.surpriseNext(after: id, recent: recorder.recent,
                                                                       tracks: local.filter { !inList.contains($0.id) }) {
                    smartCount = 0
                    session.perform(Command(action: "playNext", ids: [pick]))
                }
            } else { smartCount = 0 }
        }
        guard state.radio == "surprise", state.queue.count - state.index <= 2,
              let next = recommender.surpriseNext(after: state.queue.last, recent: recorder.recent + state.queue,
                                                  tracks: downloads.tracks) else { return }
        session.perform(Command(action: "enqueue", ids: [next]))
    }

    private func rebuildLists() {
        var catalog = rawCatalog
        catalog.playlists.removeAll { $0.subtitle?.hasPrefix("auto") == true }
        guard hideDuplicates, !duplicates.isEmpty else {
            macTracks = catalog.tracks
            macAlbums = catalog.albums
            playlists = catalog.playlists
            return
        }
        let dupes = duplicates
        func clean(_ list: Playlist) -> Playlist {
            var seen = Set<String>()
            var copy = list
            copy.trackIDs = list.trackIDs.map { dupes[$0] ?? $0 }.filter { seen.insert($0).inserted }
            return copy
        }
        macTracks = catalog.tracks.filter { dupes[$0.id] == nil }
        macAlbums = catalog.albums.map(clean).filter { !$0.trackIDs.isEmpty }
        playlists = catalog.playlists.map(clean).filter { !$0.trackIDs.isEmpty }
    }

    /// Groups every song (on the Mac or downloaded here) with its other copies,
    /// including copies the Mac has hidden as duplicates.
    private func rebuildCopies() {
        let local = downloads.tracks.filter { byID[$0.id] == nil }
        var all: [String: String] = duplicates
        for (dup, kept) in findDuplicates(in: rawCatalog.tracks + local) where all[dup] == nil && all[kept] == nil {
            all[dup] = kept
        }
        canonical = all
        copies = [:]
        for (dup, kept) in all {
            copies[kept, default: [kept]].append(dup)
            copies[dup, default: [dup]].append(kept)
        }
    }

    /// The file on this device for a song. With duplicates removed, any copy
    /// of the same song counts, so nothing is downloaded twice.
    func localCopy(_ id: String) -> URL? {
        if let url = downloads.localURL(id) { return url }
        for copy in copies[duplicates[id] ?? id] ?? [] {
            // A downloaded copy counts if duplicates are removed, or if the Mac
            // itself no longer lists that copy (it hid it as a duplicate).
            guard hideDuplicates || byID[copy] == nil else { continue }
            if let url = downloads.localURL(copy) { return url }
        }
        return nil
    }

    func isDownloaded(_ id: String) -> Bool { localCopy(id) != nil }

    func setHideDuplicates(_ on: Bool) {
        hideDuplicates = on
        UserDefaults.standard.set(on, forKey: "hideDuplicates")
        rebuildLists()
    }

    private func artData(_ id: String) async -> Data? {
        // A song on this device has its cover inside the file: no connection needed (3.3.6).
        if byID[id]?.artV == nil, let file = localCopy(id), let data = await Self.embeddedArt(file) { return data }
        if link == .wifi, let url = remoteURL("art/\(id)") {
            guard let (data, response) = try? await URLSession.shared.data(for: ServerKey.request(url)),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return data
        }
        guard link == .nearby else { return nil }
        return await withCheckedContinuation { continuation in
            let first = artWaiters[id] == nil
            artWaiters[id, default: []].append(continuation)
            guard first else { return }
            transmit(Message(type: "fetch", ids: [id], text: "art"))
            Task {
                try? await Task.sleep(for: .seconds(10))
                resolveArt(id, nil)
            }
        }
    }

    /// The cover inside a song file (MP3, M4A, FLAC…), if it has one.
    nonisolated static func embeddedArt(_ file: URL) async -> Data? {
        let asset = AVURLAsset(url: file)
        guard let items = try? await asset.load(.commonMetadata) else { return nil }
        for item in items where item.commonKey == .commonKeyArtwork {
            if let data = try? await item.load(.dataValue), !data.isEmpty { return data }
        }
        return nil
    }

    @ObservationIgnored private var coverRun: Task<Void, Never>?

    /// Keeps a cover on this device for every downloaded song, so it shows with no connection and
    /// after the app is closed: the cover in the song's file, fetched only if the file has none
    /// (3.3.8: no more fetching covers for songs that aren't downloaded; the ones you see are kept).
    func keepCoversOffline() {
        guard coverRun == nil else { return }
        let ids = Array(Set(downloads.ids + rawCatalog.playlists.filter { $0.subtitle?.hasPrefix("auto") != true }.flatMap(\.trackIDs)))
        let dir = artDir
        coverRun = Task { [weak self] in
            let missing = await Task.detached(priority: .utility) {
                ids.filter { !FileManager.default.fileExists(atPath: dir.appendingPathComponent("\($0).jpg").path) }
            }.value
            for id in missing {
                guard let self, !Task.isCancelled else { break }
                guard self.isDownloaded(id) else { continue }
                _ = await ArtCache.shared.image(id)
            }
            self?.coverRun = nil
        }
    }

    private func resolveArt(_ id: String, _ data: Data?) {
        artWaiters.removeValue(forKey: id)?.forEach { $0.resume(returning: data) }
    }

    // MARK: Playback

    /// Sends a command to the Mac when linked; otherwise plays locally.
    func send(_ command: Command) {
        if command.action == "shuffle", command.value == nil {
            session.state.shufflePressed.forEach(send)
            return
        }
        if isLinked {
            var command = command
            if command.action == "prev", let back = session.heard.back(session.state, position: session.livePosition) { command = back }
            transmit(Message(type: "command", command: command))
            // Don't wait for the round trip: pause/play this device right away.
            if session.isAudibleHere, session.state.currentID != nil {
                let playing: Bool? = switch command.action {
                case "toggle": !session.state.isPlaying
                case "pause": false
                case "resume": true
                default: nil
                }
                if let playing { session.setPlayingHere(playing) }
            }
            if command.action == "seek", let to = command.value { session.jumpHere(to: to) }
        } else {
            // (Pausing for a call isn't asking for the sound.)
            if command.action != "pause" { activateAudio() }
            session.perform(command)
        }
    }

    func smartShuffle() { session.state.smartPressed.forEach(send) }

    func send(_ action: String, value: Double? = nil, text: String? = nil) {
        tapped(Command(action: action, value: value, text: text))
    }

    func play(_ tracks: [Track], at index: Int) {
        guard tracks.indices.contains(index) else { return }
        activateAudio()
        if isLinked {
            send(Command(action: "play", ids: tracks.map(\.id), index: index))
        } else {
            // Offline: only what's on this device can play.
            let local = tracks.filter { isDownloaded($0.id) }
            guard let i = local.firstIndex(of: tracks[index]) else { return }
            session.perform(Command(action: "play", ids: local.map(\.id), index: i))
        }
    }

    /// Play and Shuffle at the top of Songs (4.6): all of these, in this order or mixed. Without a connection, the
    /// ones on this device.
    func playAll(_ tracks: [Track], shuffled: Bool) {
        let all = isLinked ? tracks : tracks.filter { isDownloaded($0.id) }
        guard !all.isEmpty else { return }
        if session.state.shuffle != shuffled { session.state.shuffle(to: shuffled ? 1 : 0).forEach(send) }
        play(all, at: shuffled ? Int.random(in: all.indices) : 0)
    }

    private func activateAudio() { audio.activate(wanted: true) }

    /// 30 seconds of a suggested song (4.6): what's playing stops first.
    let discover = Discover()
    func quietForPreview() {
        if session.state.isPlaying { send("pause") }
        activateAudio()
    }

    // MARK: Playlists (saved on the Mac)

    /// Playlists made in Musiplex, which can be added to.
    var editablePlaylists: [Playlist] { playlists.filter { $0.subtitle == "mine" || $0.id.hasPrefix("my-") } }

    func isEditable(_ list: Playlist) -> Bool { list.subtitle == "mine" || list.id.hasPrefix("my-") }

    func removeFromPlaylist(_ ids: [String], playlistID: String) {
        edit(Message(type: "playlist", text: playlistID, removeIDs: ids))
    }

    func renamePlaylist(_ playlistID: String, to name: String) {
        edit(Message(type: "playlist", name: name, text: playlistID))
    }

    /// Saves a new playlist order on the Mac (shown on every device).
    func reorderPlaylists(_ ids: [String]) {
        // Show it straight away; the Mac's catalog confirms it.
        let rank = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        playlists.sort { (rank[$0.id] ?? .max) < (rank[$1.id] ?? .max) }
        transmit(Message(type: "reorderPlaylists", ids: ids))
    }

    /// Asks the Mac to undo one version of your playlists.
    func revert(_ version: PlaylistVersion) {
        transmit(Message(type: "revert", text: String(version.number)))
    }

    func deletePlaylist(_ playlistID: String) {
        edit(Message(type: "deletePlaylist", text: playlistID))
    }

    /// Song IDs waiting for a name for a new playlist.
    var newPlaylistIDs: [String]?

    func addToPlaylist(_ ids: [String], playlistID: String) {
        edit(Message(type: "playlist", ids: ids, text: playlistID))
    }

    func createPlaylist(named name: String, with ids: [String]) {
        // Its ID is made here, so changes made to it offline find it once it's on the server.
        edit(Message(type: "playlist", name: name, ids: ids, text: "my-" + UUID().uuidString))
    }

    // MARK: Playlist changes made offline (3.3.6)
    // Your playlists stay on this device. Changes made while it isn't connected show straight away,
    // are kept, and go to your Mac or Musiplex Online (adds and removes) the next time it connects.

    private struct PendingEdit: Codable {
        var message: Message
        /// Each song by its title and artist, to find it on a server that calls it something else.
        var songs: [String: String]
        var playlistName: String?
    }

    @ObservationIgnored private var pendingEdits: [PendingEdit] = {
        guard let data = UserDefaults.standard.data(forKey: "pendingPlaylistEdits") else { return [] }
        return (try? JSONDecoder().decode([PendingEdit].self, from: data)) ?? []
    }()
    /// Changes waiting to be sent (shown in Settings).
    var pendingEditCount: Int { pendingEdits.count }

    private func savePending() {
        UserDefaults.standard.set(try? JSONEncoder().encode(pendingEdits), forKey: "pendingPlaylistEdits")
    }

    private func edit(_ m: Message) {
        if isLinked, pendingEdits.isEmpty {
            transmit(m)
            return
        }
        var songs: [String: String] = [:]
        for id in (m.ids ?? []) + (m.removeIDs ?? []) {
            if let t = track(id) { songs[id] = Self.songKey(t) }
        }
        let name = m.text.flatMap { pid in rawCatalog.playlists.first { $0.id == pid }?.name }
        pendingEdits.append(PendingEdit(message: m, songs: songs, playlistName: m.name ?? name))
        savePending()
        applyLocally(m)
        if isLinked { flushPending() }
    }

    nonisolated static func songKey(_ t: Track) -> String {
        "\(t.title.lowercased().trimmingCharacters(in: .whitespaces))|\(t.artist.lowercased().trimmingCharacters(in: .whitespaces))"
    }

    /// Makes a change to the playlists kept on this device (and saves them).
    private func applyLocally(_ m: Message) {
        var catalog = rawCatalog
        if m.type == "deletePlaylist" {
            catalog.playlists.removeAll { $0.id == m.text }
        } else if let i = catalog.playlists.firstIndex(where: { $0.id == m.text }) {
            if let name = m.name, !name.isEmpty { catalog.playlists[i].name = name }
            for id in m.ids ?? [] where !catalog.playlists[i].trackIDs.contains(id) { catalog.playlists[i].trackIDs.append(id) }
            let gone = Set(m.removeIDs ?? [])
            catalog.playlists[i].trackIDs.removeAll { gone.contains($0) }
        } else {
            let id = m.text ?? "my-" + UUID().uuidString
            catalog.playlists.insert(Playlist(id: id, name: m.name ?? "New Playlist", subtitle: "mine", trackIDs: m.ids ?? []), at: 0)
        }
        rawCatalog = catalog
        rebuildLists()
        let file = catalogFile
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(catalog) { try? data.write(to: file, options: .atomic) }
        }
    }

    /// Sends the changes made offline, each song and playlist found by name on this server.
    private func flushPending() {
        guard isLinked, !pendingEdits.isEmpty, !rawCatalog.tracks.isEmpty else { return }
        var byKey: [String: String] = [:]
        for t in rawCatalog.tracks { byKey[Self.songKey(t)] = byKey[Self.songKey(t)] ?? t.id }
        func here(_ id: String, _ edit: PendingEdit) -> String? {
            if byID[id] != nil { return id }
            return edit.songs[id].flatMap { byKey[$0] }
        }
        let edits = pendingEdits
        pendingEdits = []
        savePending()
        for e in edits {
            var m = e.message
            m.ids = m.ids?.compactMap { here($0, e) }
            m.removeIDs = m.removeIDs?.compactMap { here($0, e) }
            if let pid = m.text, !rawCatalog.playlists.contains(where: { $0.id == pid }), let name = e.playlistName,
               let same = rawCatalog.playlists.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame && isEditable($0) }) {
                m.text = same.id
            }
            if m.type == "deletePlaylist", !rawCatalog.playlists.contains(where: { $0.id == m.text }) { continue }
            transmit(m)
        }
    }

    func sendToAppleMusic(_ playlistID: String) {
        transmit(Message(type: "exportPlaylist", text: playlistID))
    }

    // MARK: Downloads

    func download(_ track: Track) {
        // With duplicates removed, fetch the kept copy instead (once).
        var track = track
        if hideDuplicates, let kept = duplicates[track.id], let keeper = byID[kept] { track = keeper }
        guard !isDownloaded(track.id), !downloads.isBusy(track.id) else { return }
        if link == .wifi, let url = remoteURL("file/\(track.id).\(track.ext)") {
            downloads.download(track, from: url)
        } else if link == .nearby {
            downloads.markQueued(track.id)
            nearbyQueue.append(track)
            pumpNearby()
        }
    }

    func download(_ tracks: [Track]) { tracks.forEach(download) }

    func missing(in tracks: [Track]) -> [Track] {
        var seen = Set<String>()
        return tracks.filter { t in
            let id = hideDuplicates ? (duplicates[t.id] ?? t.id) : t.id
            return seen.insert(id).inserted && !isDownloaded(id) && !downloads.isBusy(id)
        }
    }

    var missing: [Track] { missing(in: macTracks) }

    func downloadAllMissing() { download(missing) }

    /// Downloaded songs that are extra copies of a song already on this device.
    var extraCopies: [String] {
        var groups: [String: [String]] = [:]
        for id in downloads.ids { groups[canonical[id] ?? id, default: []].append(id) }
        var extra: [String] = []
        for (kept, ids) in groups where ids.count > 1 {
            let keep = ids.contains(kept) ? kept : ids.sorted()[0]
            extra += ids.filter { $0 != keep }
        }
        return extra.filter { $0 != session.state.currentID }
    }

    /// Makes this device match the Mac without duplicates: removes extra
    /// copies of the same song, then downloads (once) every song that's missing.
    /// Songs that are on this device but not on the Mac are left alone.
    @discardableResult
    func sync() -> (removed: Int, added: Int) {
        if !hideDuplicates { setHideDuplicates(true) }
        let extra = extraCopies
        if !extra.isEmpty {
            downloads.remove(extra)
            rebuildCopies()
        }
        let todo = missing
        download(todo)
        return (extra.count, todo.count)
    }

    /// Removes every downloaded song from this device. If one is playing from
    /// the local file, playback stops.
    func deleteAllDownloads() {
        abandonNearbyDownloads()
        if !isLinked { session.perform(Command(action: "pause")) }
        downloads.removeAll()
    }

    func stopDownloads() {
        abandonNearbyDownloads()
        downloads.cancelAll()
    }

    /// Keeps the next few songs in the queue ready on this device.
    private func prefetchUpcoming() {
        guard upcoming.enabled, link == .wifi else { return }
        let state = session.state
        guard !state.queue.isEmpty else { return }
        var next: [Track] = []
        var i = state.index + 1
        while next.count < upcoming.count, i < state.queue.count + (state.repeatMode == .all ? state.queue.count : 0) {
            let id = state.queue[i % state.queue.count]
            if let t = track(id), !isDownloaded(id), id != state.currentID { next.append(t) }
            i += 1
            if i - state.index > 50 { break }
        }
        upcoming.keep(next, current: state.currentID) { [unowned self] t in remoteURL("file/\(t.id).\(t.ext)") }
    }

    // MARK: System surfaces

    private func publish() {
        let state = session.state
        let track = currentTrack
        // (Never in the middle of a call.) Only where the music is: the device that takes the sound gets your AirPods.
        let here = !session.isFollower || session.isAudibleHere
        if here { if state.isPlaying { audio.activate() } } else if session.core.loadedID == nil { audio.rest() }
        watchSound()
        let position = session.livePosition
        nowPlaying?.update(track: here ? track : nil, position: position, playing: state.isPlaying)

        let audible = isLinked ? state.activeDevice : deviceID
        let audibleInfo = audible == deviceID ? DeviceInfo(id: deviceID, name: deviceWord, kind: kind)
            : devices.first { $0.id == audible } ?? DeviceInfo(id: "mac", name: "Mac", kind: "mac")
        live.update(track: track, position: position, playing: state.isPlaying,
                    deviceName: audibleInfo.kind == "mac" ? "Mac" : audibleInfo.name, deviceSymbol: audibleInfo.symbol)

        var context: [String: Any] = [
            "title": track?.title ?? "", "artist": track?.artist ?? "", "id": track?.id ?? "",
            "duration": track?.duration ?? 0, "playing": state.isPlaying, "linked": isLinked,
            "macName": macName, "active": audible, "volume": state.volume, "shuffle": state.shuffle,
            "devices": pickableDevices.map { ["id": $0.id, "name": $0.id == deviceID ? "This \(deviceWord)" : $0.name, "kind": $0.kind] },
        ]
        if let id = track?.id, let image = ArtCache.shared.cached(id), let thumb = LiveActivityManager.thumbnail(image, side: 96, limit: 9000) {
            context["art"] = thumb
        }
        watch.update(context, position: position, playing: state.isPlaying)

        // Artwork loads lazily; refresh the lock screen / island / watch once it's in.
        if let id = track?.id, ArtCache.shared.cached(id) == nil {
            Task {
                if await ArtCache.shared.image(id) != nil, session.state.currentID == id { publish() }
            }
        }
    }
}

/// Keeps one Live Activity (lock screen + Dynamic Island) in step with playback.
/// It only pushes an update when something visible actually changed — the
/// progress bar animates on its own from a timestamp.
@MainActor
final class LiveActivityManager {
    private var activity: Activity<MusiplexAttributes>?
    private var last: MusiplexAttributes.ContentState?
    private var thumb: (id: String, data: Data)?

    init() {
        // Clear anything left over from a previous run.
        for stale in Activity<MusiplexAttributes>.activities {
            Task { await stale.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func update(track: Track?, position: Double, playing: Bool, deviceName: String, deviceSymbol: String) {
        guard let track, ActivityAuthorizationInfo().areActivitiesEnabled else {
            if let activity {
                Task { await activity.end(nil, dismissalPolicy: .immediate) }
                self.activity = nil
                last = nil
            }
            return
        }
        if thumb?.id != track.id, let image = ArtCache.shared.cached(track.id), let data = Self.thumbnail(image, side: 64, limit: 1500) {
            thumb = (track.id, data)
        }
        let state = MusiplexAttributes.ContentState(
            title: track.title, artist: track.artist, isPlaying: playing, duration: track.duration,
            position: position, asOf: Date(), deviceName: deviceName, deviceSymbol: deviceSymbol,
            art: thumb?.id == track.id ? thumb?.data : nil)

        if let last, activity != nil, last.title == state.title, last.artist == state.artist,
           last.isPlaying == playing, last.deviceName == deviceName, last.art == state.art {
            let expected = last.position + (last.isPlaying ? Date().timeIntervalSince(last.asOf) : 0)
            if abs(expected - position) < 2 { return }
        }
        last = state
        let content = ActivityContent(state: state, staleDate: nil)
        if let activity {
            Task { await activity.update(content) }
        } else {
            activity = try? Activity.request(attributes: MusiplexAttributes(), content: content, pushType: nil)
        }
    }

    static func thumbnail(_ image: UIImage, side: CGFloat, limit: Int) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: side, height: side)
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        for quality in [0.6, 0.4, 0.25, 0.15] {
            if let data = small.jpegData(compressionQuality: quality), data.count < limit { return data }
        }
        return nil
    }
}
