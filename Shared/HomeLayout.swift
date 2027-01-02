import SwiftUI

/// What Home shows and in which order (4.2). Kept on each device as one line of text, the same as the web
/// player's (Client/musiplex.html, HOME_PARTS: change them together): "mixes,albums,-artists" = Artists hidden.
enum HomePart: String, CaseIterable, Identifiable {
    case surprise, mixes, suggested, internet, albums, again, playlists, added, top, artists
    var id: String { rawValue }

    var title: String {
        switch self {
        case .surprise: "Surprise and Guess"
        case .mixes: "Made for You"
        case .suggested: "Suggested from your library"
        case .internet: "Suggested from the internet"
        case .albums: "Newest albums"
        case .again: "Play again"
        case .playlists: "Your playlists"
        case .added: "Recently added"
        case .top: "Most played"
        case .artists: "Your artists"
        }
    }
    var detail: String {
        switch self {
        case .surprise: "Start music right away"
        case .mixes: "Your mixes and Discover"
        case .suggested: "Songs of yours you rarely or never play"
        case .internet: "New to you. Sends artist and genre names to Apple"
        case .albums: "Six small tiles"
        case .again: "Songs you played last"
        case .playlists: "The ones you made"
        case .added: "Album covers, newest first"
        case .top: "Your favorites of the last weeks"
        case .artists: "The ones you play most"
        }
    }
    var symbol: String {
        switch self {
        case .surprise: "sparkles"
        case .mixes: "square.grid.2x2.fill"
        case .suggested: "lightbulb.fill"
        case .internet: "globe"
        case .albums: "square.stack.fill"
        case .again: "clock.arrow.circlepath"
        case .playlists: "music.note.list"
        case .added: "plus.square.on.square"
        case .top: "chart.bar.fill"
        case .artists: "music.mic"
        }
    }
    /// How tall its block is in the little preview.
    fileprivate var weight: CGFloat {
        switch self {
        case .added: 34
        case .playlists, .mixes, .artists, .suggested, .internet: 22
        default: 14
        }
    }
}

struct HomeLayout: RawRepresentable, Equatable {
    struct Item: Identifiable, Equatable { let part: HomePart; var on: Bool; var id: String { part.id } }
    var items: [Item]

    static let key = "homeLayout"
    static let standard = HomeLayout(items: HomePart.allCases.map { Item(part: $0, on: $0 != .top && $0 != .artists) })

    init(items: [Item]) { self.items = items }

    /// Unknown names are skipped. Parts a newer version added come where they are in the usual layout, switched
    /// on if they are there (4.6).
    init(rawValue: String) {
        var out: [Item] = []
        for word in rawValue.split(separator: ",") {
            let on = !word.hasPrefix("-")
            if let part = HomePart(rawValue: String(on ? word : word.dropFirst())), !out.contains(where: { $0.part == part }) {
                out.append(Item(part: part, on: on))
            }
        }
        guard !out.isEmpty else { self = .standard; return }
        for (i, item) in Self.standard.items.enumerated() where !out.contains(where: { $0.part == item.part }) {
            let before = i == 0 ? nil : out.firstIndex { $0.part == Self.standard.items[i - 1].part }
            out.insert(item, at: before.map { $0 + 1 } ?? 0)
        }
        items = out
    }
    var rawValue: String { items.map { ($0.on ? "" : "-") + $0.part.rawValue }.joined(separator: ",") }

    var shown: [HomePart] { items.filter(\.on).map(\.part) }
}

/// Drag to reorder, switch on or off, and see the page change beside it. Used by the Mac's and iPhone's
/// Settings, and by Edit Home at the bottom of Home.
struct HomeLayoutEditor: View {
    @AppStorage(HomeLayout.key) private var layout = HomeLayout.standard

