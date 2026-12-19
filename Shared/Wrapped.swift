import SwiftUI

// Musiplex Wrapped: your year in music, open from December 1 to January 1 (on January 1
// it still shows the year that just ended). Everything is worked out on this device from
// Musiplex's own listening history; nothing is sent anywhere.

struct WrappedReport {
    let year: Int
    /// "Your 2026", "Your last 4 weeks", "Your all-time"
    var heading: String = ""
    let minutes: Int
    let songCount: Int
    let artistCount: Int
    let topSongs: [(track: Track, plays: Int)]
    let topArtists: [(name: String, plays: Int)]
    let genres: [(name: String, share: Double)]
    let peakHour: Int
    let peakDay: Int
    let skips: Int
    let totalPlays: Int

    var listener: (title: String, line: String, symbol: String) {
        switch peakHour {
        case 5..<11: return ("Early Bird", "Most of your music happens in the morning.", "sunrise.fill")
        case 11..<17: return ("Daytime Listener", "Your soundtrack runs through the afternoon.", "sun.max.fill")
        case 17..<22: return ("Evening Unwinder", "You press play when the day winds down.", "sunset.fill")
        default: return ("Night Owl", "Your best listening happens after dark.", "moon.stars.fill")
        }
    }
}

enum Wrapped {
    /// Open from December 1 through January 1.
    static func isOpen(_ now: Date = Date()) -> Bool {
        let c = Calendar.current.dateComponents([.month, .day], from: now)
        return c.month == 12 || (c.month == 1 && c.day == 1)
    }

    /// The year Wrapped is about (last year on January 1).
    static func year(_ now: Date = Date()) -> Int {
        let c = Calendar.current.dateComponents([.year, .month], from: now)
        return (c.year ?? 2026) - (c.month == 1 ? 1 : 0)
    }

    static func report(_ recommender: Recommender, tracks: [Track], genres: [String: String], year: Int) -> WrappedReport? {
        report(recommender.year(year), tracks: tracks, genres: genres, year: year, heading: "Your \(year)")
    }

    /// Your Stats: the last four weeks or all time.
    static func stats(_ recommender: Recommender, tracks: [Track], genres: [String: String], allTime: Bool) -> WrappedReport? {
        report(recommender.recent(allTime: allTime), tracks: tracks, genres: genres, year: year(),
               heading: allTime ? "Your all-time" : "Your last 4 weeks")
    }

    static func report(_ y: (songs: [String: (plays: Int, seconds: Double?)], hours: [Int], days: [Int], skips: Int),
                       tracks: [Track], genres: [String: String], year: Int, heading: String) -> WrappedReport? {
        let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seconds = 0.0, plays = 0
        var songs: [(Track, Int)] = []
        var artists: [String: Int] = [:]
        var genreTime: [String: Double] = [:]
        for (id, v) in y.songs {
            guard let t = byID[id] else { continue }
            let heard = v.seconds ?? Double(v.plays) * t.duration * 0.9
            seconds += heard
            plays += v.plays
            songs.append((t, v.plays))
            for name in t.artist.components(separatedBy: CharacterSet(charactersIn: ",&")).map({ $0.trimmingCharacters(in: .whitespaces) }) where !name.isEmpty {
                artists[name, default: 0] += v.plays
            }
            if let g = genres[id] ?? t.genre { genreTime[g, default: 0] += heard }
        }
        guard !songs.isEmpty else { return nil }
        let totalGenre = max(genreTime.values.reduce(0, +), 1)
        return WrappedReport(
            year: year,
            heading: heading,
            minutes: Int(seconds / 60),
            songCount: songs.count,
            artistCount: artists.count,
            topSongs: songs.sorted { $0.1 > $1.1 }.prefix(30).map { (track: $0.0, plays: $0.1) },
            topArtists: artists.sorted { $0.value > $1.value }.prefix(5).map { (name: $0.key, plays: $0.value) },
            genres: genreTime.sorted { $0.value > $1.value }.prefix(5).map { (name: $0.key, share: $0.value / totalGenre) },
            peakHour: y.hours.indices.max { y.hours[$0] < y.hours[$1] } ?? 20,
            peakDay: y.days.indices.max { y.days[$0] < y.days[$1] } ?? 5,
            skips: y.skips,
            totalPlays: plays)
    }
}

/// Wrapped as a column of big, colourful cards.
struct WrappedView: View {
    let report: WrappedReport?
    let year: Int
    /// Plays these song IDs in order (your top songs).
    let play: ([String]) -> Void
    var close: (() -> Void)?
    /// False when it sits inside a page that already scrolls (the Mac's main area).
    var scrolls = true

    private static let palettes: [[Color]] = [
        [Color(red: 0.64, green: 0.54, blue: 1.0), Color(red: 1.0, green: 0.43, blue: 0.64)],
        [Color(red: 0.13, green: 0.8, blue: 0.6), Color(red: 0.1, green: 0.45, blue: 0.95)],
        [Color(red: 1.0, green: 0.62, blue: 0.2), Color(red: 0.95, green: 0.25, blue: 0.35)],
        [Color(red: 0.9, green: 0.55, blue: 0.08), Color(red: 0.15, green: 0.6, blue: 0.3)],
        [Color(red: 0.35, green: 0.3, blue: 0.95), Color(red: 0.1, green: 0.75, blue: 0.95)],
        [Color(red: 0.95, green: 0.35, blue: 0.75), Color(red: 0.55, green: 0.2, blue: 0.9)],
    ]

    var body: some View {
        if scrolls {
            ScrollView { column }.background(Theme.bg).foregroundStyle(.white)
        } else {
            column.foregroundStyle(.white)
        }
    }

