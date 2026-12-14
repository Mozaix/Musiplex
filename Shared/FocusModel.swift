import Foundation

/// An app Focus mode keeps closed on the Mac.
struct FocusModeApp: Codable, Hashable, Sendable, Identifiable {
    var name: String
    var bundleID: String
    var path: String
    var id: String { bundleID.isEmpty ? path : bundleID }
}

/// Focus mode, shared by the Mac and every phone: what's blocked, whether it's on,
/// and which device turned it on. Only that device can turn it off.
struct FocusMode: Codable, Equatable, Sendable {
    var on = false
    /// Device ID that turned Focus on ("mac" for the Mac).
    var owner = ""
    var ownerName = ""
    /// When Focus was turned on.
    var since: Double = 0
    /// When on/off last changed (newest wins between devices).
    var changed: Double = 0
    /// Websites (example.com) and IP addresses.
    var domains: [String] = []
    var macApps: [FocusModeApp] = []
    /// When the block lists last changed.
    var listsChanged: Double = 0

    static var now: Double { Date().timeIntervalSince1970 }

    /// Combine this device's copy with one from another device.
    /// - Lists: the newest edit wins, but while Focus is on only its owner can take things off.
    /// - On/off: the newest change wins, except Focus can only be switched off by the
    ///   device that switched it on (`trustOff` skips that check: a phone trusts the Mac,
    ///   which has already checked).
    func merged(with other: FocusMode, from sender: String, trustOff: Bool = false) -> FocusMode {
        var out = self
        if other.changed > changed {
            if other.on {
                if !on {
                    out.on = true
                    out.owner = other.owner
                    out.ownerName = other.ownerName
                    out.since = other.since
                }
                out.changed = other.changed
            } else if !on || trustOff || sender == owner {
                out.on = false
                out.changed = other.changed
            }
        }
        if other.listsChanged > listsChanged {
            // While Focus is on, only the device that started it can take things off.
            if out.on && !trustOff && sender != out.owner {
                out.domains = Self.union(domains, other.domains)
                out.macApps = macApps + other.macApps.filter { app in !macApps.contains { $0.id == app.id } }
            } else {
                out.domains = other.domains
                out.macApps = other.macApps
            }
            out.listsChanged = other.listsChanged
        }
        return out
    }

    private static func union(_ a: [String], _ b: [String]) -> [String] {
        a + b.filter { !a.contains($0) }
    }

    var json: String {
        (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    init() {}

    init?(json: String) {
        guard let s = try? JSONDecoder().decode(FocusMode.self, from: Data(json.utf8)) else { return nil }
        self = s
    }

    /// "https://www.YouTube.com/watch?v=1" → "youtube.com"; IP addresses stay as they are.
    /// Nil for anything that isn't a website or an address.
    static func cleanDomain(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        s = String(s.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        if let at = s.lastIndex(of: "@") { s = String(s[s.index(after: at)...]) }
        if isIP(s) { return s }
        if let colon = s.firstIndex(of: ":") { s = String(s[..<colon]) }
        if s.hasPrefix("www.") { s = String(s.dropFirst(4)) }
        while s.hasSuffix(".") { s.removeLast() }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789.-")
        guard s.contains("."), s.count <= 253, s.allSatisfy(allowed.contains),
              !s.hasPrefix("."), !s.hasPrefix("-") else { return nil }
        return s
    }

    /// IPv4 or IPv6, optionally with a /prefix.
    static func isIP(_ s: String) -> Bool {
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count <= 2, let addr = parts.first, !addr.isEmpty else { return false }
        if parts.count == 2 { guard let n = Int(parts[1]), (0...128).contains(n) else { return false } }
        let v4 = addr.split(separator: ".", omittingEmptySubsequences: false)
        if v4.count == 4, v4.allSatisfy({ Int($0).map { (0...255).contains($0) } ?? false }) { return true }
        let hex = Set("0123456789abcdef:")
        return addr.contains(":") && addr.allSatisfy(hex.contains) && addr.count <= 39
    }
}
