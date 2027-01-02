import Foundation
import Observation
import SwiftUI

/// Puts Musiplex on your iPhone or iPad and renews it, with one button (4.2).
///
/// With a free Apple account, an app you build yourself works for 7 days. This does what you'd do in Xcode by
/// hand: it asks Apple for a fresh certificate profile, builds the iPhone app and installs it over the old one,
/// so your downloads and sign-in stay. Everything runs on this Mac with your own Xcode and Apple account;
/// Musiplex never sees your Apple password. The source is the newest version on Musiplex's GitHub page.
///
/// Each iPhone and iPad gets its own build, and its own date (4.4). A free account's certificate profile lists the
/// devices it's for, and Xcode only adds a new one when it builds for that very device: before, an iPad that Apple
/// hadn't heard of turned down an app that built just fine.
@MainActor @Observable
final class PhoneInstaller {
    static let shared = PhoneInstaller()

    struct Device: Identifiable, Hashable {
        let id: String, name: String, model: String
        let reachable: Bool
        var version: String? = nil                  // of the Musiplex that's on it (nil: none, or it didn't say)
        var kind: String { model.hasPrefix("iPad") ? "ipad" : "iphone" }
        var symbol: String { kind == "ipad" ? "ipad" : "iphone.gen3" }
    }
    /// What this Mac knows about a device it put Musiplex on.
    struct Record: Codable { var name: String, kind: String, ends: Date }
    struct Problem: Equatable { var text: String; var link: URL? }

