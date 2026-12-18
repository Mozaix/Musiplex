import Observation
import SwiftUI
#if os(macOS)
import AudioToolbox
import CoreAudio
#else
import AVFoundation
#endif

// The ear under the volume bar: a rough guess at how loud the music is at your ears, and
// how long a day that is safe for. Green is fine, yellow is loud, red is too loud, black can
// damage hearing in minutes.
//
// It's an estimate, not a measurement: it goes by the device's volume, Musiplex's own
// volume and Sound settings, and whether you're on headphones or speakers, assuming
// typical modern music. Same steps as the page's hearingEstimate() in musiplex.html.

enum HearingRisk: Int, Comparable {
    case safe, loud, tooLoud, danger

    init(db: Double) {
        self = db >= 100 ? .danger : db >= 90 ? .tooLoud : db >= 80 ? .loud : .safe
    }

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    var color: Color {
        switch self {
        case .safe: return .green
        case .loud: return .yellow
        case .tooLoud: return .red
        case .danger: return .black
        }
    }
}

struct HearingEstimate: Equatable {
    /// Estimated level at each ear, in dB SPL (nil = silent).
    var left: Double?
    var right: Double?
    var headphones: Bool

    var loudest: Double? { [left, right].compactMap { $0 }.max() }
    var risk: HearingRisk { loudest.map(HearingRisk.init(db:)) ?? .safe }
    /// One side is clearly louder than the other.
    var uneven: Bool {
        guard let l = left, let r = right else { return false }
        return abs(l - r) >= 2
    }

    /// Minutes a day this level is safe for: 85 dB for 8 hours, half as long for every 3 dB
    /// more (the NIOSH rule).
    static func safeMinutes(_ db: Double) -> Double { 480 / pow(2, (db - 85) / 3) }

    var summary: String {
        guard let db = loudest else { return "Silent" }
        let minutes = Self.safeMinutes(db)
        let time = minutes >= 90 ? "\(Int((minutes / 60).rounded())) h" : "\(max(1, Int(minutes.rounded()))) min"
        switch risk {
        case .safe: return "Safe volume"
        case .loud: return "Loud · about \(time) a day"
        case .tooLoud: return "Too loud · about \(time) a day"
        case .danger: return "Way too loud · damage in \(time)"
        }
    }

    var detail: String {
        var text = "Estimated \(headphones ? "at your ears" : "from the speakers"): "
        if let l = left, let r = right, uneven {
            text += "left about \(Int(l.rounded())) dB, right about \(Int(r.rounded())) dB."
        } else if let db = loudest {
            text += "about \(Int(db.rounded())) dB."
        } else {
            text += "silent."
        }
        text += " Under 80 dB is fine all day; 85 dB is safe for 8 hours, and every 3 dB more halves that. At 100 dB and up, hearing damage starts within about 15 minutes."
        text += " It's a guess from the volume settings and typical music, not a measurement."
        return text
    }

    /// - Parameters:
    ///   - system: the device's volume, 0…1.
    ///   - app: Musiplex's own volume, 0…1 (1 where the device's volume is all there is).
    static func make(system: Double, app: Double, headphones: Bool, builtInSpeaker: Bool, sound: SoundSettings) -> HearingEstimate {
        // Typical music at full volume: about 100 dB in earbuds and headphones (Apple and EU
        // limits sit there), less from speakers at listening distance.
        let top = headphones ? 100.0 : builtInSpeaker ? 80 : 88
        guard system > 0.005, app > 0.005 else { return HearingEstimate(left: nil, right: nil, headphones: headphones) }
        // Volume steps are close to even in dB: about 48 dB from the bottom step to the top.
        let base = top - 48 * (1 - min(system, 1)) + 20 * log10(min(app, 1))
        let side = sound.levelsDB
        return HearingEstimate(left: base + side.left, right: base + side.right, headphones: headphones)
    }
}

extension SoundSettings {
    /// How much louder or quieter each side is because of these settings, in dB, as
    /// SoundProcessor applies them (equalizer boosts count half: they make up some of the
    /// headroom taken off).
    var levelsDB: (left: Double, right: Double) {
        guard enabled else { return (0, 0) }
        let lift = Swift.max(0, eq.max() ?? 0)
        let fixLift = fixOn ? Swift.max(0, (fix.left + fix.right).max() ?? 0) : 0
        let base = -lift / 2 + 20 * log10(Swift.min(Swift.max(boost, 0.01), Self.maxBoost))
        let b = Swift.min(Swift.max(balance, -1), 1)
        func db(_ x: Double) -> Double { 20 * log10(Swift.max(x, 1e-4)) }
        let l = base + (fixOn && fix.left.count == 3 ? fix.left[1] - fixLift : 0) + db(b > 0 ? 1 - b : 1)
        let r = base + (fixOn && fix.right.count == 3 ? fix.right[1] - fixLift : 0) + db(b < 0 ? 1 + b : 1)
        return (l, r)
    }
}

