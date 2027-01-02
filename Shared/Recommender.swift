import Foundation

/// A tiny on-device taste model. No machine-learning framework and no network:
/// just counts, kept small on purpose.
///
/// Per song it keeps: plays, skips, when it was last played, and which hours
/// of the day and days of the week you play it. It also remembers which songs
/// you tend to play *after* which (top few per song). That's a few hundred
/// bytes per song you've actually played; nothing for songs you haven't.
///
/// - **Surprise** picks the next song on the fly from what's playing now:
///   songs you often play next, the same genre or artist, things you like at
///   this hour, a little discovery, and never something you just heard.
/// - **Guess** builds a playlist for right now: the songs and genres you play
///   at this time of day on this kind of day.
final class Recommender {
    private var suggestedCache: (key: String, ids: [String])?
    struct Stat: Codable {
        var p = 0                               // plays (heard most of it)
        var k = 0                               // skips
        var l = 0.0                             // last played (seconds since 1970)
        var h = [UInt16](repeating: 0, count: 24) // plays per hour of day
        var d = [UInt16](repeating: 0, count: 7)  // plays per weekday (0 = Sunday)
        var y: [String: Int]? = nil             // plays per year ("2026"), for Wrapped
        var s: [String: Double]? = nil          // seconds heard per year, for Wrapped
        var m: [String: Int]? = nil             // plays per month ("2026-12"), for Your Stats
    }

    private struct Store: Codable {
        var stats: [String: Stat] = [:]
        /// song → songs played right after it → how often.
        var next: [String: [String: UInt16]] = [:]
    }

    private var store = Store()
    private let url: URL
    private var dirty = false
    private var saveTask: DispatchWorkItem?
    /// Cached genre per song (with gaps filled from the artist), rebuilt when the library changes.
    private var genreCache: (key: Int, map: [String: String])?
    /// Songs with their copies put together (4.1.1), rebuilt when the library or what you played changes.
    private var songCache: (key: Int, list: [Track])?
    private var nameKeys: [String: String] = [:]

    /// Keep at most this many "played next" links per song.
    private let nextLimit = 10

    init(file: String = "taste.json") {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if os(macOS)
        url = dir.appendingPathComponent("Musiplex").appendingPathComponent(file)
        #else
        url = dir.appendingPathComponent(file)
        #endif
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(Store.self, from: data) {
            store = saved
        }
    }

    var hasHistory: Bool { !store.stats.isEmpty }
    var playedCount: Int { store.stats.count }

    // MARK: Learning

    /// Call when a song stops playing. `heard` = seconds listened, `length` = song length.
    func record(_ id: String, heard: Double, length: Double, after previous: String?, at date: Date = Date()) {
        guard heard >= 1 else { return }
        let fraction = length > 0 ? heard / length : 1
        let skipped = heard < 30 && fraction < 0.4
        var s = store.stats[id] ?? Stat()
        if skipped {
            s.k += 1
        } else {
            s.p += 1
            s.l = date.timeIntervalSince1970
            let cal = Calendar.current
            let hour = cal.component(.hour, from: date), day = cal.component(.weekday, from: date) - 1
            s.h[hour] = s.h[hour] &+ 1
            s.d[day] = s.d[day] &+ 1
            let year = String(cal.component(.year, from: date))
            s.y = (s.y ?? [:]).merging([year: (s.y?[year] ?? 0) + 1]) { $1 }
            s.s = (s.s ?? [:]).merging([year: (s.s?[year] ?? 0) + heard]) { $1 }
            let month = Self.monthKey(date)
            s.m = (s.m ?? [:]).merging([month: (s.m?[month] ?? 0) + 1]) { $1 }
            if let previous, previous != id {
                var links = store.next[previous] ?? [:]
                links[id, default: 0] &+= 1
                if links.count > nextLimit, let weakest = links.min(by: { $0.value < $1.value })?.key { links[weakest] = nil }
                store.next[previous] = links
            }
        }
        store.stats[id] = s
        scheduleSave()
    }

