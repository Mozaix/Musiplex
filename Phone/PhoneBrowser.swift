import SwiftUI
import UIKit
import WebKit

/// Musiplex's built-in browser on the iPhone and iPad (like the Mac's): back, forward, reload,
/// home and an address bar, with ads and trackers blocked. It opens at BrowserHome.url.
/// While Focus is on, its websites don't open here either. Music you download goes to the
/// Floaters folder (and on to your Mac); other files go to Files › Musiplex › Downloads.
@MainActor @Observable
final class PhoneBrowserModel: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    let web: WKWebView
    var address = ""
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var loading = false
    private(set) var progress = 0.0
    /// Shown for a moment when Focus mode stops a site.
    private(set) var blocked: String?
    /// The latest download: its file name, how far along it is, and where it went.
    private(set) var saving: (name: String, progress: Double, floater: Bool, done: Bool, failed: Bool)?
    @ObservationIgnored private var downloadWatch: NSKeyValueObservation?

    @ObservationIgnored private var observers: [NSKeyValueObservation] = []

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()          // keeps logins and cookies
        config.allowsInlineMediaPlayback = true
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.underPageBackgroundColor = UIColor(Theme.bg)      // the page itself stays white unless it says otherwise
        observers = [
            web.observe(\.canGoBack, options: [.initial, .new]) { [weak self] w, _ in
                MainActor.assumeIsolated { self?.canGoBack = w.canGoBack } },
            web.observe(\.canGoForward, options: [.initial, .new]) { [weak self] w, _ in
                MainActor.assumeIsolated { self?.canGoForward = w.canGoForward } },
            web.observe(\.isLoading, options: [.initial, .new]) { [weak self] w, _ in
                MainActor.assumeIsolated { self?.loading = w.isLoading } },
            web.observe(\.estimatedProgress, options: [.new]) { [weak self] w, _ in
                MainActor.assumeIsolated { self?.progress = w.estimatedProgress } },
            web.observe(\.url, options: [.new]) { [weak self] w, _ in
                MainActor.assumeIsolated {
                    if let url = w.url { self?.address = url.absoluteString }
                } },
        ]
        AdBlock.shared.open(web) { [weak self] in self?.goHome() }
    }

    func goHome() { go(BrowserHome.url) }

    func go(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let url: URL?
        if t.hasPrefix("http://") || t.hasPrefix("https://") {
            url = URL(string: t)
        } else if t.contains("."), !t.contains(" ") {
            url = URL(string: "https://" + t)
        } else {
            var comps = URLComponents(string: "https://www.google.com/search")!
            comps.queryItems = [URLQueryItem(name: "q", value: t)]
            url = comps.url
        }
        guard let url else { return }
        address = url.absoluteString
        web.load(URLRequest(url: url))
    }

    func reloadOrStop() {
        if loading { web.stopLoading() } else if web.url == nil { goHome() } else { web.reload() }
    }

    /// Focus mode's websites, while it's on.
    static func focusBlocks(_ host: String?) -> Bool {
        let focus = PhoneFocus.shared.state
        guard focus.on, let h = host?.lowercased(), !h.isEmpty else { return false }
        return focus.domains.contains { d in
            let d = d.lowercased()
            return !d.isEmpty && (h == d || h.hasSuffix("." + d))
        }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        guard let url = navigationAction.request.url else { return (.allow, preferences) }
        let scheme = url.scheme?.lowercased() ?? ""
        if !["http", "https", "about", "blob", "data"].contains(scheme) {      // mailto:, tel:, app links
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            return (.cancel, preferences)
        }
        if navigationAction.targetFrame?.isMainFrame ?? true, Self.focusBlocks(url.host()) {
            showBlocked(url.host() ?? "")
            return (.cancel, preferences)
        }
        return (navigationAction.shouldPerformDownload ? .download : .allow, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        // Anything the browser can't show, that says "attachment", or that is music, is a download.
        if !navigationResponse.canShowMIMEType { return .download }
        if let http = navigationResponse.response as? HTTPURLResponse,
           let disposition = http.value(forHTTPHeaderField: "Content-Disposition"), disposition.lowercased().hasPrefix("attachment") {
            return .download
        }
        if navigationResponse.isForMainFrame, let mime = navigationResponse.response.mimeType,
           mime.hasPrefix("audio/") || mime == "application/octet-stream" {
            return .download
        }
        return .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { adopt(download) }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { adopt(download) }

    // MARK: Downloads → Floaters

    private func adopt(_ download: WKDownload) {
        download.delegate = self
        saving = ("Downloading…", 0, false, false, false)
        downloadWatch = download.progress.observe(\.fractionCompleted) { [weak self] p, _ in
            let value = p.fractionCompleted
            Task { @MainActor in
                guard let self, var s = self.saving, !s.done, value - s.progress > 0.02 || value >= 1 else { return }
                s.progress = value
                self.saving = s
            }
        }
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        let target = PhoneFloaters.destination(for: suggestedFilename)
        let floater = target.deletingLastPathComponent().standardizedFileURL == PhoneFloaters.folder.standardizedFileURL
        saving = (target.lastPathComponent, saving?.progress ?? 0, floater, false, false)
        return target
    }

    func downloadDidFinish(_ download: WKDownload) { finishDownload(failed: false) }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) { finishDownload(failed: true) }

    private func finishDownload(failed: Bool) {
        downloadWatch = nil
        guard var s = saving else { return }
        s.done = true
        s.failed = failed
        s.progress = failed ? s.progress : 1
        saving = s
        let name = s.name
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if self.saving?.name == name, self.saving?.done == true { self.saving = nil }
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // The page process was ended (e.g. memory): load it again.
        if webView.url != nil { webView.reload() } else { goHome() }
    }

    /// Links that open a new window open here instead.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url, url.scheme?.hasPrefix("http") == true {
            if AdBlock.shared.on, navigationAction.navigationType != .linkActivated || AdBlock.isAd(url) { stopped(url) } else { webView.load(URLRequest(url: url)) }
        }
        return nil
    }

    /// A pop-up the page opened by itself (no link was clicked): it stays shut, and you can still open it.
    private(set) var popup: URL?

    private func stopped(_ url: URL) {
        popup = url
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            if self.popup == url { self.popup = nil }
        }
    }

    func openPopup() {
        if let popup { web.load(URLRequest(url: popup)) }
        popup = nil
    }

    func toggleAds() {
        AdBlock.shared.on.toggle()
        AdBlock.shared.apply(to: web)
        web.reload()
    }

    private func showBlocked(_ host: String) {
        blocked = host
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            if self.blocked == host { self.blocked = nil }
        }
    }
}

