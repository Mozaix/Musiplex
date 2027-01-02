import Foundation
import Observation

/// Your other devices' music through Musiplex Online (3.3.8). While this Mac is signed in, it keeps
/// a live link to your online server and is listed under Play on, on standby: it never takes the
/// sound by itself. What your phone plays shows in a strip above the player bar; click it and the
/// player bar shows that song, with a choice of where it plays (this Mac or your phone). Split
/// leaves, so the Mac and your phone each play their own music again, until you join again.
@MainActor @Observable
final class OnlineLive {
    struct Song: Equatable { let id, title, artist, album, ext: String; let duration: Double }

    private(set) var state: SessionState?
    private(set) var devices: [DeviceInfo] = []
    /// The server lists this Mac under Play on (servers from 3.3.8; older ones only show the song).
    private(set) var canPlay = false
    /// The player bar shows this session instead of the Mac's own (the strip was clicked, or it plays here).
    var attached = false
    /// Split from your other devices: no live link until you join again, or until Musiplex opens
    /// again (3.3.9: a split used to stay for good, so the Mac never showed your phone's music again).
    private(set) var split = false
    /// The strip's ×: hides that song's strip (your phone keeps playing, and the next song shows).
    var hiddenSong: String?
    /// The Mac's own music, shown in your Musiplex Online session (3.3.9), so your phone shows the same
    /// song and can pause or skip it. The Mac keeps playing it with its own player.
    struct Mirror: Equatable { let local, online: String }
    private(set) var mirror: Mirror?
    @ObservationIgnored private var mirrorSent = Date.distantPast
    /// The server answered with that song: from then on, another song is someone else's choice.
    @ObservationIgnored private var mirrorShown = false
    /// The Mac's own play, pause, seek or volume went out: answers to the ones before it may still arrive.
    @ObservationIgnored private var macSent = Date.distantPast
    /// Matches this Mac's songs to the same songs on your online server (title and artist).
    @ObservationIgnored private var byName: [String: String] = [:]
    /// Your phone acted on the Mac's own music: the Mac's player does it.
    @ObservationIgnored var onRemote: (Command) -> Void = { _ in }
    /// Your phone picked another song (Next, or from a list) for this Mac: its own copy, by ID.
    /// With the whole new list when it came from one (an album, say); empty when it's in the same queue.
    @ObservationIgnored var onRemotePlay: (String, [String]) -> Void = { _, _ in }
    /// The song in the Mac's own player, playing or paused.
    @ObservationIgnored var localSong: () -> (title: String, artist: String)? = { nil }
    /// Sends the Mac's own song to the session (`localChanged`).
    @ObservationIgnored var showLocal: () -> Void = {}
    /// Just connected: the session's first answer. After the first time, the Mac's own player is right about itself.
    @ObservationIgnored private var fresh = false
    @ObservationIgnored private var wasConnected = false
    /// The Mac's player is being set to the session's song.
    @ObservationIgnored private var taking = false
    /// The Mac's own player right now: playing, position, volume.
    @ObservationIgnored var localNow: () -> (playing: Bool, position: Double, volume: Double) = { (false, 0, 0.8) }
    /// Plays the session's songs on this Mac when it's picked (your own copy of the song when it's
    /// in your library, else streamed from the server).
    let player: SessionController
    /// Your own copy of a song (its ID in this Mac's library), found by title and artist.
    @ObservationIgnored var localID: (Song) -> String? = { _ in nil }
    @ObservationIgnored var localFile: (String) -> URL? = { _ in nil }
    /// Your library or playlists changed on another device.
    @ObservationIgnored var onLibrary: () -> Void = {}
    /// The song's cover from this Mac's library, when it's yours (nothing downloaded).
    var localArtID: String? { nowPlaying.flatMap { localID($0.song) } }
    /// This Mac just became the speaker: the Mac's own music pauses.
    @ObservationIgnored var onAudible: () -> Void = {}

    @ObservationIgnored private var position: Double = 0
    @ObservationIgnored private var positionAt = Date()
    @ObservationIgnored private var songs: [String: Song] = [:]
    private(set) var address: String?
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var account: OnlineAccount?
    @ObservationIgnored private var task: URLSessionWebSocketTask?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var seq = 0
    let deviceID: String