    /// Adds counts learned elsewhere (another device's history).
    func merge(_ data: Data) {
        guard let other = try? JSONDecoder().decode(Store.self, from: data) else { return }
        for (id, o) in other.stats {
            var s = store.stats[id] ?? Stat()
            s.p = max(s.p, o.p); s.k = max(s.k, o.k); s.l = max(s.l, o.l)
            for i in 0..<24 { s.h[i] = max(s.h[i], o.h[i]) }
            for i in 0..<7 { s.d[i] = max(s.d[i], o.d[i]) }
            if let oy = o.y { s.y = (s.y ?? [:]).merging(oy) { max($0, $1) } }
            if let os = o.s { s.s = (s.s ?? [:]).merging(os) { max($0, $1) } }
            if let om = o.m { s.m = (s.m ?? [:]).merging(om) { max($0, $1) } }
            store.stats[id] = s
        }
        for (id, links) in other.next {
            var mine = store.next[id] ?? [:]
            for (to, n) in links { mine[to] = max(mine[to] ?? 0, n) }
            while mine.count > nextLimit, let weakest = mine.min(by: { $0.value < $1.value })?.key { mine[weakest] = nil }
            store.next[id] = mine
        }
        scheduleSave()
    }

    static func monthKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    /// What's known about one song (nil = never played or skipped).
    func stat(_ id: String) -> Stat? { store.stats[id] }
    /// Songs often played right after this one.
    func links(_ id: String) -> [String: UInt16] { store.next[id] ?? [:] }
    /// Every song with history.
    var allStats: [String: Stat] { store.stats }

    /// The last four weeks (this month and last), or everything: same shape as `year`.
    func recent(allTime: Bool) -> (songs: [String: (plays: Int, seconds: Double?)], hours: [Int], days: [Int], skips: Int) {
        let now = Date()
        let keys = [Self.monthKey(now), Self.monthKey(Calendar.current.date(byAdding: .month, value: -1, to: now) ?? now)]
        var songs: [String: (plays: Int, seconds: Double?)] = [:]
        var hours = [Int](repeating: 0, count: 24), days = [Int](repeating: 0, count: 7), skips = 0
        for (id, st) in store.stats {
            let plays: Int
            if allTime { plays = st.p }
            else if let m = st.m { plays = keys.reduce(0) { $0 + (m[$1] ?? 0) } }
            else { plays = st.l > now.timeIntervalSince1970 - 28 * 86400 ? min(st.p, 3) : 0 }
            guard plays > 0 else { continue }
            songs[id] = (plays, nil)
            for i in 0..<24 { hours[i] += Int(st.h[i]) }
            for i in 0..<7 { days[i] += Int(st.d[i]) }
            skips += st.k
        }
        return (songs, hours, days, skips)
    }

    /// One year of listening, for Wrapped: per song, plays and seconds heard (nil = estimate
    /// from the song's length), and when in the day and week you listen.
    func year(_ year: Int) -> (songs: [String: (plays: Int, seconds: Double?)], hours: [Int], days: [Int], skips: Int) {
        let key = String(year)
        var songs: [String: (Int, Double?)] = [:]
        var hours = [Int](repeating: 0, count: 24), days = [Int](repeating: 0, count: 7), skips = 0
        let cal = Calendar.current
        for (id, st) in store.stats {
            let plays: Int, seconds: Double?
            if let y = st.y {
                plays = y[key] ?? 0
                seconds = st.s?[key]
            } else if st.l > 0, cal.component(.year, from: Date(timeIntervalSince1970: st.l)) == year {
                plays = st.p                // older history without years: counted in the year it was last played
                seconds = nil
            } else { continue }
            guard plays > 0 else { continue }
            songs[id] = (plays, seconds)
            for i in 0..<24 { hours[i] += Int(st.h[i]) }
            for i in 0..<7 { days[i] += Int(st.d[i]) }
            skips += st.k
        }
        return (songs.mapValues { (plays: $0.0, seconds: $0.1) }, hours, days, skips)
    }

    /// The whole history, for handing to another device.
    func export() -> Data { (try? JSONEncoder().encode(store)) ?? Data() }

    /// One pending save at a time (a burst of changes is written once).
    private func scheduleSave() {
        guard saveTask == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.saveTask = nil
            self?.saveNow()
        }
        saveTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    func saveNow() {
        if let data = try? JSONEncoder().encode(store) { try? data.write(to: url, options: .atomic) }
    }

    // MARK: Genres

