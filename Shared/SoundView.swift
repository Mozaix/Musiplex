import SwiftUI

/// The Sound tab (Mac sidebar, iPhone/iPad tab): equalizer, volume boost past 100 %,
/// left–right balance, and the left–right check with its one-click fix.
struct SoundView: View {
    var showsTitle: Bool
    @State private var tuning = SoundTuning.shared

    init(showsTitle: Bool = true) { self.showsTitle = showsTitle }

    var body: some View {
        let s = tuning.settings
        VStack(alignment: .leading, spacing: 18) {
            header(s)
            listening(s)
            equalizer(s)
            boost(s)
            balance(s)
            check(s)
        }
        .frame(maxWidth: 760, alignment: .leading)
        .onAppear { tuning.startMeters() }
        .onDisappear { tuning.stopMeters(); tuning.stopCheck() }
    }

    // MARK: Header

    private func header(_ s: SoundSettings) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsTitle {
                HStack {
                    Text("Sound").font(.system(size: 26, weight: .bold))
                    Spacer()
                    Button("Reset All") { tuning.resetAll() }
                        .disabled(s.eq.allSatisfy { $0 == 0 } && s.boost == 1 && s.balance == 0 && !s.fixOn)
                }
            }
            Toggle(isOn: Binding(get: { s.enabled }, set: { on in tuning.settings.enabled = on })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sound tuning").font(.headline)
                    Text(s.enabled ? "On for music playing on this \(tuning.deviceWord)."
                                   : "Off: music plays untouched. Changing anything below turns it on.")
                        .font(.caption).foregroundStyle(Theme.dim)
                }
            }
            .toggleStyle(.switch)
            .tint(Theme.accent)
            .padding(16)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    // MARK: Listening (leveling, headphones, crossfeed)

    private func listening(_ s: SoundSettings) -> some View {
        SoundCard(title: "Listening", symbol: "headphones") {
            Toggle(isOn: Binding(get: { s.level }, set: { on in tuning.settings.level = on })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Volume leveling").font(.callout.weight(.semibold))
                    Text("Every song about as loud as the last. Loud songs come down; nothing is pushed up.")
                        .font(.caption).foregroundStyle(Theme.dim)
                }
            }
            .toggleStyle(.switch).tint(Theme.accent)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Headphones").font(.callout.weight(.semibold))
                    Text("A gentle starting curve for popular models, on top of the equalizer.")
                        .font(.caption).foregroundStyle(Theme.dim)
                }
                Spacer()
                Menu {
                    ForEach(SoundPresets.headphones, id: \.name) { h in
                        Button(h.name) { tuning.change { $0.headphone = h.name } }
                    }
                } label: {
                    Text(s.headphone).font(.callout.weight(.semibold))
                }
                .fixedSize()
            }
            Toggle(isOn: Binding(get: { s.crossfeed }, set: { on in tuning.change { $0.crossfeed = on } })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Crossfeed").font(.callout.weight(.semibold))
                    Text("Blends a little of each side into the other, so old stereo mixes sound less split on headphones.")
                        .font(.caption).foregroundStyle(Theme.dim)
                }
            }
            .toggleStyle(.switch).tint(Theme.accent)
        }
    }

    // MARK: Equalizer

    private func equalizer(_ s: SoundSettings) -> some View {
        SoundCard(title: "Equalizer", symbol: "slider.vertical.3") {
            HStack {
                Menu {
                    ForEach(SoundPresets.all, id: \.name) { p in
                        Button(p.name) { tuning.applyPreset(p.name) }
                    }
                } label: {
                    Label(s.preset, systemImage: "music.note.list")
                        .font(.callout.weight(.semibold))
                }
                .fixedSize()
                Spacer()
                Button("Flat") { tuning.applyPreset("Flat") }
                    .disabled(s.eq.allSatisfy { $0 == 0 })
            }
            HStack(alignment: .bottom, spacing: 2) {
                VStack(alignment: .trailing) {
                    Text("+12").font(.caption2)
                    Spacer()
                    Text("0").font(.caption2)
                    Spacer()
                    Text("−12").font(.caption2)
                }
                .foregroundStyle(Theme.dim)
                .frame(height: 160)
                .padding(.bottom, 20)
                ForEach(0..<SoundSettings.bands.count, id: \.self) { i in
                    EQBand(label: SoundSettings.bandLabels[i], value: s.eq[i]) { tuning.setBand(i, $0) }
                }
            }
            .opacity(s.enabled ? 1 : 0.55)
            Text("Drag a bar up or down. Boosting bands lowers the overall level by the same amount, so loud songs stay clean. Turn your volume up to make up for it.")
                .font(.caption).foregroundStyle(Theme.dim)
        }
    }

    // MARK: Volume boost

    private func boost(_ s: SoundSettings) -> some View {
        SoundCard(title: "Volume Boost", symbol: "speaker.wave.3.fill") {
            HStack(spacing: 12) {
                Image(systemName: "speaker.fill").foregroundStyle(Theme.dim)
                Slider(value: Binding(get: { s.boost }, set: { v in tuning.change { $0.boost = (v * 20).rounded() / 20 } }),
                       in: 1...SoundSettings.maxBoost)
                Image(systemName: "speaker.wave.3.fill").foregroundStyle(Theme.dim)
                Text("\(Int((s.boost * 100).rounded())) %")
                    .font(.callout.weight(.semibold)).monospacedDigit()
                    .frame(width: 58, alignment: .trailing)
            }
            HStack(spacing: 6) {
                Circle().fill(tuning.meters.limiting > 0.5 ? Theme.accent2 : Color.green).frame(width: 7, height: 7)
                Text(tuning.meters.limiting > 0.5
                     ? "Limiter is evening out peaks (\(String(format: "%.1f", tuning.meters.limiting)) dB), so it stays clean."
                     : "Past 100 %, a limiter catches loud peaks instead of letting them crackle.")
                    .font(.caption).foregroundStyle(Theme.dim)
            }
            if s.boost > 1 {
                Text("Loud sound for a long time can hurt your hearing. Turn the boost back down when you don't need it.")
                    .font(.caption).foregroundStyle(Theme.dim)
            }
        }
    }

    // MARK: Balance

    private func balance(_ s: SoundSettings) -> some View {
        SoundCard(title: "Left / Right Balance", symbol: "headphones") {
            HStack(spacing: 12) {
                Text("L").font(.callout.weight(.bold))
                Slider(value: Binding(get: { s.balance }, set: { v in
                    tuning.change { $0.balance = abs(v) < 0.04 ? 0 : (v * 50).rounded() / 50 }
                }), in: -1...1)
                Text("R").font(.callout.weight(.bold))
            }
            HStack {
                Text(balanceText(s.balance)).font(.caption).foregroundStyle(Theme.dim)
                Spacer()
                Button("Centre") { tuning.change { $0.balance = 0 } }.disabled(s.balance == 0)
            }
            VStack(spacing: 6) {
                LevelBar(label: "L", level: tuning.meters.left)
                LevelBar(label: "R", level: tuning.meters.right)
            }
        }
    }

    private func balanceText(_ b: Double) -> String {
        if b == 0 { return "Both sides at the same level." }
        let pct = Int((abs(b) * 100).rounded())
        return b > 0 ? "Right louder: left side turned down \(pct) %." : "Left louder: right side turned down \(pct) %."
    }

    // MARK: Left–right check

    private func check(_ s: SoundSettings) -> some View {
        SoundCard(title: "Left–Right Check", symbol: "ear") {
            if tuning.systemBalanceOff, let b = tuning.systemBalance {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Your Mac is set to play the \(b < 0.5 ? "left" : "right") side louder (System Settings › Sound › Balance).")
                        .font(.callout)
                    Spacer()
                    Button("Centre It") { tuning.centreSystemBalance() }
                }
            }
            if let c = tuning.check {
                running(c)
            } else if let v = tuning.verdict {
                result(v)
            } else {
                Text("Finds out if one side of your headphones or speakers is quieter. A soft tone switches between left and right at three pitches. Tell it which side sounds louder until they match. Then it can fix the difference in one click. Music pauses while it runs.")
                    .font(.callout).foregroundStyle(Theme.dim)
                #if os(iOS)
                Text("Also worth checking: Settings › Accessibility › Audio & Visual › Balance.")
                    .font(.caption).foregroundStyle(Theme.dim)
                #endif
                Button { tuning.startCheck() } label: {
                    Label("Check Left and Right", systemImage: "play.fill").fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
            }
            if s.fixOn || !s.fix.isZero {
                Divider().overlay(Color.white.opacity(0.08))
                Toggle(isOn: Binding(get: { s.fixOn }, set: { on in tuning.change { $0.fixOn = on } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Left–right fix").font(.callout.weight(.semibold))
                        Text(fixText(s.fix)).font(.caption).foregroundStyle(Theme.dim)
                    }
                }
                .toggleStyle(.switch).tint(Theme.accent)
            }
        }
    }

    private func running(_ c: EarCheck) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Tone \(c.stage + 1) of \(EarCheck.tones.count)").font(.callout.weight(.semibold))
                Text(["low", "middle", "high"][min(c.stage, 2)] + " pitch").font(.callout).foregroundStyle(Theme.dim)
                Spacer()
                Button("Stop") { tuning.stopCheck() }
            }
            Text("Which side sounds louder?").font(.title3.weight(.semibold))
            HStack(spacing: 10) {
                answer("Left", "l.circle.fill", .left)
                answer("Same", "equal.circle.fill", .same)
                answer("Right", "r.circle.fill", .right)
            }
            CheckMarker(offset: c.offset)
            Text(feedback(c)).font(.callout.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            Text("Choose Same when they match, or when you can't tell: that moves on to the next pitch. Keep your volume where you normally listen.")
                .font(.caption).foregroundStyle(Theme.dim)
        }
        .animation(.easeOut(duration: 0.2), value: c)
    }

    /// Says what the last answer did, so every press shows.
    private func feedback(_ c: EarCheck) -> String {
        if c.lastDirection > 0 { return "Left turned down, right turned up (\(c.answers)). Listen again: which is louder now?" }
        if c.lastDirection < 0 { return "Right turned down, left turned up (\(c.answers)). Listen again: which is louder now?" }
        return c.stage == 0 ? "Listen to a few beeps, then choose." : "Got it. Now the \(["low", "middle", "high"][min(c.stage, 2)]) pitch."
    }

    private func answer(_ title: String, _ icon: String, _ a: EarCheck.Answer) -> some View {
        Button { tuning.answer(a) } label: {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title2)
                Text(title).font(.callout.weight(.semibold))
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(a == .same ? Theme.raised : Theme.accent.opacity(0.18),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(AnswerButtonStyle())
    }

    private func result(_ v: EarVerdict) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: v.balanced ? "checkmark.circle.fill" : "waveform.badge.exclamationmark")
                    .font(.title2).foregroundStyle(v.balanced ? Color.green : Theme.accent2)
                Text(v.summary).font(.callout)
            }
            HStack(spacing: 6) {
                ForEach(0..<v.results.count, id: \.self) { i in
                    let d = v.results[i]
                    Text("\(["Low", "Middle", "High"][i]): \(abs(d) < 0.25 ? "even" : String(format: "%@ %.1f dB", d > 0 ? "R" : "L", abs(d)))")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Theme.raised, in: Capsule())
                }
            }
            HStack {
                if !v.balanced {
                    Button { tuning.applyFix() } label: {
                        Label("Fix It", systemImage: "wand.and.stars").fontWeight(.semibold)
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                }
                Button(v.balanced ? "Done" : "Not Now") { tuning.dismissVerdict() }
                Button("Check Again") { tuning.startCheck() }
            }
        }
    }

    /// What the fix does as it's applied: it only turns sides down (see SoundProcessor.update).
    private func fixText(_ f: EarFix) -> String {
        let lift = max(0, (f.left + f.right).max() ?? 0)
        let parts = [("Left", f.left), ("Right", f.right)].compactMap { name, v -> String? in
            let down = lift - (v.count == 3 ? v[1] : 0)
            return down >= 0.05 ? "\(name) side turned down \(String(format: "%.1f", down)) dB" : nil
        }
        return (parts.isEmpty ? "Both sides at the same level" : parts.joined(separator: ", ")) + " (lows and highs adjusted separately)."
    }
}

