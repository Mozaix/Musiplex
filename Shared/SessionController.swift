import AVFoundation
import Observation

/// Plays one song at a time, with an optional crossfade: two players take
/// turns, so the next song can fade in while the last one fades out.
@MainActor
final class PlayerCore {
    private let players = [AVPlayer(), AVPlayer()]
    private var current = 0
    private var player: AVPlayer { players[current] }
    private var endObserver: NSObjectProtocol?
    private var nearEnd: (token: Any, owner: AVPlayer)?
    private var fadeTimer: Timer?
    /// Volume the audible player should be at (0 when this device is muted).
    private var target: Float = 1
    var onEnded: (() -> Void)?
    /// Fires `crossfade` seconds before the end, so the next song can start.
    var onNearEnd: (() -> Void)?
    /// Seconds of overlap between songs (0 = no crossfade).
    var crossfade: Double = 0
    private(set) var loadedID: String?
    /// Volume leveling for the loaded song (1 = as is).
    private var gain: Float = 1
    private var level: Float { target * gain }
    /// The next song, already buffering in the idle player so it starts without a gap.
    private var preloaded: (id: String, item: AVPlayerItem)?
    /// Playback speed (pitch kept).
    var rate: Float = 1 {
        didSet {
            guard rate != oldValue else { return }
            for p in players { p.defaultRate = rate }
            if player.rate > 0 { player.rate = rate }
        }
    }

    init() { SoundTuning.shared.register(self) }

    /// Songs loaded in either player (for the Sound tab to switch its effects on or off).
    var items: [AVPlayerItem] { players.compactMap(\.currentItem) }

    var position: Double {
        let t = player.currentTime().seconds
        return t.isFinite ? max(0, t) : 0
    }

    var volume: Float {
        get { target }
        set {
            target = newValue
            // While fading, the fade timer applies the new level.
            if fadeTimer == nil, player.volume != level { player.volume = level }
        }
    }

    /// Sound is really coming out, not still loading.
    var isSounding: Bool { player.timeControlStatus == .playing }

    var isBuffering: Bool { player.timeControlStatus == .waitingToPlayAtSpecifiedRate }

    /// Forgets the loaded song without stopping anything else, so the next `load` starts it afresh.
    func forget() {
        loadedID = nil
        preloaded = nil
    }

    private var loadedOn = Date()
    /// A song that's streamed and was paused for so long that the key in its address may have ended (4.4.1), or that
    /// stopped working: it's asked for again.
    var outdated: Bool {
        guard let item = player.currentItem, player.timeControlStatus == .paused,
              (item.asset as? AVURLAsset)?.url.isFileURL == false else { return false }
        return item.status == .failed || Date().timeIntervalSince(loadedOn) > 11 * 3600
    }