struct PhoneBrowserView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var browser: PhoneBrowserModel?
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let browser {
                page(browser)
            } else {
                Spacer()
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(Theme.scheme)
        .task { if browser == nil { browser = PhoneBrowserModel() } }
    }

    @ViewBuilder private func page(_ browser: PhoneBrowserModel) -> some View {
        @Bindable var browser = browser
        HStack(spacing: 8) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
                    .frame(width: 36, height: 36).background(Theme.raised, in: Circle())
            }
            .accessibilityLabel("Close browser")
            HStack(spacing: 6) {
                Image(systemName: browser.address.hasPrefix("https") ? "lock.fill" : "globe")
                    .font(.system(size: 11)).foregroundStyle(Theme.dim)
                TextField("Search or enter a site", text: $browser.address)
                    .keyboardType(.webSearch)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($typing)
                    .onSubmit { browser.go(browser.address); typing = false }
            }
            .padding(.horizontal, 12).frame(height: 36)
            .background(Theme.raised, in: Capsule())
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Theme.panel)

        ProgressView(value: browser.loading ? browser.progress : 0)
            .tint(Theme.accent)
            .frame(height: 2)
            .opacity(browser.loading ? 1 : 0)

        PhoneWebView(web: browser.web)
            .overlay(alignment: .top) {
                if let host = browser.blocked {
                    Label("\(host) is blocked by Focus mode", systemImage: "scope")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Theme.panel, in: Capsule())
                        .padding(.top, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .overlay(alignment: .top) {
                if let popup = browser.popup { PopupNote(url: popup) { browser.openPopup() } }
            }
            .animation(.spring(duration: 0.3), value: browser.popup)
            .animation(.spring(duration: 0.3), value: browser.blocked)
            .overlay(alignment: .bottom) {
                if let s = browser.saving {
                    HStack(spacing: 10) {
                        Image(systemName: s.failed ? "exclamationmark.triangle.fill" : s.done ? "checkmark.circle.fill" : "arrow.down.circle")
                            .foregroundStyle(s.failed ? .orange : Theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(s.failed ? "Download failed"
                                 : s.done ? (s.floater ? "Saved to Floaters · sending to your Mac" : "Saved to Files › Musiplex › Downloads")
                                 : "Downloading… \(Int(s.progress * 100))%")
                                .font(.caption).foregroundStyle(Theme.dim)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.panel, in: Capsule())
                    .padding(.bottom, 12).padding(.horizontal, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(duration: 0.3), value: browser.saving?.name)
            .animation(.spring(duration: 0.3), value: browser.saving?.done)

        HStack {
            toolButton("chevron.left", "Back", enabled: browser.canGoBack) { browser.web.goBack() }
            toolButton("chevron.right", "Forward", enabled: browser.canGoForward) { browser.web.goForward() }
            toolButton(browser.loading ? "xmark" : "arrow.clockwise", browser.loading ? "Stop" : "Reload", enabled: true) {
                browser.reloadOrStop()
            }
            toolButton("house", "Home", enabled: true) { browser.goHome() }
            toolButton(AdBlock.shared.on ? "shield.lefthalf.filled" : "shield.slash", AdBlock.shared.on ? "Ads are blocked. Allow them" : "Ads are allowed. Block them", enabled: true) { browser.toggleAds() }
        }
        .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 4)
        .background(Theme.panel.ignoresSafeArea(edges: .bottom))
    }

    private func toolButton(_ symbol: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 19, weight: .semibold))
                .frame(maxWidth: .infinity).frame(height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
    }
}

private struct PhoneWebView: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
