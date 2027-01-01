import Foundation
import Network

/// Whether your phone is home (4.4.1), so the Mac's music pauses when you leave with it, and only then.
///
/// While music plays on this Mac, it knocks on the phone's address on the home Wi‑Fi every 15 seconds. An iPhone
/// answers that by itself, locked and with Musiplex asleep. One missed knock means nothing (Wi‑Fi drops, phones
/// doze): it has to be gone for four minutes in a row, after having been home while this music played.
/// Works the same through Musiplex Online, where the Mac has no connection to the phone of its own.
@MainActor
final class HomeWatch {
    /// The rules, apart from the network, so they can be tested.
    struct Rules {
        static let gone: TimeInterval = 240, knocks = 10
        private struct Phone { var heard: Date?, missed = 0 }
        private var phones: [String: Phone] = [:]
        private var last: Date?
        /// Someone used the Mac's music from a phone. If the phone is out, that's on purpose.
        private var usedAt: Date?

        mutating func used(_ now: Date) { usedAt = now }

        /// The music isn't on here: what was seen before doesn't count for the next time.
        mutating func quiet() { phones = [:]; last = nil; usedAt = nil }

        /// One round of knocking. True: everyone who was home has left.
        mutating func round(_ answers: [String: Bool], _ now: Date) -> Bool {
            // This Mac slept, or was offline: that isn't the phone being away.
            if let l = last, now.timeIntervalSince(l) > 60 { phones = [:] }
            last = now
            for (id, here) in answers {
                if here { phones[id] = Phone(heard: now) } else if phones[id] != nil { phones[id]!.missed += 1 }
            }
            let seen = phones.values.compactMap(\.heard)
            guard let latest = seen.max(), phones.values.allSatisfy({ $0.missed >= Self.knocks }),
                  now.timeIntervalSince(latest) >= Self.gone else { return false }
            phones = [:]                                   // said once, until one of them is home again
            return (usedAt ?? .distantPast) <= latest
        }
    }

    var playsHere: () -> Bool = { false }
    var left: () -> Void = {}
    /// Phones that have been here, and their address on this Wi‑Fi.
    private var addresses = UserDefaults.standard.dictionary(forKey: "homePhones") as? [String: String] ?? [:]
    private var rules = Rules()
    private var timer: Timer?
    private var knocking = false
    private var gone: [String: Task<Void, Never>] = [:]
    private let path = NWPathMonitor()

    func start() {
        path.start(queue: DispatchQueue(label: "musiplex.home", qos: .utility))
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        timer?.tolerance = 2
    }

    /// A phone is on this Wi‑Fi, at this address.
    func seen(_ id: String, at host: String) {
        guard let ip = Self.homeAddress(host), addresses[id] != ip else { return }
        addresses = addresses.filter { $0.value != ip }     // (a phone set up again has a new ID)
        addresses[id] = ip
        UserDefaults.standard.set(addresses, forKey: "homePhones")
    }

    func used() { rules.used(Date()) }

    /// A phone that was here over Bluetooth only went out of reach. It has no address to knock on, so it gets four
    /// minutes to come back.
    func lost(_ id: String) {
        guard addresses[id] == nil, playsHere() else { return }
        gone[id]?.cancel()
        gone[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Rules.gone))
            guard let self, !Task.isCancelled else { return }
            self.gone[id] = nil
            if self.playsHere() { self.left() }
        }
    }

    func back(_ id: String) { gone.removeValue(forKey: id)?.cancel() }

    private func look() {
        guard playsHere(), !addresses.isEmpty else { return rules.quiet() }
        // Only phones on the network this Mac is on now.
        let nets = Set(Server.localIPs().map(Self.net))
        let near = addresses.filter { nets.contains(Self.net($0.value)) }
        guard path.currentPath.status == .satisfied, !near.isEmpty, !knocking else { return }
        knocking = true
        Task {
            var answers: [String: Bool] = [:]
            await withTaskGroup(of: (String, Bool).self) { group in
                for (id, ip) in near { group.addTask { (id, await Self.knock(ip)) } }
                for await (id, here) in group { answers[id] = here }
            }
            knocking = false
            if rules.round(answers, Date()), playsHere() { left() }
        }
    }

    /// A private address on a home network (not Tailscale's, not this Mac's own), as plain numbers.
    nonisolated static func homeAddress(_ host: String) -> String? {
        let ip = (host.split(separator: "%").first.map(String.init) ?? host).replacingOccurrences(of: "::ffff:", with: "")
        let p = ip.split(separator: ".").compactMap { UInt8($0) }
        guard p.count == 4, ip.split(separator: ".").count == 4 else { return nil }
        return p[0] == 10 || p[0] == 192 && p[1] == 168 || p[0] == 172 && (16...31).contains(p[1]) ? ip : nil
    }

    nonisolated private static func net(_ ip: String) -> String { ip.split(separator: ".").prefix(3).joined(separator: ".") }

    /// Knocks on the door every iPhone has (the one for syncing). Any answer counts, "nobody at this door" too.
    nonisolated static func knock(_ ip: String) async -> Bool {
        let conn = NWConnection(host: NWEndpoint.Host(ip), port: 62078, using: .tcp)
        let once = Answer()
        return await withCheckedContinuation { done in
            @Sendable func say(_ here: Bool) {
                guard once.first() else { return }
                conn.stateUpdateHandler = nil
                conn.cancel()
                done.resume(returning: here)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: say(true)
                case .waiting(.posix(.ECONNREFUSED)), .failed(.posix(.ECONNREFUSED)),
                     .waiting(.posix(.ECONNRESET)), .failed(.posix(.ECONNRESET)): say(true)
                case .failed, .cancelled: say(false)
                default: break
                }
            }
            conn.start(queue: .global(qos: .utility))
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { say(false) }
        }
    }

    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func first() -> Bool { lock.withLock { defer { used = true }; return !used } }
    }
}