    /// - Parameters:
    ///   - duration: song length, used to schedule the crossfade (0 = unknown).
    ///   - fade: seconds to fade from whatever is playing into this song (0 = cut).
    func load(id: String, url: URL, at position: Double, playing: Bool, duration: Double = 0, fade: Double = 0,
              gainDB: Double = 0) {
        loadedID = id
        loadedOn = Date()
        gain = Float(pow(10, min(gainDB, 0) / 20))
        let outgoing = player
        let crossfading = fade > 0 && playing && outgoing.currentItem != nil && outgoing.rate > 0
        // The next song may already be waiting in the other player.
        let reuse = preloaded?.id == id ? preloaded?.item : nil
        preloaded = nil
        stopFade(keepOutgoing: crossfading || reuse != nil)
        if crossfading {
            current = 1 - current
        } else if reuse != nil {
            outgoing.pause()
            outgoing.replaceCurrentItem(with: nil)
            current = 1 - current
        }
        let p = player

        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let nearEnd { nearEnd.owner.removeTimeObserver(nearEnd.token) }
        nearEnd = nil

        let item = reuse ?? Self.item(url)
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onEnded?() }
        }
        if reuse == nil { p.replaceCurrentItem(with: item) }
        if position > 0.3 || reuse != nil { seek(position) }
        if crossfade > 0, duration > crossfade + 2 {
            let at = NSValue(time: CMTime(seconds: duration - crossfade, preferredTimescale: 600))
            let token = p.addBoundaryTimeObserver(forTimes: [at], queue: .main) { [weak self] in
                MainActor.assumeIsolated { self?.onNearEnd?() }
            }
            nearEnd = (token, p)
        }

        if crossfading {
            p.volume = 0
            p.play()
            startFade(in: p, out: outgoing, seconds: fade)
        } else {
            p.volume = level
            if playing { p.play() } else { p.pause() }
        }
    }

    private static func item(_ url: URL) -> AVPlayerItem {
        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .spectral      // a faster or slower speed keeps the pitch
        SoundTuning.shared.prepare(item)              // equalizer, volume boost, balance, ear fix
        return item
    }

    /// Starts buffering the next song in the idle player (not while a crossfade uses it).
    func preload(id: String, url: URL) {
        guard fadeTimer == nil, preloaded?.id != id, loadedID != id else { return }
        let idle = players[1 - current]
        guard idle.currentItem == nil || preloaded != nil else { return }
        let item = Self.item(url)
        idle.volume = 0
        idle.replaceCurrentItem(with: item)
        idle.pause()
        preloaded = (id, item)
    }

    /// Volume leveling changed for the song that's playing.
    func setGain(_ db: Double) {
        gain = Float(pow(10, min(db, 0) / 20))
        if fadeTimer == nil { player.volume = level }
    }

    /// Equal-power fade, updated 20 times a second only while a fade runs.
    private func startFade(in incoming: AVPlayer, out outgoing: AVPlayer, seconds: Double) {
        let start = Date()
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let k = min(Date().timeIntervalSince(start) / seconds, 1)
                incoming.volume = self.level * Float(sin(k * .pi / 2))
                outgoing.volume = self.target * Float(cos(k * .pi / 2))
                if k >= 1 { self.stopFade(keepOutgoing: false) }
            }
        }
    }

    /// Ends any fade: the audible player goes to full level, the other stops.
    private func stopFade(keepOutgoing: Bool) {
        fadeTimer?.invalidate()
        fadeTimer = nil
        player.volume = level
        guard !keepOutgoing else { return }
        let other = players[1 - current]
        if other.currentItem != nil, other.currentItem !== preloaded?.item {
            other.pause()
            other.replaceCurrentItem(with: nil)
        }
    }

    func seek(_ t: Double) {
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func setPlaying(_ on: Bool) {
        if on {
            if player.timeControlStatus == .paused { player.play() }
        } else {
            stopFade(keepOutgoing: false)
            player.pause()
        }
    }

    func unload() {
        guard loadedID != nil else { return }
        stopFade(keepOutgoing: false)
        player.replaceCurrentItem(with: nil)
        loadedID = nil
    }

    var currentDuration: Double {
        let d = player.currentItem?.duration.seconds ?? 0
        return d.isFinite ? d : 0
    }
}

/// The songs you heard, for Back at the start of the queue (4.4): a new playlist, a song picked by itself or
/// shuffle starts a new queue, and Back should still go to the song before.
struct Heard {
    private var songs: [String] = []
    private var last: String?

    /// The song that's on now.
    mutating func saw(_ id: String?) {
        guard let id, id != last else { return }
        if songs.last == id { songs.removeLast() }                  // went back to it
        else if let last { songs = (songs + [last]).suffix(50) }
        last = id
    }

    /// Went back to `id`: it isn't behind you any more, and neither is the song you left.
    mutating func wentBack(to id: String?) {
        if songs.last == id { songs.removeLast() }
        last = id
    }

    /// The song before this one, when the queue has none before it.
    mutating func before(_ current: String?) -> String? {
        while let id = songs.popLast() { if id != current { return id } }
        return nil
    }

    /// Back, for a session that runs on a server: at the start of its queue it only knows how to start the
    /// song again, so the song before goes in front. Nil: the server's own "prev" is right.
    mutating func back(_ s: SessionState, position: Double) -> Command? {
        guard position < 3, s.index == 0, let id = before(s.currentID) else { return nil }
        last = id
        return Command(action: "play", ids: [id] + s.queue, index: 0, text: s.radio)
    }
}

/// Runs a playback session. In authoritative mode (the Mac, or the phone when
/// offline) it applies commands and owns the timeline. In follower mode (the
/// phone while connected) it mirrors the state it is sent.
@MainActor @Observable
final class SessionController {
    var state = SessionState()
    var isFollower = false
    @ObservationIgnored var heard = Heard()
    let device: String

