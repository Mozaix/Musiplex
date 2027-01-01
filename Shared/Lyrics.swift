import Foundation
import Network
import Observation
import SwiftUI

// Live lyrics, line by line, from LRCLIB (lrclib.net): free, no account or key. Only the
// song's title, artist, album and length are sent. It only goes online on Wi-Fi (or a
// wired connection): never over mobile data or a phone's hotspot. Lyrics found are kept
// on this device, so a song asks only once.

struct LyricLine: Equatable, Sendable {
    let time: Double
    let text: String
}

struct SongLyrics: Codable, Equatable, Sendable {
    /// LRC text ("[mm:ss.xx] words"), when LRCLIB has it in time with the song.
    var synced: String?
    /// The words without times, when that's all there is.
    var plain: String?
    var instrumental = false
    /// When this was looked up (a "not found" is tried again after a few days).
    var at = Date()

    var isEmpty: Bool { (synced ?? "").isEmpty && (plain ?? "").isEmpty && !instrumental }

    var lines: [LyricLine] {
        if let synced, !synced.isEmpty { return Self.parse(synced) }
        return (plain ?? "").split(separator: "\n", omittingEmptySubsequences: false)
            .map { LyricLine(time: -1, text: String($0)) }
    }

    var timed: Bool { !(synced ?? "").isEmpty }

    /// Parses LRC: each line can carry several times ("[00:12.30][01:02.00] words").
    static func parse(_ lrc: String) -> [LyricLine] {
        var out: [LyricLine] = []
        for raw in lrc.split(separator: "\n") {
            var rest = Substring(raw)
            var times: [Double] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                let parts = tag.split(separator: ":")
                if parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) { times.append(m * 60 + s) }
                rest = rest[rest.index(after: close)...]
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            for t in times { out.append(LyricLine(time: t, text: text)) }
        }
        return out.sorted { $0.time < $1.time }
    }
}

@MainActor @Observable
final class LyricsStore {
    static let shared = LyricsStore()

    enum Status: Equatable { case idle, loading, found, none, offline }

    private(set) var trackID: String?
    private(set) var lyrics: SongLyrics?
    private(set) var lines: [LyricLine] = []
    private(set) var status = Status.idle
    /// On Wi-Fi or a cable (not mobile data, not a hotspot).
    private(set) var onWiFi = false

    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var memory: [String: SongLyrics] = [:]
    @ObservationIgnored private var pending: Track?

