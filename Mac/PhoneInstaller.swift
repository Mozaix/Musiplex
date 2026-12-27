import Foundation
import Observation
import SwiftUI

/// Puts Musiplex on your iPhone or iPad and renews it, with one button (4.2).
///
/// With a free Apple account, an app you build yourself works for 7 days. This does what you'd do in Xcode by
/// hand: it asks Apple for a fresh certificate profile, builds the iPhone app and installs it over the old one,
/// so your downloads and sign-in stay. Everything runs on this Mac with your own Xcode and Apple account;
/// Musiplex never sees your Apple password. The source is this same version from Musiplex's GitHub page.
@MainActor @Observable
final class PhoneInstaller {
    static let shared = PhoneInstaller()

    struct Device: Identifiable, Hashable {
        let id: String, name: String, model: String
        let reachable: Bool
    }
    struct Problem: Equatable { var text: String; var link: URL? }

    private(set) var devices: [Device] = []
    private(set) var looking = false
    private(set) var step: String?                  // what it's doing now; nil = nothing
    private(set) var problem: Problem?
    private(set) var done: String?
    /// When the installed app stops opening (nil: not known, or a paid account's year).
    private(set) var expires: Date? = UserDefaults.standard.object(forKey: "phoneAppExpires") as? Date
    var chosen: String = UserDefaults.standard.string(forKey: "phoneAppDevice") ?? "" {
        didSet { UserDefaults.standard.set(chosen, forKey: "phoneAppDevice") }
    }
    /// Renews by itself in its last two days, when the iPhone is near and not playing.
    var automatic: Bool = UserDefaults.standard.bool(forKey: "phoneAppAutomatic") {
        didSet { UserDefaults.standard.set(automatic, forKey: "phoneAppAutomatic") }
    }
    @ObservationIgnored private var lastTry = Date.distantPast

    var daysLeft: Int? { expires.map { Int(floor($0.timeIntervalSinceNow / 86400)) } }
    var running: Bool { step != nil }

    /// "Works until Sunday, January 3 (6 days)".
    var line: String {
        guard let expires, let d = daysLeft else { return "Not refreshed from this Mac yet." }
        if expires < Date() { return "The iPhone app has expired. Refresh it to open it again." }
        let day = expires.formatted(.dateTime.weekday(.wide).month(.wide).day())
        return "Works until \(day) (\(d < 1 ? "less than a day" : d == 1 ? "1 day" : "\(d) days") left)."
    }

    // MARK: looking

    func look() async {
        guard !looking else { return }
        looking = true
        defer { looking = false }
        guard let found = await Tools.devices() else { return }
        devices = found
        if !found.contains(where: { $0.id == chosen }), let first = found.first(where: \.reachable) ?? found.first { chosen = first.id }
    }

    /// The iPhone app says when it ends as it connects: only it knows which certificate it was installed with.
    func reported(_ date: Date) {
        if !running { remember(date) }
    }

    private func remember(_ date: Date?) {
        guard let date else { return }
        expires = date
        UserDefaults.standard.set(date, forKey: "phoneAppExpires")
    }

    /// Called now and then; `quiet` is false while the iPhone is playing (installing closes the app there).
    func automaticCheck(quiet: Bool) {
        guard automatic, quiet, !running, let expires, expires.timeIntervalSinceNow < 2 * 86400,
              Date().timeIntervalSince(lastTry) > 3600 else { return }
        lastTry = Date()
        Task {
            await look()
            if devices.contains(where: { $0.id == chosen && $0.reachable }) { await refresh() }
        }
    }

    // MARK: the button

