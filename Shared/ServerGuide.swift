import SwiftUI
import AVFoundation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// "Host Your Own Server": the whole Musiplex Online set-up on an Android device, a Linux computer
/// or a Windows PC at home, one step at a time, played like a video (each screen draws itself, a
/// hand shows what to tap, a voice reads the step, then it moves on) or stepped through by hand. Every command has Copy and Share, so it can be sent to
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
                          : "Musiplex: commands for the computer's Terminal, one at a time (press Enter after each):\n\n")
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

/// Reads each step out loud while the guide plays (3.3.9), so it's a video you can follow with
/// your eyes on the other device. Uses the system's voice, offline.
@MainActor
final class GuideNarrator: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var done: CheckedContinuation<Void, Never>?
    private var current: ObjectIdentifier?
    private var length = 1
    /// How far through the step's words it is, 0…1.
    var onProgress: (Double) -> Void = { _ in }

    override init() {
        super.init()
        synth.delegate = self
    }

    /// Says it and returns when it's said (or stopped).
    func say(_ text: String) async {
        stop()
        let spoken = text.replacingOccurrences(of: " › ", with: ", ")
            .replacingOccurrences(of: "→", with: " to ")
            .replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "(", with: ", ").replacingOccurrences(of: ")", with: ",")
        let u = AVSpeechUtterance(string: spoken)
        u.voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        u.postUtteranceDelay = 0.6
        length = max(1, (spoken as NSString).length)
        current = ObjectIdentifier(u)
        await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                done = c
                synth.speak(u)
            }
        } onCancel: {
            Task { @MainActor in self.stop() }
        }
    }

    func stop() {
        current = nil
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        finish()
    }

    private func finish() {
        done?.resume()
        done = nil
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u)
        Task { @MainActor in if id == self.current { self.onProgress(1); self.finish() } }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u), at = range.location + range.length
        Task { @MainActor in if id == self.current { self.onProgress(Double(at) / Double(self.length)) } }
    }
}

struct ServerGuideView: View {
    var kind: ServerKind = .android
    /// Starts playing when it opens, like a video.
    var autoplay = true
    var close: () -> Void
    @AppStorage("guideVoice") private var voice = true
    @State private var index = 0
    @State private var playing = false
    @State private var shown = 0          // lines of the screen drawn so far
    @State private var typed = 0          // letters of the command being typed
    @State private var drawn: Int?        // the step whose screen is finished
    @State private var copied: String?
    @State private var progress = 0.0     // through this step, for the timeline
    @State private var pointing = false   // the hand that shows what to tap
    @State private var tapping = false
    @State private var narrator = GuideNarrator()

