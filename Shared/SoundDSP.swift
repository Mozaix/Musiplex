import Foundation

// The Sound tab's audio maths, with no Apple frameworks in it: the settings, the
// filters, the limiter that lets the volume go past 100 % without clipping, and the
// left–right ear check. SoundTuning.swift plugs this into the player.

/// Everything the Sound tab can change. Saved on this device only: each Mac, iPhone or
/// iPad has its own speakers and headphones, so each keeps its own sound.
struct SoundSettings: Codable, Equatable, Sendable {
    /// Centre frequencies of the ten equalizer bands, in Hz.
    static let bands: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let bandLabels = ["32", "64", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"]
    static let maxBoost = 2.5   // 250 %

    /// Master switch. Off: the music isn't touched at all.
    var enabled = false
    /// Equalizer gain per band, in dB (−12…+12).
    var eq: [Double] = Array(repeating: 0, count: 10)
    var preset = "Flat"
    /// Volume multiplier: 1 = 100 %, up to 2.5 = 250 %.
    var boost: Double = 1
    /// −1 = only the left side, 0 = even, +1 = only the right side.
    var balance: Double = 0
    /// Correction from the left–right check.
    var fix = EarFix()
    var fixOn = false
    /// Volume leveling: every song about as loud as the others (done by the player, not here).
    var level = false
    /// Headphone crossfeed: a little of each side in the other, so it sounds less "inside your head".
    var crossfeed = false
    /// A starting curve for popular headphones, added on top of the equalizer.
    var headphone = "None"
    /// The visualizer is open: measure the music without changing it.
    var analyse = false

    init() {}

    // Tolerant decoding, so settings saved by an older version still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        let e = try c.decodeIfPresent([Double].self, forKey: .eq) ?? []
        eq = e.count == 10 ? e : Array(repeating: 0, count: 10)
        preset = try c.decodeIfPresent(String.self, forKey: .preset) ?? "Flat"
        boost = try c.decodeIfPresent(Double.self, forKey: .boost) ?? 1
        balance = try c.decodeIfPresent(Double.self, forKey: .balance) ?? 0
        fix = try c.decodeIfPresent(EarFix.self, forKey: .fix) ?? EarFix()
        fixOn = try c.decodeIfPresent(Bool.self, forKey: .fixOn) ?? false
        level = try c.decodeIfPresent(Bool.self, forKey: .level) ?? false
        crossfeed = try c.decodeIfPresent(Bool.self, forKey: .crossfeed) ?? false
        headphone = try c.decodeIfPresent(String.self, forKey: .headphone) ?? "None"
        analyse = try c.decodeIfPresent(Bool.self, forKey: .analyse) ?? false
    }

    /// Equalizer plus the headphone curve.
    var totalEQ: [Double] {
        let hp = SoundPresets.headphones.first { $0.name == headphone }?.gains ?? Array(repeating: 0, count: 10)
        return zip(eq, hp).map { max(min($0 + $1, 12), -12) }
    }
}

/// Per-ear correction, in dB, for the low (≈250 Hz), middle (≈1 kHz) and high (≈4 kHz) range.
struct EarFix: Codable, Equatable, Sendable {
    var left: [Double] = [0, 0, 0]
    var right: [Double] = [0, 0, 0]
    var isZero: Bool { (left + right).allSatisfy { abs($0) < 0.05 } }
}