    private(set) var devices: [Device] = []
    private(set) var step: String?                  // what it's doing now; nil = nothing
    private(set) var started = Date()               // …since when
    private(set) var problem: Problem?
    private(set) var done: String?
    private(set) var working: String?               // the device it's on
    /// When the app on each device stops opening.
    private(set) var records: [String: Record] = UserDefaults.standard.data(forKey: "phoneAppRecords")
        .flatMap { try? JSONDecoder().decode([String: Record].self, from: $0) } ?? [:] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(records), forKey: "phoneAppRecords") }
    }
    /// Renews by itself in its last two days, when the device is near and not playing.
    var automatic: Bool = UserDefaults.standard.bool(forKey: "phoneAppAutomatic") {
        didSet {
            UserDefaults.standard.set(automatic, forKey: "phoneAppAutomatic")
            if automatic { lastTry = .distantPast }
        }
    }
    @ObservationIgnored private var lastTry = Date.distantPast
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var job: Task<Void, Never>?

    var running: Bool { step != nil }

    /// Devices found now, and ones it put Musiplex on before that aren't around.
    var shown: [Device] {
        devices + records.filter { r in !devices.contains { $0.id == r.key } }
            .map { Device(id: $0.key, name: $0.value.name, model: $0.value.kind == "ipad" ? "iPad" : "iPhone", reachable: false) }
            .sorted { $0.name < $1.name }
    }

    func daysLeft(_ id: String) -> Int? { records[id].map { Int(floor($0.ends.timeIntervalSinceNow / 86400)) } }

    /// The one that stops first, once it's in its last two days.
    var urgent: (id: String, record: Record)? {
        records.filter { $0.value.ends.timeIntervalSinceNow < 2 * 86400 }.min { $0.value.ends < $1.value.ends }.map { ($0.key, $0.value) }
    }

    /// "Works until Sunday, January 3 (6 days left)".
    func line(_ device: Device) -> String {
        guard let r = records[device.id], let d = daysLeft(device.id) else {
            return device.version.map { "Has Musiplex \($0), not installed from here yet" }
                ?? (device.reachable ? "Musiplex isn't on it yet" : "Not reachable")
        }
        if r.ends < Date() { return "Expired. Refresh it to open it again." }
        let day = r.ends.formatted(.dateTime.weekday(.wide).month(.wide).day())
        return "Works until \(day) (\(d < 1 ? "less than a day" : d == 1 ? "1 day" : "\(d) days") left)"
    }

    // MARK: looking

    /// Looks for devices. Asked twice at once, both wait for the same answer.
    func look() async {
        if let search { return await search.value }
        let t = Task {
            if let found = await Tools.devices() { devices = found }
        }
        search = t
        await t.value
        search = nil
    }

    /// The iPhone app says when it ends as it connects. Apps don't know their device's real ID, so this counts
    /// only when there's just one iPhone (or iPad) it can be.
    func reported(_ date: Date, kind: String) {
        let could = records.filter { $0.value.kind == kind }
        if !running, could.count == 1, let id = could.keys.first { records[id]?.ends = date }
    }

    /// Called now and then; `quiet` is false while music plays (installing closes the app there).
    func automaticCheck(quiet: Bool) {
        guard automatic, quiet, !running, Date().timeIntervalSince(lastTry) > 3600 else { return }
        lastTry = Date()
        Task {
            await look()
            // Ones in their last two days, and ones that have Musiplex from somewhere else (nobody knows when it ends).
            let due = devices.filter { d in
                guard d.reachable else { return false }
                return records[d.id].map { $0.ends.timeIntervalSinceNow < 2 * 86400 } ?? (d.version != nil)
            }
            if !due.isEmpty { refresh(due.map(\.id)) }
        }
    }

    // MARK: the button

    func stop() { job?.cancel() }

    func refresh(_ ids: [String]) {
        guard !running else { return }
        problem = nil; done = nil
        say("Checking Xcode and your Apple account…")
        job = Task {
            var fine: [String] = [], wrong: [String] = []
            do {
                guard let xcode = await Tools.xcode() else {
                    throw Stop("This needs Xcode, Apple's free app for building apps. Install it from the App Store, open it once, then press the button again.",
                               URL(string: "https://apps.apple.com/app/xcode/id497799835"))
                }
                guard let team = await Tools.team() else {
                    throw Stop("Sign in to your Apple account in Xcode first: Xcode › Settings › Accounts › + (a free account is fine). Then press the button again.")
                }
                say("Looking for your iPhone and iPad…")
                await look()
                say("Getting the newest Musiplex…")
                let has = devices.filter { ids.contains($0.id) }.compactMap(\.version).max { UpdatesCard.newer($1, than: $0) }
                let source = try await Tools.source(atLeast: has)
                for id in ids {
                    let name = shown.first { $0.id == id }?.name ?? "The device"
                    do {
                        guard let device = devices.first(where: { $0.id == id }), device.reachable else {
                            throw Stop("\(name) isn't reachable. Unlock it and bring it onto the same Wi‑Fi as this Mac, or plug it in.")
                        }
                        working = id
                        try await one(device, source, team, xcode)
                        fine.append(name)
                    } catch let stop as Stop where ids.count > 1 {
                        wrong.append(stop.text)
                    }
                }
                if !wrong.isEmpty { throw Stop(wrong.joined(separator: "\n")) }
            } catch is CancellationError {
                problem = Problem(text: "Stopped.")
            } catch let stop as Stop {
                problem = Problem(text: stop.text, link: stop.link)
            } catch {
                problem = Problem(text: error.localizedDescription)
            }
            if !fine.isEmpty { done = "Musiplex on \(fine.joined(separator: " and ")) is refreshed." }
            step = nil; working = nil; job = nil
        }
    }

    private func say(_ what: String) { step = what; started = Date() }

    private func one(_ device: Device, _ source: URL, _ team: String, _ xcode: URL) async throws {
        say("Building Musiplex for \(device.name) with a fresh certificate. The first time takes a few minutes…")
        let app = try await Tools.build(source, for: device, team: team, xcode: xcode) { [weak self] what in
            Task { @MainActor in if self?.step?.hasPrefix("Building") == true { self?.step = "Building Musiplex for \(device.name): \(what)…" } }
        }
        say("Installing on \(device.name). Keep it unlocked…")
        try await Tools.install(app, on: device, xcode: xcode)
        guard let ends = AppExpiry.of(app) else { return }
        records[device.id] = Record(name: device.name, kind: device.kind, ends: ends)
        if let i = devices.firstIndex(where: { $0.id == device.id }) {
            devices[i].version = await Tools.version(on: device.id, xcode: xcode) ?? devices[i].version
        }
    }

    struct Stop: Error {
        let text: String, link: URL?
        init(_ text: String, _ link: URL? = nil) { self.text = text; self.link = link }
    }
}