    private static let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Lyrics")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /// Never mobile data or a hotspot, and nothing cached by the system.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.allowsCellularAccess = false
        c.allowsExpensiveNetworkAccess = false
        c.allowsConstrainedNetworkAccess = false
        c.timeoutIntervalForRequest = 12
        c.httpAdditionalHeaders = ["User-Agent": "Musiplex (https://github.com/Mozaix/Musiplex)"]
        return URLSession(configuration: c)
    }()

    private init() {
        monitor.pathUpdateHandler = { path in
            let ok = path.status == .satisfied && !path.isExpensive && !path.isConstrained
                && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
            Task { @MainActor in LyricsStore.shared.setWiFi(ok) }
        }
        monitor.start(queue: DispatchQueue(label: "musiplex.lyrics.net", qos: .utility))
    }

    private func setWiFi(_ ok: Bool) {
        guard ok != onWiFi else { return }
        onWiFi = ok
        // Back on Wi-Fi: look up the song that was waiting.
        if ok, let t = pending, t.id == trackID, status == .offline { load(t) }
    }

    /// Shows the lyrics for this song: from memory, then this device, then LRCLIB (Wi-Fi only).
    func load(_ track: Track?) {
        guard let track else {
            job?.cancel(); trackID = nil; lyrics = nil; lines = []; status = .idle
            return
        }
        if track.id == trackID, status == .found || status == .loading { return }
        job?.cancel()
        trackID = track.id
        pending = nil
        if let hit = memory[track.id] { return show(hit, for: track.id) }
        lyrics = nil
        lines = []
        status = .loading
        let wifi = onWiFi
        job = Task { [weak self] in
            let saved = await Task.detached(priority: .utility) { Self.readSaved(track.id) }.value
            guard !Task.isCancelled, let self else { return }
            // A saved "not found" is trusted for 3 days.
            if let saved, !saved.isEmpty || Date().timeIntervalSince(saved.at) < 3 * 86400 {
                return self.show(saved, for: track.id)
            }
            guard wifi else {
                self.pending = track
                self.status = .offline
                return
            }
            let found = await Self.fetch(track)
            guard !Task.isCancelled else { return }
            if let found {
                Task.detached(priority: .background) { Self.save(found, track.id) }
                self.show(found, for: track.id)
            } else if self.trackID == track.id {
                self.status = .none     // network trouble: try again next time
            }
        }
    }

    private func show(_ l: SongLyrics, for id: String) {
        guard id == trackID else { return }
        memory[id] = l
        if memory.count > 40 { memory.removeValue(forKey: memory.keys.first { $0 != id } ?? id) }
        lyrics = l
        lines = l.lines
        status = l.isEmpty ? .none : .found
    }

    /// Index of the line being sung at `time` (nil before the first).
    func lineIndex(at time: Double) -> Int? {
        guard lyrics?.timed == true, let first = lines.first, time >= first.time - 0.2 else { return nil }
        var lo = 0, hi = lines.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lines[mid].time <= time + 0.2 { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    // MARK: Disk

    nonisolated private static func file(_ id: String) -> URL {
        dir.appendingPathComponent(id.filter { $0.isLetter || $0.isNumber } + ".json")
    }

    nonisolated private static func readSaved(_ id: String) -> SongLyrics? {
        guard let d = try? Data(contentsOf: file(id)) else { return nil }
        return try? JSONDecoder().decode(SongLyrics.self, from: d)
    }

    nonisolated private static func save(_ l: SongLyrics, _ id: String) {
        if let d = try? JSONEncoder().encode(l) { try? d.write(to: file(id), options: .atomic) }
    }

    // MARK: LRCLIB

    /// nil only on network trouble; an empty SongLyrics means LRCLIB has none.
    nonisolated private static func fetch(_ t: Track) async -> SongLyrics? {
        let title = clean(t.title), artist = clean(t.artist)
        guard !title.isEmpty else { return SongLyrics() }
        // Exact match first (title, artist, album, length), then a search.
        var exact = URLComponents(string: "https://lrclib.net/api/get")!
        exact.queryItems = [.init(name: "track_name", value: title), .init(name: "artist_name", value: artist),
                            .init(name: "album_name", value: t.album), .init(name: "duration", value: String(Int(t.duration.rounded())))]
        switch await get(exact.url!) {
        case .failure: return nil
        case .success(let data?):
            if let one = try? JSONDecoder().decode(Hit.self, from: data), one.useful { return one.lyrics }
        case .success(nil): break
        }
        var search = URLComponents(string: "https://lrclib.net/api/search")!
        search.queryItems = [.init(name: "track_name", value: title), .init(name: "artist_name", value: artist)]
        switch await get(search.url!) {
        case .failure: return nil
        case .success(let data):
            let hits = (data.flatMap { try? JSONDecoder().decode([Hit].self, from: $0) } ?? []).filter(\.useful)
            // Same length (within a few seconds), timed lyrics first.
            let close = hits.filter { t.duration <= 0 || abs(($0.duration ?? 0) - t.duration) <= 4 }
            let best = close.first { !($0.syncedLyrics ?? "").isEmpty } ?? close.first
            return best?.lyrics ?? SongLyrics()
        }
    }

    private struct Hit: Decodable {
        var duration: Double?
        var instrumental: Bool?
        var plainLyrics: String?
        var syncedLyrics: String?
        var useful: Bool { !(syncedLyrics ?? "").isEmpty || !(plainLyrics ?? "").isEmpty || instrumental == true }
        var lyrics: SongLyrics { SongLyrics(synced: syncedLyrics, plain: plainLyrics, instrumental: instrumental ?? false) }
    }

    private struct Trouble: Error {}

    /// .success(nil) = not found (404).
    nonisolated private static func get(_ url: URL) async -> Result<Data?, Trouble> {
        guard let (data, response) = try? await session.data(from: url),
              let code = (response as? HTTPURLResponse)?.statusCode else { return .failure(Trouble()) }
        if code == 404 { return .success(nil) }
        return code == 200 ? .success(data) : .failure(Trouble())
    }

    /// "Song (feat. X) - Remastered 2011 [Official Video]" → "Song".
    nonisolated static func clean(_ s: String) -> String {
        var t = s
        for pattern in [#"\s*[\(\[][^\)\]]*(feat|ft\.|official|video|audio|lyric|remaster|live|explicit|clean)[^\)\]]*[\)\]]"#,
                        #"\s+-\s+.*(remaster|live|version|edit|mix).*$"#] {
            t = t.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return t.trimmingCharacters(in: .whitespaces)
    }
}

/// The lyrics, line by line: the line being sung is bright and kept in view. Tap a line
/// to jump there.
struct LyricsView: View {
    let track: Track?
    let position: () -> Double
    let playing: Bool
    let onSeek: (Double) -> Void
    var fontSize: CGFloat = 22
    /// StandBy (4.5): wakes up when the next line is due and draws only then, rather than four times a second.
    var calm = false
    var rate = 1.0
    @State private var line: Int?
    private var store: LyricsStore { .shared }

    var body: some View {
        Group {
            switch store.status {
            case .found: lines
            case .loading: message("Finding lyrics…", symbol: nil)
            case .offline: message("Lyrics load on Wi-Fi.", symbol: "wifi.slash")
            case .none, .idle: message(track == nil ? "Nothing playing" : "No lyrics for this song.", symbol: "quote.bubble")
            }
        }
        .task(id: track?.id) { store.load(track) }
    }

    private var lines: some View {
        ScrollViewReader { proxy in
            if calm {
                page(proxy, line).task(id: "\(track?.id ?? "") \(playing ? -1 : Int(position())) \(store.lines.count)") { await follow() }
            } else {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in page(proxy, store.lineIndex(at: position())) }
            }
        }
    }

    private func follow() async {
        while !Task.isCancelled {
            let at = position(), now = store.lineIndex(at: at)
            if now != line { line = now }
            guard playing, store.lyrics?.timed == true else { return }
            // (A line is bright 0.2 s before it's sung.) At least once a second, for a jump in the song.
            let next = store.lines.dropFirst(now.map { $0 + 1 } ?? 0).first.map { ($0.time - 0.2 - at) / max(rate, 0.25) } ?? 1
            try? await Task.sleep(for: .seconds(min(max(next + 0.02, 0.05), 1)), tolerance: .milliseconds(next < 1 ? 20 : 200))
        }
    }

    private func page(_ proxy: ScrollViewProxy, _ now: Int?) -> some View {
        let all = store.lines
        return ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: fontSize * 0.7) {
                if store.lyrics?.instrumental == true && all.isEmpty {
                    Text("Instrumental").font(.system(size: fontSize, weight: .bold)).foregroundStyle(Theme.dim)
                }
                ForEach(Array(all.enumerated()), id: \.offset) { i, line in
                    Text(line.text.isEmpty ? "♪" : line.text)
                        .font(.system(size: fontSize, weight: .bold))
                        .foregroundStyle(lineColor(i, now))
                        .scaleEffect(i == now ? 1.03 : 1, anchor: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentShape(Rectangle())
                        .onTapGesture { if line.time >= 0 { onSeek(line.time) } }
                        .id(i)
                }
            }
            .padding(.vertical, 80)
            .animation(.easeOut(duration: 0.25), value: now)
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                     .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
        .onChange(of: now) { _, i in
            guard let i else { return }
            withAnimation(.easeInOut(duration: 0.45)) { proxy.scrollTo(i, anchor: UnitPoint(x: 0, y: 0.35)) }
        }
        // Opening the notch (or the player) again lands on the line being sung, not the top.
        .onAppear { jump(proxy, now) }
        .onChange(of: all.count) { _, _ in jump(proxy, store.lineIndex(at: position())) }
    }

    private func jump(_ proxy: ScrollViewProxy, _ line: Int?) {
        guard let line else { return }
        proxy.scrollTo(line, anchor: UnitPoint(x: 0, y: 0.35))
        DispatchQueue.main.async { proxy.scrollTo(line, anchor: UnitPoint(x: 0, y: 0.35)) }
    }

    private func lineColor(_ i: Int, _ now: Int?) -> Color {
        guard store.lyrics?.timed == true else { return Theme.text.opacity(0.85) }
        guard let now else { return Theme.text.opacity(0.4) }
        return i == now ? Theme.text : i < now ? Theme.text.opacity(0.32) : Theme.text.opacity(0.45)
    }

    private func message(_ text: String, symbol: String?) -> some View {
        VStack(spacing: 10) {
            if let symbol { Image(systemName: symbol).font(.title2) } else { ProgressView() }
            Text(text).font(.callout.weight(.semibold))
        }
        .foregroundStyle(Theme.dim)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