    /// Broad family for a genre tag, so "Trap", "Hip-Hop/Rap" and "Rap" count as one. Whole words, first
    /// match wins, so "Dancehall" isn't dance music and "Worship" isn't hip-hop (4.1.1).
    static func family(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        if let known = families[raw] { return known }
        let words = " " + raw.lowercased().replacingOccurrences(of: "r&b", with: "rnb").replacingOccurrences(of: "lo-fi", with: "lofi")
            .map { $0.isLetter || $0.isNumber ? String($0) : " " }.joined() + " "
        let groups: [(String, [String])] = [
            ("K-Pop/J-Pop", ["k pop", "kpop", "j pop", "jpop", "c pop", "mandopop", "cantopop", "anime", "city pop"]),
            ("Reggae/Afro", ["reggae", "afro*", "dancehall", "amapiano", "ska", "dub"]),
            ("Latin", ["latin*", "reggaeton", "salsa", "bachata", "urbano", "brazilian", "bossa", "mpb", "sertanejo", "baile"]),
            ("Chill/Ambient", ["ambient", "downtempo", "lofi", "chill*", "easy listening", "new age", "relaxation", "meditation", "lullabies", "trip hop"]),
            ("Hip-Hop/Rap", ["hip hop", "hiphop", "rap", "trap", "drill", "grime", "rapper"]),
            ("R&B/Soul", ["rnb", "soul", "funk", "motown", "neo soul"]),
            ("Classical/Score", ["classic", "classical", "orchestr*", "piano", "soundtrack", "score", "instrumental", "video game", "game", "neo classical", "opera", "original score"]),
            ("Jazz/Blues", ["jazz", "blues", "swing", "bop"]),
            ("Rock", ["rock", "grunge", "punk", "metal", "metalcore", "hardcore", "emo", "shoegaze"]),
            ("Alternative/Indie", ["altern*", "indie", "psychedel*", "bedroom*", "dream pop"]),
            ("Electronic", ["electr*", "house", "techno", "edm", "dance", "dubstep", "drum*", "jungle", "breakbeat", "trance", "phonk", "synth*", "garage", "hyperpop"]),
            ("Country/Folk", ["country", "folk", "acoustic", "singer", "bluegrass", "americana"]),
            ("Arabic", ["arab*", "khaleeji", "shaabi", "levant", "egyptian", "maghreb"]),
            ("Pop", ["pop", "vocal"]),
        ]
        // "Indie Rock" and "Alternative Rock" are indie; "Classic Rock" is rock; "Trip Hop" is calm.
        var found: String?
        if words.contains(" trip hop ") { found = "Chill/Ambient" }
        else if words.contains(" rock "), words.contains(" indie ") || words.contains(" alternative ") { found = "Alternative/Indie" }
        else if words.contains(" rock ") { found = "Rock" }
        for (name, list) in groups where found == nil {
            if list.contains(where: { $0.hasSuffix("*") ? words.contains(" " + String($0.dropLast())) : words.contains(" \($0) ") }) { found = name }
        }
        let family = found ?? raw.prefix(1).uppercased() + raw.dropFirst()
        families[raw] = family
        return family
    }
    nonisolated(unsafe) private static var families: [String: String] = [:]

    /// The song without its version or copy: every copy of a song answers the same.
    func nameKey(_ t: Track) -> String {
        let raw = t.title + "\u{1}" + t.artist
        if let k = nameKeys[raw] { return k }
        let k = SongName.key(t)
        nameKeys[raw] = k
        return k
    }

    /// One of each song (4.1.1). A library often has a song twice (two folders, an album and a playlist,
    /// a slowed version), and before, each copy was a song of its own to the mixes: the same one came
    /// twice, and one you'd played fifty times was "new" because its other copy wasn't. The copy kept is the
    /// one you play most, then the best sounding.
    func songs(_ tracks: [Track]) -> [Track] {
        var h = Hasher()
        for t in tracks { h.combine(t.id); h.combine(t.title); h.combine(t.genre); h.combine(t.energy); h.combine(store.stats[t.id]?.p) }
        let key = h.finalize()
        if let c = songCache, c.key == key { return c.list }
        var best: [String: Track] = [:], order: [String] = []
        for t in tracks {
            let k = nameKey(t)
            guard let b = best[k] else { best[k] = t; order.append(k); continue }
            let p = store.stats[t.id]?.p ?? 0, q = store.stats[b.id]?.p ?? 0
            var win = p != q ? p > q : t.kbps != b.kbps ? t.kbps > b.kbps : t.id < b.id
            // The song itself before a slowed or remixed version you haven't played more.
            if p == q, SongName.norm(t.title).count != SongName.norm(b.title).count { win = t.title.count < b.title.count }
            if win { best[k] = t }
        }
        let list = order.compactMap { best[$0] }
        songCache = (key, list)
        return list
    }

