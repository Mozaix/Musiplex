#if os(macOS) || os(iOS)
import Foundation
import Observation
import SwiftUI
import WebKit

/// The browser's ad blocker (4.3): EasyList, the list most ad blockers use, turned into WebKit's own rules, so
/// WebKit does the blocking and pages load faster. Each device gets the list itself, once a week; until then, or
/// without internet, the short built-in list does it. Pop-ups a page opens by itself are stopped too.
@MainActor @Observable
final class AdBlock {
    static let shared = AdBlock()
    var on = UserDefaults.standard.object(forKey: "browserBlockAds") as? Bool ?? true {
        didSet { UserDefaults.standard.set(on, forKey: "browserBlockAds") }
    }
    /// How many rules are in use (0: only the built-in list).
    private(set) var count = UserDefaults.standard.integer(forKey: "adRuleCount")
    @ObservationIgnored private var lists: [WKContentRuleList] = []
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var saved: Task<Void, Never>?

    private nonisolated static let source = URL(string: "https://easylist.to/easylist/easylist.txt")!
    /// Goes up when the rules are made differently.
    private static let version = 2

    /// Puts the rules on a page's web view, now and again when a newer list is ready.
    func apply(to web: WKWebView) {
        let controller = web.configuration.userContentController
        controller.removeAllContentRuleLists()
        guard on else { return }
        for list in lists { controller.add(list) }
        if saved == nil { saved = Task { await self.loadSaved() } }
        if loading == nil { loading = Task { await self.load(); self.loading = nil } }
        let running = loading
        Task { [weak web] in
            await running?.value
            guard let web, self.on else { return }
            let controller = web.configuration.userContentController
            controller.removeAllContentRuleLists()
            for list in self.lists { controller.add(list) }
        }
    }

    /// The rules this device already has go on the page, and only then does it open: the first page has no ads either.
    func open(_ web: WKWebView, then start: @escaping () -> Void) {
        apply(to: web)
        guard on else { return start() }
        Task {
            await saved?.value
            if on {
                let controller = web.configuration.userContentController
                controller.removeAllContentRuleLists()
                for list in lists { controller.add(list) }
            }
            start()
        }
    }

    private func loadSaved() async {
        let store = WKContentRuleListStore.default()!
        if count > 0, UserDefaults.standard.integer(forKey: "adRuleVersion") == Self.version,
           let net = try? await store.contentRuleList(forIdentifier: "easylist-net"),
           let hide = try? await store.contentRuleList(forIdentifier: "easylist-hide") {
            lists = [net, hide]
        }
        if let small = try? await store.compileContentRuleList(forIdentifier: "musiplex-adblock-1", encodedContentRuleList: BrowserHome.adRules) {
            lists.append(small)
        }
    }

    private func load() async {
        await saved?.value
        let store = WKContentRuleListStore.default()!
        let d = UserDefaults.standard
        let made = d.object(forKey: "adRulesMade") as? Date ?? .distantPast
        guard count == 0 || d.integer(forKey: "adRuleVersion") != Self.version || Date().timeIntervalSince(made) > 7 * 86400 else { return }
        guard let (net, hide, n) = await Self.fetch() else { return }
        guard let a = try? await store.compileContentRuleList(forIdentifier: "easylist-net", encodedContentRuleList: net),
              let b = try? await store.compileContentRuleList(forIdentifier: "easylist-hide", encodedContentRuleList: hide) else { return }
        lists = [a, b] + lists.filter { $0.identifier == "musiplex-adblock-1" }
        count = n
        d.set(n, forKey: "adRuleCount"); d.set(Date(), forKey: "adRulesMade"); d.set(Self.version, forKey: "adRuleVersion")
    }

    private nonisolated static func fetch() async -> (String, String, Int)? {
        var request = URLRequest(url: source, timeoutInterval: 40)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count > 100_000 else { return nil }
        return AdRules.make(from: String(decoding: data, as: UTF8.self))
    }

