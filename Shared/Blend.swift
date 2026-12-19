import Foundation

/// Blend: swap "taste files" with a friend and get one playlist from both of your tastes,
/// using the songs in your library. A taste file only holds song titles, artists and play
/// counts: no files, no account.
enum Blend {
    struct Taste: Codable {
        var musiplexTaste = 1
        var name: String
        var songs: [Song]
        var artists: [ArtistPlays]
        struct Song: Codable { var t: String; var a: String; var p: Int }
        struct ArtistPlays: Codable { var a: String; var p: Int }
    }

    /// Your top songs and artists, to send to a friend.
    static func export(_ recommender: Recommender, tracks: [Track], name: String) -> Data {
        let played = tracks.compactMap { t -> (Track, Int)? in
            guard let p = recommender.stat(t.id)?.p, p > 0 else { return nil }
            return (t, p)
        }
        var artists: [String: Int] = [:]
        for (t, p) in played { artists[t.artist, default: 0] += p }
        let taste = Taste(name: name,
                          songs: played.sorted { $0.1 > $1.1 }.prefix(300).map { .init(t: $0.0.title, a: $0.0.artist, p: $0.1) },
                          artists: artists.sorted { $0.value > $1.value }.prefix(60).map { .init(a: $0.key, p: $0.value) })
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? enc.encode(taste)) ?? Data()
    }

    /// One playlist from both tastes. Nil when the file isn't a taste file.
    static func make(_ recommender: Recommender, tracks: [Track], friend data: Data, count: Int = 40) -> (name: String, ids: [String])? {
        guard let friend = try? JSONDecoder().decode(Taste.self, from: data), friend.musiplexTaste == 1 else { return nil }
        var byKey: [String: Track] = [:]
        for t in tracks where byKey[songKey(title: t.title, artist: t.artist)] == nil { byKey[songKey(title: t.title, artist: t.artist)] = t }
        let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let theirArtists = Dictionary(friend.artists.map { ($0.a.lowercased(), $0.p) }, uniquingKeysWith: { a, _ in a })
        let myPlays = { (id: String) in recommender.stat(id)?.p ?? 0 }

        var shared: [(String, Double)] = [], theirs: [(String, Double)] = [], mine: [(String, Double)] = []
        var used = Set<String>()
        for s in friend.songs {
            guard let t = byKey[songKey(title: s.t, artist: s.a)], used.insert(t.id).inserted else { continue }
            if myPlays(t.id) > 0 { shared.append((t.id, Double(s.p + myPlays(t.id)))) } else { theirs.append((t.id, Double(s.p))) }
        }
        // Your favourites by artists they like too, then your favourites in general.
        for t in tracks where !used.contains(t.id) && myPlays(t.id) > 0 {
            let boost = theirArtists[t.artist.lowercased()].map { Double($0) } ?? 0
            mine.append((t.id, Double(myPlays(t.id)) + boost * 2))
        }
        let a = Recommender.spread(shared, count: count / 3, byID: byID)
        let b = Recommender.spread(theirs, count: count, byID: byID)
        let c = Recommender.spread(mine, count: count, byID: byID)
        // Songs you both love first, then take turns.
        var out = a
        var i = 0
        while out.count < count, i < max(b.count, c.count) {
            if i < b.count, !out.contains(b[i]) { out.append(b[i]) }
            if out.count < count, i < c.count, !out.contains(c[i]) { out.append(c[i]) }
            i += 1
        }
        guard !out.isEmpty else { return nil }
        let who = friend.name.trimmingCharacters(in: .whitespaces).isEmpty ? "a friend" : friend.name
        return ("Blend · You & \(who)", out)
    }
}
