import AVFoundation

/// Data saver: a 96 kbps AAC copy of a song for phones streaming over mobile data.
/// Made once per song on request and kept in Caches (at most about 400 MB).
enum LowQuality {
    static let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MusiplexLow")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /// The small copy (made now if needed; takes a second or two). Nil if the song can't be converted.
    static func file(id: String, source: String) -> URL? {
        let out = dir.appendingPathComponent("\(id).m4a")
        if FileManager.default.fileExists(atPath: out.path) { return out }
        let tmp = dir.appendingPathComponent("\(id)-\(UUID().uuidString).m4a")
        guard convert(URL(fileURLWithPath: source), to: tmp) else { try? FileManager.default.removeItem(at: tmp); return nil }
        try? FileManager.default.removeItem(at: out)
        guard (try? FileManager.default.moveItem(at: tmp, to: out)) != nil else { return nil }
        prune()
        return out
    }

    private static func convert(_ src: URL, to dst: URL) -> Bool {
        let asset = AVURLAsset(url: src)
        guard let track = asset.tracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset),
              let writer = try? AVAssetWriter(outputURL: dst, fileType: .m4a) else { return false }
        let pcm = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2,
        ])
        guard reader.canAdd(pcm) else { return false }
        reader.add(pcm)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 96000,
        ])
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { return false }
        writer.add(input)
        guard reader.startReading(), writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)
        let done = DispatchSemaphore(value: 0)
        let q = DispatchQueue(label: "musiplex.lowquality")
        input.requestMediaDataWhenReady(on: q) {
            while input.isReadyForMoreMediaData {
                if let buffer = pcm.copyNextSampleBuffer() {
                    if !input.append(buffer) { reader.cancelReading(); input.markAsFinished(); writer.finishWriting { done.signal() }; return }
                } else {
                    input.markAsFinished()
                    writer.finishWriting { done.signal() }
                    return
                }
            }
        }
        done.wait()
        return writer.status == .completed && reader.status == .completed
    }

    private static func prune() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentAccessDateKey]) else { return }
        var items = files.compactMap { u -> (URL, Int, Date)? in
            guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentAccessDateKey]) else { return nil }
            return (u, v.fileSize ?? 0, v.contentAccessDate ?? .distantPast)
        }
        var total = items.reduce(0) { $0 + $1.1 }
        items.sort { $0.2 < $1.2 }
        while total > 400_000_000, let first = items.first {
            try? fm.removeItem(at: first.0)
            total -= first.1
            items.removeFirst()
        }
    }
}