    /// Plays, skips and when it was last heard, of all copies of each song together (by `nameKey`).
    func heard(_ tracks: [Track]) -> [String: (plays: Int, skips: Int, last: Double)] {
        var out: [String: (plays: Int, skips: Int, last: Double)] = [:]
        for t in tracks {
            guard let s = store.stats[t.id] else { continue }
            let o = out[nameKey(t)] ?? (0, 0, 0)
            out[nameKey(t)] = (o.plays + s.p, o.skips + s.k, max(o.last, s.l))
        }
        return out
    }

    /// Genre family for every song; songs without a genre borrow their artist's most common one.
    func genres(_ tracks: [Track]) -> [String: String] {
        // Rebuilt when a song or a genre changes.
        var h = Hasher()
        for t in tracks { h.combine(t.id); h.combine(t.genre) }
        let key = h.finalize()
        if let cache = genreCache, cache.key == key { return cache.map }
        var byArtist: [String: [String: Int]] = [:]
        var map: [String: String] = [:]
        for t in tracks {
            guard let f = Self.family(t.genre) else { continue }
            map[t.id] = f
            byArtist[SongName.primary(t.artist), default: [:]][f, default: 0] += 1
        }
        for t in tracks where map[t.id] == nil {
            if let best = byArtist[SongName.primary(t.artist)]?.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key { map[t.id] = best }
        }
        genreCache = (key, map)
        return map
    }

    /// Your genres, strongest first: what you play (weighted) plus what you own.
    func taste(_ tracks: [Track]) -> [(genre: String, share: Double)] {
        let map = genres(tracks)
        var weight: [String: Double] = [:]
        let heard = heard(tracks)
        for t in songs(tracks) {
            guard let g = map[t.id] else { continue }
            let s = heard[nameKey(t)]
            weight[g, default: 0] += 1 + Double(s?.plays ?? 0) * 3 - Double(s?.skips ?? 0)
        }
        let total = max(weight.values.reduce(0) { $0 + max($1, 0) }, 1)
        return weight.map { ($0.key, max($0.value, 0) / total) }.filter { $0.1 > 0 }.sorted { ($1.1, $0.0) < ($0.1, $1.0) }        // (liked the same: by name, so they keep their places)
    }

    /// Every genre that has songs: the ones you play most first, then the rest by how many there are (4.6).
    func genreList(_ tracks: [Track]) -> [String] {
        let liked = taste(tracks).map(\.genre)
        var counts: [String: Int] = [:]
        for g in genres(tracks).values { counts[g, default: 0] += 1 }
        return liked + counts.filter { !liked.contains($0.key) }.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
    }

    // MARK: Picking

    /// How much you like a song in general (plays vs skips, softened).
    func liking(_ id: String) -> Double {
        guard let s = store.stats[id] else { return 0 }
        let plays = Double(s.p), skips = Double(s.k)
        return log1p(plays) - 1.5 * skips / (plays + skips + 1)
    }

    /// Home's "Suggested from your library" (4.6): songs you've never or hardly played that fit what you do play,
    /// other ones every day.
    func suggested(_ tracks: [Track], _ n: Int = 20) -> [Track] {
        let key = "\(Self.day())|\(tracks.count)|\(tracks.reduce(0) { $0 + ($1.genre == nil ? 0 : 1) })|\(n)"
        let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if let c = suggestedCache, c.key == key { return c.ids.compactMap { byID[$0] } }
        let map = genres(tracks), heard = heard(tracks)
        let share = Dictionary(taste(tracks).map { ($0.genre, $0.share) }, uniquingKeysWith: { a, _ in a })
        let fans = Set(favoriteArtists(tracks, 15).map { SongName.primary($0.name) })
        var rng = SeededRandom(seed: UInt64(Self.day()) &* 13 &+ 5)
        let scored = songs(tracks).compactMap { t -> (String, Double)? in
            let luck = Double.random(in: 0...1.5, using: &rng), h = heard[nameKey(t)]
            guard (h?.plays ?? 0) <= 2, (h?.skips ?? 0) <= (h?.plays ?? 0) else { return nil }
            let fits = (map[t.id].flatMap { share[$0] } ?? 0) * 3 + (fans.contains(SongName.primary(t.artist)) ? 0.5 : 0)
            return (t.id, fits + luck + (h == nil ? 0.3 : 0))
        }
        let ids = Self.spread(scored, count: n, byID: byID, perArtist: 2)
        suggestedCache = (key, ids)
        return ids.compactMap { byID[$0] }
    }

