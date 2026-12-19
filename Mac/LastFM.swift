import AppKit
import CryptoKit
import Observation
import Security

/// Last.fm scrobbling from this Mac (it runs the playback session, so songs played from any
/// device count). Uses your own Last.fm API key, kept in the Keychain. A song is scrobbled once
/// you've heard half of it or 4 minutes; scrobbles made offline are sent when you're back online.
@MainActor @Observable
final class LastFM {
    private(set) var user: String? = UserDefaults.standard.string(forKey: "lastfmUser")
    private(set) var status = ""
    private(set) var waitingForApproval = false
    var hasKeys: Bool { Self.read("key") != nil && Self.read("secret") != nil }

    @ObservationIgnored private var token: String?
    @ObservationIgnored private var current: (track: Track, started: Date)?
    @ObservationIgnored private var heard = 0.0
    @ObservationIgnored private var since: Date?
    @ObservationIgnored private var pending: [[String: String]] =
        UserDefaults.standard.array(forKey: "lastfmPending") as? [[String: String]] ?? []

    // MARK: Connecting

    func setKeys(key: String, secret: String) {
        Self.write("key", key.trimmingCharacters(in: .whitespaces))
        Self.write("secret", secret.trimmingCharacters(in: .whitespaces))
        status = "Keys saved. Now connect your account."
    }

    /// Opens Last.fm in the browser to approve Musiplex.
    func connect() {
        guard let key = Self.read("key") else { return }
        status = "Opening Last.fm…"
        Task {
            guard let r = await call(["method": "auth.getToken"], signed: true), let t = r["token"] as? String else {
                status = "Couldn't reach Last.fm. Check the API key and secret."
                return
            }
            token = t
            waitingForApproval = true
            status = "Approve Musiplex on the Last.fm page, then click Finish."
            if let url = URL(string: "https://www.last.fm/api/auth/?api_key=\(key)&token=\(t)") { NSWorkspace.shared.open(url) }
        }
    }

    func finish() {
        guard let token else { return }
        Task {
            guard let r = await call(["method": "auth.getSession", "token": token], signed: true),
                  let s = r["session"] as? [String: Any], let sk = s["key"] as? String else {
                status = "Not approved yet. Approve it on the Last.fm page, then click Finish again."
                return
            }
            Self.write("session", sk)
            user = s["name"] as? String
            UserDefaults.standard.set(user, forKey: "lastfmUser")
            waitingForApproval = false
            self.token = nil
            status = ""
            flush()
        }
    }

    func disconnect() {
        Self.delete("session")
        user = nil
        UserDefaults.standard.removeObject(forKey: "lastfmUser")
        status = "Disconnected."
    }

    // MARK: Scrobbling

    /// Called whenever playback changes.
    func observe(_ track: Track?, playing: Bool) {
        let now = Date()
        if let since { heard += now.timeIntervalSince(since) }
        since = playing && track != nil ? now : nil
        guard track?.id != current?.track.id else { return }
        if let done = current, user != nil, done.track.duration > 30, heard >= min(done.track.duration / 2, 240) {
            pending.append(["artist": done.track.artist, "track": done.track.title, "album": done.track.album,
                            "timestamp": String(Int(done.started.timeIntervalSince1970))])
            if pending.count > 500 { pending.removeFirst(pending.count - 500) }
            UserDefaults.standard.set(pending, forKey: "lastfmPending")
            flush()
        }
        current = track.map { ($0, now) }
        heard = 0
        if let t = track, playing, user != nil {
            Task { _ = await call(["method": "track.updateNowPlaying", "artist": t.artist, "track": t.title, "album": t.album,
                                   "duration": String(Int(t.duration))], signed: true, session: true) }
        }
    }

    /// Sends waiting scrobbles, 50 at a time.
    func flush() {
        guard user != nil, !pending.isEmpty else { return }
        let batch = Array(pending.prefix(50))
        var params = ["method": "track.scrobble"]
        for (i, s) in batch.enumerated() { for (k, v) in s { params["\(k)[\(i)]"] = v } }
        Task {
            guard await call(params, signed: true, session: true) != nil else { return }   // offline: try again later
            pending.removeFirst(min(batch.count, pending.count))
            UserDefaults.standard.set(pending, forKey: "lastfmPending")
            if !pending.isEmpty { flush() }
        }
    }

    private func call(_ p: [String: String], signed: Bool, session: Bool = false) async -> [String: Any]? {
        guard let key = Self.read("key"), let secret = Self.read("secret") else { return nil }
        var params = p
        params["api_key"] = key
        if session { guard let sk = Self.read("session") else { return nil }; params["sk"] = sk }
        if signed {
            let base = params.keys.sorted().map { $0 + params[$0]! }.joined() + secret
            params["api_sig"] = Insecure.MD5.hash(data: Data(base.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        params["format"] = "json"
        var req = URLRequest(url: URL(string: "https://ws.audioscrobbler.com/2.0/")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        req.httpBody = params.map { "\($0.key.addingPercentEncoding(withAllowedCharacters: allowed)!)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").data(using: .utf8)
        req.timeoutInterval = 15
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], obj["error"] == nil else { return nil }
        return obj
    }

    // MARK: Keychain

    private static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Musiplex Last.fm", kSecAttrAccount as String: name]
    }

    private static func read(_ name: String) -> String? {
        var q = query(name)
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private static func write(_ name: String, _ value: String) {
        delete(name)
        guard !value.isEmpty else { return }
        var q = query(name)
        q[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }

    private static func delete(_ name: String) { SecItemDelete(query(name) as CFDictionary) }
}
