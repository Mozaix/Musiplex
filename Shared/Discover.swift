import AVFoundation
import Observation
import SwiftUI

/// New songs in a genre, found on Apple's free music search (no account, no Spotify Premium):
/// songs by artists you already play in that genre that you don't own yet, mixed with the
/// genre's current chart. Each has a 30-second preview, a link to open it in Spotify, and the
/// whole list exports as a CSV that TuneMyMusic or Soundiiz import into a free Spotify account.
/// Only genre names and artist names are sent (to Apple).
@MainActor @Observable
final class Discover {
    struct Song: Codable, Hashable, Identifiable {
        var title: String
        var artist: String
        var album: String
        var preview: String?
        var link: String?
        var artwork: String?
        var id: String { "\(title)|\(artist)" }
    }

    /// Genre → its list (saved, so it's there next time).
    private(set) var lists: [String: [Song]] = [:]
    private(set) var working: String?
    private(set) var playing: String?
    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var endObserver: Any?
    @ObservationIgnored private let fileURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Musiplex/discover.json")

    init() {
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode([String: [Song]].self, from: data) {
            lists = saved
        }
    }

    /// Apple's chart genre IDs for each Musiplex genre family.
    private static let chartGenres: [String: [Int]] = [
        "Hip-Hop/Rap": [18], "R&B/Soul": [15], "Electronic": [7, 17], "Rock": [21],
        "Alternative/Indie": [20], "Pop": [14], "Jazz/Blues": [11, 2], "Classical/Score": [5, 16],
        "Latin": [12], "Country/Folk": [6, 10], "Reggae/Afro": [24],
    ]

    /// Builds (or refreshes) the list for a genre. `artists` = yours in it, most played first;
    /// `have` = song keys of everything in your library (never suggested).
    func find(genre: String, artists: [String], have: Set<String>, count: Int = 40) async {
        guard working == nil else { return }
        working = genre
        defer { working = nil }
        let session = URLSession(configuration: .ephemeral)
        let previous = Set((lists[genre] ?? []).map(\.id))

        // 1. More songs from the artists you play in this genre.
        let fromArtists = await Self.songs(by: Array(artists.prefix(10)), session)
        // 2. What's popular in the genre right now.
        let fromChart = await Self.chart(genre, session)

        // Mix: two from your artists for every one from the chart; nothing you own,
        // no repeats of the last list, at most two per artist.
        var picked: [Song] = []
        var keys = have
        var perArtist: [String: Int] = [:]
        func take(_ song: Song) {
            let key = songKey(title: Self.clean(song.title), artist: song.artist)
            let who = SongName.primary(song.artist)
            guard picked.count < count, !previous.contains(song.id), perArtist[who, default: 0] < 2,
                  keys.insert(key).inserted, keys.insert(songKey(title: song.title, artist: song.artist)).inserted else { return }
            perArtist[who, default: 0] += 1
            picked.append(song)
        }
        var a = fromArtists.shuffled().makeIterator(), c = fromChart.makeIterator()
        var more = true
        while picked.count < count, more {
            more = false
            for _ in 0..<2 { if let s = a.next() { take(s); more = true } }
            if let s = c.next() { take(s); more = true }
        }
        guard !picked.isEmpty else { return }
        lists[genre] = picked
        save()
    }

    /// Songs by these artists, on Apple's free search.
    private static func songs(by artists: [String], _ session: URLSession) async -> [Song] {
        var found: [Song] = []
        for artist in artists where !Task.isCancelled {
            var comps = URLComponents(string: "https://itunes.apple.com/search")!
            comps.queryItems = [.init(name: "term", value: artist), .init(name: "entity", value: "song"),
                                .init(name: "attribute", value: "artistTerm"), .init(name: "limit", value: "25")]
            guard let json = await get(comps.url!, session) else { continue }
            found += (json["results"] as? [[String: Any]] ?? []).compactMap { r -> Song? in
                guard let title = r["trackName"] as? String, let name = r["artistName"] as? String,
                      SongName.primary(name) == SongName.primary(artist) else { return nil }
                return Song(title: title, artist: name, album: r["collectionName"] as? String ?? "",
                            preview: r["previewUrl"] as? String, link: r["trackViewUrl"] as? String,
                            artwork: r["artworkUrl100"] as? String)
            }
            try? await Task.sleep(for: .milliseconds(400))   // be gentle with Apple's free search
        }
        return found
    }