    /// Which day it is here, for everything that's new each day.
    static func day(_ date: Date = Date()) -> Int {
        Int((date.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: date))) / 86400)
    }

    /// Songs you haven't played yet that fit the genres you play most.
    func discover(tracks: [Track], count: Int = 12) -> [String] {
        let map = genres(tracks)
        let share = Dictionary(taste(tracks).map { ($0.genre, $0.share) }, uniquingKeysWith: { a, _ in a })
        var rng = SeededRandom(seed: UInt64(Self.day()))
        let heard = heard(tracks)
        return songs(tracks).filter { heard[nameKey($0)] == nil }
            .map { ($0.id, (map[$0.id].flatMap { share[$0] } ?? 0) * 4 + Double.random(in: 0...1, using: &rng)) }
            .sorted { $0.1 > $1.1 }
            .prefix(count).map(\.0)
    }

    /// How much this song belongs to this hour (±1 h) and kind of day.
    private func timeFit(_ s: Stat?, hour: Int, weekend: Bool) -> Double {
        guard let s, s.p > 0 else { return 0 }
        let h = Double(s.h[hour]) + 0.5 * Double(s.h[(hour + 23) % 24]) + 0.5 * Double(s.h[(hour + 1) % 24])
        let dayPlays = weekend ? Double(s.d[0]) + Double(s.d[6]) : (1...5).reduce(0.0) { $0 + Double(s.d[$1]) }
        let dayShare = dayPlays / Double(max(s.p, 1))
        return h / Double(s.p) * 2 + (weekend ? dayShare * 3.5 : dayShare * 1.4)
    }

    /// Picks the next Surprise song. `recent` = songs heard lately (never repeated).
    func surpriseNext(after current: String?, recent: [String], tracks: [Track], date: Date = Date()) -> String? {
        guard !tracks.isEmpty else { return nil }
        let map = genres(tracks)
        // Not the same song again from another copy or version of it either.
        let avoidIDs = Set(recent.suffix(60) + [current].compactMap { $0 })
        let avoid = Set(tracks.filter { avoidIDs.contains($0.id) }.map(nameKey))
        let nowTrack = current.flatMap { id in tracks.first { $0.id == id } }
        let nowGenre = current.flatMap { map[$0] }
        let lastArtists = recent.suffix(2).compactMap { id in tracks.first { $0.id == id }?.artist }
        let links = current.flatMap { store.next[$0] } ?? [:]
        let linkMax = Double(links.values.max() ?? 1)
        let tasteShare = Dictionary(taste(tracks).map { ($0.genre, $0.share) }, uniquingKeysWith: { a, _ in a })
        let cal = Calendar.current
        let hour = cal.component(.hour, from: date)
        let weekday = cal.component(.weekday, from: date)
        let weekend = weekday == 1 || weekday == 7

        var scored: [(id: String, score: Double)] = []
        scored.reserveCapacity(tracks.count)
        for t in songs(tracks) where !avoid.contains(nameKey(t)) {
            let s = store.stats[t.id]
            var score = liking(t.id)
            if let n = links[t.id] { score += 3 * Double(n) / linkMax }          // you often play this next
            let g = map[t.id]
            if let g, g == nowGenre { score += 1.2 } else if let g { score += (tasteShare[g] ?? 0) * 2 }
            if let nowTrack, t.artist == nowTrack.artist { score += 0.4 }
            if lastArtists.count == 2, lastArtists.allSatisfy({ $0 == t.artist }) { score -= 2 } // no 3 in a row
            score += 0.6 * timeFit(s, hour: hour, weekend: weekend)
            if s == nil { score += 0.35 }                                         // a little discovery
            if let s, s.l > 0, date.timeIntervalSince1970 - s.l < 3 * 3600 { score -= 1.5 } // heard very recently
            scored.append((t.id, score))
        }
        return Self.sample(scored, top: 25)
    }

    /// A playlist for right now (time of day + weekday/weekend). Stable within the hour.
    func guess(tracks: [Track], date: Date = Date(), count: Int = 30) -> [String] {
        guard !tracks.isEmpty else { return [] }
        let map = genres(tracks)
        let cal = Calendar.current
        let hour = cal.component(.hour, from: date)
        let weekday = cal.component(.weekday, from: date)
        let weekend = weekday == 1 || weekday == 7

        // What genres you lean on at this hour, learned from everything you've played.
        var genreNow: [String: Double] = [:]
        for (id, s) in store.stats {
            guard let g = map[id] else { continue }
            genreNow[g, default: 0] += timeFit(s, hour: hour, weekend: weekend) * Double(s.p)
        }
        let genreMax = max(genreNow.values.max() ?? 1, 1)
        let tasteShare = Dictionary(taste(tracks).map { ($0.genre, $0.share) }, uniquingKeysWith: { a, _ in a })

        // Seeded by the hour, so it doesn't reshuffle every time you look.
        var rng = SeededRandom(seed: UInt64(date.timeIntervalSince1970 / 3600))
        var scored: [(id: String, score: Double)] = songs(tracks).map { t in
            let s = store.stats[t.id]
            var score = liking(t.id) + 1.5 * timeFit(s, hour: hour, weekend: weekend)
            if let g = map[t.id] { score += 2 * (genreNow[g] ?? 0) / genreMax + (tasteShare[g] ?? 0) }
            if let s, date.timeIntervalSince1970 - s.l < 2 * 3600 { score -= 1 }
            score += Double.random(in: 0...0.6, using: &rng)
            return (t.id, score)
        }
        scored.sort { $0.score > $1.score }

        // At most two songs per artist, so it isn't one album on repeat.
        var perArtist: [String: Int] = [:]
        let artist = Dictionary(tracks.map { ($0.id, SongName.primary($0.artist)) }, uniquingKeysWith: { a, _ in a })
        var out: [String] = []
        for item in scored where out.count < count {
            let a = artist[item.id] ?? ""
            if perArtist[a, default: 0] >= 2 { continue }
            perArtist[a, default: 0] += 1
            out.append(item.id)
        }
        return out
    }

    /// "Tuesday evening", "Weekend morning", …
    static func moment(_ date: Date = Date()) -> String {
        let cal = Calendar.current
        let hour = cal.component(.hour, from: date)
        let part = switch hour {
        case 5..<12: "morning"
        case 12..<17: "afternoon"
        case 17..<22: "evening"
        default: "night"
        }
        let day = date.formatted(.dateTime.weekday(.wide))
        return "\(day) \(part)"
    }

    /// Weighted random pick among the best few (softmax), so it isn't predictable.
    static func sample(_ scored: [(id: String, score: Double)], top: Int) -> String? {
        let best = scored.sorted { $0.score > $1.score }.prefix(top)
        guard let maxScore = best.first?.score else { return nil }
        let weights = best.map { exp(($0.score - maxScore) * 1.6) }
        var r = Double.random(in: 0..<weights.reduce(0, +))
        for (item, w) in zip(best, weights) {
            r -= w
            if r <= 0 { return item.id }
        }
        return best.first?.id
    }
}

/// Small deterministic random generator (SplitMix64).
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

/// Watches playback and tells the recommender what was played, skipped, and in
/// which order. It times listening by the clock (no polling): it only needs to
/// hear about play/pause and song changes.
final class ListeningRecorder {
    private let recommender: Recommender
    private var current: String?
    private var heard = 0.0
    private var since: Date?
    private var previousPlayed: String?
    /// Songs heard lately, newest last (Surprise avoids repeating them).
    private(set) var recent: [String] = []

    init(_ recommender: Recommender) { self.recommender = recommender }

    func observe(id: String?, playing: Bool, length: (String) -> Double) {
        let now = Date()
        if let since { heard += now.timeIntervalSince(since) }
        since = playing && id != nil ? now : nil
        guard id != current else { return }
        if let old = current {
            let len = length(old)
            recommender.record(old, heard: heard, length: len, after: previousPlayed)
            let skipped = heard < 30 && (len <= 0 || heard / len < 0.4)
            if !skipped { previousPlayed = old }
            recent.append(old)
            if recent.count > 80 { recent.removeFirst(recent.count - 80) }
        }
        current = id
        heard = 0
    }
}
