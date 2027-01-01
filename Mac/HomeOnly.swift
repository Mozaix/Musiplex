import Foundation
import Network

/// Who may connect to this Mac (4.4.1): devices at home or on Tailscale. Its two ports are for those; when a
/// router lets the internet through to them by mistake, whoever comes from there gets no answer at all.
/// And no other website may use the browser of someone at home to reach it.
enum HomeOnly {
    /// (defaults write com.musiplex.mac allowInternet -bool true: for a network where every device has an address on the internet.)
    private static var open: Bool { UserDefaults.standard.bool(forKey: "allowInternet") }

    static func allows(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return true }      // (Bluetooth and the like)
        switch host {
        case .ipv4(let a): return allows([UInt8](a.rawValue)) || open
        case .ipv6(let a): return allows([UInt8](a.rawValue)) || open
        default: return open
        }
    }

    static func allows(_ raw: [UInt8]) -> Bool {
        var a = raw
        if a.count == 16, a[..<10].allSatisfy({ $0 == 0 }), a[10] == 255, a[11] == 255 { a = Array(a[12...]) }     // IPv4 inside IPv6
        if a.count == 4 {
            switch (a[0], a[1]) {
            case (10, _), (127, _), (192, 168), (169, 254), (172, 16...31), (100, 64...127): return true
            default: return near(a)
            }
        }
        guard a.count == 16 else { return false }
        if a[..<15].allSatisfy({ $0 == 0 }), a[15] == 1 { return true }
        if a[0] & 0xfe == 0xfc || (a[0] == 0xfe && a[1] & 0xc0 == 0x80) { return true }
        return near(a)
    }

    /// On the same network as this Mac. With IPv6 every device at home has an address of its own on the internet.
    private static func near(_ a: [UInt8]) -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return false }
        defer { freeifaddrs(list) }
        for p in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let i = p?.pointee, let addr = i.ifa_addr, let mask = i.ifa_netmask, addr.pointee.sa_family == (a.count == 4 ? AF_INET : AF_INET6) else { continue }
            let at = a.count == 4 ? 4 : 8                        // where the address starts in sockaddr_in and sockaddr_in6
            func bytes(_ s: UnsafeMutablePointer<sockaddr>) -> [UInt8] {
                [UInt8](UnsafeRawBufferPointer(start: UnsafeRawPointer(s).advanced(by: at), count: a.count))
            }
            let mine = bytes(addr), m = bytes(mask)
            // At least a /16 or a /48: a wider one isn't a home's network.
            guard m[0] == 255, m[1] == 255, a.count == 4 || m[..<6].allSatisfy({ $0 == 255 }) else { continue }
            if zip(zip(mine, a), m).allSatisfy({ ($0.0 ^ $0.1) & $1 == 0 }) { return true }
        }
        return false
    }

    /// The page a browser says it's showing: Musiplex's own come from a file (Android), or from a computer at home.
    /// The apps aren't a page and say nothing.
    static func trusts(origin: String?) -> Bool {
        guard let origin, !origin.isEmpty, origin != "null", origin != "file://" else { return true }
        guard let host = URLComponents(string: origin)?.host?.lowercased().trimmingCharacters(in: ["[", "]"]) else { return false }
        if host == "localhost" || !host.contains(".") && !host.contains(":") || host.hasSuffix(".local") || host.hasSuffix(".ts.net") { return true }
        if let v4 = IPv4Address(host) { return allows([UInt8](v4.rawValue)) }
        if let v6 = IPv6Address(host) { return allows([UInt8](v6.rawValue)) }
        return false
    }
}
