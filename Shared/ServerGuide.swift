import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// "Host Your Own Server": the whole Musiplex Online set-up on an Android device or a Linux
/// computer at home, one step at a time, played like a video (each screen draws itself, then it
/// moves on) or stepped through by hand. Every command has Copy and Share, so it can be sent to
/// that device. The steps are made by Linux/cloud/guide_steps.py (ServerGuideSteps.swift); the
/// web page (Android, Windows, Linux) has the same.
struct GuideStep: Identifiable {
    let title: String
    let body: String
    let command: String?
    let link: String?
    let linkLabel: String?
    let scene: GuideScene
    var id: String { title }
}

struct GuideScene {
    enum Kind { case terminal, phone, browser, router }
    let kind: Kind
    let bar: String
    let lines: [GuideLine]
}

struct GuideLine {
    enum Style { case cmd, out, hl, ok, btn, field, big }
    let style: Style
    let text: String
    init(_ style: Style, _ text: String) { self.style = style; self.text = text }
}

enum ServerGuide {
    /// Every command in order, to send to the server device in one go.
    static func allCommands(_ kind: ServerKind) -> String {
        (kind == .android ? "Musiplex: commands for Termux, one at a time (press Enter after each):\n\n"
                          : "Musiplex: commands for the Linux computer's Terminal, one at a time (press Enter after each):\n\n")
            + kind.steps.compactMap(\.command)
                .filter { !$0.hasPrefix("sv ") && !$0.hasPrefix("sudo systemctl") }
                .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                .joined(separator: "\n\n")
    }

    static func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

struct ServerGuideView: View {
    var kind: ServerKind = .android
    var close: () -> Void
    @State private var index = 0
    @State private var playing = false
    @State private var shown = 0          // lines of the screen drawn so far
    @State private var typed = 0          // letters of the command being typed
    @State private var drawn: Int?        // the step whose screen is finished
    @State private var copied: String?