    @ObservationIgnored let core = PlayerCore()
    @ObservationIgnored var resolveURL: (String) -> URL? = { _ in nil }
    /// Song length in seconds, for scheduling crossfades.
    @ObservationIgnored var durationOf: (String) -> Double = { _ in 0 }
    @ObservationIgnored var onChange: ((SessionState) -> Void)?
    @ObservationIgnored var onApplied: (() -> Void)?
    /// Volume leveling for a song, in dB (0 = leave it).
    @ObservationIgnored var gainOf: (String) -> Double = { _ in 0 }
    /// Commands the app answers itself (song radio needs the recommender). True = handled.
    @ObservationIgnored var custom: ((Command) -> Bool)?
    @ObservationIgnored private var sleepTimer: Timer?
    @ObservationIgnored private var preloadWork: DispatchWorkItem?
    /// Where you left off in long tracks (mixes, podcasts), by song.
    @ObservationIgnored private var spots: [String: Double] =
        UserDefaults.standard.dictionary(forKey: "resumeSpots") as? [String: Double] ?? [:]
    @ObservationIgnored private var unshuffled: [String]?
    @ObservationIgnored private var anchorPos = 0.0
    @ObservationIgnored private var anchorAt = Date()
    @ObservationIgnored private var loadedAt = Date.distantPast

    init(device: String) {
        self.device = device
        core.onEnded = { [weak self] in
            guard let self, !self.isFollower else { return }
            self.perform(Command(action: "auto"))
        }
        core.onNearEnd = { [weak self] in
            guard let self, !self.isFollower, self.state.isPlaying, self.state.repeatMode != .one,
                  self.state.index + 1 < self.state.queue.count || self.state.repeatMode == .all else { return }
            // Start the next song now so the two overlap.
            self.perform(Command(action: "auto"))
        }
    }

    var isAudibleHere: Bool { state.activeDevice == device }

    /// A phone call (Siri, an alarm…) has the sound: nothing plays here until it's over, whatever the server
    /// says (4.4.1). Before, every update from the server pressed Play again in the middle of the call.
    @ObservationIgnored var held = false {
        didSet { if held != oldValue, core.loadedID != nil { core.setPlaying(sounds) } }
    }
    private var sounds: Bool { state.isPlaying && !held }
    /// Going on without the server the music came from (its volume still counts).
    @ObservationIgnored private var carrying = false
    /// Whether a song can play right now. Without a connection, one that can't is passed over.
    @ObservationIgnored var canPlay: (String) -> Bool = { _ in true }

    /// Best current estimate of the playhead, for UI.
    var livePosition: Double {
        guard isFollower else { return core.position }
        return anchorPos + (state.isPlaying ? Date().timeIntervalSince(anchorAt) * (state.rate ?? 1) : 0)
    }

    /// State with a fresh position, for sending to followers.
    var snapshot: SessionState {
        var s = state
        s.position = core.position
        return s
    }

    // MARK: Authoritative

