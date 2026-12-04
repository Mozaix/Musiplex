import Foundation
import Darwin

/// Lets an iPhone or iPad plugged in with a cable reach this Mac's server, with no Wi‑Fi,
/// Tailscale or Bluetooth at all.
///
/// usbmuxd (the macOS service Finder uses to talk to iPhones over USB) can only open
/// connections *to* a port on the phone, not the other way round. So the Mac keeps a few
/// idle connections open to the Musiplex app on each plugged-in phone. When the phone wants
/// the server it takes one of them and sends one byte saying which port it wants
/// (1 = web, 2 = live). From then on the bytes are piped to this Mac's own server.
final class USBLink: @unchecked Sendable {
    static let shared = USBLink()

    /// The port the phone app listens on for these connections (its own loopback, over USB).
    static let devicePort: UInt16 = 27860
    private static let idlePerPhone = 4

    private let lock = NSLock()
    /// usbmuxd's device id → idle tunnels waiting for the phone.
    private var idle: [Int: Int] = [:]
    private var attached: Set<Int> = []
    private var retrying: Set<Int> = []
    /// Local ports of the connections the tunnels make to this Mac's server, so the server can
    /// tell a plugged-in phone apart from apps on this Mac (which get the no-PIN /local/ routes).
    private var tunnelPorts: Set<UInt16> = []

    private var started = false

    func start() {
        lock.lock(); defer { lock.unlock() }
        guard !started else { return }
        started = true
        Thread.detachNewThread { [self] in watchDevices() }
    }

    func isTunnel(localPort: UInt16) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return tunnelPorts.contains(localPort)
    }

    // MARK: usbmuxd

    /// Follows phones being plugged in and out. Reconnects to usbmuxd if it restarts.
    private func watchDevices() {
        while true {
            if let fd = Self.muxSocket() {
                if Self.send(fd, ["MessageType": "Listen"]) {
                    while let m = Self.read(fd) {
                        guard let type = m["MessageType"] as? String, let id = m["DeviceID"] as? Int else { continue }
                        if type == "Attached" {
                            let props = m["Properties"] as? [String: Any]
                            if props?["ConnectionType"] as? String == "USB" { plugged(id) }
                        } else if type == "Detached" {
                            unplugged(id)
                        }
                    }
                }
                close(fd)
            }
            lock.lock(); let ids = attached; lock.unlock()
            ids.forEach(unplugged)
            sleep(5)
        }
    }

    private func plugged(_ id: Int) {
        lock.lock(); attached.insert(id); lock.unlock()
        topUp(id)
    }

    private func unplugged(_ id: Int) {
        lock.lock(); attached.remove(id); lock.unlock()
    }

    /// Keeps `idlePerPhone` connections waiting on the phone. If the app isn't running
    /// (the phone refuses), tries again every few seconds while it stays plugged in.
    private func topUp(_ id: Int) {
        while true {
            lock.lock()
            let need = attached.contains(id) && (idle[id] ?? 0) < Self.idlePerPhone
            if need { idle[id, default: 0] += 1 }
            lock.unlock()
            guard need else { return }
            guard let fd = Self.connect(device: id, port: Self.devicePort) else {
                lock.lock()
                idle[id, default: 1] -= 1
                let already = retrying.contains(id)
                retrying.insert(id)
                lock.unlock()
                if !already {
                    DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [self] in
                        lock.lock(); retrying.remove(id); lock.unlock()
                        topUp(id)
                    }
                }
                return
            }
            Thread.detachNewThread { [self] in waitForPhone(fd, device: id) }
        }
    }

    /// An idle tunnel: wait for the phone to say which port it wants, then pipe it there.
    private func waitForPhone(_ phone: Int32, device: Int) {
        var kind: UInt8 = 0
        let n = Darwin.read(phone, &kind, 1)
        lock.lock(); idle[device, default: 1] -= 1; lock.unlock()
        topUp(device)
        guard n == 1, kind == 1 || kind == 2,
              let server = Self.connectLocal(port: kind == 1 ? Net.httpPort : Net.wsPort) else {
            close(phone)
            return
        }
        let port = Self.localPort(server)
        lock.lock(); tunnelPorts.insert(port); lock.unlock()
        let group = DispatchGroup()
        for (from, to) in [(phone, server), (server, phone)] {
            group.enter()
            Thread.detachNewThread {
                Self.pump(from, to)
                // Either side finishing ends the whole tunnel.
                shutdown(from, SHUT_RDWR)
                shutdown(to, SHUT_RDWR)
                group.leave()
            }
        }
        group.wait()
        close(phone)
        close(server)
        lock.lock(); tunnelPorts.remove(port); lock.unlock()
    }

    // MARK: sockets

    private static func pump(_ from: Int32, _ to: Int32) {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(from, $0.baseAddress, $0.count) }
            guard n > 0 else { return }
            var sent = 0
            while sent < n {
                let w = buffer.withUnsafeBytes { Darwin.write(to, $0.baseAddress! + sent, n - sent) }
                guard w > 0 else { return }
                sent += w
            }
        }
    }

    private static func noSigPipe(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func muxSocket() -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        noSigPipe(fd)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = "/var/run/usbmuxd"
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: path.utf8.prefix(raw.count - 1))
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if ok != 0 { close(fd); return nil }
        return fd
    }

    /// Opens a raw connection to `port` on the phone, through usbmuxd.
    private static func connect(device: Int, port: UInt16) -> Int32? {
        guard let fd = muxSocket() else { return nil }
        let request: [String: Any] = ["MessageType": "Connect", "DeviceID": device,
                                      "PortNumber": Int(port.bigEndian)]
        guard send(fd, request), let reply = read(fd), reply["Number"] as? Int == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    private static func connectLocal(port: Int) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        noSigPipe(fd)
        var on: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if ok != 0 { close(fd); return nil }
        return fd
    }

    private static func localPort(_ fd: Int32) -> UInt16 {
        var addr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        return UInt16(bigEndian: addr.sin_port)
    }

    /// usbmuxd messages: a 16-byte header (length, version 1, type 8 = plist, tag) and an XML plist.
    private static func send(_ fd: Int32, _ message: [String: Any]) -> Bool {
        var m = message
        m["ClientVersionString"] = "Musiplex"
        m["ProgName"] = "Musiplex"
        guard let body = try? PropertyListSerialization.data(fromPropertyList: m, format: .xml, options: 0) else { return false }
        var packet = Data()
        for v in [UInt32(16 + body.count), 1, 8, 1] {
            withUnsafeBytes(of: v.littleEndian) { packet.append(contentsOf: $0) }
        }
        packet.append(body)
        return packet.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, packet.count) } == packet.count
    }

    private static func read(_ fd: Int32) -> [String: Any]? {
        guard let head = readExactly(fd, 16) else { return nil }
        let length = head.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard length >= 16, length < 1 << 20, let body = readExactly(fd, length - 16) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: body, format: nil)) as? [String: Any]
    }

    private static func readExactly(_ fd: Int32, _ count: Int) -> Data? {
        var data = Data(count: count)
        var got = 0
        while got < count {
            let n = data.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + got, count - got) }
            guard n > 0 else { return nil }
            got += n
        }
        return data
    }
}
