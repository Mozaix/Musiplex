import AppKit
import Observation
import SwiftUI

/// Focus mode on the Mac: keeps chosen apps closed and (with the blocker installed)
/// chosen websites and IP addresses unreachable. Shared with the phones; only the
/// device that turned Focus on can turn it off.
@MainActor @Observable
final class FocusController {
    static let shared = FocusController()

    private(set) var state: FocusMode
    /// The background blocker (websites, IPs, and apps even if Musiplex is quit).
    private(set) var helperInstalled = false
    /// An older blocker is installed and needs updating.
    private(set) var helperOutdated = false
    var installing = false
    var installError: String?
    /// Tell the phones (set by the app).
    @ObservationIgnored var onChange: ((FocusMode) -> Void)?
    @ObservationIgnored private var launchObserver: NSObjectProtocol?

    static let label = "com.musiplex.focus"
    static let helperPath = "/Library/PrivilegedHelperTools/\(label).zsh"
    static let daemonPath = "/Library/LaunchDaemons/\(label).plist"
    /// Bump when the script changes so the app offers to update it.
    static let helperVersion = "2"

    private let dir: URL
    private var stateFile: URL { dir.appendingPathComponent("focus.json") }
    /// What the background blocker reads.
    var blockFile: URL { dir.appendingPathComponent("focus-block.txt") }

    private init() {
        dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Musiplex", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        state = (try? Data(contentsOf: dir.appendingPathComponent("focus.json")))
            .flatMap { try? JSONDecoder().decode(FocusMode.self, from: $0) } ?? FocusMode()
        checkHelper()
    }

