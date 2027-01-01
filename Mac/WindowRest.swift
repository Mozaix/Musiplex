import SwiftUI
import AppKit

/// The main window lets go of its page while nobody can see it (closed, minimized, or behind other windows for two
/// minutes), which is most of what Musiplex keeps in memory (4.5). It's back the moment the window shows again, on the
/// same page; the music, the server, the notch and the menu bar never depend on it.
struct WindowRest<Content: View>: View {
    @Environment(AppModel.self) private var model
    @State private var resting = false
    @State private var window: NSWindow?
    @State private var wait: Task<Void, Never>?
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            if resting { Theme.bg.ignoresSafeArea() } else { content() }
        }
        .background(WindowFinder { window = $0; look() })
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
            if let w = note.object as? NSWindow, w === window { look() }
        }
        // Should macOS ever forget to say that it shows again: it does when it's used.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if let w = note.object as? NSWindow, w === window { resting = false; look() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            resting = false
            look()
        }
    }

    private func look() {
        wait?.cancel()
        guard let window, !window.occlusionState.contains(.visible) else { resting = false; return }
        wait = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                guard !Task.isCancelled else { return }
                if free(window) {
                    resting = true
                    try? await Task.sleep(for: .seconds(2))
                    ArtCache.shared.purge()
                    Memory.giveBack()
                    return
                }
            }
        }
    }

    /// Not in the middle of something: Settings (installs, sign-ins), a sheet, or words being typed.
    private func free(_ window: NSWindow) -> Bool {
        model.route != .settings && window.attachedSheet == nil && !model.library.scanning
            && (window.firstResponder as? NSTextView)?.string.isEmpty != false        // (the search field has the focus by itself)
    }
}

/// The window a view is in.
private struct WindowFinder: NSViewRepresentable {
    let found: (NSWindow?) -> Void
    final class Finder: NSView {
        var found: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            let window = window, found = found
            DispatchQueue.main.async { found?(window) }
        }
    }
    func makeNSView(context: Context) -> Finder { let v = Finder(); v.found = found; return v }
    func updateNSView(_ v: Finder, context: Context) {}
}

enum Memory {
    /// Freed memory goes back to macOS, instead of being kept in case it's needed again.
    static func giveBack() {
        Task.detached(priority: .utility) { malloc_zone_pressure_relief(nil, 0) }
    }
}
