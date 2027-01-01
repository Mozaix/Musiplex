import Foundation
import Observation

/// Another Musiplex server (e.g. the Linux laptop) whose Floaters are copied to
/// this Mac. You pair once with its address and PIN; after that this Mac
/// checks every minute and downloads any new Floaters into
/// Documents/Songs/Floaters (one way: laptop → Mac). Files are only fetched
/// once, so moving or deleting them here doesn't bring them back.
///
/// While linked, this Mac also tells the server what it's playing (every 2 s
/// while playing, 6 s when paused, and right away on a change), so the server's
/// window shows this Mac's song. Buttons pressed there come back in the reply.
/// The report also carries this Mac's key: a phone that connects to the server
/// is then passed straight through to this Mac (one shared session, a chain).
@MainActor @Observable
final class LinkedServer {
    private(set) var name = UserDefaults.standard.string(forKey: "linkedName")
    private(set) var hosts = UserDefaults.standard.stringArray(forKey: "linkedHosts") ?? []
    private(set) var status = ""
    private(set) var lastCheck: Date?
    private(set) var pulled = 0

    var isLinked: Bool { token != nil && !hosts.isEmpty }

    /// The linked server's key (trusted for tasks on this Mac: one pairing, both hubs).
    var key: String? { token }

    /// The linked server as Workload's hub: its address and key, so Workload on this Mac
    /// syncs with it without asking for a PIN.
    var hub: [String: Any]? {
        guard let token, let host = hosts.first else { return nil }
        return ["host": host, "hosts": hosts, "port": Net.httpPort, "token": token, "name": name ?? "Linked server", "via": "linked"]
    }