    init() {
        UserDefaults.standard.removeObject(forKey: "onlineSplit")     // from 3.3.8, when a split stayed
        let id = UserDefaults.standard.string(forKey: "onlinePanelID") ?? "mac-" + UUID().uuidString
        UserDefaults.standard.set(id, forKey: "onlinePanelID")
        deviceID = id
        player = SessionController(device: id)
        player.follow(SessionState(activeDevice: ""))
        player.resolveURL = { [unowned self] id in
            guard let song = songs[id] else { return nil }
            return localID(song).flatMap(localFile) ?? fileURL(song)
        }
        player.durationOf = { [unowned self] id in songs[id]?.duration ?? 0 }
        player.onBehind = { [unowned self] at in transmit(Message(type: "command", command: Command(action: "seek", value: at))) }
    }

    /// The song another device is playing (or paused on) through Musiplex Online, with where.
    var nowPlaying: (song: Song, device: String)? {
        guard let state, let id = state.currentID, let song = songs[id] else { return nil }
        if let mirror, mirror.online == id { return nil }        // the Mac's own song: its own player bar shows it
        if state.activeDevice == deviceID { return (song, "this Mac") }
        guard let speaker = devices.first(where: { $0.id == state.activeDevice }) else { return nil }
        return (song, speaker.name)
    }

    var isPlaying: Bool { state?.isPlaying ?? false }
    var isAudibleHere: Bool { state?.activeDevice == deviceID }
    /// The other devices the music can move to.
    var others: [DeviceInfo] { devices.filter { $0.id != deviceID } }

    var livePosition: Double {
        if isAudibleHere, mirror == nil { return player.livePosition }
        guard isPlaying else { return position }
        return position + Date().timeIntervalSince(positionAt) * (state?.rate ?? 1)
    }

    var artURL: URL? {
        guard let id = state?.currentID else { return nil }
        return url("/art/" + id)
    }

    /// Keeps the link up while signed in (again after sleep, a dropped connection or a server switch).
    func connect(_ account: OnlineAccount?, token: String?) {
        guard account != self.account || token != self.token || (loop == nil && !split) else { return }
        stop()
        self.account = account
        self.token = token
        start()
    }

    func disconnect() {
        stop()
        account = nil
        token = nil
    }

    /// Split: this Mac leaves, so it and your phone each play their own music.
    func leave() {
        split = true
        stop()
    }

    /// Join your other devices again after a split.
    func join() {
        split = false
        start()
    }

    /// play / pause / toggle / next / prev / seek / device, for the whole session.
    func send(_ action: String, value: Double? = nil, text: String? = nil) {
        if action == "toggle", var s = state {          // shows at once; the server's answer follows
            position = livePosition
            positionAt = Date()
            s.isPlaying.toggle()
            state = s
        }
        // The sound here too, right away: it used to wait for the server's answer (4.4).
        if ["toggle", "pause", "resume"].contains(action), let s = state, isAudibleHere, mirror == nil {
            player.tick(position: player.core.position, isPlaying: action == "toggle" ? s.isPlaying : action == "resume")
        }
        if action == "seek", let value {                // at once, in the sound and the lyrics (4.6)
            position = value
            positionAt = Date()
            jumped = (state?.currentID, value, Date())
            if isAudibleHere, mirror == nil { player.jumpHere(to: value) }
        }
        var command = Command(action: action, value: value, text: text)
        if action == "prev", let s = state, let back = heard.back(s, position: livePosition) { command = back }
        transmit(Message(type: "command", command: command))
        expectAnswer()
    }
    @ObservationIgnored private var heard = Heard()
    @ObservationIgnored private var jumped: (song: String?, to: Double, at: Date)?
    /// True while the server still talks about the time before a jump made here.
    private func late(_ at: Double, _ song: String?) -> Bool {
        guard let j = jumped else { return false }
        let since = Date().timeIntervalSince(j.at)
        if j.song == song, since < 4, abs(at - j.to - (isPlaying ? since * (state?.rate ?? 1) : 0)) > 1.5 { return true }
        jumped = nil
        return false
    }
    @ObservationIgnored private var heardFrom = Date()              // the server's last word
    @ObservationIgnored private var checking: Task<Void, Never>?