    func start() {
        launchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { if let app { FocusController.shared.block(app) } }
        }
        apply()
    }

    // MARK: Changes made on this Mac

    var canTurnOff: Bool { state.on && state.owner == "mac" }

    func turnOn() {
        guard !state.on else { return }
        state.on = true
        state.owner = "mac"
        state.ownerName = Host.current().localizedName ?? "Mac"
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
            listsChanged()
        }
        return true
    }

    /// Lists can shrink while Focus is off, or from the device that turned it on.
    var canRemove: Bool { !state.on || canTurnOff }

    func removeDomain(_ d: String) {
        guard canRemove else { return }
        state.domains.removeAll { $0 == d }
        listsChanged()
    }

    func addApp(at url: URL) {
        guard let bundle = Bundle(url: url) else { return }
        let id = bundle.bundleIdentifier ?? ""
        guard id != Bundle.main.bundleIdentifier, id != "com.apple.finder" else { return }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        let app = FocusModeApp(name: name, bundleID: id, path: url.path)
        guard !state.macApps.contains(where: { $0.id == app.id }) else { return }
        state.macApps.append(app)
        listsChanged()
    }

    func removeApp(_ app: FocusModeApp) {
        guard canRemove else { return }
        state.macApps.removeAll { $0.id == app.id }
        listsChanged()
    }

    private func listsChanged() {
        state.listsChanged = FocusMode.now
        changed()
    }

    private func changed() {
        apply()
        onChange?(state)
    }

    // MARK: From a phone

    /// A phone sent its copy, or a linked Windows/Linux server (`trusted`: it has already
    /// checked who may turn Focus off, the same way this Mac does).
    func receive(_ incoming: FocusMode, from deviceID: String, trusted: Bool = false) {
        var merged = state.merged(with: incoming, from: deviceID, trustOff: trusted)
        // A phone asked to end a Focus it didn't start: refuse, and make sure it hears
        // the real state (newer than its request).
        if incoming.changed > state.changed, !incoming.on, merged.on {
            merged.changed = FocusMode.now
        }
        // Both lists were put together: newer than either, so every device takes the result.
        if merged.listsChanged == incoming.listsChanged,
           merged.domains != incoming.domains || merged.macApps != incoming.macApps {
            merged.listsChanged = FocusMode.now
        }
        if merged != state {
            state = merged
            changed()
        } else if merged != incoming {
            onChange?(state)
        }
    }

    // MARK: Enforcing

    private func apply() {
        if let data = try? JSONEncoder().encode(state) { try? data.write(to: stateFile, options: .atomic) }
        writeBlockFile()
        guard state.on else { return }
        for app in NSWorkspace.shared.runningApplications { block(app) }
    }

    private func block(_ app: NSRunningApplication) {
        guard state.on, app.processIdentifier != getpid() else { return }
        let id = app.bundleIdentifier ?? ""
        let path = app.bundleURL?.path ?? ""
        if state.macApps.contains(where: { (!$0.bundleID.isEmpty && $0.bundleID == id) || $0.path == path }) {
            app.forceTerminate()
        }
    }

    private func writeBlockFile() {
        var lines = [state.on ? "on" : "off"]
        for d in state.domains {
            lines.append(FocusMode.isIP(d) ? "ip \(d)" : "domain \(d)")
        }
        for app in state.macApps where !app.path.contains("\n") { lines.append("app \(app.path)") }
        try? (lines.joined(separator: "\n") + "\n").write(to: blockFile, atomically: true, encoding: .utf8)
    }

    // MARK: Background blocker

    func checkHelper() {
        let script = (try? String(contentsOfFile: Self.helperPath, encoding: .utf8)) ?? ""
        let present = FileManager.default.fileExists(atPath: Self.daemonPath)
        helperInstalled = present && script.contains("# version \(Self.helperVersion)\n")
        helperOutdated = present && !helperInstalled
    }

    /// Installs the blocker (asks for the Mac's password once, in the system dialog).
    func installHelper() {
        guard !installing else { return }
        installing = true
        installError = nil
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("musiplex-focus-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let script = tmp.appendingPathComponent("focus.zsh")
        let plist = tmp.appendingPathComponent("focus.plist")
        try? Self.helperScript.write(to: script, atomically: true, encoding: .utf8)
        let daemon: [String: Any] = [
            "Label": Self.label,
            "ProgramArguments": ["/bin/zsh", Self.helperPath, blockFile.path],
            "RunAtLoad": true,
            "KeepAlive": true,
        ]
        (try? PropertyListSerialization.data(fromPropertyList: daemon, format: .xml, options: 0))
            .map { try? $0.write(to: plist) }
        let sh = [
            "mkdir -p /Library/PrivilegedHelperTools",
            "install -o root -g wheel -m 755 \(q(script.path)) \(Self.helperPath)",
            "install -o root -g wheel -m 644 \(q(plist.path)) \(Self.daemonPath)",
            "(launchctl bootout system/\(Self.label) 2>/dev/null; true)",
            "launchctl bootstrap system \(Self.daemonPath)",
        ].joined(separator: " && ")
        runAsAdmin(sh, prompt: "Musiplex needs your password once to install the Focus blocker.") { [weak self] error in
            try? FileManager.default.removeItem(at: tmp)
            self?.installing = false
            self?.installError = error
            self?.checkHelper()
        }
    }

    /// Takes the blocker off this Mac (only while Focus is off).
    func uninstallHelper() {
        guard !state.on, !installing else { return }
        installing = true
        let sh = [
            "(launchctl bootout system/\(Self.label) 2>/dev/null; true)",
            "(/bin/zsh \(Self.helperPath) --clean 2>/dev/null; true)",
            "rm -f \(Self.helperPath) \(Self.daemonPath)",
        ].joined(separator: " && ")
        runAsAdmin(sh, prompt: "Musiplex needs your password to remove the Focus blocker.") { [weak self] error in
            self?.installing = false
            self?.installError = error
            self?.checkHelper()
        }
    }

    private func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private func runAsAdmin(_ sh: String, prompt: String, done: @escaping @MainActor (String?) -> Void) {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        }
        let source = "do shell script \"\(esc(sh))\" with administrator privileges with prompt \"\(esc(prompt))\""
        Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", source]
            let err = Pipe()
            p.standardError = err
            p.standardOutput = Pipe()
            var message: String?
            do {
                try p.run()
                p.waitUntilExit()
                if p.terminationStatus != 0 {
                    let text = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    message = text.contains("-128") ? "Cancelled." : text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } catch {
                message = error.localizedDescription
            }
            let result = message
            await MainActor.run { done(result) }
        }
    }

    /// Runs as root, in a loop: reads the block file Musiplex writes and applies it
    /// (/etc/hosts for websites, the pf firewall for IP addresses, and closes blocked
    /// apps). Everything read from the file is checked before use.
    static let helperScript = #"""
    #!/bin/zsh
    # Musiplex Focus blocker
    # version 2
    # Websites: /etc/hosts (the name and www.), /etc/resolver (every other subdomain),
    # and the pf firewall on the addresses they resolve to (catches browsers that
    # look names up themselves, and connections that were already open).
    STATE="$1"
    HOSTS=/etc/hosts
    RESOLVER=/etc/resolver
    MARK="# Musiplex Focus"
    BEGIN="# >>> Musiplex Focus"
    END="# <<< Musiplex Focus"
    ANCHOR="com.apple/250.MusiplexFocus"
    IPRE='^[0-9a-f:.]+(/[0-9]{1,3})?$'

    write_hosts() {
      local tmp=$(mktemp /tmp/musiplex-hosts.XXXXXX)
      awk -v b="$BEGIN" -v e="$END" '$0==b{skip=1;next} $0==e{skip=0;next} !skip' "$HOSTS" > "$tmp"
      if (( $# )); then
        print -r -- "$BEGIN" >> "$tmp"
        for d in "$@"; do
          print -r -- "0.0.0.0 $d www.$d" >> "$tmp"
          print -r -- ":: $d www.$d" >> "$tmp"
        done
        print -r -- "$END" >> "$tmp"
      fi
      cat "$tmp" > "$HOSTS"
      rm -f "$tmp"
    }

    # One file per site sends every *.site lookup to a closed port, so it fails.
    write_resolvers() {
      mkdir -p "$RESOLVER"
      for f in "$RESOLVER"/*(N); do
        grep -qxF "$MARK" "$f" 2>/dev/null || continue
        (( ${@[(Ie)${f:t}]} )) || rm -f "$f"
      done
      for d in "$@"; do
        f="$RESOLVER/$d"
        [[ -e "$f" ]] && ! grep -qxF "$MARK" "$f" && continue
        printf '%s\nnameserver 127.0.0.1\nport 1\n' "$MARK" > "$f"
      done
    }

    flush_dns() {
      dscacheutil -flushcache
      killall -HUP mDNSResponder 2>/dev/null
    }

    # Ask the network's DNS server directly (not the blocked system resolver).
    resolve() {
      local d t a
      for d in "$@"; do
        for t in A AAAA; do
          for a in $(dig +short +time=2 +tries=1 "$t" "$d" "www.$d" 2>/dev/null); do
            [[ "$a" =~ $IPRE ]] && print -r -- "$a"
          done
        done
      done | sort -u
    }

    write_firewall() {
      if (( $# )); then
        {
          print "table <musiplexfocus> persist { ${(j:, :)@} }"
          print "block drop out quick to <musiplexfocus>"
          print "block drop in quick from <musiplexfocus>"
        } | pfctl -a "$ANCHOR" -f - 2>/dev/null
        pfctl -e 2>/dev/null
        for a in "$@"; do pfctl -k 0.0.0.0/0 -k "$a" 2>/dev/null; pfctl -k "$a" 2>/dev/null; done
      else
        pfctl -a "$ANCHOR" -F all 2>/dev/null
      fi
    }

    if [[ "$1" == "--clean" ]]; then
      write_hosts
      write_resolvers
      write_firewall
      flush_dns
      exit 0
    fi

    last=""; lastfw=""; resolved=(); resolvedAt=0
    while true; do
      on=0; domains=(); ips=(); apps=()
      if [[ -r "$STATE" ]]; then
        while IFS= read -r line; do
          case "$line" in
            on) on=1 ;;
            "domain "*)
              d="${line#domain }"
              [[ "$d" =~ '^[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)+$' && ${#d} -le 253 ]] && domains+=("$d") ;;
            "ip "*)
              ip="${line#ip }"
              [[ "$ip" =~ $IPRE ]] && ips+=("$ip") ;;
            "app "*)
              a="${line#app }"
              if [[ "$a" == *.app && "$a" != *"/../"* && ( "$a" == /Applications/* || "$a" == /System/Applications/* || "$a" == /Users/*/Applications/* ) ]]; then
                apps+=("$a")
              fi ;;
          esac
        done < "$STATE"
      fi
      (( on )) || { domains=(); ips=(); apps=() }

      # Someone took the block out of /etc/hosts by hand: put it back.
      if (( ${#domains} )) && ! grep -qxF "$BEGIN" "$HOSTS"; then last=""; fi
      sig="$on|${(j:,:)domains}"
      if [[ "$sig" != "$last" ]]; then
        resolved=( ${(f)"$(resolve "${domains[@]}")"} )
        resolvedAt=$SECONDS
        write_hosts "${domains[@]}"
        write_resolvers "${domains[@]}"
        flush_dns
        last="$sig"
      elif (( ${#domains} && SECONDS - resolvedAt > 300 )); then
        # Sites move between addresses: look again every 5 minutes, keeping the old ones.
        resolved=( ${(u)resolved} ${(f)"$(resolve "${domains[@]}")"} )
        resolvedAt=$SECONDS
      fi
      fw=( ${(u)ips} ${(u)resolved} )
      (( ${#domains} )) || fw=( ${(u)ips} )
      fwsig="${(j:,:)fw}"
      if [[ "$fwsig" != "$lastfw" ]]; then
        write_firewall "${fw[@]}"
        lastfw="$fwsig"
      fi

      if (( ${#apps} )); then
        ps -axo pid=,comm= | while read -r pid comm; do
          for a in "${apps[@]}"; do
            [[ "$comm" == "$a"/* ]] && kill -9 "$pid" 2>/dev/null
          done
        done
      fi
      sleep 2
    done
    """#
}

// MARK: - Notch tab

struct NotchFocus: View {
    @State private var focus = FocusController.shared
    @State private var newDomain = ""
    @State private var badDomain = false

    var body: some View {
        let s = focus.state
        HStack(alignment: .top, spacing: 14) {
            status(s).frame(width: 170)
            column("Websites & IPs") {
                HStack(spacing: 6) {
                    TextField("youtube.com or 1.2.3.4", text: $newDomain)
                        .textFieldStyle(.plain).font(.system(size: 12))
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(Color.white.opacity(badDomain ? 0.18 : 0.08),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .onSubmit(add)
                    Button(action: add) { Image(systemName: "plus") }
                        .buttonStyle(.plain).disabled(newDomain.isEmpty)
                }
                list(s.domains, id: \.self, empty: "No websites yet") { d in
                    row(Image(systemName: FocusMode.isIP(d) ? "number" : "globe"), d) { focus.removeDomain(d) }
                }
                if !focus.helperInstalled {
                    Button(focus.installing ? "Installing…" : focus.helperOutdated ? "Update website blocker…" : "Turn on website blocking…") { focus.installHelper() }
                        .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accent)
                        .disabled(focus.installing)
                        .help("Installs a small background blocker. Asks for your Mac password once.")
                }
                if let error = focus.installError {
                    Text(error).font(.system(size: 10)).foregroundStyle(Theme.dim).lineLimit(2)
                }
            }
            column("Apps") {
                Menu {
                    let running = NSWorkspace.shared.runningApplications
                        .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() && $0.bundleURL != nil }
                        .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
                    ForEach(running, id: \.processIdentifier) { app in
                        Button(app.localizedName ?? "App") { if let url = app.bundleURL { focus.addApp(at: url) } }
                    }
                    Divider()
                    Button("Other App…") { chooseApp() }
                } label: {
                    Label("Add App", systemImage: "plus").font(.system(size: 11, weight: .semibold))
                }
                .menuStyle(.borderlessButton).fixedSize()
                list(s.macApps, id: \.id, empty: "No apps yet") { app in
                    row(Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable(), app.name) {
                        focus.removeApp(app)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func status(_ s: FocusMode) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "scope").font(.system(size: 30, weight: .semibold))
                .foregroundStyle(s.on ? AnyShapeStyle(Theme.gradient) : AnyShapeStyle(Theme.dim))
            Text(s.on ? "Focus is on" : "Focus is off").font(.system(size: 14, weight: .bold))
            Group {
                if s.on {
                    Text("Since \(Date(timeIntervalSince1970: s.since).formatted(date: .omitted, time: .shortened)) · \(s.owner == "mac" ? "this Mac" : s.ownerName)")
                } else {
                    Text("Blocks the websites and apps you list, here and on your phone.")
                }
            }
            .font(.system(size: 10)).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
            if !s.on {
                Button("Turn On") { focus.turnOn() }.buttonStyle(PillButton(filled: true))
            } else if focus.canTurnOff {
                Button("Turn Off") { focus.turnOff() }.buttonStyle(PillButton(filled: false))
            } else {
                Text("Only \(s.ownerName) can turn it off.")
                    .font(.system(size: 10, weight: .semibold)).multilineTextAlignment(.center)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func column(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.dim)
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func list<T, ID: Hashable>(_ items: [T], id: KeyPath<T, ID>, empty: String,
                                       @ViewBuilder row: @escaping (T) -> some View) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 3) {
                if items.isEmpty {
                    Text(empty).font(.system(size: 11)).foregroundStyle(Theme.dim).padding(.top, 4)
                }
                ForEach(items, id: id) { row($0) }
            }
        }
    }

    private func row(_ icon: Image, _ text: String, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            icon.frame(width: 14, height: 14).font(.system(size: 11)).foregroundStyle(Theme.dim)
            Text(text).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 4)
            if focus.canRemove {
                Button(action: remove) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.dim)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func add() {
        badDomain = !focus.addDomain(newDomain)
        if !badDomain { newDomain = "" }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { panel.urls.forEach(focus.addApp) }
    }
}