    @ObservationIgnored private var token = LinkedServer.savedKey()
    @ObservationIgnored private var fetched = Set(UserDefaults.standard.stringArray(forKey: "linkedFetched") ?? [])
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var busy = false
    /// What's playing here, for the server's window (nil = nothing).
    @ObservationIgnored var nowPlaying: () -> [String: Any]? = { nil }
    /// A button pressed in the server's window: ["action": "toggle" | "next" | "prev" | "surprise" | "play", ...].
    @ObservationIgnored var onCommand: ([String: Any]) -> Void = { _ in }
    /// This Mac's own key, shared with the linked server so it can chain your phones to this Mac.
    @ObservationIgnored var chainToken: () -> String? = { nil }
    @ObservationIgnored private var liveTask: Task<Void, Never>?
    @ObservationIgnored private var liveHost: String?
    @ObservationIgnored private var wake: CheckedContinuation<Void, Never>?
    @ObservationIgnored private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        return URLSession(configuration: c)
    }()

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.check() }
        }
        timer?.tolerance = 10
        Task { await check() }
        startLive()
    }

    /// GET a path on the linked server with its key (tries each of its addresses).
    func get(_ path: String) async -> Data? {
        guard let token else { return nil }
        for host in hosts {
            guard let url = URL(string: "http://\(host):\(Net.httpPort)/\(path)\(path.contains("?") ? "&" : "?")t=\(token)"),
                  let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
            return data
        }
        return nil
    }

    /// POST JSON to a path on the linked server with its key.
    func post(_ path: String, _ body: [String: Any]) async -> Data? {
        guard let token, let payload = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        for host in hosts {
            guard let url = URL(string: "http://\(host):\(Net.httpPort)/\(path)?t=\(token)") else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = payload
            guard let (data, response) = try? await session.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
            return data
        }
        return nil
    }

    @ObservationIgnored private var lastKey = ""

    /// Call when playback may have changed; tells the server at once if the song or play/pause did.
    func playbackChanged(_ key: String) {
        guard key != lastKey else { return }
        lastKey = key
        poke()
    }

    private func poke() {
        wake?.resume()
        wake = nil
    }

    private func startLive() {
        guard liveTask == nil else { return }
        liveTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isLinked else { return }
                let playing = await self.pushNowPlaying()
                await self.sleep(playing ? 2 : 6)
            }
        }
    }

    private func sleep(_ seconds: Double) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            wake = c
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.poke()
            }
        }
    }

    /// Sends what's playing; runs any buttons pressed in the server's window. Returns whether it's playing.
    private func pushNowPlaying() async -> Bool {
        guard let token else { return false }
        let info = nowPlaying()
        var payload: [String: Any] = ["name": Host.current().localizedName ?? "Mac",
                                      "track": info.map { $0 as Any } ?? NSNull()]
        // Lets the server pass phones that connect to it straight through to this Mac,
        // so everything shares one session while this Mac is on.
        if let leader = chainToken() {
            payload["leader"] = ["token": leader, "http": Net.httpPort, "ws": Net.wsPort]
        }
        let body = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        for host in [liveHost].compactMap({ $0 }) + hosts.filter({ $0 != liveHost }) {
            guard let url = URL(string: "http://\(host):\(Net.httpPort)/linked/nowplaying?t=\(token)") else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 4
            guard let (data, response) = try? await session.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
            liveHost = host
            let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            for command in reply?["commands"] as? [[String: Any]] ?? [] { onCommand(command) }
            return info?["isPlaying"] as? Bool ?? false
        }
        liveHost = nil
        return false
    }

    private static let service = "com.musiplex.linked"

    /// The key is in the Keychain (4.4.1); one kept in the settings file before moves there.
    private static func savedKey() -> String? {
        if let old = UserDefaults.standard.string(forKey: "linkedToken") { keep(old); return old }
        return OnlineKey.read(service)
    }

    private static func keep(_ token: String) {
        OnlineKey.write(token, service)
        if OnlineKey.read(service) == token { UserDefaults.standard.removeObject(forKey: "linkedToken") }
        else { UserDefaults.standard.set(token, forKey: "linkedToken") }
    }

    /// Pairs with a server using the PIN it shows.
    func link(address: String, pin: String) async {
        let host = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, let url = URL(string: "http://\(host):\(Net.httpPort)/pair?pin=\(pin.filter(\.isNumber))") else { return }
        status = "Pairing…"
        guard let (data, response) = try? await session.data(from: url) else {
            status = "Couldn't reach \(host). Is the server running and on the same network or Tailscale?"
            return
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["token"] as? String else {
            status = "That PIN didn't work."
            return
        }
        self.token = token
        name = json["name"] as? String ?? host
        var all = [host] + ((json["hosts"] as? [String]) ?? [])
        all = all.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        hosts = all
        let d = UserDefaults.standard
        Self.keep(token); d.set(name, forKey: "linkedName"); d.set(hosts, forKey: "linkedHosts")
        status = "Linked."
        start()
        await check()
    }

    func unlink() {
        liveTask?.cancel(); liveTask = nil; poke()
        token = nil; name = nil; hosts = []; status = ""
        OnlineKey.write(nil, Self.service)
        for key in ["linkedToken", "linkedName", "linkedHosts"] { UserDefaults.standard.removeObject(forKey: key) }
    }

    /// Lists the server's Floaters and downloads the new ones.
    func check() async {
        guard let token, !hosts.isEmpty, !busy else { return }
        busy = true
        defer { busy = false; lastCheck = Date() }
        for host in hosts {
            guard let url = URL(string: "http://\(host):\(Net.httpPort)/floaters?t=\(token)"),
                  let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { continue }
            let new = items.compactMap { $0["name"] as? String }.filter { !fetched.contains($0) }
            for file in new { await download(file, from: host, token: token) }
            status = new.isEmpty ? "Up to date" : "Copied \(new.count) new song\(new.count == 1 ? "" : "s")"
            return
        }
        status = "\(name ?? "Server") isn't reachable right now."
    }

    private func download(_ file: String, from host: String, token: String) async {
        var comps = URLComponents(string: "http://\(host):\(Net.httpPort)/floater")!
        comps.queryItems = [URLQueryItem(name: "t", value: token), URLQueryItem(name: "name", value: file)]
        guard let url = comps.url, let (temp, response) = try? await session.download(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return }
        let folder = LibraryStore.floatersFolder
        var target = folder.appendingPathComponent(file)
        if FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(target.deletingPathExtension().lastPathComponent) (laptop).\(target.pathExtension)")
        }
        guard (try? FileManager.default.moveItem(at: temp, to: target)) != nil else { return }
        fetched.insert(file)
        UserDefaults.standard.set(Array(fetched), forKey: "linkedFetched")
        pulled += 1
    }
}
