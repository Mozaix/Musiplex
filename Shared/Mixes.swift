import Foundation

/// The "Made for you" mixes, song and artist radio, similar artists and Smart Shuffle picks.
/// All worked out on this device from your own listening; nothing is sent anywhere.
struct Mix: Identifiable {
    let id: String          // "auto-mix-1", "auto-discover", "auto-mood-chill", …
    let name: String
    let subtitle: String
    let symbol: String
    let trackIDs: [String]
}

extension Recommender {
    /// Everything for the Made for You page, new every day (4.6: Discover too).
    ///
    /// Each song counts once however many copies there are, is in one mix at most, and only in a mix it
    /// fits (4.1.1): by its own genre, how it sounds (`energy`) and what its title says. A mix that can't
    /// be filled that way isn't made, rather than filled up with songs that don't belong.
    func mixes(tracks: [Track], date: Date = Date()) -> [Mix] {
        let songs = songs(tracks)
        guard songs.count >= 20 else { return [] }
        let map = genres(tracks), heard = heard(tracks)
        let byID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let day = UInt64(Self.day(date))
        let sound = MoodSound(songs)
        let roomy = songs.count >= 150          // a small library can't fill seven mixes without sharing songs
        var taken = Set<String>()
        var made: [String: Mix] = [:]
        func plays(_ t: Track) -> Int { heard[nameKey(t)]?.plays ?? 0 }
        func like(_ t: Track) -> Double {
            guard let h = heard[nameKey(t)] else { return 0 }
            return log1p(Double(h.plays)) - 1.5 * Double(h.skips) / Double(h.plays + h.skips + 1)
        }
        /// Fills a mix with the best-scoring songs that aren't in one yet (nil = doesn't belong).
        func fill(_ id: String, _ name: String, _ line: String?, _ symbol: String, seed: UInt64, count: Int, least: Int = 10,
                  random: Double = 2, _ score: (Track) -> Double?) {
            var rng = SeededRandom(seed: seed)
            let scored = songs.compactMap { t -> (String, Double)? in
                // Songs take turns, one day on and one day off, so tomorrow's mix isn't today's again (4.6).
                let turn = random > 0 && (t.id.utf8.reduce(day) { $0 &+ UInt64($1) }) % 2 == 1 ? 1.8 : 0
                let r = Double.random(in: 0...random, using: &rng) + turn
                guard !taken.contains(t.id), let s = score(t) else { return nil }
                return (t.id, s + r)
            }
            let ids = Self.spread(scored, count: count, byID: byID)
            guard ids.count >= least else { return }
            if roomy { taken.formUnion(ids) }
            made[id] = Mix(id: id, name: name, subtitle: line ?? Self.artistLine(ids, byID), symbol: symbol, trackIDs: ids)
        }

        // The pickiest first, so they get the songs that fit them best.
        let cutoff = date.timeIntervalSince1970 - 45 * 86400
        fill("auto-forgotten", "Forgotten Favorites", "You loved these. It's been a while", "clock.arrow.circlepath",
             seed: day, count: 30, least: 6, random: 1.6) { t in
            guard let h = heard[nameKey(t)], h.plays >= 3, h.last > 0, h.last < cutoff else { return nil }
            return log1p(Double(h.plays))
        }
        fill("auto-mood-focus", "Focus", "Few words, steady flow", "brain.head.profile", seed: day &* 17 &+ 102, count: 30) { t in
            sound.focus(t, map[t.id]).map { $0 * 3 + max(like(t), 0) * 0.5 }
        }
        fill("auto-mood-chill", "Chill", "Slow down", "leaf.fill", seed: day &* 17 &+ 100, count: 30) { t in
            sound.chill(t, map[t.id]).map { $0 * 3 + max(like(t), 0) * 0.8 }
        }
        fill("auto-mood-energy", "Energy", "Turn it up", "bolt.fill", seed: day &* 17 &+ 101, count: 30) { t in
            sound.energy(t, map[t.id]).map { $0 * 3 + max(like(t), 0) * 0.8 }
        }

        // One per genre you play most, called by its genre: favourites, with a few you rarely play.
        let taste = taste(tracks)
        var n = 0
        for g in taste where n < 3 {
            let id = "auto-mix-\(n + 1)"
            fill(id, Self.mixName(g.genre), nil, "music.note.list", seed: day &* 31 &+ UInt64(n), count: 25, random: 2.2) { t in
                map[t.id] == g.genre ? like(t) * 1.4 + (plays(t) == 0 ? 0.5 : 0) : nil
            }
            if made[id] != nil { n += 1 }
        }

        // Discover: songs you own and have never played (any copy). Each genre gets places by how much
        // you like it, not by how many songs it has, so it isn't all one genre.
        let share = Dictionary(taste.map { ($0.genre, $0.share) }, uniquingKeysWith: { a, _ in a })
        let new = songs.filter { heard[nameKey($0)] == nil }
        let many = Dictionary(new.map { (map[$0.id] ?? "", 1.0) }, uniquingKeysWith: +)
        var rng = SeededRandom(seed: day &* 7 &+ 7), draw: [String: Double] = [:]
        for t in songs {
            let x = Double.random(in: 1e-9...1, using: &rng), g = map[t.id] ?? ""
            if let n = many[g] { draw[t.id] = log(x) * n / max(share[g] ?? 0, 0.002).squareRoot() }
        }
        fill("auto-discover", "Discover", "Songs you have but haven't played yet", "binoculars.fill",
             seed: day, count: 30, random: 0) { heard[nameKey($0)] == nil ? draw[$0.id] : nil }
        return ["auto-mix-1", "auto-mix-2", "auto-mix-3", "auto-discover", "auto-mood-chill", "auto-mood-energy",
                "auto-mood-focus", "auto-forgotten"].compactMap { made[$0] }
    }

