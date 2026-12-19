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
    /// Everything for the Made for You page, stable for a day (Discover Weekly for a week).
    func mixes(tracks: [Track], date: Date = Date()) -> [Mix] {
        guard tracks.count >= 20 else { return [] }
        let map = genres(tracks)
        let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let day = UInt64(date.timeIntervalSince1970 / 86400)
        var out: [Mix] = []

        // Daily Mix 1–3: one per genre you play most, mostly favourites with a few you rarely play.
        for (n, g) in taste(tracks).prefix(3).enumerated() {
            var rng = SeededRandom(seed: day &* 31 &+ UInt64(n))
            let pool = tracks.filter { map[$0.id] == g.genre }
            guard pool.count >= 8 else { continue }
            let scored = pool.map { t -> (String, Double) in
                (t.id, liking(t.id) * 1.4 + (stat(t.id) == nil ? 0.5 : 0) + Double.random(in: 0...1.2, using: &rng))
            }
            let ids = Self.spread(scored, count: 25, byID: byID)
            out.append(Mix(id: "auto-mix-\(n + 1)", name: "Daily Mix \(n + 1)",
                           subtitle: "\(g.genre) · \(Self.artistLine(ids, byID))", symbol: "music.note.list", trackIDs: ids))
        }

        // Discover Weekly: songs you own but have hardly heard, in the genres you like.
        do {
            var rng = SeededRandom(seed: UInt64(date.timeIntervalSince1970 / (7 * 86400)) &+ 7)
            let share = Dictionary(taste(tracks).map { ($0.genre, $0.share) }, uniquingKeysWith: { a, _ in a })
            let scored = tracks.filter { (stat($0.id)?.p ?? 0) <= 1 }.map { t -> (String, Double) in
                (t.id, (map[t.id].flatMap { share[$0] } ?? 0) * 5 + Double.random(in: 0...1, using: &rng))
            }
            let ids = Self.spread(scored, count: 30, byID: byID)
            if ids.count >= 10 {
                out.append(Mix(id: "auto-discover", name: "Discover Weekly", subtitle: "Songs you haven't really heard yet",
                               symbol: "binoculars.fill", trackIDs: ids))
            }
        }

        // Moods, from genres (and a little from when you play things).
        let moods: [(id: String, name: String, symbol: String, line: String, weights: [String: Double])] = [
            ("chill", "Chill", "leaf.fill", "Slow down", ["R&B/Soul": 1, "Jazz/Blues": 1, "Country/Folk": 0.8,
                "Alternative/Indie": 0.7, "Reggae/Afro": 0.6, "Classical/Score": 0.5, "Arabic": 0.4]),
            ("energy", "Energy", "bolt.fill", "Turn it up", ["Hip-Hop/Rap": 1, "Electronic": 1, "Rock": 1, "Latin": 0.9,
                "Pop": 0.8, "Reggae/Afro": 0.5]),
            ("focus", "Focus", "brain.head.profile", "Fewer words, more flow", ["Classical/Score": 1, "Jazz/Blues": 0.7,
                "Electronic": 0.5, "Alternative/Indie": 0.3]),
        ]
        for (n, mood) in moods.enumerated() {
            var rng = SeededRandom(seed: day &* 17 &+ UInt64(n) &+ 100)
            let scored = tracks.compactMap { t -> (String, Double)? in
                guard let g = map[t.id], let w = mood.weights[g] else { return nil }
                return (t.id, w * 2 + max(liking(t.id), 0) + Double.random(in: 0...1.5, using: &rng))
            }
            let ids = Self.spread(scored, count: 30, byID: byID)
            if ids.count >= 10 {
                out.append(Mix(id: "auto-mood-\(mood.id)", name: mood.name, subtitle: mood.line, symbol: mood.symbol, trackIDs: ids))
            }
        }

        // Forgotten favourites: played a lot, not in the last 45 days.
        let cutoff = date.timeIntervalSince1970 - 45 * 86400
        let forgotten = allStats.filter { $0.value.p >= 3 && $0.value.l > 0 && $0.value.l < cutoff && byID[$0.key] != nil }
            .sorted { $0.value.p > $1.value.p }.prefix(30).map(\.key)
        if forgotten.count >= 6 {
            out.append(Mix(id: "auto-forgotten", name: "Forgotten Favorites", subtitle: "You loved these. It's been a while",
                           symbol: "clock.arrow.circlepath", trackIDs: Array(forgotten)))
        }
        return out
    }

    /// A station from one song: it first, then songs you play after it, the same artist and the same sound.
    func radio(seed: String, tracks: [Track], count: Int = 40) -> [String] {
        let map = genres(tracks)
        let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard let seedTrack = byID[seed] else { return [] }
        let g = map[seed]
        let links = links(seed)
        let linkMax = Double(links.values.max() ?? 1)
        let near = Set(similarArtists(seedTrack.artist, tracks: tracks, limit: 6))
        let scored = tracks.compactMap { t -> (String, Double)? in
            guard t.id != seed else { return nil }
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
            let a = byID[id]?.artist ?? ""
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
