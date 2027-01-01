import Foundation
import Observation

/// Settings › Musiplex Online: sign this Mac in to your online server and send it your library,
/// so your phones (and anyone's browser you sign in on) have all your music without this Mac.
/// Songs keep their place (Artist/Album/Song.m4a); ones already there are skipped, so sending
/// again only sends what's new. With "Keep sending new songs" on, it checks every 30 minutes.
@MainActor @Observable
final class OnlineSync {
    private(set) var account = OnlineAccount.load()
    private(set) var running = false
    private(set) var status = ""
    /// The address in use right now: the main server, or its backup.
    @ObservationIgnored private var active: String?
    private(set) var sent = 0
    private(set) var toSend = 0
    private(set) var lastRun = UserDefaults.standard.object(forKey: "onlineLastRun") as? Date
    var keepSending = UserDefaults.standard.object(forKey: "onlineKeepSending") as? Bool ?? true {
        didSet { UserDefaults.standard.set(keepSending, forKey: "onlineKeepSending") }
    }

    /// The songs to send: where each is, and where it goes on the server.
    @ObservationIgnored var songs: () -> [(url: URL, path: String)] = { [] }
    /// Your playlists, sent after the songs (3.3.2): each song by where it goes on the server.
    @ObservationIgnored var playlists: () -> [(key: String, id: String?, name: String, paths: [String])] = { [] }
    /// Your Made for You mixes (4.1), so your phone shows the same ones when it's signed in.
    @ObservationIgnored var mixes: () -> [(mix: Mix, paths: [String])] = { [] }
    /// Each song's genre and sound (4.1.1), by where it is on the server. Sent when they changed.
    @ObservationIgnored var details: () -> [String: [String: Any]] = { [:] }
    @ObservationIgnored private var detailsSent: Data?
    /// Makes the changes your other devices made to your playlists here too (3.3.6); answers how many changed.
    @ObservationIgnored var applyChanges: ([[String: Any]]) -> Int = { _ in 0 }
    /// Which of these songs (by where they are on the server) aren't in this Mac's library (4.4.1).
    @ObservationIgnored var lacking: ([String]) -> [String] = { _ in [] }
    /// Whether this Mac has a song by that title and artist, kept somewhere else.
    @ObservationIgnored var has: (String, String) -> Bool = { _, _ in false }
    /// Reads in songs that were just fetched; returns when they're in the library.
    @ObservationIgnored var takeIn: () async -> Void = {}
    /// Settings › Your Devices: your servers and devices, and which are on.
    private(set) var devices: [DeviceStatus] = []
    /// What your other devices are playing through Musiplex Online, shown above the player bar.
    let live = OnlineLive()
    @ObservationIgnored private var heartbeat: Timer?
    /// This Mac, to the server (so it knows what this Mac sent last time).
    @ObservationIgnored private let computer: String = {
        if let id = UserDefaults.standard.string(forKey: "computerID") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "computerID")
        return id
    }()
    @ObservationIgnored private var token = OnlineKey.read()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var stopAsked = false
    @ObservationIgnored private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 60
        c.timeoutIntervalForResource = 6 * 3600
        return URLSession(configuration: c)
    }()

    func start() {
        guard timer == nil else { return }
        live.connect(account, token: token)
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.keepSending, self.account != nil, !self.running else { return }
                await self.send()
            }
        }
        timer?.tolerance = 120
        // Every minute: tells the server this Mac is on, and asks which of your devices are.
        heartbeat = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refreshDevices() }
        }
        heartbeat?.tolerance = 10
        Task { await refreshDevices() }
    }

    func refreshDevices() async {
        guard let account, let token else { devices = []; return }
        devices = await YourDevices.online(account, token: token, kind: "mac")
    }

    func signIn(address: String, user: String, password: String, code: String?) async -> OnlineError? {
        guard let origin = OnlineAccount.origin(from: address) else { return OnlineError("Type the server's address, like music.example.com.") }
        let device = Host.current().localizedName ?? "Mac"
        return completeSignIn(await OnlineAccount.signIn(origin: origin, user: user.trimmingCharacters(in: .whitespaces), password: password, invite: nil, code: code, device: device))
    }

    /// Continue with Google (`open` is the sign-in sheet; see OnlineAccount.signInWithGoogle).
    func signInWithGoogle(address: String, open: (URL) async throws -> URL) async -> String? {
        guard let origin = OnlineAccount.origin(from: address) else { return "Type the server's address, like music.example.com." }
        return completeSignIn(await OnlineAccount.signInWithGoogle(origin: origin, invite: nil, device: Host.current().localizedName ?? "Mac", open: open))?.message
    }

    private func completeSignIn(_ result: Swift.Result<(String, OnlineAccount), OnlineError>) -> OnlineError? {
        switch result {
        case .failure(let e):
            return e
        case .success(let (key, account)):
            token = key
            OnlineKey.write(key)
            self.account = account
            OnlineAccount.save(account)
            status = ""
            live.connect(account, token: key)
            Task { await refreshDevices() }
            if keepSending { Task { await send() } }
            return nil
        }
    }

    /// For Settings › Security (4.4.1).
    var security: SecurityLink? { account.flatMap { a in token.map { SecurityLink(account: a, token: $0) } } }

    func signOut() {
        stopAsked = true
        if let account, let token { Task { await OnlineAccount.signOut(origin: account.origin, token: token) } }
        token = nil
        OnlineKey.write(nil)
        account = nil
        OnlineAccount.save(nil)
        live.disconnect()
        status = ""
        devices = []
    }

    func stop() { stopAsked = true }

    /// A playlist changed here or on your phone (3.3.9): sends what's new about 20 seconds later,
    /// so your playlists match on every device without waiting half an hour.
    func soon() {
        guard keepSending, account != nil else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self else { return }
            if self.running { self.soon(); return }
            // On its own (4.4.1): the next change must only cancel the wait above, never a send that's
            // under way. A song arriving is a change too, so it used to stop the ones after it.
            Task { await self.send() }
        }
    }
    @ObservationIgnored private var pending: Task<Void, Never>?

    /// Sends every song the server doesn't have yet, one at a time.
    func send() async {
        guard let account, let token, !running else { return }
        running = true
        stopAsked = false
        sent = 0
        toSend = 0
        status = "Checking what \(account.name) already has…"
        defer { running = false }
        // The main server, or its backup (3.2) when the main one doesn't answer.
        let listed = await OnlineAccount.servers(origin: account.origin)
        if listed.count > 1, var updated = self.account, updated.servers != listed {
            updated.servers = listed
            self.account = updated
            OnlineAccount.save(updated)
        }
        active = await OnlineAccount.reachable(self.account ?? account)
        guard active != nil else { status = "Can't reach \(account.name) right now."; return }
        guard let have = await serverFiles(account, token) else { return }
        let missing = songs().filter { song in
            let size = (try? song.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            return have[song.path.precomposedStringWithCanonicalMapping] != size
        }
        toSend = missing.count
        if missing.isEmpty {
            let lists = await sendPlaylists(account, token)
            status = "Everything's there" + (lists.map { $0 > 0 ? ", with your \($0) playlist\($0 == 1 ? "" : "s")" : "" } ?? "") + "."
            finish()
            return
        }
        var failed = 0
        for song in missing {
            if stopAsked || self.account?.origin != account.origin || self.account?.user != account.user { status = "Stopped. \(sent) sent."; return }
            status = "Sending \(sent + 1) of \(toSend): \(song.url.deletingPathExtension().lastPathComponent)"
            switch await upload(song, account, token) {
            case .ok: sent += 1
            case .full(let message): status = message; return
            case .signedOut: status = "Signed out. Sign in again to keep sending."; return
            case .failed: failed += 1
            }
        }
        let lists = await sendPlaylists(account, token)
        let also = lists.map { $0 > 0 ? " and your \($0) playlist\($0 == 1 ? "" : "s")" : "" } ?? ""
        status = failed == 0 ? "Sent \(sent) song\(sent == 1 ? "" : "s")\(also)." : "Sent \(sent)\(also). \(failed) didn't go — they'll be tried again next time."
        finish()
    }

    private func finish() {
        lastRun = Date()
        UserDefaults.standard.set(lastRun, forKey: "onlineLastRun")
    }

    /// (The key goes in a header, where no log keeps it.)
    private func request(_ account: OnlineAccount, _ path: String, _ token: String, _ extra: [URLQueryItem] = []) -> URLRequest? {
        var c = URLComponents(string: (active ?? account.origin) + path)
        if !extra.isEmpty { c?.queryItems = extra }
        guard let url = c?.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }

    private func serverFiles(_ account: OnlineAccount, _ token: String) async -> [String: Int]? {
        guard let request = request(account, "/library/files", token) else { return nil }
        do {
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 { status = "Signed out. Sign in again."; return nil }
            guard code == 200, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let files = json["files"] as? [[String: Any]] else {
                status = "\(account.name) didn't answer properly (\(code)). Try again later."
                return nil
            }
            var out: [String: Int] = [:]
            for f in files {
                if let p = f["path"] as? String, let s = f["size"] as? Int { out[p.precomposedStringWithCanonicalMapping] = s }
            }
            return out
        } catch {
            status = "Couldn't reach \(account.name). Check your internet."
            return nil
        }
    }

    /// Sends your playlists, so they're on Musiplex Online too. The server keeps what was sent last
    /// time, so changes made on a phone stay. Returns how many, or nil if it didn't work (the songs
    /// are sent all the same; the playlists go next time).
    private func sendPlaylists(_ account: OnlineAccount, _ token: String, again: Bool = true,
                               fetch: Bool = true) async -> Int? {
        let lists = playlists()
        guard var request = request(account, "/library/playlists", token) else { return 0 }
        var body: [String: Any] = [
            "source": Host.current().localizedName ?? "Mac",
            "computer": computer,
            "playlists": lists.map { item -> [String: Any] in
                var one: [String: Any] = ["name": item.name, "paths": item.paths]
                if let id = item.id { one["id"] = id } else { one["key"] = item.key }
                return one
            },
            "mixes": mixes().map { ["id": $0.mix.id, "name": $0.mix.name, "subtitle": $0.mix.subtitle, "paths": $0.paths] },
        ]
        let details = details()
        let facts = try? JSONSerialization.data(withJSONObject: details, options: .sortedKeys)
        if !details.isEmpty, facts != detailsSent { body["details"] = details }
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            let (answer, response) = try await session.upload(for: request, from: data)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            detailsSent = facts
            // What your phone (or the web, or another computer) changed since: made here too, then
            // sent once more so the server knows this Mac has it.
            let json = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any]
            let changes = json?["changes"] as? [[String: Any]] ?? []
            // Songs added on your phone that this Mac doesn't have come here first (4.4.1). Then the
            // changes are asked for again: your playlists may have changed while they were coming.
            if again, fetch, await fetchSongs(changes, account, token) > 0 {
                return await sendPlaylists(account, token, fetch: false)
            }
            if again, applyChanges(changes) > 0 {
                _ = await sendPlaylists(account, token, again: false)
            }
            return lists.count
        } catch {
            return nil
        }
    }

    /// Gets the songs in `changes` that this Mac doesn't have from the server. Returns how many came.
    private func fetchSongs(_ changes: [[String: Any]], _ account: OnlineAccount, _ token: String) async -> Int {
        let wanted = lacking(OnlineFetch.added(changes))
        guard !wanted.isEmpty, let files = await serverFiles(account, token),
              let ask = request(account, "/catalog", token), let (data, _) = try? await session.data(for: ask),
              let catalog = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return 0 }
        let items = OnlineFetch.plan(wanted, files: files, songs: OnlineFetch.songs(catalog)) { has($0.title, $0.artist) }
        var got = 0
        for (n, item) in items.enumerated() {
            if stopAsked || self.account?.origin != account.origin || self.account?.user != account.user { break }
            status = "Getting \(n + 1) of \(items.count) from your other devices: \(item.song.title)"
            // The connection may drop halfway: try again, on whichever of your servers answers then.
            for attempt in 0..<4 where !stopAsked {
                if attempt > 0 {
                    try? await Task.sleep(for: .seconds(attempt * 4))
                    if let on = await OnlineAccount.reachable(self.account ?? account) { active = on }
                }
                guard let from = self.request(account, "/file/\(item.song.id).\(item.song.ext)", token) else { break }
                if await OnlineFetch.get(item, from: from, into: LibraryStore.songsFolder, session: session) { got += 1; break }
            }
        }
        if got > 0 { await takeIn() }
        return got
    }

    private enum Result { case ok, full(String), signedOut, failed }

    private func upload(_ song: (url: URL, path: String), _ account: OnlineAccount, _ token: String) async -> Result {
        guard var request = request(account, "/library/add", token, [URLQueryItem(name: "path", value: song.path)]) else { return .failed }
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        do {
            let (data, response) = try await session.upload(for: request, fromFile: song.url)
            switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200: return .ok
            case 401: return .signedOut
            case 507:
                let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                return .full((json?["error"] as? String ?? "The server is full.") + " \(sent) sent.")
            default: return .failed
            }
        } catch {
            return .failed
        }
    }
}