    /// "Hip-Hop/Rap" → "Hip-Hop Mix"
    static func mixName(_ family: String) -> String {
        let short = ["Alternative/Indie": "Indie & Alternative", "Jazz/Blues": "Jazz & Blues", "Classical/Score": "Classical & Scores",
                     "Country/Folk": "Country & Folk", "Reggae/Afro": "Reggae & Afro", "K-Pop/J-Pop": "K-Pop & J-Pop",
                     "Chill/Ambient": "Ambient"][family] ?? family.split(separator: "/").first.map(String.init) ?? family
        return short + " Mix"
    }

    /// A station from one song: it first, then songs you play after it, the same artist and the same sound.
    func radio(seed: String, tracks: [Track], count: Int = 40) -> [String] {
        let map = genres(tracks)
        let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard let seedTrack = byID[seed] else { return [] }
        let seedName = nameKey(seedTrack)
        let g = map[seed]
        let links = links(seed)
        let linkMax = Double(links.values.max() ?? 1)
        let near = Set(similarArtists(seedTrack.artist, tracks: tracks, limit: 6))
        let scored = songs(tracks).compactMap { t -> (String, Double)? in
            guard t.id != seed, nameKey(t) != seedName else { return nil }     // nor another copy of it
            var s = 0.0
            if let n = links[t.id] { s += 3 * Double(n) / linkMax }
            if t.artist == seedTrack.artist { s += 1.6 }
            if near.contains(t.artist) { s += 1.1 }
            if let g, map[t.id] == g { s += 1.4 }
            guard s > 0 else { return nil }
            return (t.id, s + max(liking(t.id), 0) * 0.6 + Double.random(in: 0...1.4))
        }
        return [seed] + Self.spread(scored, count: count - 1, byID: byID, perArtist: 4)
    }

    /// Radio from an artist: starts with their song you play most.
    func artistRadio(_ artist: String, tracks: [Track]) -> [String] {
        let theirs = tracks.filter { $0.artist == artist }
        guard let top = theirs.max(by: { liking($0.id) < liking($1.id) }) else { return [] }
        return radio(seed: top.id, tracks: tracks)
    }

    /// Artists in your library that sound like this one: you play them back to back, or they share a genre.
    func similarArtists(_ artist: String, tracks: [Track], limit: Int = 8) -> [String] {
        let map = genres(tracks)
        var artistOf: [String: String] = [:]
        var genreCount: [String: [String: Int]] = [:]
        for t in tracks {
            artistOf[t.id] = t.artist
            if let g = map[t.id] { genreCount[t.artist, default: [:]][g, default: 0] += 1 }
        }
        let mine = genreCount[artist] ?? [:]
        let myTotal = Double(max(mine.values.reduce(0, +), 1))
        var score: [String: Double] = [:]
        for t in tracks where t.artist == artist {
            for (to, n) in links(t.id) { if let a = artistOf[to], a != artist { score[a, default: 0] += Double(n) * 1.5 } }
        }
        for (other, counts) in genreCount where other != artist {
            let total = Double(max(counts.values.reduce(0, +), 1))
            let overlap = counts.reduce(0.0) { $0 + min(Double($1.value) / total, Double(mine[$1.key] ?? 0) / myTotal) }
            if overlap > 0 { score[other, default: 0] += overlap * 3 }
        }
        var liked: [String: Double] = [:]
        for t in tracks { liked[t.artist, default: 0] += max(liking(t.id), 0) }
        return score.map { ($0.key, $0.value + log1p(liked[$0.key] ?? 0) * 0.5) }
            .sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// Best `count` songs with at most `perArtist` per artist, then lightly mixed so one artist isn't bunched up.
    static func spread(_ scored: [(String, Double)], count: Int, byID: [String: Track], perArtist: Int = 3) -> [String] {
        var per: [String: Int] = [:]
        var out: [String] = []
        for (id, _) in scored.sorted(by: { $0.1 > $1.1 }) where out.count < count {
            let a = SongName.primary(byID[id]?.artist ?? "")
            if per[a, default: 0] >= perArtist { continue }
            per[a, default: 0] += 1
            out.append(id)
        }
        // No two songs by the same artist in a row where it can be avoided.
        for i in 1..<max(out.count, 1) where i < out.count {
            if byID[out[i]]?.artist == byID[out[i - 1]]?.artist,
               let j = out.indices.dropFirst(i + 1).first(where: { byID[out[$0]]?.artist != byID[out[i]]?.artist }) {
                out.swapAt(i, j)
            }
        }
        return out
    }

    static func artistLine(_ ids: [String], _ byID: [String: Track]) -> String {
        var seen: [String] = []
        for id in ids { if let a = byID[id]?.artist, !a.isEmpty, !seen.contains(a) { seen.append(a) }; if seen.count == 2 { break } }
        return seen.isEmpty ? "Made for you" : seen.joined(separator: ", ") + " and more"
    }
}

/// Which songs suit Chill, Energy and Focus (4.1.1): how each one sounds next to the rest of your library
/// when that's been measured, its genre, and words in its title ("slowed", "acoustic", "sped up").
/// Answers how well a song fits, 0…about 1.5, or nil when it doesn't.
struct MoodSound {
    private var place: [String: Double] = [:]          // 0 = your calmest song, 1 = the most energetic