    private var steps: [GuideStep] { kind.steps }
    private var step: GuideStep { steps[index] }
    private var hasCommands: Bool { steps.contains { $0.command != nil } }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    screen
                    Text("Step \(index + 1) of \(steps.count)").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                    Text(step.title).font(.title2.bold())
                    Text(step.body).font(.body).foregroundStyle(Theme.text.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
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
        .foregroundStyle(Theme.text)
        .background(Theme.bg.ignoresSafeArea())
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 640, minHeight: 680, idealHeight: 760)
        #endif
        .task(id: "\(index)-\(playing)-\(voice)") { await run() }
        .onAppear {
            narrator.onProgress = { p in withAnimation(.linear(duration: 0.25)) { progress = max(progress, p) } }
            if autoplay { playing = true }
        }
        .onDisappear { narrator.stop() }
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: 12) {
            ServerIcon(kind: kind, size: 20)
                .frame(width: 34, height: 34)
                .background(Theme.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(kind.title).font(.headline)
                Text(kind.place).font(.caption).foregroundStyle(Theme.dim)
            }
            Spacer()
            if hasCommands {
                ShareLink(item: ServerGuide.allCommands(kind)) {
                    Image(systemName: "square.and.arrow.up").font(.body.weight(.semibold))
                }
                .help(kind == .android ? "Send all the commands to your Android device" : "Send all the commands to your computer")
                .accessibilityLabel("Share all commands")
            }
            Button("Done") { narrator.stop(); close() }.fontWeight(.semibold)
        }
        .tint(Theme.accent)
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    /// The drawn screen: Termux, a browser, Android's settings or a router page.
    private var screen: some View {
        let scene = step.scene
        let terminal = scene.kind == .terminal
        let target = pointAt(scene)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if scene.kind == .browser || scene.kind == .router {
                    ForEach(0..<3) { _ in Circle().fill(Theme.text.opacity(0.25)).frame(width: 7, height: 7) }
                }
                Image(systemName: symbol(scene.kind)).font(.caption2)
                Text(scene.bar).font(.caption.weight(.semibold)).lineLimit(1)
                Spacer()
            }
            .foregroundStyle(terminal ? Color.green.opacity(0.9) : Theme.dim)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Theme.text.opacity(0.06))
            VStack(alignment: .leading, spacing: terminal ? 4 : 9) {
                ForEach(Array(scene.lines.enumerated()), id: \.offset) { i, line in
                    if i < shown || (i == shown && line.style == .cmd && typed > 0) {
                        lineView(line, current: i == shown, terminal: terminal)
                            .overlay(alignment: .bottomTrailing) {
                                if i == target, pointing { pointer }
                            }
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading)
        }
        .background(terminal ? Color.black : Theme.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.text.opacity(0.12)))
        .shadow(color: Theme.accent.opacity(0.18), radius: 18, y: 6)
        .animation(.easeOut(duration: 0.25), value: shown)
        .accessibilityElement(children: .combine)
    }

    /// A hand that moves to what you'd tap or look at, and taps it.
    private var pointer: some View {
        ZStack {
            Circle().strokeBorder(Theme.accent, lineWidth: 2)
                .frame(width: 30, height: 30)
                .scaleEffect(tapping ? 1.6 : 0.4)
                .opacity(tapping ? 0 : 0.9)
                .offset(x: -14, y: -14)
            Image(systemName: "hand.point.up.left.fill")
                .font(.system(size: 24))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 4, y: 2)
                .scaleEffect(tapping ? 0.85 : 1)
        }
        .offset(x: 18, y: 22)
        .transition(.offset(x: 60, y: 60).combined(with: .opacity))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// What the hand points at: the button to press, else the line to look for. Not in a terminal,
    /// where the typing shows what to do.
    private func pointAt(_ scene: GuideScene) -> Int? {
        guard scene.kind != .terminal else { return nil }
        return scene.lines.lastIndex { $0.style == .btn } ?? scene.lines.firstIndex { $0.style == .hl }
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
                .foregroundStyle(terminal ? Color.yellow : Theme.text)
                .padding(.horizontal, terminal ? 0 : 8).padding(.vertical, terminal ? 0 : 6)
                .background(terminal ? Color.clear : Theme.accent.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
                .overlay(terminal ? nil : RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.accent))
        case .ok:
            Text(line.text).font(terminal ? mono : .callout.weight(.semibold)).foregroundStyle(.green)
        case .btn:
            Text(line.text).font(.callout.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(Theme.accent, in: Capsule())
                .scaleEffect(tapping && pointing ? 0.94 : 1)
        case .field:
            Text(line.text).font(.callout).foregroundStyle(Theme.text.opacity(0.75))
                .frame(maxWidth: 320, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Theme.text.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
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

    /// One bar per step, like a video's: tap one to jump there.
    private var timeline: some View {
        HStack(spacing: 4) {
            ForEach(steps.indices, id: \.self) { i in
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.text.opacity(0.15))
                        Capsule().fill(Theme.gradient)
                            .frame(width: g.size.width * (i < index ? 1 : i > index ? 0 : progress))
                    }
                }
                .frame(height: i == index ? 6 : 4)
                .frame(height: 22)
                .contentShape(Rectangle())
                .onTapGesture { go(i) }
                #if os(macOS)
                .help(steps[i].title)
                #endif
            }
        }
        .animation(.easeOut(duration: 0.2), value: index)
        .padding(.horizontal, 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(index + 1) of \(steps.count): \(step.title)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: go(index + 1)
            case .decrement: go(index - 1)
            default: break
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 4) {
            timeline.padding(.top, 6)
            HStack(spacing: 10) {
                Button { go(index - 1) } label: { Image(systemName: "backward.fill").frame(width: 36, height: 36) }
                    .disabled(index == 0)
                    .accessibilityLabel("Previous step")
                Button {
                    if !playing, index == steps.count - 1 { go(0) }
                    playing.toggle()
                } label: {
                    Label(playing ? "Pause" : (index == 0 && drawn == nil ? "Play" : "Play from here"),
                          systemImage: playing ? "pause.fill" : "play.fill")
                        .frame(minWidth: 120, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                Button { go(index + 1) } label: { Image(systemName: "forward.fill").frame(width: 36, height: 36) }
                    .disabled(index == steps.count - 1)
                    .accessibilityLabel("Next step")
                Button { voice.toggle() } label: {
                    Image(systemName: voice ? "speaker.wave.2.fill" : "speaker.slash.fill").frame(width: 30, height: 36)
                }
                .accessibilityLabel(voice ? "Turn the voice off" : "Turn the voice on")
                #if os(macOS)
                .help(voice ? "Turn the voice off" : "Read each step out loud")
                #endif
            }
            .buttonStyle(.bordered)
            .tint(Theme.accent)
            .padding(.bottom, 12)
        }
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
        guard steps.indices.contains(i), i != index else { return }
        narrator.stop()
        pointing = false
        tapping = false
        progress = 0
        index = i
    }

    /// Draws this step's screen (unless it already is), shows what to tap, then, while playing,
    /// reads it out (or waits long enough to read it) and moves on.
    private func run() async {
        let lines = step.scene.lines
        if drawn != index {
            shown = 0
            typed = 0
            pointing = false
            progress = 0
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
            if pointAt(step.scene) != nil {
                withAnimation(.spring(duration: 0.6)) { pointing = true }
                try? await Task.sleep(for: .milliseconds(700))
                if Task.isCancelled { return }
                withAnimation(.easeOut(duration: 0.35)) { tapping = true }
                try? await Task.sleep(for: .milliseconds(450))
                tapping = false
            }
        }
        guard playing else { narrator.stop(); return }
        let reading = max(5, Double(step.body.split(separator: " ").count) * 0.3), began = Date.now
        if voice { await narrator.say("\(step.title). \(step.body)") }
        if Task.isCancelled { return }
        let spoke = Date.now.timeIntervalSince(began)
        if spoke < reading * 0.4 {                    // no voice, or it couldn't speak: time to read it
            let from = progress, ticks = max(1, Int((reading - spoke) * 4))
            for tick in 1...ticks {
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { return }
                withAnimation(.linear(duration: 0.25)) { progress = from + (1 - from) * Double(tick) / Double(ticks) }
            }
        }
        guard !Task.isCancelled, playing else { return }
        progress = 1
        if index < steps.count - 1 { go(index + 1) } else { playing = false }
    }
}
