import AVFoundation

/// Volume leveling: measures how loud each song is, once, in the background, so every song
/// can play at about the same loudness. Gated loudness of the whole song (like ReplayGain /
/// EBU R128, without the ear-shaped weighting), saved so nothing is measured twice.
@MainActor
final class LoudnessScanner {
    /// dB to add to each song (negative = turn down).
    private(set) var gains: [String: Double] = [:]
    var onUpdate: (([String: Double]) -> Void)?
    private let url: URL
    private var pending: [(String, URL)] = []
    private var busy = false
    private var unsent = 0
    private var flushWork: DispatchWorkItem?
    /// Loudness every song is brought to.
    static let target = -15.0

    init() {
        url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Musiplex/loudness.json")
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([String: Double].self, from: data) {
            gains = saved
        }
    }

    /// The song playing now goes to the front; the rest of the library trickles through slowly.
    func want(_ id: String, _ file: URL, first: Bool = false) {
        guard gains[id] == nil else { return }
        pending.removeAll { $0.0 == id }
        if first { pending.insert((id, file), at: 0) } else { pending.append((id, file)) }
        next()
    }

    func wantAll(_ items: [(String, URL)]) {
        let known = Set(pending.map(\.0))
        pending += items.filter { gains[$0.0] == nil && !known.contains($0.0) }
        next()
    }

    private func next() {
        guard !busy, !pending.isEmpty else { return }
        busy = true
        let (id, file) = pending.removeFirst()
        Task.detached(priority: .utility) {
            let gain = Self.measure(file)
            try? await Task.sleep(for: .milliseconds(400))     // stay gentle on the battery
            await MainActor.run {
                self.busy = false
                if let gain { self.store(id, gain) } else { self.gains[id] = 0 }
                self.next()
            }
        }
    }

    private func store(_ id: String, _ gain: Double) {
        gains[id] = gain
        unsent += 1
        // Hand them over in batches (each hand-over refreshes the song list on every device).
        if unsent >= 40 || pending.isEmpty { flush() } else if flushWork == nil {
            let w = DispatchWorkItem { [weak self] in self?.flush() }
            flushWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: w)
        }
    }

    func flush() {
        flushWork?.cancel()
        flushWork = nil
        unsent = 0
        if let data = try? JSONEncoder().encode(gains) { try? data.write(to: url, options: .atomic) }
        onUpdate?(gains)
    }

    /// Decodes the song at 22 kHz mono and returns the gain in dB (nil if unreadable).
    nonisolated static func measure(_ file: URL) -> Double? {
        let asset = AVURLAsset(url: file)
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        guard let track = asset.tracks(withMediaType: .audio).first else { return nil }   // runs off the main thread
        let rate = 22050.0
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
        ])
        guard reader.canAdd(out) else { return nil }
        reader.add(out)
        guard reader.startReading() else { return nil }
        let block = Int(rate * 0.4)
        var blocks: [Double] = []
        var sum = 0.0, n = 0
        while let buffer = out.copyNextSampleBuffer() {
            guard let data = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var length = 0
            var pointer: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(data, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                              dataPointerOut: &pointer) == noErr, let pointer else { continue }
            pointer.withMemoryRebound(to: Float.self, capacity: length / 4) { f in
                for i in 0..<(length / 4) {
                    let v = Double(f[i])
                    sum += v * v
                    n += 1
                    if n == block { blocks.append(sum / Double(n)); sum = 0; n = 0 }
                }
            }
        }
        guard reader.status == .completed, !blocks.isEmpty else { return nil }
        // Gates: ignore near-silence, then anything 10 dB under the average (quiet intros, fades).
        let loud = blocks.filter { $0 > 1e-7 }
        guard !loud.isEmpty else { return 0 }
        let first = 10 * log10(loud.reduce(0, +) / Double(loud.count))
        let kept = loud.filter { 10 * log10($0) > first - 10 }
        let level = 10 * log10(kept.reduce(0, +) / Double(max(kept.count, 1)))
        return min(max(target - level, -12), 6)
    }
}
