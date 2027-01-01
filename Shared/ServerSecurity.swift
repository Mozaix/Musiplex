import CoreImage.CIFilterBuiltins
import SwiftUI

/// Settings › Security (4.4.1): who tried to get in to your Musiplex Online server, where you're signed in, and
/// two-step sign-in. The server keeps the counts; servers paired with it are added up.
struct SecurityReport: Decodable {
    struct Counts: Decodable {
        var wrong: Int?, refused: Int?, probe: Int?, limited: Int?
        var turnedAway: Int { (refused ?? 0) + (limited ?? 0) }
    }
    struct Source: Decodable {
        var address: String, last: Double
        var home: Bool?, blocked: Bool?, wrong: Int?, refused: Int?, probe: Int?, blocks: Int?, names: [String]?, you: Bool?
    }
    struct SignIn: Decodable {
        var at: Double, user: String, device: String, from: String, how: String
        var home: Bool?, you: Bool?, on: Bool?, here: Bool?
    }
    struct Event: Decodable {
        var at: Double, what: String, from: String?
        var times: Int?, you: Bool?
    }
    var since: Double?
    var today: Counts?, month: Counts?
    var blocks: Int?, guardCount: Int?
    var sources: [Source]?, signins: [SignIn]?, events: [Event]?
    var owner: Bool?, user: String?, twoStep: Bool?, hasPassword: Bool?, missing: Int?

    enum CodingKeys: String, CodingKey {
        case since, today, month, blocks, sources, signins, events, owner, user, twoStep, hasPassword, missing
        case guardCount = "guard"
    }

    /// Someone had the right password, but not the code, from somewhere else in the last 30 days.
    var knownPassword: Event? {
        events?.first { $0.what == "right password, wrong code" && $0.you != true && Date().timeIntervalSince1970 - $0.at < 30 * 86400 }
    }
}

/// Asks the server, with the key in a header.
struct SecurityLink {
    let account: OnlineAccount
    let token: String