    private var column: some View {
            VStack(spacing: 18) {
                if let close {
                    HStack {
                        Spacer()
                        Button(action: close) {
                            Image(systemName: "xmark").font(.system(size: 14, weight: .bold))
                                .frame(width: 32, height: 32).background(.white.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                if let r = report { cards(r) } else { empty }
            }
            .padding(20)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
    }

    private var empty: some View {
        card(0) {
            Text("Wrapped \(String(year))").font(.system(size: 40, weight: .heavy))
            Text("Play some music in Musiplex and your year shows up here: your top songs, artists, genres and when you listen.")
                .font(.title3.weight(.semibold))
        }
    }

    @ViewBuilder private func cards(_ r: WrappedReport) -> some View {
        card(0) {
            Text(r.heading.isEmpty ? "Your \(String(r.year))" : r.heading).font(.title2.weight(.bold)).opacity(0.85)
            Text("in Musiplex").font(.system(size: 44, weight: .heavy))
            Spacer().frame(height: 10)
            big(r.minutes.formatted(), "minutes of music")
            HStack(spacing: 28) {
                small(r.songCount.formatted(), "songs")
                small(r.artistCount.formatted(), "artists")
                small(r.totalPlays.formatted(), "plays")
            }
        }
        if let top = r.topSongs.first {
            card(1) {
                Text("Your top song").font(.title3.weight(.bold)).opacity(0.85)
                HStack(spacing: 16) {
                    ArtworkView(id: top.track.id, radius: 12).frame(width: 120, height: 120)
                        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(top.track.title).font(.system(size: 26, weight: .heavy)).lineLimit(2)
                        Text(top.track.artist).font(.title3.weight(.semibold)).opacity(0.85)
                        Text("\(top.plays) plays").font(.callout.weight(.bold)).opacity(0.75)
                    }
                }
                ForEach(Array(r.topSongs.prefix(5).enumerated()).dropFirst(), id: \.offset) { i, s in
                    row(i + 1, s.track.title, s.track.artist, "\(s.plays)")
                }
            }
        }
        if !r.topArtists.isEmpty {
            card(2) {
                Text("Your top artists").font(.title3.weight(.bold)).opacity(0.85)
                Text(r.topArtists[0].name).font(.system(size: 40, weight: .heavy)).lineLimit(2).minimumScaleFactor(0.6)
                ForEach(Array(r.topArtists.enumerated()).dropFirst(), id: \.offset) { i, a in
                    row(i + 1, a.name, nil, "\(a.plays) plays")
                }
            }
        }
        if let g = r.genres.first {
            card(3) {
                Text("Your top genre").font(.title3.weight(.bold)).opacity(0.85)
                Text(g.name).font(.system(size: 40, weight: .heavy))
                ForEach(r.genres, id: \.name) { genre in
                    HStack(spacing: 10) {
                        Text(genre.name).font(.callout.weight(.bold)).frame(width: 110, alignment: .leading).lineLimit(1)
                        GeometryReader { geo in
                            Capsule().fill(.white.opacity(0.9)).frame(width: max(6, geo.size.width * genre.share))
                        }
                        .frame(height: 10)
                        Text("\(Int((genre.share * 100).rounded())) %").font(.caption.weight(.bold)).frame(width: 44, alignment: .trailing)
                    }
                }
            }
        }
        let who = r.listener
        card(4) {
            Image(systemName: who.symbol).font(.system(size: 40))
            Text("You're a").font(.title3.weight(.bold)).opacity(0.85)
            Text(who.title).font(.system(size: 44, weight: .heavy))
            Text(who.line).font(.title3.weight(.semibold))
            Text("Your busiest time: \(hourText(r.peakHour)) on \(Calendar.current.weekdaySymbols[r.peakDay])s.")
                .font(.callout.weight(.semibold)).opacity(0.85)
        }
        card(5) {
            Text("That's a wrap").font(.system(size: 40, weight: .heavy))
            Text("Your top \(r.topSongs.count) songs, ready to play.").font(.title3.weight(.semibold))
            Button { play(r.topSongs.map(\.track.id)) } label: {
                Label("Play My Top Songs", systemImage: "play.fill").font(.headline)
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .background(.white, in: Capsule()).foregroundStyle(.black)
            }
            .buttonStyle(.plain)
        }
    }

    private func hourText(_ h: Int) -> String {
        let f = DateFormatter()
        f.dateFormat = "h a"
        return f.string(from: Calendar.current.date(bySettingHour: h, minute: 0, second: 0, of: Date()) ?? Date())
    }

    private func card<Content: View>(_ i: Int, @ViewBuilder _ content: () -> Content) -> some View {
        let colors = Self.palettes[i % Self.palettes.count]
        return VStack(alignment: .leading, spacing: 12) { content() }
            .frame(maxWidth: .infinity, minHeight: 260, alignment: .leading)
            .padding(26)
            .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(.black.opacity(0.12)).allowsHitTesting(false))
            .shadow(color: colors[0].opacity(0.35), radius: 18, y: 8)
    }

    private func big(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.system(size: 56, weight: .heavy)).minimumScaleFactor(0.5).lineLimit(1)
            Text(label).font(.title3.weight(.bold)).opacity(0.85)
        }
    }

    private func small(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.system(size: 26, weight: .heavy))
            Text(label).font(.callout.weight(.bold)).opacity(0.85)
        }
    }

    private func row(_ n: Int, _ title: String, _ sub: String?, _ trailing: String) -> some View {
        HStack(spacing: 12) {
            Text("\(n)").font(.headline.weight(.heavy)).frame(width: 22).opacity(0.8)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.headline).lineLimit(1)
                if let sub { Text(sub).font(.caption.weight(.semibold)).opacity(0.8).lineLimit(1) }
            }
            Spacer()
            Text(trailing).font(.caption.weight(.bold)).opacity(0.8)
        }
    }
}