    /// The genre's current chart.
    private static func chart(_ genre: String, _ session: URLSession) async -> [Song] {
        var found: [Song] = []
        for id in chartGenres[genre] ?? [] {
            guard let json = await get(URL(string: "https://itunes.apple.com/us/rss/topsongs/limit=100/genre=\(id)/json")!, session),
                  let entries = (json["feed"] as? [String: Any])?["entry"] as? [[String: Any]] else { continue }
            for e in entries {
                func label(_ key: String) -> String? { (e[key] as? [String: Any])?["label"] as? String }
                guard let title = label("im:name"), let artist = label("im:artist") else { continue }
                let links = (e["link"] as? [[String: Any]] ?? []).compactMap { ($0["attributes"] as? [String: Any])?["href"] as? String }
                let art = (e["im:image"] as? [[String: Any]])?.last?["label"] as? String
                found.append(Song(title: title, artist: artist, album: ((e["im:collection"] as? [String: Any])?["im:name"] as? [String: Any])?["label"] as? String ?? "",
                                  preview: links.first { $0.hasSuffix(".m4a") }, link: links.first { $0.contains("music.apple.com") },
                                  artwork: art))
            }
        }
        return found
    }

    // MARK: Suggested from the internet (4.6)

    /// Home's row of songs you don't have: new ones every day, half by artists you play, half by others from
    /// the charts of the genres you play most. Asked for only while that part of Home is showing.
    private struct Daily: Codable { var day: Int; var songs: [Song] }
    private(set) var suggested: [Song] = []
    private(set) var suggesting = false
    @ObservationIgnored private var suggestedDay = 0
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var dailyURL: URL { fileURL.deletingLastPathComponent().appendingPathComponent("suggested.json") }

    /// Gets today's, and keeps trying while there's no internet, for as long as the row is on screen. The search itself
    /// goes on when you scroll the row away or leave the page.
    func suggest(_ taste: @escaping @MainActor () -> Taste) async {
        var wait = 10.0
        while !Task.isCancelled {
            suggestOnce(taste)
            await search?.value
            if suggestedDay == Recommender.day() { return }
            try? await Task.sleep(for: .seconds(wait))
            wait = min(wait * 2, 600)
        }
    }

    func suggestOnce(_ taste: @escaping @MainActor () -> Taste) {
        if suggestedDay == 0, let data = try? Data(contentsOf: dailyURL), let saved = try? JSONDecoder().decode(Daily.self, from: data) {
            suggested = saved.songs
            suggestedDay = saved.day
        }
        guard suggestedDay != Recommender.day(), search == nil else { return }
        search = Task { await look(Recommender.day(), taste()); search = nil }
    }

    private func look(_ day: Int, _ taste: Taste) async {
        guard !taste.artists.isEmpty else { return }
        suggesting = true
        defer { suggesting = false }
        var rng = SeededRandom(seed: UInt64(day))
        let session = URLSession(configuration: .ephemeral)
        let mine = await Self.songs(by: Array(taste.artists.prefix(24).shuffled(using: &rng).prefix(8)), session)
        var charts: [Song] = []
        for genre in (taste.genres.isEmpty ? ["Pop", "Hip-Hop/Rap"] : taste.genres).prefix(3) { charts += await Self.chart(genre, session) }
        let known = Set(taste.artists.map(SongName.primary))
        let others = charts.filter { !known.contains(SongName.primary($0.artist)) }
        let picked = Self.pick(mine.shuffled(using: &rng), others.shuffled(using: &rng), count: 24, have: taste.have, not: Set(suggested.map(\.id)))
        guard picked.count >= 5 else { return }          // no internet: yesterday's stay, and it's tried again
        suggested = picked
        suggestedDay = day
        try? FileManager.default.createDirectory(at: dailyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(Daily(day: day, songs: picked)) { try? data.write(to: dailyURL, options: .atomic) }
    }

    /// For the web player, in the same form as the Linux server's (`suggestions` in musiplex_server.py).
    func json(library: [String], internet: Bool) -> Data {
        var out: [String: Any] = ["library": library, "looking": internet && search != nil]
        if internet {
            out["internet"] = suggested.map { ["title": $0.title, "artist": $0.artist, "album": $0.album, "preview": $0.preview ?? "",
                                               "art": $0.cover?.absoluteString ?? "", "url": $0.link ?? ""] }
        }
        return (try? JSONSerialization.data(withJSONObject: out)) ?? Data("{}".utf8)
    }

    /// What the suggestions go by: artists and genres you play most first, and everything you have.
    struct Taste {
        var artists: [String]
        var genres: [String]
        var have: Set<String>

        @MainActor init(_ tracks: [Track], _ recommender: Recommender) {
            artists = recommender.favoriteArtists(tracks, 200).map(\.name).filter { !$0.isEmpty && $0 != "Unknown Artist" }
            genres = recommender.taste(tracks).map(\.genre)
            have = Set(tracks.flatMap { [songKey(title: $0.title, artist: $0.artist), songKey(title: Discover.clean($0.title), artist: $0.artist)] })
        }
    }

    /// One from each in turn: none you have, and two per artist at most.
    private static func pick(_ a: [Song], _ b: [Song], count: Int, have: Set<String>, not old: Set<String>) -> [Song] {
        var keys = have, per: [String: Int] = [:], out: [Song] = []
        func take(_ s: Song) -> Bool {
            let key = songKey(title: clean(s.title), artist: s.artist), who = SongName.primary(s.artist)
            guard !old.contains(s.id), !have.contains(songKey(title: s.title, artist: s.artist)), per[who, default: 0] < 2,
                  keys.insert(key).inserted else { return false }
            per[who, default: 0] += 1
            out.append(s)
            return true
        }
        var i = a.makeIterator(), j = b.makeIterator(), more = true
        while out.count < count, more {
            more = false
            while let s = i.next() { if take(s) { more = true; break } }
            guard out.count < count else { break }
            while let s = j.next() { if take(s) { more = true; break } }
        }
        return out
    }

    /// "Song (feat. X)" / "Song - Remastered" → "Song", so owned songs are recognised.
    fileprivate static func clean(_ title: String) -> String {
        let cut = title.range(of: #"\s*(\(|\[| - ).*$"#, options: .regularExpression)
        return cut.map { String(title[..<$0.lowerBound]) } ?? title
    }

    private static func get(_ url: URL, _ session: URLSession) async -> [String: Any]? {
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func save() {
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(lists) { try? data.write(to: fileURL, options: .atomic) }
    }

    // MARK: Preview

    func togglePreview(_ song: Song) {
        if playing == song.id { stopPreview(); return }
        guard let s = song.preview, let url = URL(string: s) else { return }
        stopPreview()
        let item = AVPlayerItem(url: url)
        let p = AVPlayer(playerItem: item)
        p.volume = 0.8
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopPreview() }
        }
        p.play()
        player = p
        playing = song.id
    }

    func stopPreview() {
        player?.pause()
        player = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        playing = nil
    }

    // MARK: To Spotify (free account)

    static func spotifySearch(_ song: Song) -> URL? {
        let q = "\(song.title) \(song.artist)".addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(.init(charactersIn: "/?&#"))) ?? ""
        return URL(string: "https://open.spotify.com/search/\(q)")
    }
}

