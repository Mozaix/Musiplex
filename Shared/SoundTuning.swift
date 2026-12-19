import AVFoundation
import MediaToolbox
import Observation
import os
#if os(macOS)
import AudioToolbox
import CoreAudio
#else
import UIKit
#endif

/// The Sound tab on the Mac, iPhone and iPad: keeps the settings, hooks the
/// equalizer / boost / balance / ear fix into every song the player loads, and runs the
/// left–right check. The maths is in SoundDSP.swift.
@MainActor @Observable
final class SoundTuning {
    static let shared = SoundTuning()

    var settings: SoundSettings {
        didSet {
            guard settings != oldValue else { return }
            SoundBus.shared.publish(settings)
            if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: Self.key) }
            if settings.enabled != oldValue.enabled || settings.analyse != oldValue.analyse { refreshPlayers() }
            if settings.level != oldValue.level { onLevel?() }
        }
    }
    private(set) var meters = SoundMeters()
    /// The left–right check while it runs (nil otherwise).
    private(set) var check: EarCheck?
    /// The last finished check's result, until it's applied or dismissed.
    private(set) var verdict: EarVerdict?
    /// The Mac's own left–right balance (0 left … 0.5 centre … 1 right); nil on iPhone/iPad
    /// or when the output has none.
    private(set) var systemBalance: Float?
    /// Pauses the music during the check (set by the app).
    @ObservationIgnored var pauseMusic: (() -> Void)?
    /// Volume leveling switched on or off (the player re-applies it).
    @ObservationIgnored var onLevel: (() -> Void)?

    @ObservationIgnored private weak var core: PlayerCore?
    @ObservationIgnored private var meterTimer: Timer?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var tone: TonePlayer?
    private static let key = "soundSettings"

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(SoundSettings.self, from: data) {
            settings = saved
        } else {
            settings = SoundSettings()
        }
        SoundBus.shared.publish(settings)
    }

    var deviceWord: String {
        #if os(macOS)
        return "Mac"
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }

    // MARK: Changing settings (any change turns sound tuning on)

    func change(_ edit: (inout SoundSettings) -> Void) {
        var s = settings
        edit(&s)
        s.enabled = true
        settings = s
    }

    func setBand(_ i: Int, _ db: Double) {
        guard SoundSettings.bands.indices.contains(i) else { return }
        change { s in
            s.eq[i] = (min(max(db, -12), 12) * 2).rounded() / 2
            let eq = s.eq
            s.preset = SoundPresets.all.first { $0.gains == eq }?.name ?? "Custom"
        }
    }

    func applyPreset(_ name: String) {
        guard let p = SoundPresets.all.first(where: { $0.name == name }) else { return }
        change { $0.eq = p.gains; $0.preset = p.name }
    }

    func resetAll() {
        var s = SoundSettings()
        s.enabled = settings.enabled
        settings = s
    }

    // MARK: Hooking into the player

    func register(_ core: PlayerCore) { self.core = core }

    /// Called for every song the player loads.
    func prepare(_ item: AVPlayerItem) {
        guard settings.enabled || settings.analyse else { return }
        Task { @MainActor in
            guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first,
                  self.settings.enabled || self.settings.analyse, item.audioMix == nil else { return }
            item.audioMix = SoundTap.mix(for: track)
        }
    }

    /// Sound tuning turned on or off: add or remove it on what's already playing.
    private func refreshPlayers() {
        for item in core?.items ?? [] {
            if settings.enabled || settings.analyse { prepare(item) } else { item.audioMix = nil }
        }
    }

    // MARK: Meters (only while the Sound tab is open)

    func startMeters() {
        guard meterTimer == nil else { return }
        readSystemBalance()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                let me = SoundTuning.shared
                let m = SoundBus.shared.takeMeters()
                if m != me.meters { me.meters = m }
                me.ticks += 1
                if me.ticks % 10 == 0 { me.readSystemBalance() }
            }
        }
    }

    private func readSystemBalance() {
        #if os(macOS)
        let b = SystemBalance.get()
        if b != systemBalance { systemBalance = b }
        #endif
    }

    /// Whether the Mac itself plays one side louder (System Settings › Sound › Balance).
    var systemBalanceOff: Bool { systemBalance.map { abs($0 - 0.5) > 0.02 } ?? false }

    func centreSystemBalance() {
        #if os(macOS)
        SystemBalance.set(0.5)
        readSystemBalance()
        #endif
    }

    /// The visualizer's bands right now (empty when nothing is measured).
    func bands() -> [Double] { SoundBus.shared.bands() }

    func stopMeters() {
        meterTimer?.invalidate()
        meterTimer = nil
    }

    // MARK: Left–right check

    func startCheck() {
        pauseMusic?()
        verdict = nil
        check = EarCheck()
        if tone == nil { tone = TonePlayer() }
        updateTone()
        tone?.start()
    }

    func answer(_ a: EarCheck.Answer) {
        guard var c = check else { return }
        c.answer(a)
        if c.done {
            check = nil
            verdict = c.verdict
            tone?.stop()
        } else {
            check = c
            updateTone()
        }
    }

    func stopCheck() {
        check = nil
        tone?.stop()
    }

    private func updateTone() {
        guard let c = check else { return }
        tone?.set(frequency: c.tone, leftDB: c.leftDB, rightDB: c.rightDB)
    }

    /// The one-click fix: applies the check's correction (and on a Mac, centres the
    /// system balance if it was off).
    func applyFix() {
        if systemBalanceOff { centreSystemBalance() }
        guard let v = verdict else { return }
        change {
            $0.fix = v.fix
            $0.fixOn = !v.fix.isZero
        }
        verdict = nil
    }

    func dismissVerdict() { verdict = nil }
}