// MARK: - Pieces

struct SoundCard<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: symbol).font(.headline)
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// The check's buttons: they dip and light up when pressed.
private struct AnswerButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(Color.white.opacity(configuration.isPressed ? 0.18 : 0).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)))
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Where the check's tone sits between the two sides now; it moves with every answer.
private struct CheckMarker: View {
    let offset: Double

    var body: some View {
        HStack(spacing: 10) {
            Text("L").font(.caption.weight(.bold))
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1)).frame(height: 6)
                    Rectangle().fill(Color.white.opacity(0.3)).frame(width: 1, height: 14).offset(x: g.size.width / 2)
                    Circle().fill(Theme.gradient).frame(width: 16, height: 16)
                        .offset(x: (g.size.width - 16) * CGFloat((offset / EarCheck.maxOffset + 1) / 2))
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 18)
            Text("R").font(.caption.weight(.bold))
        }
        .foregroundStyle(Theme.dim)
        .accessibilityElement()
        .accessibilityLabel("Tone balance")
        .accessibilityValue(offset == 0 ? "centre" : "\(String(format: "%.0f", abs(offset))) decibels louder on the \(offset > 0 ? "right" : "left")")
    }
}

/// One equalizer band: drag up or down (−12…+12 dB).
private struct EQBand: View {
    let label: String
    let value: Double
    let set: (Double) -> Void

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { g in
                let h = g.size.height
                let y = CGFloat((12 - value) / 24) * h
                ZStack(alignment: .top) {
                    Capsule().fill(Color.white.opacity(0.08)).frame(width: 6, height: h)
                    Rectangle().fill(Color.white.opacity(0.25)).frame(width: 12, height: 1).offset(y: h / 2)
                    Capsule().fill(Theme.gradient)
                        .frame(width: 6, height: max(2, abs(y - h / 2)))
                        .offset(y: min(y, h / 2))
                    Circle().fill(.white).frame(width: 16, height: 16)
                        .shadow(color: .black.opacity(0.4), radius: 2)
                        .offset(y: y - 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .contentShape(Rectangle())
                .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { d in
                    set(12 - Double(min(max(d.location.y / max(h, 1), 0), 1)) * 24)
                })
            }
            .frame(height: 160)
            Text(label).font(.caption2.weight(.semibold)).foregroundStyle(Theme.dim)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel("\(label) hertz")
        .accessibilityValue("\(String(format: "%+.1f", value)) decibels")
        .accessibilityAdjustableAction { dir in
            set(value + (dir == .increment ? 1 : -1))
        }
    }
}

/// Live level of one side, on a decibel scale.
private struct LevelBar: View {
    let label: String
    let level: Double

    var body: some View {
        let db = 20 * log10(max(level, 1e-5))
        let k = min(max((db + 60) / 60, 0), 1)
        HStack(spacing: 8) {
            Text(label).font(.caption.weight(.bold)).foregroundStyle(Theme.dim).frame(width: 12)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule().fill(Theme.gradient).frame(width: g.size.width * k)
                }
            }
            .frame(height: 6)
            .animation(.linear(duration: 0.1), value: k)
        }
    }
}