/// Ready-made equalizer settings.
enum SoundPresets {
    static let all: [(name: String, gains: [Double])] = [
        ("Flat", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        ("Bass Boost", [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        ("Bass Reducer", [-6, -5, -4, -2, 0, 0, 0, 0, 0, 0]),
        ("Treble Boost", [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]),
        ("Vocal", [-2, -2, -1, 0, 2, 3, 3, 2, 0, -1]),
        ("Loudness", [5, 4, 2, 0, -1, -1, 0, 2, 4, 5]),
        ("Acoustic", [3, 3, 2, 1, 1, 1, 2, 2, 2, 1]),
        ("Rock", [4, 3, 2, 0, -1, -1, 1, 2, 3, 4]),
        ("Electronic", [4, 4, 2, 0, -2, 0, 1, 2, 4, 4]),
        ("Hip-Hop", [5, 4, 2, 3, -1, -1, 1, 0, 2, 3]),
        ("Podcast", [-4, -3, -1, 1, 3, 4, 3, 1, -1, -3]),
    ]

    /// Gentle starting curves for popular headphones, from how these models are usually
    /// measured (not your own pair). Added on top of the equalizer.
    static let headphones: [(name: String, gains: [Double])] = [
        ("None", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        ("AirPods", [3, 2.5, 1.5, 0, 0, 0, -1, -1.5, 1, 2]),
        ("AirPods Pro", [1.5, 1, 0.5, 0, 0, 0, -0.5, -1, 0.5, 1.5]),
        ("AirPods Max", [0, 0, -0.5, -1, 0, 0.5, 1, -1, -1.5, 1]),
        ("EarPods (wired)", [5, 4.5, 3, 1, 0, 0, -0.5, -1, 1, 2]),
        ("Beats", [-3, -3.5, -3, -1.5, 0, 0.5, 1.5, 2.5, 1, 1]),
        ("Bose QuietComfort", [0, -1, -1.5, -1, 0, 0, 1, 1, -0.5, 1.5]),
        ("Galaxy Buds", [0, -1, -1.5, -1, 0, 0.5, 1, 0.5, -1, 1]),
        ("Sennheiser HD 600/650", [5, 3.5, 1.5, 0, 0, 0, 0.5, -0.5, 1, 3]),
        ("Sony WH-1000XM", [-1, -2, -2.5, -2, -0.5, 0, 1.5, 2, -1, 1]),
    ]
}

// MARK: - Filters

/// One second-order filter (RBJ cookbook), run in transposed direct form II.
struct Biquad {
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0

    static func peak(_ f: Double, q: Double, db: Double, rate: Double) -> Biquad {
        let A = pow(10, db / 40), w = 2 * Double.pi * f / rate, cw = cos(w), alpha = sin(w) / (2 * q)
        let a0 = 1 + alpha / A
        return Biquad(b0: (1 + alpha * A) / a0, b1: -2 * cw / a0, b2: (1 - alpha * A) / a0,
                      a1: -2 * cw / a0, a2: (1 - alpha / A) / a0)
    }

    /// Band-pass (constant peak gain) for measuring one band.
    static func peakBand(_ f: Double, rate: Double) -> Biquad {
        let w = 2 * Double.pi * f / rate, alpha = sin(w) / (2 * 1.2), a0 = 1 + alpha
        return Biquad(b0: alpha / a0, b1: 0, b2: -alpha / a0, a1: -2 * cos(w) / a0, a2: (1 - alpha) / a0)
    }

    static func lowShelf(_ f: Double, db: Double, rate: Double) -> Biquad {
        let A = pow(10, db / 40), w = 2 * Double.pi * f / rate, cw = cos(w)
        let s = 2 * sqrt(A) * (sin(w) / 2 * sqrt(2.0))
        let a0 = (A + 1) + (A - 1) * cw + s
        return Biquad(b0: A * ((A + 1) - (A - 1) * cw + s) / a0,
                      b1: 2 * A * ((A - 1) - (A + 1) * cw) / a0,
                      b2: A * ((A + 1) - (A - 1) * cw - s) / a0,
                      a1: -2 * ((A - 1) + (A + 1) * cw) / a0,
                      a2: ((A + 1) + (A - 1) * cw - s) / a0)
    }

    static func highShelf(_ f: Double, db: Double, rate: Double) -> Biquad {
        let A = pow(10, db / 40), w = 2 * Double.pi * f / rate, cw = cos(w)
        let s = 2 * sqrt(A) * (sin(w) / 2 * sqrt(2.0))
        let a0 = (A + 1) - (A - 1) * cw + s
        return Biquad(b0: A * ((A + 1) + (A - 1) * cw + s) / a0,
                      b1: -2 * A * ((A - 1) + (A + 1) * cw) / a0,
                      b2: A * ((A + 1) + (A - 1) * cw - s) / a0,
                      a1: 2 * ((A - 1) - (A + 1) * cw) / a0,
                      a2: ((A + 1) - (A - 1) * cw - s) / a0)
    }
}

/// The filters for one channel, with their memory.
struct FilterChain {
    var filters: [Biquad] = []
    var z1: [Double] = []
    var z2: [Double] = []

    /// Swaps in new filters, keeping the memory of the ones that stay, so moving a
    /// slider doesn't click.
    mutating func set(_ new: [Biquad]) {
        if new.count != filters.count {
            z1 = Array(repeating: 0, count: new.count)
            z2 = Array(repeating: 0, count: new.count)
        }
        filters = new
    }

    @inline(__always) mutating func run(_ x: Double) -> Double {
        var v = x
        for i in 0..<filters.count {
            let f = filters[i]
            let y = f.b0 * v + z1[i]
            z1[i] = f.b1 * v - f.a1 * y + z2[i]
            z2[i] = f.b2 * v - f.a2 * y
            v = y
        }
        return v
    }
}

// MARK: - Processor

/// Levels measured while the music plays, for the meters in the Sound tab.
struct SoundMeters: Sendable, Equatable {
    /// Loudness (RMS) of what goes to each side, 0…1.
    var left: Double = 0
    var right: Double = 0
    /// How much the limiter turned the music down to keep it clean, in dB (0 = not at all).
    var limiting: Double = 0
    /// Seven bands, low to high, 0…1 (for the visualizer).
    var bands: [Double] = []

    mutating func merge(_ m: SoundMeters) {
        if !m.bands.isEmpty { bands = m.bands }
        left = max(left, m.left)
        right = max(right, m.right)
        limiting = max(limiting, m.limiting)
    }
}

/// Runs the Sound tab's settings over one stream of audio: equalizer → ear fix →
/// volume and balance → limiter. One per playing song (they don't share memory).
final class SoundProcessor {
    let rate: Double
    private var chains = [FilterChain(), FilterChain()]
    private var target = (1.0, 1.0)        // gain per side the settings ask for
    private var gain = (1.0, 1.0)          // gain per side now (eased towards target)
    private let ease: Double

    // Limiter: looks 2 ms ahead, so it turns the level down before a loud peak arrives
    // instead of clipping it. Ceiling −1 dBFS: Bluetooth earbuds re-encode the sound, and
    // music pinned right at full scale comes out of that crackling.
    private let ceiling = 0.891
    private let look: Int
    // After a peak it holds the lower level for 50 ms before coming back up. Without the
    // hold, deep bass (one wave every 15–30 ms) gets turned down and up on every wave,
    // which sounds like gargling.
    private let hold: Int
    private var delayL: [Double], delayR: [Double]
    private var at = 0
    private var env = 1.0                  // gain the limiter applies now
    private var attackStep = 0.0
    // Lowest gain needed by any sample still in the look-ahead (a sliding-window minimum).
    private var queueGain: [Double], queueAt: [Int]
    private var qh = 0, qt = 0, index = 0
    private let release: Double

    // Crossfeed: the other side, low-passed at 700 Hz, mixed in at about −10 dB.
    private var feed = false
    private var lpL = 0.0, lpR = 0.0
    private let lpA: Double
    // Visualizer: seven band-pass filters over the mono mix.
    var analyse = false
    private var bandFilters: [FilterChain]
    private var bandSums = [Double](repeating: 0, count: 7)
    // Meters
    private var sumL = 0.0, sumR = 0.0, count = 0, minEnv = 1.0
    private(set) var meters = SoundMeters()

    init(rate: Double) {
        let r = rate > 0 ? rate : 44100
        let n = max(16, Int(r * 0.002))
        self.rate = r
        look = n
        hold = Int(r * 0.05)
        delayL = Array(repeating: 0, count: n)
        delayR = Array(repeating: 0, count: n)
        queueGain = Array(repeating: 1, count: n + hold + 2)
        queueAt = Array(repeating: 0, count: n + hold + 2)
        release = 1 - exp(-1 / (0.15 * r))
        ease = 1 - exp(-1 / (0.02 * r))
        lpA = 1 - exp(-2 * Double.pi * 700 / r)
        bandFilters = [60, 150, 400, 1000, 2500, 6000, 12000].map { f in
            var c = FilterChain()
            c.set(f < r * 0.45 ? [.peakBand(f, rate: r)] : [])
            return c
        }
    }

    /// Crossfeed, then the visualizer's measuring (both cheap when off).
    @inline(__always) private func extras(_ l: Double, _ r: Double) -> (Double, Double) {
        var l = l, r = r
        if feed {
            lpL += (l - lpL) * lpA
            lpR += (r - lpR) * lpA
            (l, r) = (l * 0.86 + lpR * 0.3, r * 0.86 + lpL * 0.3)
        }
        if analyse {
            let m = (l + r) * 0.5
            for i in 0..<7 { let v = bandFilters[i].run(m); bandSums[i] += v * v }
        }
        return (l, r)
    }

    /// Applies new settings (cheap; called when they change).
    func update(_ s: SoundSettings) {
        let nyquist = rate * 0.45
        // Headroom: whatever the equalizer boosts comes back off the overall level, so a
        // boost never pushes the song past its own peak level. Otherwise the limiter has to
        // squash it all the time, and earbuds turn that into crackling and farting bass.
        let eq = s.totalEQ
        feed = s.crossfeed
        let lift = max(0, eq.max() ?? 0)
        let pre = pow(10, -lift / 20)
        // The ear fix only ever turns a side down: the quieter side stays where it was and
        // the louder side comes down to match. (Turning the quieter side up made it distort.)
        let fixLift = s.fixOn ? max(0, (s.fix.left + s.fix.right).max() ?? 0) : 0
        var shared: [Biquad] = []
        for (i, f) in SoundSettings.bands.enumerated() where i < eq.count && abs(eq[i]) >= 0.05 && f < nyquist {
            shared.append(.peak(f, q: 1.41, db: eq[i], rate: rate))
        }
        var sideGain = [1.0, 1.0]
        for (ch, ear) in [s.fix.left, s.fix.right].enumerated() {
            var filters = shared
            if s.fixOn, ear.count == 3 {
                // Middle sets the side's level; the shelves move the lows and highs from there.
                sideGain[ch] = pow(10, (ear[1] - fixLift) / 20)
                if abs(ear[0] - ear[1]) >= 0.05 { filters.append(.lowShelf(400, db: ear[0] - ear[1], rate: rate)) }
                if abs(ear[2] - ear[1]) >= 0.05, 2500 < nyquist { filters.append(.highShelf(2500, db: ear[2] - ear[1], rate: rate)) }
            }
            chains[ch].set(filters)
        }
        let b = min(max(s.balance, -1), 1)
        let boost = min(max(s.boost, 0), SoundSettings.maxBoost)
        target = (pre * boost * sideGain[0] * (b > 0 ? 1 - b : 1),
                  pre * boost * sideGain[1] * (b < 0 ? 1 + b : 1))
    }

    /// Processes audio in place. `right` is nil for mono, which gets the left settings.
    func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?, frames: Int) {
        for n in 0..<frames {
            gain.0 += (target.0 - gain.0) * ease
            gain.1 += (target.1 - gain.1) * ease
            let l0 = chains[0].run(Double(left[n])) * gain.0
            let r0 = right.map { chains[1].run(Double($0[n])) * gain.1 } ?? l0
            let (l, r) = extras(l0, r0)
            let (ol, or) = limit(l, r)
            left[n] = Float(ol)
            right?[n] = Float(or)
            sumL += ol * ol
            sumR += or * or
        }
        count += frames
        if count >= Int(rate / 20) { publishMeters() }
    }

    /// Same, for interleaved audio (left, right, left, right…).
    func processInterleaved(_ data: UnsafeMutablePointer<Float>, frames: Int, channels: Int) {
        guard channels >= 1 else { return }
        for n in 0..<frames {
            gain.0 += (target.0 - gain.0) * ease
            gain.1 += (target.1 - gain.1) * ease
            let i = n * channels
            let l0 = chains[0].run(Double(data[i])) * gain.0
            let r0 = channels > 1 ? chains[1].run(Double(data[i + 1])) * gain.1 : l0
            let (l, r) = extras(l0, r0)
            let (ol, or) = limit(l, r)
            data[i] = Float(ol)
            if channels > 1 { data[i + 1] = Float(or) }
            sumL += ol * ol
            sumR += or * or
        }
        count += frames
        if count >= Int(rate / 20) { publishMeters() }
    }

    @inline(__always) private func limit(_ l: Double, _ r: Double) -> (Double, Double) {
        // Gain this new sample needs to stay under the ceiling, and the lowest any waiting sample needs.
        let peak = max(abs(l), abs(r))
        let need = peak > ceiling ? ceiling / peak : 1
        let cap = queueGain.count
        while qt != qh, queueGain[(qt - 1 + cap) % cap] >= need { qt = (qt - 1 + cap) % cap }
        queueGain[qt] = need
        queueAt[qt] = index
        qt = (qt + 1) % cap
        while queueAt[qh] < index - look - hold { qh = (qh + 1) % cap }
        let target = queueGain[qh]
        index &+= 1
        // Glide down so the gain is there when the peak comes out; come back up slowly.
        if target < env {
            attackStep = max(attackStep, (env - target) / Double(look))
            env = max(target, env - attackStep)
        } else {
            attackStep = 0
            env += (target - env) * release
        }
        minEnv = min(minEnv, env)
        let dl = delayL[at], dr = delayR[at]
        delayL[at] = l
        delayR[at] = r
        at = at + 1 == look ? 0 : at + 1
        // Safety net: nothing leaves above the ceiling.
        return (min(max(dl * env, -ceiling), ceiling), min(max(dr * env, -ceiling), ceiling))
    }

    private func publishMeters() {
        let c = Double(max(count, 1))
        meters = SoundMeters(left: sqrt(sumL / c), right: sqrt(sumR / c), limiting: -20 * log10(max(minEnv, 1e-4)),
                             bands: analyse ? bandSums.map { min(sqrt($0 / c) * 3.2, 1) } : [])
        sumL = 0; sumR = 0; count = 0; minEnv = 1
        if analyse { bandSums = [Double](repeating: 0, count: 7) }
    }

    /// Only measures (the Sound settings are off but the visualizer is open).
    func measure(_ data: UnsafeMutablePointer<Float>, second: UnsafeMutablePointer<Float>?, frames: Int, channels: Int) {
        for n in 0..<frames {
            let l: Double, r: Double
            if let second { l = Double(data[n]); r = Double(second[n]) }
            else { l = Double(data[n * channels]); r = channels > 1 ? Double(data[n * channels + 1]) : l }
            let m = (l + r) * 0.5
            for i in 0..<7 { let v = bandFilters[i].run(m); bandSums[i] += v * v }
        }
        count += frames
        if count >= Int(rate / 20) { publishMeters() }
    }
}

// MARK: - Left–right check

/// Finds out whether one side of the headphones (or speakers) is quieter, by ear.
///
/// It plays a tone that alternates left, right, left, right at three pitches. At each
/// pitch you say which side sounds louder, and it moves the level between the sides
/// (big steps first, then smaller each time your answer flips) until both sound the
/// same. That difference is what the quieter side is missing, per pitch.
struct EarCheck: Equatable, Sendable {
    static let tones: [Double] = [250, 1000, 4000]
    static let maxOffset = 18.0

    enum Answer: Sendable { case left, same, right }

    /// Which pitch is being matched (0…2), or 3 when done.
    private(set) var stage = 0
    /// dB added to the right side and taken from the left (split in half each way).
    private(set) var offset = 0.0
    private var step = 4.0
    /// What the last Left/Right answer at this pitch did: +1 right turned up, −1 left turned up, 0 nothing yet.
    private(set) var lastDirection = 0
    /// Left/Right answers given at this pitch.
    private(set) var answers = 0
    /// Result per pitch: dB the right side needs over the left.
    private(set) var results: [Double] = []

    var done: Bool { stage >= Self.tones.count }
    var tone: Double { Self.tones[min(stage, Self.tones.count - 1)] }
    /// Levels to play each side at, in dB.
    var leftDB: Double { -offset / 2 }
    var rightDB: Double { offset / 2 }

    mutating func answer(_ a: Answer) {
        guard !done else { return }
        answers += 1
        let direction: Int
        switch a {
        case .same: return finishTone()
        case .left: direction = 1     // left louder → right needs more
        case .right: direction = -1
        }
        if lastDirection != 0, direction != lastDirection { step /= 2 }
        lastDirection = direction
        let before = offset
        offset = min(max(offset + Double(direction) * step, -Self.maxOffset), Self.maxOffset)
        // Settled: the steps got small enough, it's as far as it goes, or it's taking too long.
        if step < 0.75 || offset == before || answers >= 10 { finishTone() }
    }

    private mutating func finishTone() {
        results.append(offset)
        stage += 1
        step = 4
        lastDirection = 0
        answers = 0
        // Start the next pitch where this one ended: most of a difference is the same at every pitch.
        if !done { offset = results.last ?? 0 }
    }

    /// What was found, in plain words, and the fix for it.
    var verdict: EarVerdict? {
        guard done, results.count == Self.tones.count else { return nil }
        return EarVerdict(results: results)
    }
}

struct EarVerdict: Equatable, Sendable {
    /// dB the right side needs over the left, at 250 Hz, 1 kHz, 4 kHz.
    let results: [Double]

    var average: Double { results.reduce(0, +) / Double(results.count) }
    var balanced: Bool { results.allSatisfy { abs($0) < 1.5 } }
    /// The quieter side, or nil when they're even.
    var quieter: String? { balanced ? nil : average > 0 ? "right" : "left" }

    /// Half the difference goes up on the quiet side and half down on the loud side, so
    /// the overall level stays about the same and the louder side keeps its headroom.
    var fix: EarFix {
        let r = results.map { min(max($0, -EarCheck.maxOffset), EarCheck.maxOffset) }
        return EarFix(left: r.map { -$0 / 2 }, right: r.map { $0 / 2 })
    }

    var summary: String {
        guard let side = quieter else {
            return "Both sides sound even. Nothing needs fixing."
        }
        let db = abs(average)
        let amount = db < 3 ? "a little" : db < 6 ? "noticeably" : "a lot"
        var text = "The \(side) side is \(amount) quieter (about \(String(format: "%.1f", db)) dB)."
        let sign = average > 0 ? 1.0 : -1.0
        let low = results[0] * sign, high = results[2] * sign
        if high - low > 3 {
            text += " It's mostly the high notes, which is what earwax or dust in the \(side) earbud's mesh usually does. Cleaning it gently may fix it for good."
        } else if low - high > 3 {
            text += " It's mostly the bass, which usually means the \(side) ear tip isn't sealing. Try a different tip size or reseating it."
        }
        if db > 10 {
            text += " That's a big difference: the fix helps, but the \(side) speaker may be damaged."
        }
        return text
    }
}