// MARK: - Between the app and the audio thread

/// Hands settings to the audio thread and levels back, without the audio thread ever waiting.
final class SoundBus: @unchecked Sendable {
    static let shared = SoundBus()
    private struct State {
        var settings = SoundSettings()
        var version = 0
        var meters = SoundMeters()
        var bands: [Double] = []
        var bandsAt = 0.0
    }
    private let lock = OSAllocatedUnfairLock(initialState: State())

    func publish(_ s: SoundSettings) {
        lock.withLock { $0.settings = s; $0.version &+= 1 }
    }

    /// New settings, if they changed since `version`. Never blocks (audio thread).
    func read(newerThan version: Int) -> (SoundSettings, Int)? {
        let r: (SoundSettings, Int)?? = lock.withLockIfAvailable { st in
            st.version == version ? nil : (st.settings, st.version)
        }
        return r ?? nil
    }

    /// Never blocks (audio thread); a missed report just means one less meter update.
    func report(_ m: SoundMeters) {
        _ = lock.withLockIfAvailable {
            $0.meters.merge(m)
            if !m.bands.isEmpty { $0.bands = m.bands; $0.bandsAt = Date().timeIntervalSince1970 }
        }
    }

    /// Latest visualizer bands (not cleared by the Sound tab's meters); empty once stale.
    func bands() -> [Double] {
        lock.withLock { Date().timeIntervalSince1970 - $0.bandsAt < 0.5 ? $0.bands : [] }
    }

    func takeMeters() -> SoundMeters {
        lock.withLock { st in
            let m = st.meters
            st.meters = SoundMeters()
            return m
        }
    }
}

// MARK: - The audio tap

/// Runs SoundProcessor on a player item's audio, via an MTAudioProcessingTap.
private final class TapBox {
    var processor: SoundProcessor?
    var version = -1
    var usable = false
    var active = false
    var interleaved = false
    var channels = 2
}

enum SoundTap {
    static func mix(for track: AVAssetTrack) -> AVAudioMix? {
        let box = Unmanaged.passRetained(TapBox())
        var callbacks = MTAudioProcessingTapCallbacks(
            version: Int32(kMTAudioProcessingTapCallbacksVersion_0),
            clientInfo: box.toOpaque(),
            init: tapInit, finalize: tapFinalize, prepare: tapPrepare, unprepare: tapUnprepare, process: tapProcess)
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                                MTAudioProcessingTapCreationFlags(kMTAudioProcessingTapCreationFlag_PostEffects), &tap)
        guard status == noErr, let tap else {
            box.release()
            return nil
        }
        let params = AVMutableAudioMixInputParameters(track: track)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }
}

private func box(_ tap: MTAudioProcessingTap) -> TapBox {
    Unmanaged<TapBox>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
}

private let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, storage in
    storage.pointee = clientInfo
}

private let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    Unmanaged<TapBox>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, format in
    let b = box(tap)
    let f = format.pointee
    b.usable = f.mFormatID == kAudioFormatLinearPCM && f.mFormatFlags & kAudioFormatFlagIsFloat != 0 && f.mBitsPerChannel == 32
    b.interleaved = f.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
    b.channels = Int(f.mChannelsPerFrame)
    b.processor = SoundProcessor(rate: f.mSampleRate)
    b.version = -1
}

private let tapUnprepare: MTAudioProcessingTapUnprepareCallback = { tap in
    box(tap).processor = nil
}

private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, frames, _, buffers, framesOut, flagsOut in
    guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr else { return }
    let b = box(tap)
    guard b.usable, let p = b.processor else { return }
    if let fresh = SoundBus.shared.read(newerThan: b.version) {
        b.version = fresh.1
        b.active = fresh.0.enabled
        p.analyse = fresh.0.analyse
        if b.active { p.update(fresh.0) }
    }
    guard b.active || p.analyse else { return }
    let list = UnsafeMutableAudioBufferListPointer(buffers)
    let n = Int(framesOut.pointee)
    guard n > 0, list.count > 0, let first = list[0].mData?.assumingMemoryBound(to: Float.self) else { return }
    if !b.active {
        let second = !b.interleaved && list.count > 1 ? list[1].mData?.assumingMemoryBound(to: Float.self) : nil
        p.measure(first, second: second, frames: n, channels: b.interleaved ? max(1, Int(list[0].mNumberChannels)) : 1)
    } else if b.interleaved {
        p.processInterleaved(first, frames: n, channels: max(1, Int(list[0].mNumberChannels)))
    } else {
        let second = list.count > 1 ? list[1].mData?.assumingMemoryBound(to: Float.self) : nil
        p.process(left: first, right: second, frames: n)
    }
    SoundBus.shared.report(p.meters)
}