    /// Whether an address belongs to an advertiser we know by name (for pop-ups).
    static func isAd(_ url: URL?) -> Bool {
        guard let host = url?.host()?.lowercased() else { return false }
        return BrowserHome.adHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

/// Slides in when a pop-up was stopped, with a way to open it after all (some sign-in windows are pop-ups too).
struct PopupNote: View {
    let url: URL
    let open: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Label("Pop-up blocked: \(url.host() ?? "")", systemImage: "shield.lefthalf.filled").lineLimit(1)
            Button("Open", action: open).buttonStyle(.plain).foregroundStyle(Theme.accent)
        }
        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Theme.panel, in: Capsule()).overlay(Capsule().strokeBorder(Theme.text.opacity(0.12)))
        .padding(.top, 12).padding(.horizontal, 16)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// EasyList's lines as WebKit content rules (JSON): one text that blocks requests, one that hides ad boxes.
enum AdRules {
    static func make(from text: String) -> (net: String, hide: String, count: Int)? {
        var block: [String] = [], allow: [String] = []
        var generic: [String] = [], pages: [String: [String]] = [:], excepted: [String: [String]] = [:]
        for raw in text.split(separator: "\n") {
            let line = String(raw).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, line.first != "!", line.first != "[", line.utf8.allSatisfy({ $0 < 128 }) else { continue }
            if let r = line.range(of: "#@#") {
                excepted[String(line[r.upperBound...]), default: []] += domains(line[..<r.lowerBound], by: ",").only
                continue
            }
            if line.contains("#?#") || line.contains("#$#") { continue }
            if let r = line.range(of: "##") {
                let selector = String(line[r.upperBound...])
                guard plain(selector) else { continue }
                if r.lowerBound == line.startIndex { generic.append(selector) } else {
                    let d = domains(line[..<r.lowerBound], by: ",")
                    if d.no.isEmpty, !d.only.isEmpty { pages[d.only.sorted().joined(separator: ","), default: []].append(selector) }
                }
                continue
            }
            let free = line.hasPrefix("@@")
            if let rule = network(free ? String(line.dropFirst(2)) : line, free: free) { if free { allow.append(rule) } else { block.append(rule) } }
        }
        guard block.count > 1000 else { return nil }

        var hide: [String] = []
        // Many selectors to a rule keeps WebKit quick; one with exceptions stands alone.
        let shared = generic.filter { excepted[$0] == nil }
        for i in stride(from: 0, to: shared.count, by: 250) {
            hide.append(#"{"trigger":{"url-filter":".*"},"action":{"type":"css-display-none","selector":\#(json(shared[i..<min(i + 250, shared.count)].joined(separator: ", ")))}}"#)
        }
        for s in generic { if let d = excepted[s] {
            hide.append(#"{"trigger":{"url-filter":".*"\#(d.isEmpty ? "" : #","unless-domain":\#(list(d))"#)},"action":{"type":"css-display-none","selector":\#(json(s))}}"#)
        } }
        for (d, s) in pages {
            hide.append(#"{"trigger":{"url-filter":".*","if-domain":\#(list(d.split(separator: ",").map(String.init)))},"action":{"type":"css-display-none","selector":\#(json(s.joined(separator: ", ")))}}"#)
        }
        // WebKit takes 150,000 rules at most.
        let net = Array(block.prefix(140_000 - allow.count)) + allow
        return ("[" + net.joined(separator: ",") + "]", "[" + hide.prefix(140_000).joined(separator: ",") + "]", net.count + generic.count + pages.values.reduce(0) { $0 + $1.count })
    }

    /// One "||ads.example.com^$third-party" as a rule, or nil for what WebKit can't do.
    private static func network(_ line: String, free: Bool) -> String? {
        var pattern = line, options: [Substring] = []
        if let i = line.lastIndex(of: "$"), i != line.startIndex, line[line.index(after: i)...].range(of: "^[a-z~]", options: .regularExpression) != nil {
            pattern = String(line[..<i]); options = line[line.index(after: i)...].split(separator: ",")
        }
        guard !(pattern.hasPrefix("/") && pattern.hasSuffix("/") && pattern.count > 1) else { return nil }
        var types: [String] = [], extra = ""
        for o in options {
            switch o {
            case "third-party", "3p": extra += #","load-type":["third-party"]"#
            case "~third-party", "1p": extra += #","load-type":["first-party"]"#
            case "script": types.append("script")
            case "image": types.append("image")
            case "stylesheet": types.append("style-sheet")
            case "font": types.append("font")
            case "media": types.append("media")
            case "xmlhttprequest", "websocket", "ping", "other", "object": types.append("raw")
            case "popup": types.append("popup")
            case "subdocument", "document": types.append("document")
            case "match-case": break
            default:
                guard o.hasPrefix("domain=") else { return nil }
                let d = domains(o.dropFirst(7), by: "|")
                if !d.only.isEmpty { extra += #","if-domain":\#(list(d.only))"# } else if !d.no.isEmpty { extra += #","unless-domain":\#(list(d.no))"# }
            }
        }
        // "elemhide" and the like never get here; a page itself is only blocked when the rule says so.
        if types.isEmpty { types = ["script", "image", "style-sheet", "font", "media", "raw", "popup"] }
        if types.contains("document"), !free { extra += extra.contains("load-type") ? "" : #","load-type":["third-party"]"# }
        var regex = "", rest = Substring(pattern)
        if rest.hasPrefix("||") { regex = "^[^:]+:(//)?([^/]+\\.)?"; rest = rest.dropFirst(2) }
        else if rest.hasPrefix("|") { regex = "^"; rest = rest.dropFirst() }
        var end = ""
        if rest.hasSuffix("|") { rest = rest.dropLast(); end = "$" }
        guard rest.count > 2 else { return nil }
        for c in rest {
            switch c {
            case "*": regex += ".*"
            case "^": regex += "[/:?=&]"
            case ".", "?", "+", "(", ")", "[", "]", "{", "}", "$", "\\", "|": regex += "\\" + String(c)
            default: regex.append(c)
            }
        }
        let kinds = Array(Set(types)).sorted().map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"trigger":{"url-filter":\#(json(regex + end)),"resource-type":[\#(kinds)]\#(extra)},"action":{"type":"\#(free ? "ignore-previous-rules" : "block")"}}"#
    }

    /// Leaves out selectors only an extension understands, and ":has" inside ":has": WebKit drops the whole rule for one of those.
    private static func plain(_ s: String) -> Bool {
        !s.contains(":-abp") && !s.contains(":contains(") && !s.contains(":has-text") && !s.contains(":matches") && !s.contains(":upward")
            && !s.contains(":xpath") && !s.contains(":style(") && !s.contains(":remove(") && !s.hasPrefix("+js") && !s.contains("{")
            && s.components(separatedBy: ":has(").count < 3
    }

    private static func domains(_ text: some StringProtocol, by separator: Character) -> (only: [String], no: [String]) {
        var only: [String] = [], no: [String] = []
        for d in text.split(separator: separator) where !d.contains("*") && !d.contains("/") {
            if d.hasPrefix("~") { no.append(d.dropFirst().lowercased()) } else { only.append(d.lowercased()) }
        }
        return (only, no)
    }

    private static func list(_ d: [String]) -> String { "[" + d.map { "\"*\($0)\"" }.joined(separator: ",") + "]" }

    private static func json(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\t", with: " ") + "\""
    }
}
#endif