/// Home's row of songs from the internet: a tap plays 30 seconds, and the ⋯ menu finds the whole song.
struct SuggestedRow: View {
    let discover: Discover
    let playing: Bool
    var size: CGFloat = 140
    var edge: CGFloat = 0
    /// False while the whole library isn't there yet (a phone that's still connecting): it waits a little for it.
    var ready = true
    let taste: @MainActor () -> Discover.Taste
    /// Before a preview: what's playing stops.
    let quiet: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Suggested from the internet").sectionTitle(20)
                Text("New songs every day. Tap one to hear 30 seconds.").font(.caption).foregroundStyle(Theme.dim)
            }
            .padding(.horizontal, edge)
            if discover.suggested.isEmpty {
                Text(discover.suggesting ? "Looking for songs you might like…" : "Suggestions show up here once you've played some music and there's internet.")
                    .font(.footnote).foregroundStyle(Theme.dim).padding(.horizontal, edge).padding(.vertical, 8)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) { ForEach(discover.suggested) { card($0) } }.padding(.horizontal, edge)
                }
            }
        }
        .task(id: "\(Recommender.day()) \(ready)") {
            if !ready { try? await Task.sleep(for: .seconds(12)) }
            await discover.suggest(taste)
        }
        .onChange(of: playing) { if playing { discover.stopPreview() } }
        .onDisappear { discover.stopPreview() }
    }

    private func card(_ song: Discover.Song) -> some View {
        let on = discover.playing == song.id
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if !on { quiet() }
                discover.togglePreview(song)
            } label: {
                AsyncImage(url: song.cover) { $0.resizable().scaledToFill() } placeholder: { Theme.raised }
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.cover, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        if song.preview != nil {
                            Image(systemName: on ? "stop.fill" : "play.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 34, height: 34).background(.black.opacity(0.6), in: Circle()).padding(8)
                        }
                    }
                    .coverShadow()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(song.preview == nil)
            .accessibilityLabel("\(on ? "Stop" : "Hear 30 seconds of") \(song.title) by \(song.artist)")
            ShelfBoard()
            HStack(alignment: .top, spacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(song.artist).font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
                }
                Spacer(minLength: 0)
                Menu { links(song) } label: {
                    Image(systemName: "ellipsis").font(.footnote.weight(.bold)).foregroundStyle(Theme.dim).frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Find \(song.title)")
            }
            .padding(.top, 9)
        }
        .frame(width: size, alignment: .leading)
        .contextMenu { links(song) }
    }

    @ViewBuilder private func links(_ song: Discover.Song) -> some View {
        if let link = song.link.flatMap(URL.init(string:)) { Button("Open in Apple Music", systemImage: "arrow.up.right.square") { openURL(link) } }
        if let link = Discover.spotifySearch(song) { Button("Find on Spotify", systemImage: "magnifyingglass") { openURL(link) } }
    }
}

extension Discover.Song {
    /// The cover, big enough for a card.
    var cover: URL? {
        artwork.flatMap { URL(string: $0.replacingOccurrences(of: #"/\d+x\d+bb"#, with: "/300x300bb", options: .regularExpression)) }
    }
}
