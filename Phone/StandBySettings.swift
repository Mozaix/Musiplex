import Foundation

/// What a side of StandBy can show (4.5).
enum StandByPart: String, Codable, CaseIterable, Identifiable {
    case clock, cover, record, lyrics, song, next, visualizer, calendar, battery
    var id: String { rawValue }

    var title: String {
        switch self {
        case .clock: "Clock"
        case .cover: "Album Cover"
        case .record: "Spinning Record"
        case .lyrics: "Lyrics"
        case .song: "Song & Controls"
        case .next: "Up Next"
        case .visualizer: "Visualizer"
        case .calendar: "Calendar"
        case .battery: "Battery"
        }
    }

    var symbol: String {
        switch self {
        case .clock: "clock"
        case .cover: "photo"
        case .record: "opticaldisc"
        case .lyrics: "quote.bubble"
        case .song: "playpause"
        case .next: "list.bullet"
        case .visualizer: "waveform"
        case .calendar: "calendar"
        case .battery: "battery.100percent.bolt"
        }
    }

    /// Nothing to show without a song.
    var needsSong: Bool { ![.clock, .calendar, .battery].contains(self) }
}

/// One page: two sides, or one thing across the whole screen.
struct StandByPage: Codable, Equatable, Identifiable {
    var id = UUID()
    var left: StandByPart
    var right: StandByPart?

    /// What's really shown. Without a song, or for a song without lyrics, a side shows something else instead of
    /// an empty box, and never the same thing as the other side.
    func shown(song: Bool, lyrics: Bool) -> [StandByPart] {
        var out: [StandByPart] = []
        let wanted = [left] + (right.map { [$0] } ?? [])
        func has(_ p: StandByPart) -> Bool { (!p.needsSong || song) && (p != .lyrics || lyrics) }
        let kept = wanted.filter(has)
        for part in wanted {
            let pick = has(part) ? part
                : (song ? [.clock, .next, .calendar] : [.clock, .calendar, .battery]).first { !kept.contains($0) && !out.contains($0) } ?? .clock
            if !out.contains(pick) { out.append(pick) }
        }
        return out
    }
}

/// StandBy, as chosen in Settings.
struct StandBySettings: Codable, Equatable {
    enum Clock: String, Codable, CaseIterable, Identifiable {
        case digital, stacked, analog
        var id: String { rawValue }
        var title: String { switch self { case .digital: "Digital"; case .stacked: "Big"; case .analog: "Analog" } }
    }
    enum Tint: String, Codable, CaseIterable, Identifiable {
        case cover, white, look, orange, yellow, green, blue, pink
        var id: String { rawValue }
        var title: String {
            switch self {
            case .cover: "From the album cover"
            case .look: "Your look's color"
            default: rawValue.capitalized
            }
        }
    }
    /// Red and dim, easier on the eyes in the dark (like Apple's StandBy).
    enum Night: String, Codable, CaseIterable, Identifiable {
        case off, night, always
        var id: String { rawValue }
        var title: String { switch self { case .off: "Off"; case .night: "10 PM – 7 AM"; case .always: "Always" } }
    }

    static let maxPages = 6
    static let start: [StandByPage] = [
        StandByPage(left: .cover, right: .lyrics),
        StandByPage(left: .clock, right: .song),
        StandByPage(left: .clock, right: nil),
    ]

    var on = true
    var pages = Self.start
    var page = 0
    var clock = Clock.digital
    var tint = Tint.cover
    var night = Night.night
    var glow = true

    init() {}

    /// Anything missing or unknown (from another version) takes its standard value; the rest is kept.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        on = (try? c.decode(Bool.self, forKey: .on)) ?? on
        pages = (try? c.decode([StandByPage].self, forKey: .pages)) ?? pages
        page = (try? c.decode(Int.self, forKey: .page)) ?? page
        clock = (try? c.decode(Clock.self, forKey: .clock)) ?? clock
        tint = (try? c.decode(Tint.self, forKey: .tint)) ?? tint
        night = (try? c.decode(Night.self, forKey: .night)) ?? night
        glow = (try? c.decode(Bool.self, forKey: .glow)) ?? glow
        if pages.isEmpty { pages = Self.start }
        page = min(max(page, 0), pages.count - 1)
    }

    func isRed(hour: Int) -> Bool {
        switch night { case .off: false; case .always: true; case .night: hour >= 22 || hour < 7 }
    }
}

/// Which way the phone is held, from gravity (x to its right, y to its top). Read straight from the sensor, so it
/// also works with the rotation lock on. A new way counts once it's held for a second; lying flat changes nothing.
struct StandByTurn {
    enum Way: Equatable { case upright, topLeft, topRight }

    private(set) var way = Way.upright
    private var next: (way: Way, since: Double)?

    /// True when the way changed.
    mutating func saw(x: Double, y: Double, at time: Double) -> Bool {
        let seen: Way? = abs(x) > 0.45 && abs(x) > abs(y) * 1.5 ? (x < 0 ? .topLeft : .topRight)
            : abs(y) > 0.45 && abs(y) > abs(x) * 1.5 ? .upright : nil
        guard let seen, seen != way else { next = nil; return false }
        guard let n = next, n.way == seen else { next = (seen, time); return false }
        guard time - n.since >= 1 else { return false }
        way = seen
        next = nil
        return true
    }
}

/// Whether StandBy is on screen. It opens when the phone charges on its side, and ends when it's stood up,
/// unplugged or closed by hand. Closed by hand, it stays away until the phone was turned or unplugged.
struct StandByRule {
    var on = true
    var active = false          // Musiplex is on screen
    var charging = false
    var busy = false            // typing, or in the browser (a video there is watched sideways)
    var sideways = false { didSet { if !sideways { closed = false; if oldValue { trying = false } } } }
    private(set) var closed = false
    /// Opened with a button: needs no charger, and stays until it's closed, or turned and stood up again.
    private(set) var trying = false
    private(set) var shown = false

    mutating func update() {
        if !charging { closed = false }
        guard active else { return }                    // behind another app: as it was
        if trying { shown = true; return }
        shown = on && charging && sideways && !closed && (shown || !busy)
    }
    mutating func close() { closed = sideways; trying = false; update() }
    mutating func show() { closed = false; trying = true; update() }
}