/// The steps, off the main thread.
private enum Tools {
    typealias Stop = PhoneInstaller.Stop
    static let bundle = "com.musiplex.remote"
    static var fm: FileManager { .default }
    static var support: URL { fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Musiplex/PhoneApp") }
    static var caches: URL { fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Musiplex/PhoneApp") }

    /// Runs a program and answers its exit code and what it said. No shell: nothing in a name or path is run.
    ///
    /// What it says goes to a file, not a pipe: Xcode leaves helpers running that hold on to a pipe, and waiting for
    /// that to close is waiting forever (4.4). `limit` ends one that got stuck (code 124).
    static func run(_ tool: String, _ args: [String], in folder: URL? = nil, xcode: URL? = nil, limit: TimeInterval = 60,
                    log: URL? = nil, heard: (@Sendable (String) -> Void)? = nil) async -> (code: Int32, text: String) {
        let work = Task.detached(priority: .userInitiated) { () -> (Int32, String) in
            let p = Process()
            let out = log ?? fm.temporaryDirectory.appendingPathComponent("musiplex-run-\(UUID().uuidString).log")
            fm.createFile(atPath: out.path, contents: nil, attributes: [.posixPermissions: 0o600])
            guard let writing = try? FileHandle(forWritingTo: out), let reading = try? FileHandle(forReadingFrom: out) else { return (127, "") }
            defer {
                try? writing.close(); try? reading.close()
                if log == nil { try? fm.removeItem(at: out) }
            }
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            if let folder { p.currentDirectoryURL = folder }
            if let xcode {
                var env = ProcessInfo.processInfo.environment
                env["DEVELOPER_DIR"] = xcode.path
                p.environment = env
            }
            p.standardOutput = writing
            p.standardError = writing
            p.standardInput = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return (127, "") }
            var said = Data(), told = 0
            let start = Date()
            var late = false, asked: Date?
            while p.isRunning {
                try? await Task.sleep(for: .milliseconds(200))
                if Task.isCancelled { usleep(100_000) }           // (a cancelled task doesn't sleep)
                if let heard {
                    said.append((try? reading.readToEnd()) ?? Data())
                    if let end = said.lastIndex(of: 10), end > told {
                        heard(String(decoding: said[told..<end], as: UTF8.self))
                        told = end + 1
                    }
                }
                if asked == nil, Task.isCancelled || Date().timeIntervalSince(start) > limit {
                    late = true; asked = Date(); p.terminate()
                } else if let a = asked, Date().timeIntervalSince(a) > 5 {
                    kill(p.processIdentifier, SIGKILL)
                }
            }
            said.append((try? reading.readToEnd()) ?? Data())
            return (late ? 124 : p.terminationStatus, String(decoding: said, as: UTF8.self))
        }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    static func xcode() async -> URL? {
        let picked = await run("/usr/bin/xcode-select", ["-p"]).text.trimmingCharacters(in: .whitespacesAndNewlines)
        // (The command line tools alone can't build iPhone apps.)
        return [picked, "/Applications/Xcode.app/Contents/Developer", "/Applications/Xcode-beta.app/Contents/Developer"]
            .first { fm.isExecutableFile(atPath: $0 + "/usr/bin/xcodebuild") && fm.fileExists(atPath: $0 + "/Platforms/iPhoneOS.platform") }
            .map { URL(fileURLWithPath: $0) }
    }

    /// The Apple account's team that Xcode used last, else its first.
    static func team() async -> String? {
        let all = UserDefaults(suiteName: "com.apple.dt.Xcode")
        var ids: [String] = []
        for key in ["IDEProvisioningTeamByIdentifier", "IDEProvisioningTeams"] {
            for (_, value) in all?.dictionary(forKey: key) ?? [:] {
                for team in value as? [[String: Any]] ?? [] { if let id = team["teamID"] as? String { ids.append(id) } }
            }
        }
        if let last = all?.string(forKey: "IDEProvisioningTeamManagerLastSelectedTeamID"), ids.contains(last) { return last }
        return ids.sorted().first
    }

    static func devices() async -> [PhoneInstaller.Device]? {
        guard let xcode = await xcode() else { return nil }
        let out = fm.temporaryDirectory.appendingPathComponent("musiplex-devices-\(UUID().uuidString).json")
        defer { try? fm.removeItem(at: out) }
        _ = await run("/usr/bin/xcrun", ["devicectl", "list", "devices", "--timeout", "10", "--json-output", out.path], xcode: xcode, limit: 30)
        guard let data = try? Data(contentsOf: out), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = (json["result"] as? [String: Any])?["devices"] as? [[String: Any]] else { return nil }
        let found = list.compactMap { d -> PhoneInstaller.Device? in
            let hard = d["hardwareProperties"] as? [String: Any] ?? [:], link = d["connectionProperties"] as? [String: Any] ?? [:]
            guard hard["platform"] as? String == "iOS", hard["reality"] as? String == "physical", let id = hard["udid"] as? String else { return nil }
            let name = (d["deviceProperties"] as? [String: Any])?["name"] as? String ?? "iPhone"
            return .init(id: id, name: name, model: hard["marketingName"] as? String ?? "",
                         reachable: link["pairingState"] as? String == "paired" && link["tunnelState"] as? String != "unavailable")
        }
        // Which Musiplex is on each, all asked at once.
        return await withTaskGroup(of: (String, String?).self) { group in
            for d in found where d.reachable { group.addTask { (d.id, await version(on: d.id, xcode: xcode)) } }
            var has: [String: String] = [:]
            for await (id, v) in group { has[id] = v }
            return found.map { d in var d = d; d.version = has[d.id]; return d }
        }
    }

    /// The version of Musiplex on a device (nil: it isn't there, or the device didn't answer).
    static func version(on id: String, xcode: URL) async -> String? {
        let out = fm.temporaryDirectory.appendingPathComponent("musiplex-apps-\(UUID().uuidString).json")
        defer { try? fm.removeItem(at: out) }
        _ = await run("/usr/bin/xcrun", ["devicectl", "device", "info", "apps", "--device", id, "--bundle-id",
                                         UserDefaults.standard.string(forKey: "phoneAppID") ?? bundle,
                                         "--timeout", "15", "--json-output", out.path], xcode: xcode, limit: 25)
        guard let data = try? Data(contentsOf: out), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let apps = (json["result"] as? [String: Any])?["apps"] as? [[String: Any]] else { return nil }
        return apps.first?["version"] as? String
    }

    /// The newest version's source from GitHub (4.4.1; before, this Mac's own version, so a Mac that wasn't updated
    /// put an old Musiplex on the phone). Without GitHub, the newest one already here. Never one older than what's on
    /// the device (`atLeast`). (A developer can point `phoneAppSource` at their own copy.)
    static func source(atLeast: String?) async throws -> URL {
        if let own = UserDefaults.standard.string(forKey: "phoneAppSource") {
            let folder = URL(fileURLWithPath: (own as NSString).expandingTildeInPath)
            if fm.fileExists(atPath: folder.appendingPathComponent("Musiplex.xcodeproj").path) { return folder }
        }
        let mine = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let here = ((try? fm.contentsOfDirectory(atPath: support.path)) ?? []).filter { $0.hasPrefix("Musiplex-") }.map { String($0.dropFirst(9)) }
        let latest = await newest()
        let tries = versions(newest: latest, mine: mine, here: here, atLeast: atLeast)
        for version in tries { if let folder = await download(version) { return folder } }
        // Before 4.5 this said to check the internet, which was fine.
        if let latest, let atLeast, UpdatesCard.newer(atLeast, than: latest) {
            throw Stop("The device has Musiplex \(atLeast), which isn't on GitHub yet (the newest there is \(latest)). It can be refreshed once \(atLeast) is published.")
        }
        throw Stop("Couldn't download Musiplex's source from GitHub. Check the internet connection and try again.")
    }

    /// Which versions to try, best first.
    static func versions(newest: String?, mine: String, here: [String], atLeast: String?) -> [String] {
        let real = ([newest, mine].compactMap { $0 } + here).filter { $0.range(of: #"^[0-9]+(\.[0-9]+)*$"#, options: .regularExpression) != nil }
        return Set(real).filter { v in atLeast.map { !UpdatesCard.newer($0, than: v) } ?? true }.sorted { UpdatesCard.newer($0, than: $1) }
    }

    /// The newest release's version (nil: GitHub didn't answer).
    static func newest() async -> String? {
        var ask = URLRequest(url: URL(string: "https://api.github.com/repos/Mozaix/Musiplex/releases/latest")!, timeoutInterval: 15)
        ask.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        ask.setValue("Musiplex-Updater", forHTTPHeaderField: "User-Agent")
        guard let (data, answer) = try? await URLSession.shared.data(for: ask), (answer as? HTTPURLResponse)?.statusCode == 200,
              let release = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let tag = release["tag_name"] as? String,
              tag.hasPrefix("v") else { return nil }
        return String(tag.dropFirst())
    }

    /// One version's source, kept until the next one. Nil: there's no such version, or no internet.
    static func download(_ version: String) async -> URL? {
        let home = support.appendingPathComponent("Musiplex-\(version)")
        if fm.fileExists(atPath: home.appendingPathComponent("Musiplex.xcodeproj").path) { return home }
        guard let url = URL(string: "https://github.com/Mozaix/Musiplex/archive/refs/tags/v\(version).tar.gz"),
              let (file, answer) = try? await URLSession.shared.download(from: url) else { return nil }
        defer { try? fm.removeItem(at: file) }
        // Unpacked on the side first, so a broken download doesn't cost the one that's here.
        let fresh = support.deletingLastPathComponent().appendingPathComponent("PhoneApp-new")
        try? fm.removeItem(at: fresh)
        defer { try? fm.removeItem(at: fresh) }
        guard (answer as? HTTPURLResponse)?.statusCode == 200, (try? fm.createDirectory(at: fresh, withIntermediateDirectories: true)) != nil,
              await run("/usr/bin/tar", ["xzf", file.path, "-C", fresh.path]).code == 0,
              fm.fileExists(atPath: fresh.appendingPathComponent("Musiplex-\(version)/Musiplex.xcodeproj").path) else { return nil }
        try? fm.removeItem(at: support)                  // older versions' source
        return (try? fm.moveItem(at: fresh, to: support)) == nil ? nil : home
    }

    // MARK: certificate profiles

    static var profileFolders: [URL] {
        let lib = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return [lib.appendingPathComponent("Developer/Xcode/UserData/Provisioning Profiles"),
                lib.appendingPathComponent("MobileDevice/Provisioning Profiles")]
    }

    static func ours() -> [(file: URL, free: Bool, ends: Date)] {
        profileFolders.flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .compactMap { f in AppExpiry.read(f).flatMap { $0.app == bundle || $0.app.hasPrefix(bundle + ".") ? (f, $0.free, $0.ends) : nil } }
    }

    // MARK: building

    static func build(_ source: URL, for device: PhoneInstaller.Device, team: String, xcode: URL,
                      heard: @escaping @Sendable (String) -> Void) async throws -> URL {
        // Xcode keeps using a profile until it ends, so the old ones step aside for a fresh 7 days. They come back
        // if anything goes wrong.
        let aside = caches.appendingPathComponent("old-profiles-\(UUID().uuidString)")
        try fm.createDirectory(at: aside, withIntermediateDirectories: true)
        var moved: [(from: URL, to: URL)] = []
        for p in ours() where p.free {
            let to = aside.appendingPathComponent(p.file.lastPathComponent)
            if (try? fm.moveItem(at: p.file, to: to)) != nil { moved.append((p.file, to)) }
        }
        var worked = false
        defer {
            if !worked { for m in moved where !fm.fileExists(atPath: m.from.path) { try? fm.moveItem(at: m.to, to: m.from) } }
            try? fm.removeItem(at: aside)
        }
        // An app's ID can belong to one Apple account only, so other people's gets their team's ID at the end.
        let mine = UserDefaults.standard.string(forKey: "phoneAppID") ?? bundle
        var log = ""
        let words = Phases(heard)
        for id in mine == bundle ? [bundle, "\(bundle).\(team.lowercased())"] : [mine] {
            let got = await run(xcode.appendingPathComponent("usr/bin/xcodebuild").path, [
                "-project", "Musiplex.xcodeproj", "-scheme", "MusiplexRemote", "-configuration", "Release",
                "-destination", "id=\(device.id)", "-destination-timeout", "60", "-derivedDataPath", caches.appendingPathComponent("Build").path,
                "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration",
                "DEVELOPMENT_TEAM=\(team)", "MUSIPLEX_PHONE_ID=\(id)", "build"], in: source, xcode: xcode, limit: 1500,
                log: caches.appendingPathComponent("last-build.log"), heard: { words.hear($0) })
            log = got.text
            try Task.checkCancellation()
            if got.code == 124 {
                throw Stop(log.suffix(3000).contains("CodeSign ")
                    ? "Xcode was waiting to use your signing key. Unlock this Mac, press the button again, and choose Always Allow when macOS asks."
                    : "Xcode didn't finish in 25 minutes, so it was stopped. Open Xcode once, let it finish what it's doing, then press the button again.")
            }
            let app = caches.appendingPathComponent("Build/Build/Products/Release-iphoneos/MusiplexRemote.app")
            if got.code == 0, fm.fileExists(atPath: app.path) {
                guard covers(app, device.id) else {
                    throw Stop("Apple's certificate for the app doesn't include \(device.name) yet. Plug it in, open Xcode › Window › Devices and Simulators once, then press the button again.")
                }
                worked = true
                UserDefaults.standard.set(id, forKey: "phoneAppID")
                return app
            }
            if !log.contains("cannot be registered to your development team"), !log.contains("is not available") { break }
        }
        throw Stop(why(log))
    }

    /// The app's certificate profile names this device (or everyone's: a paid account's in-house one).
    static func covers(_ app: URL, _ id: String) -> Bool {
        guard let list = AppExpiry.devices(app.appendingPathComponent("embedded.mobileprovision")) else { return true }
        return list.contains(id)
    }

    /// Xcode's long log, as a few words about where it is.
    final class Phases: @unchecked Sendable {                      // (used from one task only)
        private let tell: @Sendable (String) -> Void
        private var last = ""
        init(_ tell: @escaping @Sendable (String) -> Void) { self.tell = tell }
        func hear(_ text: String) {
            for line in text.split(separator: "\n").reversed() {
                let now = line.hasPrefix("CodeSign ") ? "signing it (if macOS asks about your key, choose Always Allow)"
                    : line.hasPrefix("SwiftCompile") || line.hasPrefix("CompileSwift") || line.hasPrefix("SwiftDriver") ? "compiling"
                    : line.hasPrefix("CompileAssetCatalog") ? "icons and pictures" : line.hasPrefix("Ld ") ? "putting it together" : ""
                guard !now.isEmpty else { continue }
                if now != last { last = now; tell(now) }
                return
            }
        }
    }

    /// Xcode's reason, in plain words where we know it.
    static func why(_ log: String) -> String {
        let has = { (s: String) in log.range(of: s, options: .caseInsensitive) != nil }
        if has("No Accounts") || has("No Account for Team") || has("session has expired") || has("Unable to log in") {
            return "Xcode needs you to sign in to your Apple account again: Xcode › Settings › Accounts. Then press the button again."
        }
        if has("Unable to find a destination") || has("Timed out waiting for all destinations") || has("is not available because") {
            return "Xcode couldn't reach the device. Unlock it, plug it in with a cable, wait a moment, then press the button again."
        }
        if has("license") && has("agree") { return "Open Xcode once and accept its license, then press the button again." }
        if has("is not installed") && has("platform") || has("iOS") && has("download") && has("Components") {
            return "Xcode is missing its iOS part: Xcode › Settings › Components › iOS › Get. Then press the button again."
        }
        if has("maximum number of") { return "Your free Apple account has reached its limit of new apps this week. Try again in a few days." }
        if has("errSecInternalComponent") || has("User interaction is not allowed") {
            return "macOS didn't let Xcode use your signing key. Unlock this Mac, press the button again, and choose Always Allow if it asks."
        }
        let first = log.split(separator: "\n").first { $0.contains("error:") }.map { String($0.split(separator: "error:", maxSplits: 1).last ?? $0) }
        return "Xcode couldn't build the iPhone app." + (first.map { " It said: " + $0.trimmingCharacters(in: .whitespaces) } ?? "")
    }

    static func install(_ app: URL, on device: PhoneInstaller.Device, xcode: URL) async throws {
        var text = ""
        for go in 1...3 {                                   // one that's just waking up often drops the first try
            let got = await run("/usr/bin/xcrun", ["devicectl", "device", "install", "app", "--timeout", "180", "--device", device.id, app.path],
                                xcode: xcode, limit: 200)
            try Task.checkCancellation()
            if got.code == 0 { return }
            text = got.text
            let has = { (s: String) in text.range(of: s, options: .caseInsensitive) != nil }
            if has("Developer Mode") { throw Stop("Turn on Developer Mode on \(device.name): Settings › Privacy & Security › Developer Mode. Then press the button again.") }
            if has("maximum") && has("app") { throw Stop("A free Apple account can have three of its own apps on an iPhone. Remove one, then press the button again.") }
            if has("0xe8008012") { throw Stop("Apple's certificate for the app doesn't include \(device.name) yet. Plug it in, open Xcode › Window › Devices and Simulators once, then press the button again.") }
            if has("is locked") || has("device was locked") { throw Stop("\(device.name) is locked. Unlock it and press the button again.") }
            if got.code == 124 { break }
            if go < 3 { try await Task.sleep(for: .seconds(8)) }
        }
        // Its own words: the last reason is the real one, the first only says that installing failed.
        let reason = text.split(separator: "\n").last { $0.contains("NSLocalizedFailureReason") || $0.contains("NSLocalizedDescription") || $0.contains("ERROR:") }
            .map { String($0.split(whereSeparator: { "=:".contains($0) }).dropFirst().joined(separator: ":")).trimmingCharacters(in: .whitespaces) }
        throw Stop("The app was built, but \(device.name) didn't take it. Unlock it, keep it near this Mac or plug it in, and press the button again."
                   + (reason.map { " It said: \($0)" } ?? ""))
    }
}

/// Settings › iPhone App.
struct PhoneAppCard: View {
    @State private var phone = PhoneInstaller.shared
    @State private var guide = false
    @State private var looking = false

    private func search() {
        looking = true
        Task { await phone.look(); looking = false }
    }

    var body: some View {
        SettingsCard(title: "iPhone & iPad App", symbol: "iphone.gen3") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(phone.shown) { device in
                    HStack(spacing: 10) {
                        Image(systemName: device.symbol).foregroundStyle(Theme.accent).frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(device.name + (device.version.map { "  ·  Musiplex \($0)" } ?? "")).font(.callout.weight(.semibold))
                            Text(phone.line(device)).font(.caption)
                                .foregroundStyle((phone.daysLeft(device.id) ?? 9) < 2 ? Theme.accent : Theme.dim)
                        }
                        Spacer()
                        if phone.working == device.id { ProgressView().controlSize(.small) }
                        Button(phone.records[device.id] == nil && device.version == nil ? "Install" : "Refresh for 7 More Days") { phone.refresh([device.id]) }
                            .disabled(phone.running || !device.reachable)
                            .help(device.reachable ? "" : "Unlock it and bring it onto the same Wi‑Fi, or plug it in")
                    }
                }
                HStack(spacing: 10) {
                    if phone.shown.isEmpty {
                        Text(looking ? "Looking for your iPhone and iPad…" : "No iPhone or iPad found. Connect it with a cable once, unlock it, tap Trust, and turn on Developer Mode in its Settings › Privacy & Security.")
                            .font(.callout).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    }
                    if phone.devices.filter(\.reachable).count > 1 {
                        Button { phone.refresh(phone.devices.filter(\.reachable).map(\.id)) } label: { Label("Refresh All", systemImage: "arrow.clockwise") }
                            .buttonStyle(.borderedProminent).tint(Theme.accent).disabled(phone.running)
                    }
                    Button { search() } label: { Label("Look Again", systemImage: "magnifyingglass") }.disabled(looking || phone.running)
                }
                PhoneInstallProgress()
                Button { guide = true } label: { Label("First time? Show me how", systemImage: "list.number") }
                    .buttonStyle(.link).tint(Theme.accent)
                    .sheet(isPresented: $guide) { PhoneInstallGuide { guide = false } }
                Toggle("Refresh by itself in the last two days, when the device is near and nothing is playing", isOn: $phone.automatic)
                    .toggleStyle(BouncySwitch())
                Text("Apps you put on an iPhone or iPad with a free Apple account stop opening after 7 days. This renews Musiplex and updates it to the newest version. Your downloads and sign-in stay; Musiplex there closes for a moment. It uses Xcode and the Apple account you signed in to there.")
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { if !phone.running { search() } }
    }
}

/// How to put Musiplex on an iPhone from this Mac, from nothing: six steps once, then one button.
struct PhoneInstallGuide: View {
    let close: () -> Void
    private struct Step { let title: String, text: String; var button: String? = nil; var url: String? = nil }
    private let steps = [
        Step(title: "Get Xcode", text: "Apple's free app that builds apps for iPhone. It's a big download, so give it time. Open it once, accept Apple's terms and let it install iOS when it asks (or later: Xcode › Settings › Components).",
             button: "Open the App Store", url: "macappstore://apps.apple.com/app/id497799835"),
        Step(title: "Sign in to Xcode", text: "Xcode › Settings › Accounts › + › Apple ID. Your normal Apple account is fine and it's free. It doesn't have to be the one on the iPhone."),
        Step(title: "Connect the iPhone", text: "Plug it into this Mac with a cable, unlock it, and tap Trust when it asks. You need the cable only this once: after that the same Wi‑Fi is enough."),
        Step(title: "Turn on Developer Mode", text: "On the iPhone: Settings › Privacy & Security › Developer Mode, at the very bottom. It restarts and asks once more. (Not in the list? Open Xcode with the iPhone plugged in, then look again.)"),
        Step(title: "Press Install", text: "Back here, in Settings › iPhone & iPad App, next to its name. Keep the iPhone unlocked. The first time takes a few minutes, because this Mac builds the app."),
        Step(title: "Trust yourself", text: "If the iPhone says Untrusted Developer: Settings › General › VPN & Device Management › your Apple account › Trust. Then open Musiplex."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Musiplex on your iPhone").font(.title2.bold())
                        Text("Six steps the first time. After that it's one button.").foregroundStyle(Theme.dim)
                    }
                    ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                        HStack(alignment: .top, spacing: 14) {
                            Text("\(i + 1)").font(.headline.monospacedDigit()).foregroundStyle(Theme.ink)
                                .frame(width: 28, height: 28).background(Theme.accent, in: Circle())
                            VStack(alignment: .leading, spacing: 4) {
                                Text(step.title).font(.headline)
                                Text(step.text).font(.callout).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                                if let button = step.button, let url = step.url.flatMap(URL.init) { Link(button, destination: url).font(.callout.weight(.semibold)).tint(Theme.accent) }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Good to know", systemImage: "info.circle").font(.headline)
                        Text("With a free Apple account the app works for 7 days. Press Refresh before then, or leave “Refresh by itself” on: this Mac renews it when the iPhone is near. An iPhone can have three such apps at a time. Everyone who wants Musiplex on their iPhone does this with their own Mac, or brings the iPhone to yours. On Android it's just one file to tap.")
                            .font(.callout).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .padding(24)
            }
            HStack { Spacer(); Button("Done", action: close).buttonStyle(PillButton(filled: true)).keyboardShortcut(.defaultAction) }
                .padding(.horizontal, 24).padding(.vertical, 14)
        }
        .frame(width: 600, height: 640)
        .foregroundStyle(Theme.text).background(Theme.bg).preferredColorScheme(Theme.scheme)
    }
}

struct PhoneInstallProgress: View {
    private var phone: PhoneInstaller { .shared }

    var body: some View {
        if let step = phone.step {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ProgressView().controlSize(.small)
                Text(step).fixedSize(horizontal: false, vertical: true)
                TimelineView(.periodic(from: phone.started, by: 1)) { t in
                    let s = max(0, Int(t.date.timeIntervalSince(phone.started)))
                    Text(String(format: "%d:%02d", s / 60, s % 60)).monospacedDigit().foregroundStyle(Theme.dim)
                }
                Button("Stop") { phone.stop() }.buttonStyle(.link).tint(Theme.accent)
            }.font(.callout)
        } else if let problem = phone.problem {
            VStack(alignment: .leading, spacing: 6) {
                Label(problem.text, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if let link = problem.link { Link("Open the App Store", destination: link) }
            }
        } else if let done = phone.done {
            Label(done, systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.green)
        }
    }
}

/// On Home in the app's last two days: the same button, where you'll see it.
struct PhoneAppBanner: View {
    private var phone: PhoneInstaller { .shared }

    var body: some View {
        if let urgent = phone.urgent {
            let ended = urgent.record.ends < Date()
            HStack(spacing: 12) {
                Image(systemName: urgent.record.kind == "ipad" ? "ipad" : "iphone.gen3").font(.title3).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Musiplex on \(urgent.record.name) \(ended ? "has expired" : "needs a refresh")").font(.callout.weight(.semibold))
                    if phone.running || phone.problem != nil { PhoneInstallProgress() } else {
                        Text(ended ? "Refresh it to open it again." : "It stops opening on \(AppExpiry.line(urgent.record.ends)).").font(.caption).foregroundStyle(Theme.dim)
                    }
                }
                Spacer()
                Button("Refresh") { phone.refresh([urgent.id]) }.buttonStyle(.borderedProminent).tint(Theme.accent).disabled(phone.running)
            }
            .padding(14)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}
