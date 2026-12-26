import SwiftUI

/// Settings › Your Devices (3.3.5): which of your servers and devices are on right now: Musiplex
/// Online's main server and its backups, the Mac, phones, iPads, computers and browsers signed in.
struct DeviceStatus: Identifiable, Equatable {
    enum Kind: String { case server, mac, iphone, ipad, android, windows, linux, web, other }

    var id: String
    var name: String
    var kind: Kind
    var online: Bool
    /// "This iPhone", "Main server · music.example.com", "Last seen 2 hours ago"…
    var detail: String
    var here = false

    var symbol: String {
        switch kind {
        case .server: "server.rack"
        case .mac: "laptopcomputer"
        case .iphone: "iphone"
        case .ipad: "ipad"
        case .android: "candybarphone"
        case .windows: "pc"
        case .linux: "desktopcomputer"
        case .web: "globe"
        case .other: "dot.radiowaves.left.and.right"
        }
    }

    /// What a device is, from what it said (or, for older apps, from its name).
    static func kind(_ raw: String?, name: String) -> Kind {
        if let raw, let k = Kind(rawValue: raw) { return k }
        let n = name.lowercased()
        if n.contains("iphone") { return .iphone }
        if n.contains("ipad") { return .ipad }
        if n.contains("mac") { return .mac }
        if n.contains("android") || n.contains("galaxy") || n.contains("pixel") { return .android }
        if n.contains("windows") { return .windows }
        if n.contains("linux") { return .linux }
        if n.contains("chrome") || n.contains("safari") || n.contains("firefox") || n.contains("browser") { return .web }
        return .other
    }

    static func ago(_ seconds: Double?) -> String {
        guard let seconds, seconds > 0 else { return "Offline" }
        let date = Date(timeIntervalSince1970: seconds)
        guard Date().timeIntervalSince(date) > 60 else { return "Offline" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return "Last seen " + f.localizedString(for: date, relativeTo: Date())
    }
}

enum YourDevices {
    /// Asks Musiplex Online (the main server, else a backup) which of your devices are on. Asking
    /// also tells it this device is on. When no server answers, all of them show as offline.
    static func online(_ account: OnlineAccount, token: String, kind: String) async -> [DeviceStatus] {
        var json: [String: Any]?
        for origin in account.addresses {
            guard var c = URLComponents(string: origin + "/account/devices") else { continue }
            c.queryItems = [URLQueryItem(name: "kind", value: kind), URLQueryItem(name: "t", value: token)]
            guard let url = c.url else { continue }
            var request = URLRequest(url: url, timeoutInterval: 8)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            json = answer
            break
        }
        guard let json else {
            return account.addresses.enumerated().map { i, address in
                DeviceStatus(id: "server-\(i)", name: "Server \(i + 1)", kind: .server, online: false,
                             detail: (i == 0 ? "Main server · " : "Backup server · ") + host(address))
            }
        }
        var out: [DeviceStatus] = []
        let servers = json["servers"] as? [[String: Any]] ?? []
        for (i, s) in servers.enumerated() {
            let main = (s["role"] as? String) != "backup"
            let address = s["address"] as? String ?? ""
            let on = s["online"] as? Bool ?? false
            var detail = main ? "Main server" : "Backup server"
            if !address.isEmpty { detail += " · " + host(address) }
            if s["here"] as? Bool == true { detail += " · in use" }
            out.append(DeviceStatus(id: "server-\(i)", name: "Server \(i + 1)", kind: .server, online: on, detail: detail))
        }
        // Joined since this device last asked: the other address, as the account lists it.
        if servers.count == 1, account.addresses.count > 1 {
            for (i, address) in account.addresses.enumerated().dropFirst() {
                out.append(DeviceStatus(id: "server-\(i)", name: "Server \(i + 1)", kind: .server, online: false,
                                        detail: "Backup server · " + host(address)))
            }
        }
        for d in json["devices"] as? [[String: Any]] ?? [] {
            let name = d["name"] as? String ?? "A device"
            let here = d["here"] as? Bool ?? false
            let on = here || (d["online"] as? Bool ?? false)
            out.append(DeviceStatus(id: "device-" + name.lowercased(), name: name,
                                    kind: DeviceStatus.kind(d["kind"] as? String, name: name), online: on,
                                    detail: here ? "This device" : on ? "Online" : DeviceStatus.ago(d["seen"] as? Double),
                                    here: here))
        }
        return out
    }

    static func host(_ origin: String) -> String {
        origin.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
    }

    /// Adds devices this one can see by itself (on the same Wi‑Fi, by cable or Bluetooth), or marks
    /// ones already listed as on.
    static func merge(_ list: [DeviceStatus], local: [DeviceStatus]) -> [DeviceStatus] {
        var out = list
        for d in local {
            if let i = out.firstIndex(where: { $0.kind != .server && $0.name.lowercased() == d.name.lowercased() }) {
                if d.online && !out[i].online || d.here {
                    out[i].online = out[i].online || d.online
                    out[i].detail = d.detail
                    out[i].here = out[i].here || d.here
                }
            } else {
                out.append(d)
            }
        }
        // Servers first, then this device, then what's on, then the rest.
        return out.enumerated().sorted { a, b in
            func rank(_ d: DeviceStatus) -> Int { d.kind == .server ? 0 : d.here ? 1 : d.online ? 2 : 3 }
            return (rank(a.element), a.offset) < (rank(b.element), b.offset)
        }.map(\.element)
    }
}

/// The list itself: one row per server or device, with a green dot when it's on.
struct DeviceStatusRows: View {
    let items: [DeviceStatus]

    var body: some View {
        VStack(spacing: 6) {
            ForEach(items) { d in
                HStack(spacing: 12) {
                    Image(systemName: d.symbol)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(d.online ? Theme.accent : Theme.dim)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(d.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(d.detail).font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 6) {
                        Circle().fill(d.online ? Color.green : Color.gray.opacity(0.6)).frame(width: 8, height: 8)
                        Text(d.online ? "Online" : "Offline").font(.caption.weight(.semibold))
                            .foregroundStyle(d.online ? Color.green : Theme.dim)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
        }
    }
}
