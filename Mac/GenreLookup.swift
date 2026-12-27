import Foundation
import Observation

/// Finds the genre of each song that has none in its file, once, with Apple's free public music search
/// (itunes.apple.com), if you turn it on. Only song titles and artist names are sent: never what you play,
/// and no account. The answers are saved, so nothing is asked twice.
///
/// Up to 4.1 it only asked for each *artist's* genre, so every Drake song was hip-hop, whatever it was.
/// Now a song gets its own; its artist's is used when Apple doesn't have the song.
@MainActor @Observable
final class GenreLookup {
    var enabled = UserDefaults.standard.bool(forKey: "genreLookup") {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "genreLookup")
            if enabled { start() } else { task?.cancel(); task = nil; running = false }
        }
    }
    private struct Found: Codable {
        /// `SongName.key` → genre ("" = asked, not found).
        var songs: [String: String] = [:]
        /// `SongName.primary` → genre ("" = asked, not found).
        var artists: [String: String] = [:]
        /// 2 = asked through the artist's own list too, which has the explicit songs Apple's search leaves out.
        var way: Int?
    }
    @ObservationIgnored private var found = Found()
    /// What versions up to 4.1 found per artist, used until a song has been looked up itself.
    @ObservationIgnored private var before: [String: String] = [:]
    @ObservationIgnored private var keys: [String: String] = [:]
    private(set) var running = false
    private(set) var remaining = 0

    /// The songs without a genre of their own (asked for each time it runs).
    @ObservationIgnored var songs: (() -> [Track])?
    /// Called when new genres are in.
    @ObservationIgnored var onUpdate: (() -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Musiplex")
    private var fileURL: URL { folder.appendingPathComponent("genres.json") }

    init() {
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode(Found.self, from: data) { found = saved }
        if found.way != 2 { found.songs = found.songs.filter { !$0.value.isEmpty }; found.way = 2 }
        if let data = try? Data(contentsOf: folder.appendingPathComponent("artist-genres.json")),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) { before = saved }
    }

    private func key(_ t: Track) -> String {
        let raw = t.title + "\u{1}" + t.artist
        if let k = keys[raw] { return k }
        let k = SongName.key(t)
        keys[raw] = k
        return k
    }

    /// The genre found for a song: its own, else its artist's.
    func genre(for t: Track) -> String? {
        let own = found.songs[key(t)]
        if let own, !own.isEmpty { return own }
        let artist = SongName.primary(t.artist)
        if let g = found.artists[artist] { return g.isEmpty ? nil : g }
        // Not asked yet: the old answer for now.
        guard own == nil, let g = before[artist], !g.isEmpty else { return nil }
        return g
    }

    func start() {
        guard enabled, task == nil, let songs else { return }
        var todo: [String: [Track]] = [:]              // artist → songs to look up
        var seen = Set<String>()
        for t in songs() where found.songs[key(t)] == nil && seen.insert(key(t)).inserted {
            todo[SongName.primary(t.artist), default: []].append(t)
        }
        // Songs Apple didn't have, whose artist hasn't been asked for either (it was closed before that).
        let left = Set(songs().filter { found.songs[key($0)] == "" }.map { SongName.primary($0.artist) })
            .filter { !$0.isEmpty && found.artists[$0] == nil && todo[$0] == nil }
        for a in left { todo[a] = [] }
        remaining = todo.values.reduce(0) { $0 + $1.count }
        guard !todo.isEmpty else { return }
        running = true
        // Artists with the most songs first: one question can answer many of them.
        let order = todo.sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }
        task = Task { [weak self] in
            let session = URLSession(configuration: .ephemeral)
            var asked = 0, trouble = 0
            /// One question; nil = network trouble, or Apple wants us to slow down.
            func ask(_ what: String, _ query: [String: String]) async -> [[String: Any]]? {
                while !Task.isCancelled {
                    let answer = await Self.fetch(what, query, session: session)
                    // Apple allows roughly 20 searches a minute.
                    try? await Task.sleep(for: .seconds(answer == nil ? 40 : 3.2))
                    asked += 1
                    if let answer { trouble = 0; return answer }
                    trouble += 1
                    if trouble >= 5 { return nil }
                }
                return nil
            }
            func song(_ t: Track, _ artist: String) async -> [[String: Any]]? {
                await ask("search", ["term": artist + " " + SongName.bare(t.title), "entity": "song", "limit": "15"])
            }
            artists: for (artist, all) in order {
                var list = all
                // One song: ask for it. More: the artist's own list answers most of them at once.
                if all.count == 1 || artist.isEmpty {
                    for t in all {
                        guard let self, let results = await song(t, artist) else { break artists }
                        if let g = Self.match(t, results) { self.learned(t, g); list.removeAll { $0.id == t.id } }
                    }
                }
                if !artist.isEmpty, !list.isEmpty || all.isEmpty {
                    guard let self, let results = await ask("search", ["term": artist, "entity": "musicArtist", "limit": "10"]) else { break }
                    // Only the artist with exactly this name: the first result can be anyone.
                    let hit = results.first { SongName.primary($0["artistName"] as? String ?? "") == artist }
                    self.found.artists[artist] = hit?["primaryGenreName"] as? String ?? ""
                    if !list.isEmpty, let id = hit?["artistId"] as? Int {
                        guard let theirs = await ask("lookup", ["id": String(id), "entity": "song", "limit": "200"]) else { break }
                        list.removeAll { t in Self.match(t, theirs).map { self.learned(t, $0) } != nil }
                    }
                }
                for t in list {
                    guard let self else { return }
                    var g: String?
                    if all.count > 1, !artist.isEmpty {
                        guard let results = await song(t, artist) else { break artists }
                        g = Self.match(t, results)
                    }
                    self.learned(t, g ?? "")
                    self.tell(asked)
                }
                self?.tell(asked)
            }
            guard let self else { return }
            self.save()
            self.running = false
            self.task = nil
            self.onUpdate?()
        }
    }

    private func learned(_ t: Track, _ genre: String) {
        found.songs[key(t)] = genre
        remaining -= 1
    }

    /// Saves now and then, and hands the new genres over (which refreshes the song list on every device).
    @ObservationIgnored private var told = 0
    private func tell(_ asked: Int) {
        if asked < told { told = 0 }
        guard asked - told >= 40 else { return }
        told = asked
        save()
        onUpdate?()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(found) { try? data.write(to: fileURL, options: .atomic) }
    }

    /// The genre of the result that is this song: same artist, same title (versions aside).
    nonisolated static func match(_ t: Track, _ results: [[String: Any]]) -> String? {
        let artist = SongName.norm(SongName.primary(t.artist)), title = SongName.base(t.title), whole = SongName.norm(t.title)
        guard !artist.isEmpty else { return nil }
        var best: String?
        for r in results {
            guard let name = r["trackName"] as? String, let by = r["artistName"] as? String,
                  let genre = r["primaryGenreName"] as? String, !["Karaoke", "Music", "Fitness & Workout"].contains(genre),
                  SongName.base(name) == title else { continue }
            let who = SongName.norm(by)
            guard who == artist || SongName.norm(SongName.primary(by)) == artist || (artist.count >= 4 && who.contains(artist)) else { continue }
            if SongName.norm(name) == whole { return genre }
            if best == nil { best = genre }
        }
        return best
    }

    nonisolated private static func fetch(_ what: String, _ query: [String: String], session: URLSession) async -> [[String: Any]]? {
        var comps = URLComponents(string: "https://itunes.apple.com/" + what)!
        comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url,
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["results"] as? [[String: Any]]
    }
}
