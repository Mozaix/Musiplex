import Foundation
import Network

/// The phone's half of the USB cable link (the Mac's half is Mac/USBLink.swift).
///
/// While the phone is plugged into the Mac, the Mac opens a few idle connections to
/// `devicePort` here, through the cable. This app also listens on its own 127.0.0.1 at the
/// server's ports, so the rest of the app just connects to "127.0.0.1" as if the Mac were
/// right here: each of those connections takes one idle cable connection, sends one byte
/// (1 = web, 2 = live) and the bytes are piped through.
@MainActor
final class USBLink {
    static let shared = USBLink()
    static let host = "127.0.0.1"
    static let devicePort: UInt16 = 27860

    /// Called when the Mac's cable connections first show up (so the app can switch to them).
    var onAvailable: (() -> Void)?
    var available: Bool { !idle.isEmpty }

    private final class Tunnel {
        let conn: NWConnection
        var peer: NWConnection?
        init(_ conn: NWConnection) { self.conn = conn }
    }

    private var idle: [Tunnel] = []
    private var macListener: NWListener?
    private var localListeners: [NWListener] = []

    func start() {
        if macListener == nil {
            macListener = listen(port: Self.devicePort, loopbackOnly: false) { [weak self] in self?.macConnected($0) }
        }
        if localListeners.isEmpty {
            for (port, kind) in [(Net.httpPort, UInt8(1)), (Net.wsPort, UInt8(2))] {
                if let l = listen(port: UInt16(port), loopbackOnly: true, { [weak self] in self?.appConnected($0, kind: kind) }) {
                    localListeners.append(l)
                }
            }
        }
    }

    /// iOS stops listeners while the app is suspended; this starts them again.
    private func restart() {
        macListener?.cancel(); macListener = nil
        localListeners.forEach { $0.cancel() }; localListeners = []
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            self.start()
        }
    }

    private func listen(port: UInt16, loopbackOnly: Bool, _ accept: @escaping @MainActor (NWConnection) -> Void) -> NWListener? {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        if loopbackOnly {
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        }
        let listener: NWListener
        do {
            listener = loopbackOnly ? try NWListener(using: params)
                                    : try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        } catch {
            return nil
        }
        listener.newConnectionHandler = { conn in
            Task { @MainActor in accept(conn) }
        }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed = state { Task { @MainActor in self?.restart() } }
        }
        listener.start(queue: .main)
        return listener
    }

    /// The Mac opened a cable connection: keep it until the app needs one.
    private func macConnected(_ conn: NWConnection) {
        let tunnel = Tunnel(conn)
        let wasEmpty = idle.isEmpty
        idle.append(tunnel)
        conn.start(queue: .main)
        forward(tunnel)
        if wasEmpty { onAvailable?() }
    }

    /// Whatever the Mac sends goes to the app's connection; when the Mac closes, it's gone.
    private func forward(_ tunnel: Tunnel) {
        tunnel.conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self else { return }
                if let data, !data.isEmpty, let peer = tunnel.peer {
                    peer.send(content: data, completion: .contentProcessed { _ in })
                }
                if done || error != nil {
                    self.idle.removeAll { $0 === tunnel }
                    tunnel.conn.cancel()
                    tunnel.peer?.cancel()
                } else {
                    self.forward(tunnel)
                }
            }
        }
    }

    /// Something in this app connected to 127.0.0.1: send it through the cable.
    private func appConnected(_ conn: NWConnection, kind: UInt8) {
        guard !idle.isEmpty else { conn.cancel(); return }
        let tunnel = idle.removeFirst()
        tunnel.peer = conn
        tunnel.conn.send(content: Data([kind]), completion: .contentProcessed { _ in })
        conn.start(queue: .main)
        pump(conn, into: tunnel)
    }

    private func pump(_ conn: NWConnection, into tunnel: Tunnel) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            Task { @MainActor in
                if let data, !data.isEmpty {
                    tunnel.conn.send(content: data, completion: .contentProcessed { _ in })
                }
                if done || error != nil {
                    conn.cancel()
                    tunnel.conn.cancel()
                } else {
                    self?.pump(conn, into: tunnel)
                }
            }
        }
    }
}