    private var steps: [GuideStep] { kind.steps }
    private var step: GuideStep { steps[index] }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    screen
                    Text("Step \(index + 1) of \(steps.count)").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                    Text(step.title).font(.title2.bold())
                    Text(step.body).font(.body).foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                    if let command = step.command { commandBox(command) }
                    if let link = step.link, let url = URL(string: link) {
                        Link(destination: url) {
                            Label(step.linkLabel ?? link, systemImage: "arrow.up.right.square")
                                .font(.callout.weight(.semibold))
                        }
                        .tint(Theme.accent)
                    }
                }
                .padding(20)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
            controls
        }
        .foregroundStyle(.white)
        .background(Theme.bg.ignoresSafeArea())
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 640, minHeight: 680, idealHeight: 760)
        #endif
        .task(id: "\(index)-\(playing)") { await run() }
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: 12) {
            ServerIcon(kind: kind, size: 20)
                .frame(width: 34, height: 34)
                .background(Theme.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(kind.title).font(.headline)
                Text(kind == .android ? "Musiplex Online on an Android device at home" : "Musiplex Online on a Linux computer at home")
                    .font(.caption).foregroundStyle(Theme.dim)
            }
            Spacer()
            ShareLink(item: ServerGuide.allCommands(kind)) {
                Image(systemName: "square.and.arrow.up").font(.body.weight(.semibold))
            }
            .help(kind == .android ? "Send all the commands to your Android device" : "Send all the commands to your Linux computer")
            .accessibilityLabel("Share all commands")
            Button("Done", action: close).fontWeight(.semibold)
        }
        .tint(Theme.accent)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .overlay(alignment: .bottom) {
            GeometryReader { g in
                Rectangle().fill(Theme.gradient)
                    .frame(width: g.size.width * CGFloat(index + 1) / CGFloat(steps.count), height: 3)
                    .animation(.easeInOut, value: index)
            }
            .frame(height: 3)
        }
    }

    /// The drawn screen: Termux, a browser, Android's settings or a router page.
    private var screen: some View {
        let scene = step.scene
        let terminal = scene.kind == .terminal
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if scene.kind == .browser || scene.kind == .router {
                    ForEach(0..<3) { _ in Circle().fill(.white.opacity(0.25)).frame(width: 7, height: 7) }
                }
                Image(systemName: symbol(scene.kind)).font(.caption2)
                Text(scene.bar).font(.caption.weight(.semibold)).lineLimit(1)
                Spacer()
            }
            .foregroundStyle(terminal ? Color.green.opacity(0.9) : Theme.dim)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.white.opacity(0.06))
            VStack(alignment: .leading, spacing: terminal ? 4 : 9) {
                ForEach(Array(scene.lines.enumerated()), id: \.offset) { i, line in
                    if i < shown || (i == shown && line.style == .cmd && typed > 0) {
                        lineView(line, current: i == shown, terminal: terminal)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading)
        }
        .background(terminal ? Color.black : Theme.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .shadow(color: Theme.accent.opacity(0.18), radius: 18, y: 6)
        .animation(.easeOut(duration: 0.25), value: shown)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func lineView(_ line: GuideLine, current: Bool, terminal: Bool) -> some View {
        let mono = Font.system(.footnote, design: .monospaced)
        switch line.style {
        case .cmd:
            let text = current ? String(line.text.prefix(typed)) : line.text
            HStack(alignment: .top, spacing: 6) {
                Text("$").foregroundStyle(.green)
                Text(text + (current || line.text.isEmpty ? "▍" : "")).foregroundStyle(.white)
            }
            .font(mono)
        case .out:
            Text(line.text).font(terminal ? mono : .callout).foregroundStyle(.white.opacity(0.5))
        case .hl:
            Text(line.text).font(terminal ? mono.weight(.semibold) : .callout.weight(.semibold))
                .foregroundStyle(terminal ? Color.yellow : .white)
                .padding(.horizontal, terminal ? 0 : 8).padding(.vertical, terminal ? 0 : 6)
                .background(terminal ? Color.clear : Theme.accent.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
                .overlay(terminal ? nil : RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.accent))
        case .ok:
            Text(line.text).font(terminal ? mono : .callout.weight(.semibold)).foregroundStyle(.green)
        case .btn:
            Text(line.text).font(.callout.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(Theme.accent, in: Capsule())
        case .field:
            Text(line.text).font(.callout).foregroundStyle(.white.opacity(0.75))
                .frame(maxWidth: 320, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        case .big:
            Text(line.text).font(.title.bold())
        }
    }

    private func commandBox(_ command: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(command).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.black, in: RoundedRectangle(cornerRadius: 10))
            HStack(spacing: 10) {
                Button {
                    ServerGuide.copy(command)
                    copied = command
                } label: {
                    Label(copied == command ? "Copied" : "Copy", systemImage: copied == command ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
                ShareLink(item: command) { Label(kind == .android ? "Send to Android" : "Send to Computer", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.bordered)
            }
            .tint(Theme.accent)
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button { go(index - 1) } label: { Image(systemName: "backward.fill").frame(width: 44, height: 36) }
                .disabled(index == 0)
                .accessibilityLabel("Previous step")
            Button {
                if !playing, index == steps.count - 1 { go(0) }
                playing.toggle()
            } label: {
                Label(playing ? "Pause" : (index == 0 && drawn == nil ? "Play" : "Play from here"),
                      systemImage: playing ? "pause.fill" : "play.fill")
                    .frame(minWidth: 150, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            Button { go(index + 1) } label: { Image(systemName: "forward.fill").frame(width: 44, height: 36) }
                .disabled(index == steps.count - 1)
                .accessibilityLabel("Next step")
        }
        .buttonStyle(.bordered)
        .tint(Theme.accent)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Theme.panel)
    }

    // MARK: Playing

    private func symbol(_ kind: GuideScene.Kind) -> String {
        switch kind {
        case .terminal: "terminal"
        case .phone: "iphone"
        case .browser: "globe"
        case .router: "wifi.router"
        }
    }

    private func go(_ i: Int) {
        guard steps.indices.contains(i) else { return }
        index = i
    }

    /// Draws this step's screen (unless it already is), then, while playing, waits long enough
    /// to read it and moves on.
    private func run() async {
        let lines = step.scene.lines
        if drawn != index {
            shown = 0
            typed = 0
            try? await Task.sleep(for: .milliseconds(350))
            for line in lines {
                if Task.isCancelled { return }
                if line.style == .cmd, !line.text.isEmpty {
                    for n in 1...line.text.count {
                        typed = n
                        try? await Task.sleep(for: .milliseconds(28))
                        if Task.isCancelled { return }
                    }
                    try? await Task.sleep(for: .milliseconds(300))
                } else {
                    try? await Task.sleep(for: .milliseconds(450))
                }
                if Task.isCancelled { return }
                typed = 0
                shown += 1
            }
            drawn = index
        }
        guard playing else { return }
        let words = step.body.split(separator: " ").count
        try? await Task.sleep(for: .seconds(max(5, Double(words) * 0.3)))
        guard !Task.isCancelled, playing else { return }
        if index < steps.count - 1 { index += 1 } else { playing = false }
    }
}