    func refresh() async {
        guard !running else { return }
        problem = nil; done = nil
        defer { step = nil }
        do {
            step = "Checking Xcode and your Apple account…"
            guard let xcode = await Tools.xcode() else {
                throw Stop("This needs Xcode, Apple's free app for building apps. Install it from the App Store, open it once, then press the button again.",
                           URL(string: "https://apps.apple.com/app/xcode/id497799835"))
            }
            guard let team = await Tools.team() else {
                throw Stop("Sign in to your Apple account in Xcode first: Xcode › Settings › Accounts › + (a free account is fine). Then press the button again.")
            }
            await look()
            guard let device = devices.first(where: { $0.id == chosen }) else {
                throw Stop("No iPhone or iPad found. Connect it with a cable once, unlock it, tap Trust, and turn on Developer Mode in its Settings › Privacy & Security.")
            }
            guard device.reachable else {
                throw Stop("\(device.name) isn't reachable. Unlock it and bring it onto the same Wi‑Fi as this Mac, or plug it in.")
            }
            step = "Getting the iPhone app's source…"
            let source = try await Tools.source()
            step = "Getting a fresh 7-day certificate and building. This takes a few minutes the first time…"
            let app = try await Tools.build(source, team: team, xcode: xcode)
            step = "Installing on \(device.name). Keep it unlocked…"
            try await Tools.install(app, on: device, xcode: xcode)
            remember(AppExpiry.of(app))
            done = "Musiplex on \(device.name) is refreshed."
        } catch let stop as Stop {
            problem = Problem(text: stop.text, link: stop.link)
        } catch {
            problem = Problem(text: error.localizedDescription)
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
    static func run(_ tool: String, _ args: [String], in folder: URL? = nil, xcode: URL? = nil) async -> (code: Int32, text: String) {
        await Task.detached(priority: .userInitiated) { () -> (Int32, String) in
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            if let folder { p.currentDirectoryURL = folder }
            if let xcode {
                var env = ProcessInfo.processInfo.environment
                env["DEVELOPER_DIR"] = xcode.path
                p.environment = env
            }
            p.standardOutput = pipe
            p.standardError = pipe
            p.standardInput = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return (127, "") }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: data, as: UTF8.self))
        }.value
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
        _ = await run("/usr/bin/xcrun", ["devicectl", "list", "devices", "--timeout", "10", "--json-output", out.path], xcode: xcode)
        guard let data = try? Data(contentsOf: out), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = (json["result"] as? [String: Any])?["devices"] as? [[String: Any]] else { return nil }
        return list.compactMap { d in
            let hard = d["hardwareProperties"] as? [String: Any] ?? [:], link = d["connectionProperties"] as? [String: Any] ?? [:]
            guard hard["platform"] as? String == "iOS", hard["reality"] as? String == "physical", let id = hard["udid"] as? String else { return nil }
            let name = (d["deviceProperties"] as? [String: Any])?["name"] as? String ?? "iPhone"
            return .init(id: id, name: name, model: hard["marketingName"] as? String ?? "",
                         reachable: link["pairingState"] as? String == "paired" && link["tunnelState"] as? String != "unavailable")
        }
    }

    /// This version's source from GitHub, kept until the next version. (A developer can point `phoneAppSource`
    /// at their own copy.)
    static func source() async throws -> URL {
        if let own = UserDefaults.standard.string(forKey: "phoneAppSource") {
            let folder = URL(fileURLWithPath: (own as NSString).expandingTildeInPath)
            if fm.fileExists(atPath: folder.appendingPathComponent("Musiplex.xcodeproj").path) { return folder }
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let home = support.appendingPathComponent("Musiplex-\(version)")
        if fm.fileExists(atPath: home.appendingPathComponent("Musiplex.xcodeproj").path) { return home }
        guard version.range(of: #"^[0-9]+(\.[0-9]+)*$"#, options: .regularExpression) != nil,
              let url = URL(string: "https://github.com/Mozaix/Musiplex/archive/refs/tags/v\(version).tar.gz"),
              let (file, answer) = try? await URLSession.shared.download(from: url), (answer as? HTTPURLResponse)?.statusCode == 200 else {
            throw Stop("Couldn't download the source of version \(version) from GitHub. Check the internet connection and try again.")
        }
        defer { try? fm.removeItem(at: file) }
        try? fm.removeItem(at: support)                  // older versions' source
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        guard await run("/usr/bin/tar", ["xzf", file.path, "-C", support.path]).code == 0,
              fm.fileExists(atPath: home.appendingPathComponent("Musiplex.xcodeproj").path) else {
            throw Stop("The download from GitHub wasn't complete. Try again.")
        }
        return home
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

    static func build(_ source: URL, team: String, xcode: URL) async throws -> URL {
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
        for id in mine == bundle ? [bundle, "\(bundle).\(team.lowercased())"] : [mine] {
            let got = await run(xcode.appendingPathComponent("usr/bin/xcodebuild").path, [
                "-project", "Musiplex.xcodeproj", "-scheme", "MusiplexRemote", "-configuration", "Release",
                "-destination", "generic/platform=iOS", "-derivedDataPath", caches.appendingPathComponent("Build").path,
                "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration",
                "DEVELOPMENT_TEAM=\(team)", "MUSIPLEX_PHONE_ID=\(id)", "build"], in: source, xcode: xcode)
            log = got.text
            let app = caches.appendingPathComponent("Build/Build/Products/Release-iphoneos/MusiplexRemote.app")
            if got.code == 0, fm.fileExists(atPath: app.path) {
                worked = true
                UserDefaults.standard.set(id, forKey: "phoneAppID")
                return app
            }
            if !log.contains("cannot be registered to your development team"), !log.contains("is not available") { break }
        }
        throw Stop(why(log))
    }

    /// Xcode's reason, in plain words where we know it.
    static func why(_ log: String) -> String {
        let has = { (s: String) in log.range(of: s, options: .caseInsensitive) != nil }
        if has("No Accounts") || has("No Account for Team") || has("session has expired") || has("Unable to log in") {
            return "Xcode needs you to sign in to your Apple account again: Xcode › Settings › Accounts. Then press the button again."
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
        let got = await run("/usr/bin/xcrun", ["devicectl", "device", "install", "app", "--timeout", "180", "--device", device.id, app.path], xcode: xcode)
        guard got.code != 0 else { return }
        let has = { (s: String) in got.text.range(of: s, options: .caseInsensitive) != nil }
        if has("Developer Mode") { throw Stop("Turn on Developer Mode on \(device.name): Settings › Privacy & Security › Developer Mode. Then press the button again.") }
        if has("locked") { throw Stop("\(device.name) is locked. Unlock it and press the button again.") }
        if has("maximum") && has("app") { throw Stop("A free Apple account can have three of its own apps on an iPhone. Remove one, then press the button again.") }
        throw Stop("The app was built, but \(device.name) didn't take it. Unlock it, keep it near this Mac or plug it in, and press the button again.")
    }
}

/// Settings › iPhone App.
struct PhoneAppCard: View {
    @State private var phone = PhoneInstaller.shared
    @State private var guide = false

    var body: some View {
        SettingsCard(title: "iPhone App", symbol: "iphone.gen3") {
            VStack(alignment: .leading, spacing: 10) {
                Text(phone.line).font(.callout)
                    .foregroundStyle((phone.daysLeft ?? 9) < 2 ? Theme.accent : Theme.dim)
                HStack(spacing: 10) {
                    Button { Task { await phone.refresh() } } label: {
                        Label(phone.expires == nil ? "Install on iPhone" : "Refresh for 7 More Days", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.accent).disabled(phone.running)
                    if phone.devices.count > 1 {
                        Picker("", selection: $phone.chosen) {
                            ForEach(phone.devices) { Text($0.reachable ? $0.name : "\($0.name) (not reachable)").tag($0.id) }
                        }
                        .labelsHidden().fixedSize().disabled(phone.running)
                    }
                }
                PhoneInstallProgress()
                Button { guide = true } label: { Label("First time? Show me how", systemImage: "list.number") }
                    .buttonStyle(.link).tint(Theme.accent)
                    .sheet(isPresented: $guide) { PhoneInstallGuide { guide = false } }
                Toggle("Refresh by itself in the last two days, when the iPhone is near and not playing", isOn: $phone.automatic)
                    .toggleStyle(.switch)
                Text("Apps you put on an iPhone with a free Apple account stop opening after 7 days. This renews Musiplex and updates it to this Mac's version. Your downloads and sign-in stay; Musiplex on the iPhone closes for a moment. It uses Xcode and the Apple account you signed in to there.")
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await phone.look() }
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
        Step(title: "Press Install on iPhone", text: "Back here, in Settings › iPhone App. Keep the iPhone unlocked. The first time takes a few minutes, because this Mac builds the app."),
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
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text(step) }.font(.callout)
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
        if let days = phone.daysLeft, days < 2 || phone.running {
            HStack(spacing: 12) {
                Image(systemName: "iphone.gen3").font(.title3).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(days < 0 ? "Musiplex on your iPhone has expired" : "Musiplex on your iPhone needs a refresh").font(.callout.weight(.semibold))
                    if phone.running || phone.problem != nil { PhoneInstallProgress() } else { Text(phone.line).font(.caption).foregroundStyle(Theme.dim) }
                }
                Spacer()
                Button("Refresh") { Task { await phone.refresh() } }.buttonStyle(.borderedProminent).tint(Theme.accent).disabled(phone.running)
            }
            .padding(14)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}