    var body: some View {
        #if os(macOS)
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                list.scrollDisabled(true).frame(height: CGFloat(layout.items.count) * 46 + 12)
                    .scrollContentBackground(.hidden)
                reset
            }
            preview.frame(width: 150)
        }
        #else
        List {
            Section {
                rows
            } header: {
                HStack { Spacer(); preview.frame(width: 130); Spacer() }.textCase(nil).padding(.vertical, 12)
            } footer: {
                Text("Drag the lines on the right to move a part, and use the switches to show or hide it.")
            }
            Section { reset }
        }
        .environment(\.editMode, .constant(.active))
        #endif
    }

    private var list: some View { List { rows } }

    private var rows: some View {
        ForEach($layout.items) { $item in
            HStack(spacing: 12) {
                #if os(macOS)
                Image(systemName: "line.3.horizontal").foregroundStyle(Theme.dim).help("Drag to move")
                #endif
                Image(systemName: item.part.symbol).frame(width: 24).foregroundStyle(item.on ? Theme.accent : Theme.dim)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.part.title).font(.callout.weight(.medium)).foregroundStyle(item.on ? .primary : .secondary)
                    Text(item.part.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                Toggle(item.part.title, isOn: $item.on).labelsHidden().toggleStyle(.switch).tint(Theme.accent)
            }
            .frame(minHeight: 34)
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: "Move up") { move(item.part, -1) }
            .accessibilityAction(named: "Move down") { move(item.part, 1) }
        }
        .onMove { layout.items.move(fromOffsets: $0, toOffset: $1) }
    }

    private func move(_ part: HomePart, _ by: Int) {
        guard let i = layout.items.firstIndex(where: { $0.part == part }), layout.items.indices.contains(i + by) else { return }
        layout.items.swapAt(i, i + by)
    }

    private var reset: some View {
        Button("Back to the Usual Layout") { withAnimation { layout = .standard } }.disabled(layout == .standard)
    }

    /// Home in miniature.
    private var preview: some View {
        VStack(alignment: .leading, spacing: 6) {
            Capsule().fill(Theme.text.opacity(0.5)).frame(width: 54, height: 5).padding(.bottom, 2)
            ForEach(layout.shown) { part in
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Theme.accent.opacity(0.28))
                    .frame(height: part.weight)
                    .overlay { Image(systemName: part.symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.text.opacity(0.85)) }
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
            if layout.shown.isEmpty {
                Text("Home is empty").font(.caption2).foregroundStyle(Theme.dim).frame(maxWidth: .infinity)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(height: 220, alignment: .top)
        .background(Theme.bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.text.opacity(0.14)) }
        .clipped()
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: layout)
        .accessibilityHidden(true)
    }
}

extension Recommender {
    /// The songs you played last, newest first.
    func playedLately(_ tracks: [Track], _ n: Int = 12) -> [Track] {
        let played = tracks.compactMap { t in stat(t.id).flatMap { $0.l > 0 ? (t, $0.l) : nil } }
        return played.sorted { $0.1 > $1.1 }.prefix(n).map(\.0)
    }

    /// The last weeks' most played songs.
    func mostPlayed(_ tracks: [Track], _ n: Int = 12) -> [Track] {
        let songs = recent(allTime: false).songs
        return tracks.filter { songs[$0.id] != nil }
            .sorted { (songs[$0.id]?.plays ?? 0, $1.title) > (songs[$1.id]?.plays ?? 0, $0.title) }.prefix(n).map { $0 }
    }

    /// Artists by how often you play them, then by how many of their songs you have.
    func favoriteArtists(_ tracks: [Track], _ n: Int = 12) -> [(name: String, tracks: [Track])] {
        Dictionary(grouping: tracks, by: \.artist).map { (name: $0.key, tracks: $0.value) }
            .map { a in (a, a.tracks.reduce(0) { $0 + (stat($1.id)?.p ?? 0) }) }
            .sorted { ($0.1, $0.0.tracks.count, $1.0.name) > ($1.1, $1.0.tracks.count, $0.0.name) }
            .prefix(n).map(\.0)
    }

    /// Your Stats for the web player, in the same form as the Linux server's (`listening` in musiplex_server.py).
    func statsJSON(_ tracks: [Track]) -> Data {
        let year = Wrapped.year()
        func part(_ y: (songs: [String: (plays: Int, seconds: Double?)], hours: [Int], days: [Int], skips: Int)) -> [String: Any] {
            guard let r = Wrapped.report(y, tracks: tracks, genres: [:], year: year, heading: "", artists: 12) else {
                return ["minutes": 0, "songs": 0, "artists": 0, "plays": 0, "skips": 0, "top": [], "topArtists": [], "genres": [], "hours": y.hours]
            }
            return ["minutes": r.minutes, "songs": r.songCount, "artists": r.artistCount, "plays": r.totalPlays, "skips": r.skips,
                    "top": r.topSongs.map { ["id": $0.track.id, "plays": $0.plays] },
                    "topArtists": r.topArtists.map { ["name": $0.name, "plays": $0.plays] },
                    "genres": r.genres.map { ["name": $0.name, "share": $0.share] }, "hours": y.hours]
        }
        let all: [String: Any] = ["year": year, "wrapped": Wrapped.isOpen(), "again": playedLately(tracks).map(\.id),
                                  "recent": part(recent(allTime: false)), "all": part(recent(allTime: true)), "yearly": part(self.year(year))]
        return (try? JSONSerialization.data(withJSONObject: all)) ?? Data("{}".utf8)
    }
}
