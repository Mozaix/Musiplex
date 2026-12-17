import AppIntents
import Observation
import SwiftUI
import UIKit

/// This phone's copy of Focus mode, kept in step with the Mac.
@MainActor @Observable
final class PhoneFocus {
    static let shared = PhoneFocus()

    private(set) var state: FocusMode
    /// A blocked app was opened (via the Focus Guard shortcut): show why.
    var bounced = false
    /// Sends this phone's copy to the Mac (set by PhoneModel; nil while offline).
    @ObservationIgnored var send: ((FocusMode) -> Void)?

    private init() {
        state = UserDefaults.standard.string(forKey: "focusMode").flatMap(FocusMode.init(json:)) ?? FocusMode()
    }

    var deviceID: String { UserDefaults.standard.string(forKey: "deviceID") ?? "" }
    var canTurnOff: Bool { state.on && state.owner == deviceID }
    var ownedHere: Bool { state.owner == deviceID }
    /// Lists can shrink while Focus is off, or from the device that turned it on.
    var canRemove: Bool { !state.on || canTurnOff }

    func turnOn() {
        guard !state.on else { return }
        state.on = true
        state.owner = deviceID
        state.ownerName = UIDevice.current.name
        state.since = FocusMode.now
        state.changed = FocusMode.now
        changed()
    }

    func turnOff() {
        guard canTurnOff else { return }
        state.on = false
        state.changed = FocusMode.now
        changed()
    }

    @discardableResult
    func addDomain(_ raw: String) -> Bool {
        guard let d = FocusMode.cleanDomain(raw) else { return false }
        if !state.domains.contains(d) {
            state.domains.append(d)
            state.listsChanged = FocusMode.now
            changed()
        }
        return true
    }

    func removeDomain(_ d: String) {
        guard canRemove else { return }
        state.domains.removeAll { $0 == d }
        state.listsChanged = FocusMode.now
        changed()
    }

    func removeApp(_ app: FocusModeApp) {
        guard canRemove else { return }
        state.macApps.removeAll { $0.id == app.id }
        state.listsChanged = FocusMode.now
        changed()
    }

    private func changed() {
        save()
        send?(state)
    }

    private func save() {
        UserDefaults.standard.set(state.json, forKey: "focusMode")
    }

    /// The Mac's copy arrived. The Mac has already checked who may turn Focus off.
    func received(_ remote: FocusMode) {
        let merged = state.merged(with: remote, from: "mac", trustOff: true)
        guard merged != state else { return }
        state = merged
        save()
    }

    /// Just connected: hand the Mac anything changed here while offline.
    func connected() { send?(state) }

    /// Ask the Mac directly (used by the shortcut when the app wasn't running, so
    /// a Focus started on the Mac still counts). Gives up quickly.
    func refresh() async {
        let defaults = UserDefaults.standard
        guard let token = defaults.string(forKey: "token") else { return }
        var hosts = [String]()
        if let last = defaults.string(forKey: "lastHost") { hosts.append(last) }
        hosts += defaults.stringArray(forKey: "autoHosts") ?? []
        let remote: FocusMode? = await withTaskGroup(of: FocusMode?.self) { group in
            for host in hosts {
                group.addTask {
                    let bracketed = host.contains(":") ? "[\(host)]" : host
                    guard let url = URL(string: "http://\(bracketed):\(Net.httpPort)/focus?t=\(token)") else { return nil }
                    var request = URLRequest(url: url, timeoutInterval: 2)
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
                    return try? JSONDecoder().decode(FocusMode.self, from: data)
                }
            }
            for await result in group where result != nil {
                group.cancelAll()
                return result
            }
            return nil
        }
        if let remote { received(remote) }
    }
}

// MARK: - Shortcut

/// Put this in a Shortcuts automation ("When Instagram is opened → Focus Guard") and
/// the app bounces back to Musiplex while Focus is on.
@available(iOS 26.0, *)
struct FocusGuardIntent: AppIntent {
    static let title: LocalizedStringResource = "Focus Guard"
    static let description = IntentDescription(
        "While Musiplex Focus mode is on, sends you back to Musiplex instead of the app you opened. Use it in an automation: App → Is Opened → Run Immediately.")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]

    @MainActor
    func perform() async throws -> some IntentResult {
        let focus = PhoneFocus.shared
        if !focus.state.on { await focus.refresh() }
        guard focus.state.on else { return .result() }
        focus.bounced = true
        try await continueInForeground(nil, alwaysConfirm: false)
        return .result()
    }
}

// MARK: - Tab

struct FocusPanel: View {
    @Environment(PhoneModel.self) private var model
    @State private var focus = PhoneFocus.shared
    @State private var newDomain = ""
    @State private var badDomain = false