    init(_ songs: [Track]) {
        let measured = songs.filter { $0.energy != nil }.sorted { ($0.energy!, $0.id) < ($1.energy!, $1.id) }
        guard measured.count >= 20, measured.count * 2 >= songs.count else { return }
        for (i, t) in measured.enumerated() { place[t.id] = Double(i) / Double(measured.count - 1) }
    }

    private static func says(_ t: Track, _ words: [String]) -> Bool {
        let title = " " + t.title.lowercased().replacingOccurrences(of: "lo-fi", with: "lofi")
            .map { $0.isLetter || $0.isNumber ? String($0) : " " }.joined() + " "
        return words.contains { title.contains(" \($0) ") }
    }
    private static let calm = ["slowed", "reverb", "acoustic", "piano", "lullaby", "lofi", "ambient", "stripped", "unplugged"]
    private static let loud = ["sped up", "speed up", "nightcore", "hardstyle", "phonk", "hardcore", "workout", "club mix"]
    private static let wordless = ["instrumental", "piano", "lofi", "ost", "orchestral", "sonata", "nocturne", "suite", "theme"]

    func chill(_ t: Track, _ genre: String?) -> Double? {
        let fits: [String: Double] = ["Chill/Ambient": 1, "R&B/Soul": 0.8, "Jazz/Blues": 0.9, "Country/Folk": 0.8, "Alternative/Indie": 0.6,
                                      "Classical/Score": 0.6, "Reggae/Afro": 0.5, "Pop": 0.4, "K-Pop/J-Pop": 0.4, "Arabic": 0.4, "Latin": 0.4,
                                      "Hip-Hop/Rap": 0.3, "Electronic": 0.3]
        let calm = Self.says(t, Self.calm)
        guard !Self.says(t, Self.loud) else { return nil }
        let g = genre.flatMap { fits[$0] } ?? 0.1
        if let p = place[t.id] {
            guard p <= (calm ? 0.55 : 0.4) else { return nil }
            return g + (0.55 - p) + (calm ? 0.3 : 0)
        }
        return g >= 0.8 || calm ? g + (calm ? 0.3 : 0) : nil
    }

    func energy(_ t: Track, _ genre: String?) -> Double? {
        let fits: [String: Double] = ["Electronic": 0.9, "Rock": 0.9, "Hip-Hop/Rap": 0.8, "Latin": 0.8, "K-Pop/J-Pop": 0.8, "Pop": 0.7,
                                      "Reggae/Afro": 0.7, "Alternative/Indie": 0.5, "Arabic": 0.5, "R&B/Soul": 0.4]
        guard !Self.says(t, Self.calm), let g = genre == nil ? 0.4 : fits[genre!] else { return nil }
        let loud = Self.says(t, Self.loud)
        if let p = place[t.id] {
            guard p >= (loud ? 0.5 : 0.7) else { return nil }
            return g + (p - 0.5) + (loud ? 0.3 : 0)
        }
        return g >= 0.8 || loud ? g + (loud ? 0.3 : 0) : nil
    }

    func focus(_ t: Track, _ genre: String?) -> Double? {
        let fits: [String: Double] = ["Chill/Ambient": 1, "Classical/Score": 1, "Jazz/Blues": 0.7]
        let wordless = Self.says(t, Self.wordless)
        guard !Self.says(t, Self.loud), let g = genre.flatMap({ fits[$0] }) ?? (wordless ? 0.7 : nil) else { return nil }
        if let p = place[t.id], p > 0.75 { return nil }
        return g + (wordless ? 0.3 : 0)
    }
}