/// Reads the device's volume and output while an ear is on screen.
@MainActor @Observable
final class HearingMonitor {
    static let shared = HearingMonitor()

    private(set) var systemVolume: Double = 1
    private(set) var headphones = false
    private(set) var builtInSpeaker = false

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var watchers = 0

    func start() {
        watchers += 1
        guard timer == nil else { return }
        read()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { HearingMonitor.shared.read() }
        }
    }

    func stop() {
        watchers = max(0, watchers - 1)
        if watchers == 0 { timer?.invalidate(); timer = nil }
    }

    func estimate(app: Double) -> HearingEstimate {
        HearingEstimate.make(system: systemVolume, app: app, headphones: headphones,
                             builtInSpeaker: builtInSpeaker, sound: SoundTuning.shared.settings)
    }

    private func read() {
        #if os(macOS)
        let out = MacOutput.read()
        set(volume: out.volume, headphones: out.headphones, builtIn: out.builtIn)
        #else
        let session = AVAudioSession.sharedInstance()
        let ports = session.currentRoute.outputs
        let ear: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP]
        let phones = ports.contains { ear.contains($0.portType) && !Self.soundsLikeSpeaker($0.portName) }
        set(volume: Double(session.outputVolume), headphones: phones,
            builtIn: ports.contains { $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver })
        #endif
    }

    private func set(volume: Double, headphones: Bool, builtIn: Bool) {
        if abs(volume - systemVolume) > 0.001 { systemVolume = volume }
        if headphones != self.headphones { self.headphones = headphones }
        if builtIn != builtInSpeaker { builtInSpeaker = builtIn }
    }

    nonisolated static func soundsLikeSpeaker(_ name: String) -> Bool {
        let n = name.lowercased()
        return ["speaker", "soundbar", "boom", "flip", "charge", "car", "sonos", "homepod", "tv"].contains { n.contains($0) }
    }
}

#if os(macOS)
/// The Mac's current output: its volume and whether it's headphones.
private enum MacOutput {
    static func read() -> (volume: Double, headphones: Bool, builtIn: Bool) {
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
              id != 0 else { return (1, false, false) }

        var volume = Float32(1)
        size = UInt32(MemoryLayout<Float32>.size)
        addr = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                          mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        if AudioHardwareServiceGetPropertyData(id, &addr, 0, nil, &size, &volume) != noErr { volume = 1 }
        var muted = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        addr.mSelector = kAudioDevicePropertyMute
        if AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &muted) == noErr, muted != 0 { volume = 0 }

        let transport = uint32(id, kAudioDevicePropertyTransportType, scope: kAudioObjectPropertyScopeGlobal)
        let name = deviceName(id).lowercased()
        let named = ["airpods", "beats", "head", "bud", "ear", "phones", "buds"].contains { name.contains($0) }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn:
            // The headphone jack is the built-in device with the "headphones" source picked.
            let source = uint32(id, kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeOutput)
            let jack = source == 0x6864_706E /* 'hdpn' */
            return (Double(volume), jack, !jack)
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return (Double(volume), !HearingMonitor.soundsLikeSpeaker(name) || named, false)
        default:
            return (Double(volume), named, false)
        }
    }

    private static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope) -> UInt32 {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr ? value : 0
    }

    private static func deviceName(_ id: AudioObjectID) -> String {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr, let name else { return "" }
        return name.takeRetainedValue() as String
    }
}
#endif

/// The small ear (or two, when one side is louder) with a short note, for under a volume bar.
struct HearingBadge: View {
    /// Musiplex's own volume, 0…1 (1 where only the device's volume counts).
    let app: Double
    var showText = true
    private var monitor: HearingMonitor { .shared }

    var body: some View {
        let e = monitor.estimate(app: app)
        HStack(spacing: 5) {
            if e.uneven {
                ear(e.left, "L")
                ear(e.right, "R")
            } else {
                ear(e.loudest, nil)
            }
            if showText {
                Text(e.summary)
                    .font(.caption2.weight(e.risk >= .tooLoud ? .bold : .medium))
                    .foregroundStyle(e.risk == .safe ? Theme.dim : e.risk == .danger ? .white : e.risk.color)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .fixedSize()
        .help(e.detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hearing: \(e.summary). \(e.detail)")
        .animation(.easeOut(duration: 0.2), value: e.risk)
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
    }

    private func ear(_ db: Double?, _ side: String?) -> some View {
        let risk = db.map(HearingRisk.init(db:)) ?? .safe
        return HStack(spacing: 1) {
            Image(systemName: "ear.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(risk.color)
                .frame(width: 16, height: 16)
                // Black needs a light disc behind it to show on the dark player.
                .background(Circle().fill(risk == .danger ? Color.white : Color.white.opacity(0.08)))
                .overlay(Circle().stroke(risk == .danger ? Color.red : .clear, lineWidth: 1.5))
            if let side {
                Text(side).font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.75))
            }
        }
    }
}
