import Foundation
import MultipeerConnectivity

/// Finds the Mac over Bluetooth / peer-to-peer Wi‑Fi (MultipeerConnectivity)
/// for when there's no shared network. Messages are the same JSON as the
/// Wi‑Fi link; files arrive as Multipeer resources.
final class NearbyClient: NSObject, MCSessionDelegate, MCNearbyServiceBrowserDelegate, @unchecked Sendable {
    private let peerID: MCPeerID
    private let session: MCSession
    /// The search that's on now. Never started twice: Apple's code crashes now and then when a search that was
    /// stopped is started again, and that closed Musiplex whenever the network came and went (4.4.1).
    private var browser: MCNearbyServiceBrowser?
    private var found: MCPeerID?
    private var mac: MCPeerID?
    private var inviting = false
    private var progressObservers: [String: NSKeyValueObservation] = [:]

    @MainActor var onFound: (() -> Void)?
    @MainActor var onConnect: (() -> Void)?
    @MainActor var onDisconnect: (() -> Void)?
    @MainActor var onData: ((Data) -> Void)?
    @MainActor var onProgress: ((String, Double) -> Void)?
    /// (resource name, local file you now own, or nil on failure)
    @MainActor var onResource: ((String, URL?) -> Void)?

    init(name: String) {
        peerID = MCPeerID(displayName: name)
        session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        super.init()
        session.delegate = self
        setBrowsing(true)
    }

    private var browsing = false

    /// Scanning keeps Bluetooth and peer-to-peer Wi‑Fi busy (which can make
    /// streaming stutter), so it only runs while it might be needed.
    func setBrowsing(_ on: Bool) {
        guard on != browsing else { return }
        browsing = on
        pause = 10
        if on { scan() } else { stopScan() }
    }

    private func stopScan() {
        browser?.delegate = nil
        browser?.stopBrowsingForPeers()
        browser = nil
        found = nil
    }

    private func scan() {
        stopScan()
        let new = MCNearbyServiceBrowser(peer: peerID, serviceType: Net.nearbyService)
        new.delegate = self
        browser = new
        new.startBrowsingForPeers()
        failures = 0
        lastScan = Date()
    }

    // Keeps trying until it's connected (or told to stop), not just once: asks the Mac
    // again every few seconds, and restarts the scan when the Mac hasn't been seen for
    // a while or keeps saying no (a Mac that restarted can leave a stale entry behind).
    private var wanted = false
    private var retry: Timer?
    private var lastScan = Date.distantPast
    private var failures = 0
    /// Seconds until the next fresh scan when no Mac shows up: longer each time, up to a minute.
    private var pause = 10.0

    private func startRetrying() {
        DispatchQueue.main.async { [self] in
            guard retry == nil else { return }
            retry = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.attempt() }
        }
    }

    private func stopRetrying() {
        DispatchQueue.main.async { [self] in
            retry?.invalidate()
            retry = nil
        }
    }

    private func restartScan() {
        guard browsing else { return }
        pause = min(pause * 2, 60)
        scan()
    }

    private func attempt() {
        guard wanted, mac == nil, !inviting else { return }
        guard let found else {
            if Date().timeIntervalSince(lastScan) > pause { restartScan() }
            return
        }
        if failures >= 3 { return restartScan() }
        inviting = true
        browser?.invitePeer(found, to: session, withContext: nil, timeout: 10)
    }

    var hasMacNearby: Bool { found != nil }
    var isConnected: Bool { mac != nil }

    func connect() {
        wanted = true
        guard mac == nil else { return }
        startRetrying()
        attempt()
    }

    func disconnect() {
        wanted = false
        stopRetrying()
        session.disconnect()
        mac = nil
        inviting = false
    }

    func send(_ data: Data) {
        guard let mac else { return }
        try? session.send(data, toPeers: [mac], with: .reliable)
    }

    // MARK: Browser

    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        guard browser === self.browser else { return }
        found = peerID
        failures = 0
        pause = 10
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onFound?() } }
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        if browser === self.browser, found == peerID { found = nil }
    }

    // MARK: Session

    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        switch state {
        case .connected:
            mac = peerID
            inviting = false
            failures = 0
            stopRetrying()
            DispatchQueue.main.async { MainActor.assumeIsolated { self.onConnect?() } }
        case .notConnected:
            let wasConnected = mac == peerID
            if wasConnected { mac = nil } else if inviting { failures += 1 }
            inviting = false
            // Still wanted (a standby link that dropped, or an ask that failed): keep at it.
            if wanted { startRetrying() }
            if wasConnected { DispatchQueue.main.async { MainActor.assumeIsolated { self.onDisconnect?() } } }
        default:
            break
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onData?(data) } }
    }

    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID,
                 with progress: Progress) {
        guard resourceName.hasPrefix("file|") else { return }
        var last = 0.0
        progressObservers[resourceName] = progress.observe(\.fractionCompleted) { [weak self] p, _ in
            let value = p.fractionCompleted
            guard value - last > 0.04 else { return }
            last = value
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.onProgress?(resourceName, value) } }
        }
    }

    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID,
                 at localURL: URL?, withError error: Error?) {
        progressObservers[resourceName] = nil
        // The temporary file is deleted when this returns, so move it first.
        var owned: URL?
        if error == nil, let localURL {
            let target = FileManager.default.temporaryDirectory.appendingPathComponent("nearby-\(UUID().uuidString)")
            if (try? FileManager.default.moveItem(at: localURL, to: target)) != nil { owned = target }
        }
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onResource?(resourceName, owned) } }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
}