    func perform(_ c: Command) {
        guard !isFollower else { return }
        if custom?(c) == true { return }
        var seek: Double?
        state.fade = 0
        switch c.action {
        case "play":
            guard let ids = c.ids, !ids.isEmpty else { return }
            var i = min(max(c.index ?? 0, 0), ids.count - 1)
            var queue = ids
            if state.shuffle {
                unshuffled = ids
                let current = queue.remove(at: i)
                queue.shuffle()
                queue.insert(current, at: 0)
                i = 0
            } else {
                unshuffled = nil
            }
            state.queue = queue
            state.index = i
            state.isPlaying = true
            seek = 0
            state.radio = c.text == "surprise" || c.text == "radio" ? c.text : nil
        case "jump":
            guard let i = c.index, state.queue.indices.contains(i) else { return }
            state.index = i
            state.isPlaying = true
            seek = 0
        case "toggle":
            guard state.currentID != nil else { return }
            state.isPlaying.toggle()
        case "pause":
            state.isPlaying = false
        case "resume":
            guard state.currentID != nil else { return }
            state.isPlaying = true
        case "next":
            advance(auto: false)
            seek = 0
        case "auto":
            if let spot = state.currentID { spots[spot] = nil }
            advance(auto: true)
            state.fade = state.crossfade
            seek = 0
            if state.sleepAt == -1 {                       // sleep timer: "end of this song"
                state.sleepAt = nil
                state.isPlaying = false
            }
        case "sleep":
            // value: minutes (0 = off, -1 = at the end of this song)
            let v = c.value ?? 0
            state.sleepAt = v == 0 ? nil : v < 0 ? -1 : Date().timeIntervalSince1970 + v * 60
            watchSleep()
        case "rate":
            let r = min(max(c.value ?? 1, 0.5), 2)
            state.rate = abs(r - 1) < 0.01 ? nil : r
        case "autoplay":
            state.autoplay = !(state.autoplay ?? true)
        case "jam":
            state.jam = c.text
        case "crossfade":
            state.crossfade = min(max(c.value ?? 0, 0), 12)
        case "prev":
            if core.position < 3 {
                if state.index > 0 {
                    state.index -= 1
                } else if let id = heard.before(state.currentID) {
                    state.queue.insert(id, at: 0)
                }
                heard.wentBack(to: state.currentID)
            }
            seek = 0
        case "seek":
            seek = max(0, c.value ?? 0)
        case "volume":
            state.volume = min(max(c.value ?? state.volume, 0), 1)
        case "device":
            guard let d = c.text, !d.isEmpty else { return }
            state.activeDevice = d
        case "shuffle":
            // Off → Shuffle → Smart Shuffle → off.
            if state.shuffle, state.smart != true {
                state.smart = true
                break
            }
            state.smart = nil
            state.shuffle.toggle()
            if state.shuffle {
                unshuffled = state.queue
                if let current = state.currentID {
                    var rest = state.queue
                    rest.remove(at: state.index)
                    rest.shuffle()
                    state.queue = [current] + rest
                    state.index = 0
                }
            } else if let original = unshuffled, let current = state.currentID,
                      let i = original.firstIndex(of: current) {
                state.queue = original
                state.index = i
                unshuffled = nil
            }
        case "repeat":
            state.repeatMode = switch state.repeatMode {
            case .off: .all
            case .all: .one
            case .one: .off
            }
        case "playNext", "enqueue":
            guard let ids = c.ids, !ids.isEmpty else { return }
            if state.queue.isEmpty {
                state.queue = ids
                state.index = 0
                state.isPlaying = true
                seek = 0
            } else if c.action == "playNext" {
                state.queue.insert(contentsOf: ids, at: state.index + 1)
            } else {
                state.queue.append(contentsOf: ids)
            }
        default:
            return
        }
        heard.saw(state.currentID)
        apply(seek: seek)
        onChange?(snapshot)
        onApplied?()
    }

    /// Opening again: the songs from last time, paused where they were (4.4). Before, Play did nothing until
    /// you picked a song.
    func restore(queue: [String], index: Int, position: Double) {
        guard !isFollower, state.queue.isEmpty, queue.indices.contains(index) else { return }
        state.queue = queue
        state.index = index
        state.isPlaying = false
        heard.saw(state.currentID)
        apply(seek: position)
        onChange?(snapshot)
        onApplied?()
    }

    private func advance(auto: Bool) {
        guard !state.queue.isEmpty else { return }
        if auto, state.repeatMode == .one { return }
        if state.index + 1 < state.queue.count {
            state.index = state.queue[(state.index + 1)...].firstIndex(where: canPlay) ?? state.index + 1
        } else {
            state.index = 0
            if auto, state.repeatMode == .off { state.isPlaying = false }
        }
    }

    private func apply(seek: Double?) {
        // The Mac honours the session volume; the phone uses its hardware volume.
        core.volume = isAudibleHere ? (device == "mac" || carrying ? Float(min(max(state.volume, 0), 1)) : 1) : 0
        core.crossfade = state.crossfade
        core.rate = Float(state.rate ?? 1)
        guard let id = state.currentID, let url = resolveURL(id) else {
            core.unload()
            return
        }
        if core.loadedID != id {
            rememberSpot()
            var at = seek ?? 0
            if at < 1, let spot = spots[id] { at = spot }        // long tracks pick up where you left off
            core.load(id: id, url: url, at: at, playing: sounds,
                      duration: durationOf(id), fade: state.fade, gainDB: gainOf(id))
            schedulePreload()
        } else if sounds, core.outdated {
            let at = seek ?? core.position
            core.forget()
            core.load(id: id, url: url, at: at, playing: true, duration: durationOf(id), gainDB: gainOf(id))
            schedulePreload()
        } else {
            if let seek { core.seek(seek) }
            core.setPlaying(sounds)
        }
    }

    // MARK: Follower