    /// A button was pressed: if the server says nothing, the link may have died without telling (the Wi‑Fi changed,
    /// the server went to sleep). Then it starts over, instead of taking presses that go nowhere (4.4).
    private func expectAnswer() {
        guard checking == nil, let task else { return }
        let asked = Date()
        checking = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            defer { self?.checking = nil }
            guard let self, !Task.isCancelled, self.heardFrom < asked, self.task === task else { return }
            if await !Self.answers(task) { task.cancel(with: .goingAway, reason: nil) }
        }
    }

    /// Whether the other end still answers, within three seconds.
    private static func answers(_ task: URLSessionWebSocketTask) async -> Bool {
        await withCheckedContinuation { done in
            let once = Once()
            task.sendPing { error in if once.first() { done.resume(returning: error == nil) } }
            Task { try? await Task.sleep(for: .seconds(3)); if once.first() { done.resume(returning: false) } }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func first() -> Bool { lock.withLock { defer { used = true }; return !used } }
    }

    /// The session's volume (shows at once; sent at most every 0.15 s while dragging).
    func setVolume(_ v: Double) {
        guard var s = state else { return }
        s.volume = v
        state = s
        if isAudibleHere { player.follow(s) }
        volumeSend?.cancel()
        volumeSend = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.send("volume", value: v)
        }
    }
    @ObservationIgnored private var volumeSend: Task<Void, Never>?

    /// Play it here, or on one of your other devices.
    func play(on device: String) { send("device", text: device) }

    /// The Mac's own music just started: the session pauses if it was playing here, and the player
    /// bar goes back to the Mac's own music.
    func localStarted() {
        if isPlaying, mirror == nil { send("pause") }        // also on another device: the last one to play leads (4.6)
        if attached { attached = false }
    }

    /// The Mac's own player changed (3.3.9): its song becomes your online session's song, playing on
    /// this Mac, so your phone shows it too. Songs your online server doesn't have stay on the Mac only.
    func localChanged(queue: [String], index: Int, describe: (String) -> (title: String, artist: String)?) {
        guard !taking else { return }                                  // the session's own change: nothing to tell it
        let now = localNow()
        if now.playing, !localWas.playing || localWas.list != queue.first { localSince = Date() }      // (not each next song)
        localWas = (now.playing, queue.first)
        guard !split, canPlay, task != nil, queue.indices.contains(index) else {
            if now.playing { localStarted() }
            return
        }
        let local = queue[index]
        guard let d = describe(local), let online = byName[Self.key(d.title, d.artist)] else {
            if mirror != nil, isPlaying { send("pause") }           // the session's song isn't this one any more
            mirror = nil
            if now.playing { localStarted() }
            return
        }
        let shown = mirror == Mirror(local: local, online: online) && state?.currentID == online && isAudibleHere
        if !shown {
            guard now.playing || mirror != nil else { return }        // a paused song that was never shown: leave the session as it is
            mirror = Mirror(local: local, online: online)
            mirrorSent = Date()
            mirrorShown = false
            macSent = Date()
            attached = false
            player.follow(SessionState(activeDevice: ""))           // the Mac's own player plays it, not this one
            var ids: [String] = []                                   // what came before, so Back works on the phone (4.4)…
            for past in queue[..<index].suffix(50) {
                if let n = describe(past), let o = byName[Self.key(n.title, n.artist)] { ids.append(o) }
            }
            let at = ids.count
            ids.append(online)                                       // …and what comes next, so Next follows the Mac
            for next in queue[(index + 1)...].prefix(50) {
                if let n = describe(next), let o = byName[Self.key(n.title, n.artist)] { ids.append(o) }
            }
            send("device", text: deviceID)                           // first, so your phone goes quiet before the song changes
            send("volume", value: now.volume)
            transmit(Message(type: "command", command: Command(action: "play", ids: ids, index: at)))
            if now.position > 2 { send("seek", value: now.position) }
            if !now.playing { send("pause") }
            return
        }
        if let s = state, s.isPlaying != now.playing { send(now.playing ? "resume" : "pause"); macSent = Date() }
        settle()
        if let s = state, abs(s.volume - now.volume) > 0.01 { send("volume", value: now.volume); macSent = Date() }
    }

    // MARK: Listen Together (4.1)
    // The Mac's own music is in your online session, so friends can join from anywhere, not only on
    // your Wi‑Fi: the session gets the Mac's code while its music is shown there.

    @ObservationIgnored private var wantedJam: String?
    @ObservationIgnored private var sharedJam: String?

    func share(jam code: String?) {
        wantedJam = code
        shareJam()
    }

    private func shareJam() {
        guard mirror != nil, isAudibleHere, let state else { return }
        if let code = wantedJam {
            if state.jam == code { sharedJam = code; return }
            if sharedJam == code {                                   // ended on your phone: it ends here too
                sharedJam = nil
                if state.jam == nil { onRemote(Command(action: "jam")) }
                return
            }
            guard Date().timeIntervalSince(jamSent) > 2 else { return }
            jamSent = Date()
            send("jam", text: code)
        } else if let code = sharedJam {
            sharedJam = nil
            if state.jam == code { send("jam", text: "") }
        }
    }
    @ObservationIgnored private var jamSent = Date.distantPast

    /// The link that works from anywhere, once the online session has the Mac's code.
    func jamLink(_ code: String) -> String? {
        guard let address, state?.jam == code, isAudibleHere else { return nil }
        return "\(address)/jam?c=\(code)"
    }

    /// A moment after the Mac's own change (a seek takes effect just after it's asked for): where the Mac
    /// is in the song now, if the session doesn't have that yet.
    private func settle() {
        settling?.cancel()
        settling = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, let mirror = self.mirror, self.isAudibleHere, self.state?.currentID == mirror.online else { return }
            let now = self.localNow()
            if abs(self.livePosition - now.position) > 3 { self.send("seek", value: now.position); self.macSent = Date() }
        }
    }
    @ObservationIgnored private var settling: Task<Void, Never>?

    private static func key(_ title: String, _ artist: String) -> String {
        title.lowercased() + "\u{1F}" + artist.lowercased()
    }

    private func start() {
        guard loop == nil, !split, account != nil, token != nil else { return }
        loop = Task { [weak self] in
            var wait: Double = 3
            while !Task.isCancelled {
                guard let self else { return }
                if await self.runOnce() { wait = 3; self.lostAt = self.heardFrom } else { wait = min(wait * 2, 20) }
                self.clear()
                if self.split { return }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    private func stop() {
        loop?.cancel()
        loop = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        address = nil
        clear()
    }

    private func clear() {
        mirror = nil
        sharedJam = nil
        state = nil
        devices = []
        canPlay = false
        attached = false
        player.follow(SessionState(activeDevice: ""))     // stops anything playing here
    }

    private func transmit(_ message: Message) {
        guard let task, let data = try? JSONEncoder().encode(message), let text = String(data: data, encoding: .utf8) else { return }
        seq += 1
        task.send(.string(text)) { _ in }
    }

    @ObservationIgnored private let tickets = MediaTicket()

    /// The address of a song or a cover, with the short-lived key.
    private func url(_ path: String) -> URL? {
        guard let address, let key = token.map({ tickets.key(for: address, else: $0) }),
              var c = URLComponents(string: address + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path)) else { return nil }
        c.queryItems = [URLQueryItem(name: "t", value: key)]
        return c.url
    }

    private func fileURL(_ song: Song) -> URL? { url("/file/\(song.id).\(song.ext.isEmpty ? "m4a" : song.ext)") }

    /// One connection, until it ends. True if it got in (so the next try comes soon).
    private func runOnce() async -> Bool {
        guard let account, let token, let at = await OnlineAccount.reachable(account),
              let url = URL(string: at.replacingOccurrences(of: "https://", with: "wss://")
                  .replacingOccurrences(of: "http://", with: "ws://") + "/ws") else { return false }
        address = at
        let task = URLSession.shared.webSocketTask(with: url)
        task.maximumMessageSize = 16 << 20
        self.task = task
        task.resume()
        // A panel first (older servers: never the speaker), then standby (newer: listed under Play on).
        transmit(Message(type: "hello", token: token, name: Host.current().localizedName ?? "Mac", deviceID: deviceID, kind: "panel"))
        var welcomed = false
        heardFrom = Date()
        // A quiet link is asked now and then whether it's still there; a dead one never says so by itself.
        let alive = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard let self, !Task.isCancelled else { return }
                if Date().timeIntervalSince(self.heardFrom) > 18, await !Self.answers(task) {
                    task.cancel(with: .goingAway, reason: nil)
                    return
                }
            }
        }
        // On the backup server: to the main one as soon as it answers, where your other devices are (4.6).
        let home = Task {
            while at != account.main, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                if !Task.isCancelled, await OnlineAccount.mainIsBack(account, token: token, using: at) {
                    task.cancel(with: .goingAway, reason: nil)
                    return
                }
            }
        }
        defer { alive.cancel(); home.cancel() }
        while !Task.isCancelled {
            guard let incoming = try? await task.receive() else { break }
            heardFrom = Date()
            let raw: Data
            switch incoming {
            case .string(let s): raw = Data(s.utf8)
            case .data(let d): raw = d
            @unknown default: continue
            }
            guard let m = try? JSONDecoder().decode(Message.self, from: raw) else { continue }
            switch m.type {
            case "welcome":
                welcomed = true
                tickets.take(m.ticket, until: m.ticketUntil, from: at)
                if let d = m.devices { devices = d }
                await loadSongs()
                fresh = true
                if let s = m.state { take(s) }
                fresh = false
                wasConnected = true
                transmit(Message(type: "standby"))
            case "standby":
                canPlay = true
                // The connection came back while the Mac played on: your phone shows its song again.
                if mirror == nil, localNow().playing, !isPlaying || isAudibleHere || localSince > lostAt { showLocal() }
            case "state", "promoted":
                if let id = m.state?.currentID, songs[id] == nil { await loadSongs() }
                if let s = m.state { take(s) }
            case "tick":
                if let at = m.position, !late(at, state?.currentID) {
                    position = at
                    positionAt = Date()
                }
                if let playing = m.isPlaying, var s = state, s.isPlaying != playing { s.isPlaying = playing; state = s }
                if isAudibleHere { player.tick(position: m.position ?? 0, isPlaying: m.isPlaying ?? false) }
            case "devices":
                devices = m.devices ?? []
            case "library":
                await loadSongs()
                onLibrary()                              // a playlist changed on your phone: sync it here
            case "split":
                leave()                                  // your phone split from this Mac
                return true
            case "denied":
                task.cancel(with: .normalClosure, reason: nil)
                if self.task === task { self.task = nil }
                return false
            default:
                break
            }
        }
        task.cancel(with: .goingAway, reason: nil)
        if self.task === task { self.task = nil }
        return welcomed
    }

    private func take(_ s: SessionState) {
        heard.saw(s.currentID)
        if let m = mirror, followMirror(m, s) { shareJam(); return }
        if mirror == nil, adopt(s) { shareJam(); return }
        let wasHere = isAudibleHere
        let starts = started(s)
        state = s
        if !late(s.position, s.currentID) {
            position = s.position
            positionAt = Date()
        }
        if s.activeDevice == deviceID {
            if !wasHere {
                attached = true
                onAudible()
            }
            player.follow(s)
        } else {
            if player.core.loadedID != nil { player.follow(SessionState(activeDevice: "")) }
            // Music started on another device (4.6): the last one to play leads, so its song comes into the player
            // bar, and what this Mac played by itself pauses.
            if starts, nowPlaying != nil {
                if localNow().playing { onAudible() }
                hiddenSong = nil
                attached = true
            }
        }
    }

    /// Another device just began to play (not: it's still playing, or went on to the next song).
    private func started(_ s: SessionState) -> Bool {
        guard s.isPlaying, s.activeDevice != deviceID, s.currentID != nil else { return false }
        // Just connected, and this Mac began its own song while there was no connection: then the Mac was last.
        if fresh, localNow().playing, localSince > lostAt { return false }
        guard let was = state else { return true }
        return !was.isPlaying || was.activeDevice != s.activeDevice || was.queue != s.queue
    }
    /// When this Mac's own music last began, and when the connection ended.
    @ObservationIgnored private var localSince = Date.distantPast
    @ObservationIgnored private var lostAt = Date.distantPast
    @ObservationIgnored private var localWas: (playing: Bool, list: String?) = (false, nil)

    /// The session plays on this Mac, but not (yet) as the Mac's own music: Musiplex was reopened, the
    /// connection came back, or your phone moved the music here. When every song coming up is in this Mac's
    /// library, its own player plays it, so the notch, the media keys and the queue have it like any other
    /// song. False for songs only the server has: those are streamed (`attached`).
    private func adopt(_ s: SessionState) -> Bool {
        guard s.activeDevice == deviceID, let id = s.currentID, let song = songs[id], let local = localID(song) else { return false }
        let now = localNow()
        let own = localSong().map { Self.key($0.title, $0.artist) }
        let same = own == Self.key(song.title, song.artist)
        let macIsRight = fresh && (wasConnected || now.playing)
        let queue = s.queue.map { songs[$0].flatMap(localID) }
        if !same, !(macIsRight && now.playing), queue.dropFirst(s.index).contains(where: { $0 == nil }) { return false }
        state = s
        position = s.position
        positionAt = Date()
        attached = false
        player.follow(SessionState(activeDevice: ""))
        if macIsRight, now.playing, !same {              // another song started here while the connection was down
            showLocal()
            return true
        }
        mirror = Mirror(local: local, online: id)
        mirrorSent = Date()
        mirrorShown = true
        if macIsRight, same {                              // the same song all along: only the session needs telling
            if s.isPlaying != now.playing { send(now.playing ? "resume" : "pause") }
            if abs(s.position - now.position) > 3 { send("seek", value: now.position) }
            macSent = Date()
            return true
        }
        taking = true
        defer { taking = false }
        if !same { onRemotePlay(local, queue.compactMap { $0 }) }
        if abs(s.position - localNow().position) > 2 { onRemote(Command(action: "seek", value: s.position)) }
        if localNow().playing != s.isPlaying { onRemote(Command(action: s.isPlaying ? "resume" : "pause")) }
        if abs(s.volume - now.volume) > 0.01 { onRemote(Command(action: "volume", value: s.volume)) }
        return true
    }

    /// The session while it shows the Mac's own music. True when that's all there is to do.
    private func followMirror(_ m: Mirror, _ s: SessionState) -> Bool {
        let now = localNow()
        let before = state, expected = livePosition
        if s.activeDevice == deviceID, s.currentID == m.online {
            let first = !mirrorShown                     // the answer to the Mac's new song: its place comes next
            mirrorShown = true
            // A friend added songs (Listen Together): they go at the end of the Mac's own queue.
            if s.jam != nil, let old = before?.queue, s.queue.count > old.count, Array(s.queue.prefix(old.count)) == old {
                let added = s.queue.dropFirst(old.count).compactMap { songs[$0].flatMap(localID) }
                if !added.isEmpty { onRemote(Command(action: "enqueue", ids: added)) }
            }
            state = s
            position = s.position
            positionAt = Date()
            let answer = Date().timeIntervalSince(macSent) < 0.7      // may still be about how the Mac was before
            if !answer, s.isPlaying != now.playing { onRemote(Command(action: s.isPlaying ? "resume" : "pause")) }
            // Only a jump made in the session (your phone, a friend) moves the Mac; else the Mac tells it where it is.
            if abs(s.position - now.position) > 3 { !first && abs(s.position - expected) > 3 ? onRemote(Command(action: "seek", value: s.position)) : settle() }
            if !answer, abs(s.volume - now.volume) > 0.01 { onRemote(Command(action: "volume", value: s.volume)) }
            return true
        }
        if Date().timeIntervalSince(mirrorSent) < (mirrorShown ? 1 : 3), s.activeDevice == deviceID {
            state = s                                    // the Mac's own change, on its way
            return true
        }
        if s.activeDevice == deviceID, let id = s.currentID, let song = songs[id], let local = localID(song) {
            mirror = Mirror(local: local, online: id)    // your phone picked another song for this Mac
            state = s
            position = s.position
            positionAt = Date()
            let list = s.queue == before?.queue ? [] : s.queue.dropFirst(s.index).compactMap { songs[$0].flatMap(localID) }
            taking = true
            defer { taking = false }
            onRemotePlay(local, list)
            if !s.isPlaying { onRemote(Command(action: "pause")) }
            return true
        }
        // The music moved to another device (Play on your phone), or to a song this Mac doesn't have.
        mirror = nil
        if now.playing { onRemote(Command(action: "pause")) }
        if s.activeDevice == deviceID { attached = true }       // streamed here: the player bar shows it
        return false
    }

    /// Titles and artists of the songs on your online server, to show what's playing.
    private func loadSongs() async {
        guard let address, let token, let url = URL(string: address + "/catalog") else { return }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tracks = json["tracks"] as? [[String: Any]] else { return }
        var out: [String: Song] = [:]
        for t in tracks {
            guard let id = t["id"] as? String else { continue }
            out[id] = Song(id: id, title: t["title"] as? String ?? "Unknown", artist: t["artist"] as? String ?? "",
                           album: t["album"] as? String ?? "", ext: t["ext"] as? String ?? "m4a",
                           duration: (t["duration"] as? NSNumber)?.doubleValue ?? 0)
        }
        songs = out
        var names: [String: String] = [:]
        for song in out.values where names[Self.key(song.title, song.artist)] == nil {
            names[Self.key(song.title, song.artist)] = song.id
        }
        byName = names
    }
}