    var body: some View {
        let s = focus.state
        VStack(alignment: .leading, spacing: 18) {
            statusCard(s)

            section("Websites & IP addresses", footer: "Blocked on your computers (in every browser) while Focus is on.") {
                HStack(spacing: 8) {
                    TextField("youtube.com or 1.2.3.4", text: $newDomain)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .onSubmit(add)
                    Button("Add", action: add).disabled(newDomain.isEmpty)
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(badDomain ? Theme.raised.opacity(0.6) : Theme.raised,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                if badDomain { Text("That isn't a website or an IP address.").font(.caption).foregroundStyle(.red) }
                ForEach(s.domains, id: \.self) { d in
                    row(FocusMode.isIP(d) ? "number" : "globe", d, removable: focus.canRemove) { focus.removeDomain(d) }
                }
            }

            section("Mac apps", footer: "Add apps from the Focus tab in your Mac's notch. They're closed as soon as they open.") {
                if s.macApps.isEmpty {
                    Text("None yet").foregroundStyle(Theme.dim).font(.subheadline)
                }
                ForEach(s.macApps) { app in
                    row("app.dashed", app.name, removable: focus.canRemove) { focus.removeApp(app) }
                }
            }

            section("\(model.deviceWord) apps", footer: nil) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Apple only lets paid developer apps block apps directly, so this uses a Shortcuts automation. Set it up once:")
                    Text("1. Open Shortcuts and tap New Shortcut.")
                    Text("2. Search for Automation, scroll down to Apps and tap App (it reads like “When Weather is opened or closed”).")
                    Text("3. Tap the app name and pick the apps you want blocked.")
                    Text("4. Tap “opened or closed” and choose Opened only.")
                    Text("5. Pull up the bar at the bottom, search for Focus Guard and tap it.")
                    Text("6. Turn off Notify so it doesn't show a banner each time.")
                    Text("While Focus is on, opening one of those apps brings you straight back here.")
                        .foregroundStyle(Theme.dim)
                }
                .font(.subheadline)
                Button {
                    if let url = URL(string: "shortcuts://") { UIApplication.shared.open(url) }
                } label: {
                    Label("Open Shortcuts", systemImage: "square.2.layers.3d")
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 16)
        .task { if model.link != .wifi && model.link != .nearby { await focus.refresh() } }
    }

    private func statusCard(_ s: FocusMode) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "scope")
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(s.on ? AnyShapeStyle(Theme.gradient) : AnyShapeStyle(Theme.dim))
            Text(s.on ? "Focus is on" : "Focus is off").font(.title2.bold())
            Group {
                if s.on {
                    Text("Since \(Date(timeIntervalSince1970: s.since).formatted(date: .omitted, time: .shortened)), from \(focus.ownedHere ? "this \(model.deviceWord)" : s.ownerName).")
                } else {
                    Text("Blocks the websites and apps below on your computers and this \(model.deviceWord). Only the device that turns it on can turn it off.")
                }
            }
            .font(.subheadline).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
            if !s.on {
                Button { focus.turnOn() } label: {
                    Text("Turn On Focus").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
            } else if focus.canTurnOff {
                Button { focus.turnOff() } label: {
                    Text("Turn Off").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
                }
                .buttonStyle(.bordered)
            } else {
                Label("Only \(s.ownerName) can turn it off.", systemImage: "lock.fill")
                    .font(.subheadline.weight(.semibold))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func section(_ title: String, footer: String?, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
            if let footer { Text(footer).font(.caption).foregroundStyle(Theme.dim) }
        }
    }

    private func row(_ symbol: String, _ text: String, removable: Bool, remove: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: symbol).foregroundStyle(Theme.dim).frame(width: 22)
            Text(text).lineLimit(1)
            Spacer()
            if removable {
                Button(action: remove) { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.dim) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func add() {
        badDomain = !focus.addDomain(newDomain)
        if !badDomain { newDomain = "" }
    }
}

/// Shown when a blocked app sent you back here.
struct FocusBounceView: View {
    @State private var focus = PhoneFocus.shared

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "scope").font(.system(size: 64, weight: .semibold)).foregroundStyle(Theme.gradient)
            Text("Focus is on").font(.largeTitle.bold())
            Text(focus.ownedHere
                 ? "That app is blocked until you turn Focus off."
                 : "That app is blocked until you turn Focus off on \(focus.state.ownerName).")
                .font(.body).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
            Spacer()
            Button { focus.bounced = false } label: {
                Text("Back to Musiplex").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent).tint(Theme.accent)
        }
        .padding(28)
        .background(Theme.bg.ignoresSafeArea())
        .foregroundStyle(.white)
    }
}