    func follow(_ s: SessionState) {
        isFollower = true
        carrying = false
        if state != s { state = s }
        heard.saw(s.currentID)
        sync(position: s.position)
    }

    func tick(position: Double, isPlaying: Bool) {
        guard isFollower else { return }
        if state.isPlaying != isPlaying { state.isPlaying = isPlaying }
        sync(position: position)
    }

    private func sync(position: Double) {
        anchorPos = position
        anchorAt = Date()
        // The session's volume, so the Mac's slider sets it on the phone that's playing too (3.3.8),
        // like the Android app. Under the phone's own volume, which no app can change.
        core.volume = isAudibleHere ? Float(min(max(state.volume, 0), 1)) : 0
        defer { onApplied?() }
        guard let id = state.currentID, let url = resolveURL(id) else {
            core.unload()
            return
        }
        core.rate = Float(state.rate ?? 1)
        if sounds, core.loadedID == id, core.outdated { core.forget() }
        if core.loadedID != id {
            // Crossfade along with the Mac when it just moved to this song.
            let fade = position < state.fade + 1.5 ? state.fade : 0
            core.load(id: id, url: url, at: position, playing: sounds, fade: fade, gainDB: gainOf(id))
            loadedAt = Date()
            schedulePreload()
        } else {
            // Muted mirrors stay tight; the device you're listening on only
            // jumps if it's well out (a small drift isn't worth an audible skip).
            let limit = isAudibleHere ? 4.0 : 2.0
            if !core.isBuffering, Date().timeIntervalSince(loadedAt) > 5, abs(core.position - position) > limit {
                core.seek(position)
            }
            core.setPlaying(sounds)
        }
    }

    // MARK: Gapless, long tracks, sleep timer

    /// A few seconds into a song, start buffering the next one (only on the device you hear).
    private func schedulePreload() {
        preloadWork?.cancel()
        guard isAudibleHere else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isAudibleHere, self.state.repeatMode != .one else { return }
                let s = self.state
                let next = s.index + 1 < s.queue.count ? s.queue[s.index + 1] : s.repeatMode == .all ? s.queue.first : nil
                if let next, next != s.currentID, let url = self.resolveURL(next) { self.core.preload(id: next, url: url) }
            }
        }
        preloadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(8, state.crossfade + 2), execute: work)
    }

    /// Re-applies volume leveling (the setting changed, or the song was just measured).
    func refreshGain() {
        if let id = core.loadedID { core.setGain(gainOf(id)) }
    }

    /// Songs 20 minutes or longer remember where you stopped.
    private func rememberSpot() {
        guard let old = core.loadedID else { return }
        let length = max(durationOf(old), core.currentDuration)
        guard length >= 1200 else { return }
        let at = core.position
        spots[old] = at > 60 && at < length - 60 ? at : nil
        if spots.count > 60 { spots.removeValue(forKey: spots.keys.first!) }
        UserDefaults.standard.set(spots, forKey: "resumeSpots")
    }

    private func watchSleep() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        guard let at = state.sleepAt, at > 0 else { return }
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, let at = self.state.sleepAt, at > 0 else { t.invalidate(); return }
                if Date().timeIntervalSince1970 >= at {
                    t.invalidate()
                    self.state.sleepAt = nil
                    self.perform(Command(action: "pause"))
                }
            }
        }
    }

    /// The connection is gone while this device plays the music: it goes on by itself, from the songs that are
    /// here (4.4.1). Before, it paused: walking out of Wi‑Fi cut the music.
    func carryOn() {
        guard isFollower else { return }
        isFollower = false
        carrying = true
        state.position = core.position
        onApplied?()
    }

    /// Starts the current song again where it stopped: its stream broke off when the network changed.
    @discardableResult
    func reload() -> Bool {
        guard let id = state.currentID, let url = resolveURL(id) else { return false }
        let at = core.loadedID == id ? core.position : livePosition
        core.forget()
        core.load(id: id, url: url, at: at, playing: sounds, duration: isFollower ? 0 : durationOf(id), gainDB: gainOf(id))
        loadedAt = Date()
        return true
    }

    /// Leave follower mode (connection lost): pause and take local control.
    func detach() {
        guard isFollower else { return }
        let position = livePosition
        isFollower = false
        carrying = false
        state.isPlaying = false
        state.activeDevice = device
        state.position = position
        core.setPlaying(false)
        core.volume = 1
        onApplied?()
    }
}