    func ask<T: Decodable>(_ path: String, _ body: [String: String]? = nil) async throws -> T {
        guard let at = await OnlineAccount.reachable(account), let url = URL(string: at + path) else {
            throw OnlineError("Couldn't reach your server. It keeps counting; look again later.")
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        guard let (data, response) = try? await URLSession.shared.data(for: request) else {
            throw OnlineError("Couldn't reach your server. Check your internet.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw OnlineError("Your server is from before 4.5. Update it to see who tried to get in, and to use two-step sign-in.") }
        guard status == 200 else {
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw OnlineError(json?["error"] as? String ?? "The server answered \(status).", twoStep: json?["twoStep"] as? Bool ?? false)
        }
        guard let out = try? JSONDecoder().decode(T.self, from: data) else { throw OnlineError("The server's answer wasn't what this app expects. Update both.") }
        return out
    }
}

struct SecurityView: View {
    let link: SecurityLink
    /// "iPhone", "iPad" or "Mac"
    let word: String
    @State private var report: SecurityReport?
    @State private var problem: String?
    @State private var all: Set<String> = []
    @State private var sheet: Step?

    enum Step: String, Identifiable { case on, off, codes, password; var id: String { rawValue } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let report { details(report) }
            else if let problem { Text(problem).font(.callout).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
            else { ProgressView().controlSize(.small) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: link.account.origin + link.account.user) { await load() }
        .sheet(item: $sheet) { step in
            TwoStepSheet(link: link, step: step, word: word, needsCode: report?.twoStep == true) { sheet = nil; Task { await load() } }
        }
    }

    private func load() async {
        do { report = try await link.ask("/account/security") }
        catch { if report == nil { problem = (error as? OnlineError)?.message ?? "Couldn't reach your server." } }
    }

    @ViewBuilder private func details(_ r: SecurityReport) -> some View {
        if let e = r.knownPassword {
            Label("Someone may know your password. A sign-in \(Self.ago(e.at)) had it right, but not the code. Change your password.", systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
        let owner = r.owner == true
        count("Wrong passwords and codes", owner ? "At this server, from anywhere" : "At your account", r.today?.wrong, r.month?.wrong)
        if owner {
            count("Turned away", "Tries from a blocked address, or too many at once", r.today?.turnedAway, r.month?.turnedAway)
            count("Bots looking for other programs", "They go through every address on the internet. Nothing here answers them.", r.today?.probe, r.month?.probe)
            row("Addresses blocked", "After 20 wrong tries, or for looking around", (r.blocks ?? 0).formatted())
        }
        if let stopped = r.guardCount { row("Stopped at other ports", "By the server's firewall, since it was set up", stopped.formatted()) }

        let tried = (r.sources ?? []).filter { ($0.wrong ?? 0) + ($0.blocks ?? 0) + ($0.refused ?? 0) > 0 }
        title("Where wrong tries came from")
        if tried.isEmpty {
            note("Nobody has tried a wrong password" + (r.since.map { " since " + Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .omitted) } ?? "") + ".")
        }
        list("sources", tried, first: 5) { s in
            row(s.address + (s.you == true ? " (this network)" : s.home == true ? " (at home)" : ""),
                ((s.wrong ?? 0) > 0 ? "\(s.wrong ?? 0) wrong" : "Looked for other programs \(s.probe ?? 0)×")
                    + ((s.refused ?? 0) > 0 ? ", \(s.refused ?? 0) turned away" : "")
                    + ((s.names ?? []).isEmpty ? "" : " · at " + (s.names ?? []).joined(separator: ", ")) + " · " + Self.ago(s.last),
                s.blocked == true ? "Blocked now" : (s.blocks ?? 0) > 0 ? "Blocked \(s.blocks ?? 0)×" : "", s.blocked == true ? .red : Theme.dim)
        }

        title("New sign-ins")
        if (r.signins ?? []).isEmpty { note("None yet.") }
        list("signins", r.signins ?? [], first: 4) { s in
            row(s.device + (s.user == r.user ? "" : " · " + s.user), "\(Self.ago(s.at)) · \(Self.place(s.from, s.you, s.home)) · \(Self.how[s.how] ?? s.how)",
                s.here == true ? "This \(word)" : s.on == true ? "Signed in" : "Signed out", s.on == true ? .green : Theme.dim)
        }
        if let events = r.events, !events.isEmpty {
            title("Your account")
            list("events", events, first: 3) { e in
                row(e.what.prefix(1).uppercased() + e.what.dropFirst() + ((e.times ?? 1) > 1 ? " (\(e.times ?? 1)×)" : ""),
                    "\(Self.ago(e.at)) · \(Self.place(e.from, e.you, nil))", "")
            }
        }
        if let missing = r.missing, missing > 0 {
            note(missing == 1 ? "One of your servers is off or not updated yet, so its part isn't here." : "\(missing) of your servers are off or not updated yet, so their part isn't here.")
        }

        title("Two-step sign-in")
        if r.hasPassword == false {
            note("You sign in with Google, which has its own.")
        } else {
            note(r.twoStep == true ? "On: a new device needs your password and a code from your authenticator app."
                 : "A new device then needs a code from an app on your phone too, so a stolen password isn't enough. Works with any authenticator app (Apple Passwords, Google Authenticator, 1Password…).")
            ViewThatFits(in: .horizontal) {
                HStack { buttons(r) }
                VStack(alignment: .leading) { buttons(r) }
            }
        }
    }

    @ViewBuilder private func buttons(_ r: SecurityReport) -> some View {
        if r.twoStep == true {
            Button("New Recovery Codes") { sheet = .codes }.buttonStyle(.bordered)
            Button("Turn Off", role: .destructive) { sheet = .off }.buttonStyle(.bordered)
        } else {
            Button("Turn On…") { sheet = .on }.buttonStyle(.borderedProminent)
        }
        Button("Change Password") { sheet = .password }.buttonStyle(.bordered)
    }

    private func title(_ text: String) -> some View { Text(text).font(.subheadline.weight(.bold)).padding(.top, 6) }
    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
    }
    private func count(_ name: String, _ detail: String, _ today: Int?, _ month: Int?) -> some View {
        row(name, detail, "\((today ?? 0).formatted()) today\n\((month ?? 0).formatted()) in 30 days")
    }
    private func row(_ name: String, _ detail: String, _ side: String, _ color: Color = Theme.dim) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Text(detail).font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Text(side).font(.caption.weight(.semibold)).foregroundStyle(color).multilineTextAlignment(.trailing).fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
    @ViewBuilder private func list<T>(_ id: String, _ items: [T], first: Int, @ViewBuilder _ one: @escaping (T) -> some View) -> some View {
        ForEach(Array((all.contains(id) ? items : Array(items.prefix(first))).enumerated()), id: \.offset) { one($0.element) }
        if items.count > first, !all.contains(id) {
            Button("Show All \(items.count)") { all.insert(id) }.buttonStyle(.bordered).controlSize(.small)
        }
    }

    private static let how = ["password": "password", "two-step": "password and code", "google": "Google", "invite": "new account"]
    private static func place(_ from: String?, _ you: Bool?, _ home: Bool?) -> String {
        you == true ? "this network" : home == true ? "at home" : from ?? "?"
    }
    static func ago(_ at: Double) -> String {
        let date = Date(timeIntervalSince1970: at)
        guard Date().timeIntervalSince(date) > 60 else { return "just now" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }
}

/// Turning two-step sign-in on or off, new recovery codes, and a new password.
struct TwoStepSheet: View {
    let link: SecurityLink
    let step: SecurityView.Step
    let word: String
    let needsCode: Bool
    let done: () -> Void

    private struct Begun: Decodable { var key: String, link: String }
    private struct Codes: Decodable { var codes: [String]? }

    @State private var password = ""
    @State private var fresh = ""
    @State private var code = ""
    @State private var begun: Begun?
    @State private var codes: [String]?
    @State private var problem: String?
    @State private var busy = false
    @State private var copied = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(codes != nil ? "Your Recovery Codes" : name).font(.title2.bold())
                    Spacer()
                    if codes == nil { Button("Cancel", role: .cancel) { done() }.keyboardShortcut(.cancelAction) }
                }
                if let codes { recovery(codes) } else if let begun { scan(begun) } else { ask }
                if let problem { Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(24)
        }
        #if os(macOS)
        .frame(width: 440, height: begun != nil && codes == nil ? 600 : 400)
        #endif
        .interactiveDismissDisabled(codes != nil)
    }

    private var name: String {
        switch step {
        case .on: "Two-Step Sign-In"
        case .off: "Turn Off Two-Step Sign-In"
        case .codes: "New Recovery Codes"
        case .password: "Change Password"
        }
    }

    private var ask: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(step == .on ? "First, your password." : step == .off ? "Then your password alone is enough again."
                 : step == .codes ? "The ones you have now stop working." : "Your other devices are signed out and need the new one.")
                .foregroundStyle(Theme.dim)
            SecureField("Your current password", text: $password).textContentType(.password)
            if needsCode, step != .on { codeField("Code from your authenticator app") }
            if step == .password { SecureField("New password (10 or more characters)", text: $fresh).textContentType(.newPassword) }
            button(step == .on ? "Continue" : step == .off ? "Turn Off" : step == .codes ? "Make New Codes" : "Change",
                   ready: !password.isEmpty && (step != .password || fresh.count >= 10)) {
                switch step {
                case .on: begun = try await link.ask("/account/twostep/begin", ["password": password])
                case .off: _ = try await link.ask("/account/twostep/off", ["password": password, "code": code]) as Codes; done()
                case .codes: codes = (try await link.ask("/account/twostep/codes", ["password": password, "code": code]) as Codes).codes
                case .password: _ = try await link.ask("/account/password", ["old": password, "new": fresh, "code": code]) as Codes; done()
                }
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    private func scan(_ b: Begun) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("1. Scan this with your authenticator app, or tap the button if the app is on this \(word).").foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
            if let image = Self.square(b.link) {
                Image(decorative: image, scale: 1).interpolation(.none).resizable().frame(width: 190, height: 190)
                    .padding(10).background(.white, in: RoundedRectangle(cornerRadius: 12)).frame(maxWidth: .infinity)
                    .accessibilityLabel("Square code for your authenticator app")
            }
            Button("Open in Authenticator App") { if let url = URL(string: b.link) { openURL(url) } }
                .buttonStyle(.bordered).frame(maxWidth: .infinity)
            VStack(spacing: 2) {
                Text("Or type this key into it:").font(.caption).foregroundStyle(Theme.dim)
                Text(Self.spaced(b.key)).font(.callout.monospaced()).textSelection(.enabled).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            Text("2. Type the 6-digit code it shows.").foregroundStyle(Theme.dim)
            codeField("6-digit code")
            button("Turn On", ready: code.filter(\.isNumber).count == 6) {
                codes = (try await link.ask("/account/twostep/on", ["code": code]) as Codes).codes ?? []
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    private func recovery(_ list: [String]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Keep these somewhere safe, not only on this \(word). If you lose your authenticator app, each one signs you in once. They're shown only now.")
                .foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            Text(list.joined(separator: "\n")).font(.title3.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity)
            HStack {
                Button(copied ? "Copied" : "Copy") { copy(list.joined(separator: "\n")); copied = true }.buttonStyle(.bordered)
                Spacer()
                Button("I've Saved Them") { done() }.buttonStyle(.borderedProminent)
            }
        }
    }

    private func codeField(_ prompt: String) -> some View {
        TextField(prompt, text: $code).textContentType(.oneTimeCode).autocorrectionDisabled()
            #if os(iOS)
            .keyboardType(step == .on ? .numberPad : .asciiCapable).textInputAutocapitalization(.characters)
            #endif
    }

    private func button(_ title: String, ready: Bool, _ run: @escaping () async throws -> Void) -> some View {
        Button {
            busy = true
            problem = nil
            Task {
                do { try await run(); code = "" } catch { problem = (error as? OnlineError)?.message ?? "That didn't work. Try again." }
                busy = false
            }
        } label: { HStack { Text(title); if busy { ProgressView().controlSize(.small) } } }
        .buttonStyle(.borderedProminent).disabled(busy || !ready).keyboardShortcut(.defaultAction)
    }

    private static func spaced(_ key: String) -> String {
        stride(from: 0, to: key.count, by: 4).map { String(key.dropFirst($0).prefix(4)) }.joined(separator: " ")
    }

    /// Made on this device: the key in it goes nowhere else.
    private static func square(_ text: String) -> CGImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        return f.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
    }

    /// (Only on this device, and gone from the clipboard after two minutes on an iPhone.)
    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        #endif
    }
}