// MARK: - Test tone for the left–right check

/// A soft tone that alternates left, right, left, right (0.35 s each, short gaps),
/// at a set level per side. It bypasses the Sound settings: it tests the hardware.
@MainActor
final class TonePlayer {
    private let engine = AVAudioEngine()
    private let params = ToneParams()

    init() {
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate > 0 ? rate : 48000, channels: 2) else { return }
        let node = Self.makeNode(format: format, params: params)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    /// Built outside the main actor: the block runs on the audio thread.
    nonisolated private static func makeNode(format: AVAudioFormat, params: ToneParams) -> AVAudioSourceNode {
        let sr = format.sampleRate
        return AVAudioSourceNode(format: format) { _, _, frameCount, abl -> OSStatus in
            params.render(UnsafeMutableAudioBufferListPointer(abl), frames: Int(frameCount), rate: sr)
            return noErr
        }
    }

    func set(frequency: Double, leftDB: Double, rightDB: Double) {
        params.write(ToneParams.Values(on: true, frequency: frequency, leftDB: leftDB, rightDB: rightDB))
    }

    func start() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        if !engine.isRunning { try? engine.start() }
    }

    func stop() {
        params.write(ToneParams.Values())
        engine.stop()
    }
}

private final class ToneParams: @unchecked Sendable {
    struct Values: Sendable {
        var on = false, frequency = 1000.0, leftDB = 0.0, rightDB = 0.0
    }
    private let lock = OSAllocatedUnfairLock(initialState: (Values(), 0))
    // Only touched by the audio thread:
    private var last = Values()
    private var round = 0
    private var phase = 0.0, time = 0.0
    private var nowLeft = 0.0, nowRight = 0.0

    /// New tone or levels. The left–right cycle starts over, so the change is heard right away.
    func write(_ v: Values) { lock.withLock { $0 = (v, $0.1 &+ 1) } }

    /// 1 s cycle: left 0–0.35 s, gap, right 0.5–0.85 s, gap. 15 ms fades, so no clicks.
    func render(_ list: UnsafeMutableAudioBufferListPointer, frames: Int, rate: Double) {
        if let (v, r) = lock.withLockIfAvailable({ $0 }) {
            last = v
            if r != round { round = r; time = 0.88 }   // a short gap, then left again
        }
        let p = last
        let left = list.count > 0 ? list[0].mData?.assumingMemoryBound(to: Float.self) : nil
        let right = list.count > 1 ? list[1].mData?.assumingMemoryBound(to: Float.self) : nil
        let base = 0.05   // about −26 dBFS: clearly audible, never loud
        let gl = base * pow(10, p.leftDB / 20), gr = base * pow(10, p.rightDB / 20)
        let ease = 1 - exp(-1 / (0.004 * rate))   // starting over mid-beep fades instead of clicking
        for i in 0..<frames {
            let c = time.truncatingRemainder(dividingBy: 1)
            let s = sin(phase)
            nowLeft += ((p.on ? gl * Self.envelope(c, 0, 0.35) : 0) - nowLeft) * ease
            nowRight += ((p.on ? gr * Self.envelope(c, 0.5, 0.85) : 0) - nowRight) * ease
            left?[i] = Float(s * nowLeft)
            right?[i] = Float(s * nowRight)
            phase += 2 * .pi * p.frequency / rate
            if phase > 2 * .pi { phase -= 2 * .pi }
            time += 1 / rate
            if time > 1000 { time -= 1000 }
        }
    }

    private static func envelope(_ c: Double, _ a: Double, _ b: Double) -> Double {
        guard c >= a, c < b else { return 0 }
        return min(1, (c - a) / 0.015, (b - c) / 0.015)
    }
}

// MARK: - macOS output balance

#if os(macOS)
/// The Mac's own left–right balance for the current output (System Settings › Sound ›
/// Output › Balance). 0 = left, 0.5 = centre, 1 = right. nil if the device has none.
enum SystemBalance {
    private static func device() -> AudioObjectID? {
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
              id != 0 else { return nil }
        return id
    }

    private static var address: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainBalance,
                                   mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func get() -> Float? {
        guard let dev = device() else { return nil }
        var addr = address
        var value = Float32(0.5)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioHardwareServiceGetPropertyData(dev, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    @discardableResult
    static func set(_ v: Float) -> Bool {
        guard let dev = device() else { return false }
        var addr = address
        var value = Float32(min(max(v, 0), 1))
        return AudioHardwareServiceSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }
}
#endif
