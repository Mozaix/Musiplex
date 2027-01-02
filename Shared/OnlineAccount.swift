import AuthenticationServices
import CryptoKit
import Foundation
import Security

/// Musiplex Online: an always-on server (Linux/cloud) you sign in to with a name (or email) and password, or Google,
/// so your music is there from anywhere, on every device you sign in on. While signed in, this
/// device uses only that server (no home Wi‑Fi, USB or Bluetooth search).
struct OnlineAccount: Codable, Equatable {
    /// e.g. https://music.example.com (no path)
    var origin: String
    var user: String
    var owner: Bool
    /// Every address this account's server is at (a main server and its backup, 3.2), so the
    /// apps can switch to the other one when one doesn't answer.
    var servers: [String]? = nil

    /// The main server first, then its backups: the same order on all your devices, also on one that was signed in
    /// at the backup's address (4.6). Each server has its own "now playing", so they should all use the same one.
    var addresses: [String] {
        if let servers, servers.contains(origin) { return servers }
        return [origin] + (servers ?? [])
    }
    var main: String { addresses[0] }

    var name: String { origin.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "") }

    static func load() -> OnlineAccount? {
        guard let data = UserDefaults.standard.data(forKey: "online") else { return nil }
        return try? JSONDecoder().decode(OnlineAccount.self, from: data)
    }

    static func save(_ account: OnlineAccount?) {
        if let account, let data = try? JSONEncoder().encode(account) {
            UserDefaults.standard.set(data, forKey: "online")
            // Kept after signing out, so signing in again can find the backup when the main one is off (3.3.7).
            if let servers = account.servers, servers.count > 1 {
                var known = UserDefaults.standard.dictionary(forKey: "onlineServers") as? [String: [String]] ?? [:]
                known[account.origin] = servers
                UserDefaults.standard.set(known, forKey: "onlineServers")
            }
        } else {
            UserDefaults.standard.removeObject(forKey: "online")
        }
    }

    /// What someone typed (music.example.com, https://music.example.com/whatever) as an https origin.
    static func origin(from typed: String) -> String? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.lowercased().hasPrefix("http://"), !text.lowercased().hasPrefix("https://") {
            // A Tailscale address is a server reached over Tailscale (4.4), which does the encrypting.
            let host = text.prefix { $0 != ":" && $0 != "/" }
            let tailscale = host.hasPrefix("100.") && isHome(String(host))
            text = tailscale ? "http://" + (text.contains(":") ? text : host + ":8780") : "https://" + text
        }
        guard let url = URL(string: text), let host = url.host, host.contains("."),
              let scheme = url.scheme?.lowercased() else { return nil }
        // Plain http only for a server on this device or its own network: elsewhere, others on the way could
        // read your password.
        if scheme != "https", scheme != "http" || !isHome(host) { return nil }
        return "\(scheme)://\(host)\(url.port.map { ":\($0)" } ?? "")"
    }

    /// Home networks, Tailscale, .local names and this device itself.
    static func isHome(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".local") { return true }
        let p = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard p.count == 4, !p.contains(nil), let a = p[0], let b = p[1] else { return false }
        return a == 10 || a == 127 || (a == 192 && b == 168) || (a == 169 && b == 254)
            || (a == 172 && (16...31).contains(b)) || (a == 100 && (64...127).contains(b))
    }

    /// Where this server may also be when the typed address doesn't answer (its main server is off):
    /// the addresses it listed the last time this device was signed in, then the backups' usual
    /// ports (8444, 8445, 8446) on the same name.
    static func alternatives(_ origin: String) -> [String] {
        var list = (UserDefaults.standard.dictionary(forKey: "onlineServers") as? [String: [String]])?[origin] ?? []
        if let url = URL(string: origin), url.scheme == "https", url.port == nil, let host = url.host {
            list += [8444, 8445, 8446].map { "https://\(host):\($0)" }
        }
        var seen: Set<String> = [origin]
        return list.filter { seen.insert($0).inserted }
    }

    /// The typed address if it answers, else the first of its alternatives that does, else the
    /// typed address (so the error names what was typed).
    static func answering(_ origin: String) async -> String {
        await reachable(OnlineAccount(origin: origin, user: "", owner: false, servers: alternatives(origin))) ?? origin
    }

    /// An account for the typed address that was signed in at `at` (its backup when that isn't the
    /// typed one), so the apps use the backup now and the main server again once it's back.
    private static func account(_ origin: String, at: String, user: String, owner: Bool) -> OnlineAccount {
        OnlineAccount(origin: origin, user: user, owner: owner, servers: at == origin ? nil : [origin, at])
    }

    /// Sign in (or, with an invite code, make an account). Answers the key, or an error to show.
    /// When the typed address doesn't answer, signs in at its backup.
    static func signIn(origin: String, user: String, password: String, invite: String?, code: String? = nil, device: String) async -> Result<(String, OnlineAccount), OnlineError> {
        let at = await answering(origin)
        guard let url = URL(string: at + (invite == nil ? "/account/login" : "/account/signup")) else { return .failure(OnlineError("That address doesn't look right.")) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: String] = ["user": user, "password": password, "device": device]
        if let invite { body["invite"] = invite }
        if let code, !code.isEmpty { body["code"] = code }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            guard (response as? HTTPURLResponse)?.statusCode == 200, let token = json["token"] as? String else {
                return .failure(OnlineError(json["error"] as? String ?? "That didn't work (the server answered \((response as? HTTPURLResponse)?.statusCode ?? 0)).",
                                           twoStep: json["twoStep"] as? Bool ?? false))
            }
            return .success((token, account(origin, at: at, user: json["user"] as? String ?? user, owner: json["owner"] as? Bool ?? false)))
        } catch {
            return .failure(OnlineError("Couldn't reach \(origin.replacingOccurrences(of: "https://", with: "")). Check the address and your internet."))
        }
    }

    /// The main server when it answers, else the first backup that does. A backup that's quicker has to wait for the
    /// main one (4.6): with a short head start, a busy main server sent some devices to the backup, where they
    /// didn't see what the others played.
    static func reachable(_ account: OnlineAccount, patience: Double = 4) async -> String? {
        let list = account.addresses, began = Date()
        return await withTaskGroup(of: (Int, Bool).self) { group in
            for (i, origin) in list.enumerated() {
                group.addTask {
                    guard let url = URL(string: origin + "/ping") else { return (i, false) }
                    var request = URLRequest(url: url, timeoutInterval: 6)
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    guard let (data, _) = try? await URLSession.shared.data(for: request) else { return (i, false) }
                    return (i, String(decoding: data, as: UTF8.self) == "musiplex")
                }
            }
            if list.count > 1 {                          // (-1: that's long enough for the ones before it)
                group.addTask { try? await Task.sleep(for: .seconds(patience)); return (-1, false) }
            }
            var said = [Bool?](repeating: nil, count: list.count)
            for await (i, up) in group {
                if i >= 0 { said[i] = up }
                let late = i < 0 || Date().timeIntervalSince(began) >= patience
                for (n, answer) in said.enumerated() {
                    if answer == true { group.cancelAll(); return list[n] }
                    if answer == nil, !late { break }    // an earlier one may still answer
                }
                if !said.contains(nil) { group.cancelAll(); return nil }
            }
            return nil
        }
    }

    /// On a backup: whether the main server is there again, and knows this sign-in.
    static func mainIsBack(_ account: OnlineAccount, token: String, using now: String) async -> Bool {
        guard now != account.main, account.addresses.contains(now), let url = URL(string: account.main + "/account/me") else { return false }
        for n in 0..<2 {                                  // twice: not one that's only just starting
            if n > 0 { try? await Task.sleep(for: .seconds(2)) }
            var request = URLRequest(url: url, timeoutInterval: 4)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            guard let (_, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
        }
        return true
    }

    /// Which of the account's servers know this sign-in key (4.1.1): the first that does, main one first, and
    /// whether any said it doesn't, and whether they all answered. One that's off or still starting says neither.
    static func accepting(_ account: OnlineAccount, token: String) async -> (yes: String?, no: Bool, all: Bool) {
        let list = account.addresses
        return await withTaskGroup(of: (Int, Int).self) { group in
            for (i, origin) in list.enumerated() {
                group.addTask {
                    guard let url = URL(string: origin + "/account/me") else { return (i, 0) }
                    var request = URLRequest(url: url, timeoutInterval: 8)
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                    guard let (_, response) = try? await URLSession.shared.data(for: request) else { return (i, 0) }
                    return (i, (response as? HTTPURLResponse)?.statusCode ?? 0)
                }
            }
            var yes: Int?, no = false, answered = 0
            for await (i, status) in group {
                if status == 200 { yes = min(yes ?? i, i) }
                if status == 401 { no = true }
                if status == 200 || status == 401 { answered += 1 }
            }
            return (yes.map { list[$0] }, no, answered == list.count)
        }
    }

    /// The account's addresses as its server lists them (empty if it can't be reached).
    static func servers(origin: String) async -> [String] {
        guard let url = URL(string: origin + "/account/options"),
              let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8)),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        return json["servers"] as? [String] ?? []
    }

    /// Does this server offer Continue with Google?
    static func googleOn(origin: String) async -> Bool {
        let at = await answering(origin)
        guard let url = URL(string: at + "/account/options"),
              let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8)),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return json["google"] as? Bool ?? false
    }

    /// Continue with Google. `open` shows the sign-in in a browser sheet (SwiftUI's
    /// webAuthenticationSession) and answers the musiplex://signin address it ends on. The one-time
    /// code in it only works with the secret made here (PKCE), so nobody else can use it.
    /// A cancelled sign-in answers an empty error.
    @MainActor
    static func signInWithGoogle(origin: String, invite: String?, device: String,
                                 open: (URL) async throws -> URL) async -> Result<(String, OnlineAccount), OnlineError> {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return .failure(OnlineError("Try again.")) }
        let verifier = base64url(Data(bytes))
        var body: [String: Any] = ["app": "apple", "cc": base64url(Data(SHA256.hash(data: Data(verifier.utf8)))), "device": device]
        if let invite, !invite.isEmpty { body["invite"] = invite }
        let at = await answering(origin)
        let begun = await post(at, "/account/google/begin", body)
        guard case .success(let json) = begun, let start = (json["url"] as? String).flatMap(URL.init(string:)) else {
            if case .failure(let e) = begun { return .failure(e) }
            return .failure(OnlineError("This server's Google sign-in isn't set up right."))
        }
        let back: URL
        do {
            back = try await open(start)
        } catch {
            let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
            return .failure(OnlineError(cancelled ? "" : "Google sign-in didn't finish. Try again."))
        }
        let items = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let error = items.first(where: { $0.name == "error" })?.value { return .failure(OnlineError(error)) }
        guard let code = items.first(where: { $0.name == "code" })?.value else { return .failure(OnlineError("Google sign-in didn't finish. Try again.")) }
        switch await post(at, "/account/exchange", ["code": code, "verifier": verifier]) {
        case .failure(let e):
            return .failure(e)
        case .success(let json):
            guard let token = json["token"] as? String, let user = json["user"] as? String else { return .failure(OnlineError("Try again.")) }
            return .success((token, account(origin, at: at, user: user, owner: json["owner"] as? Bool ?? false)))
        }
    }

    private static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func post(_ origin: String, _ path: String, _ body: [String: Any]) async -> Result<[String: Any], OnlineError> {
        guard let url = URL(string: origin + path) else { return .failure(OnlineError("That address doesn't look right.")) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { return .failure(OnlineError(json["error"] as? String ?? "That didn't work (the server answered \(status)).")) }
            return .success(json)
        } catch {
            return .failure(OnlineError("Couldn't reach \(origin.replacingOccurrences(of: "https://", with: "")). Check the address and your internet."))
        }
    }

    static func signOut(origin: String, token: String) async {
        guard let url = URL(string: origin + "/account/logout") else { return }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.httpMethod = "POST"
        _ = try? await URLSession.shared.data(for: request)
    }
}

struct OnlineError: Error {
    let message: String
    /// The password was right; it needs the code from the authenticator app (4.4.1).
    let twoStep: Bool
    init(_ message: String, twoStep: Bool = false) { self.message = message; self.twoStep = twoStep }
}

/// The sign-in key, kept in the Keychain (this device only, not in backups).
enum OnlineKey {
    private static let service = "com.musiplex.online"

    static func read() -> String? { read(service) }
    static func write(_ token: String?) { write(token, service) }

    static func read(_ service: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// There may be a key, but it can't be read until the device is unlocked once after a restart.
    static var locked: Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecInteractionNotAllowed
    }

    static func write(_ token: String?, _ service: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(base as CFDictionary)
        guard let token else { return }
        var add = base
        add[kSecValueData as String] = Data(token.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}
