import Foundation

/// What a side of StandBy can show (4.5).
enum StandByPart: String, Codable, CaseIterable, Identifiable {
    case clock, cover, record, lyrics, song, next, visualizer, calendar, battery, notices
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
        case .notices: "Notifications"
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
        case .notices: "bell.badge"
        }
    }

    /// Nothing to show without a song.
    var needsSong: Bool { ![.clock, .calendar, .battery, .notices].contains(self) }
}

/// The two sides. Each is a stack of its own: swipe up or down on it for the next one, like Apple's StandBy.
enum StandBySide: String, Codable, CaseIterable { case left, right
    var other: StandBySide { self == .left ? .right : .left }
}

/// StandBy, as chosen in Settings.
struct StandBySettings: Codable, Equatable {
    enum Clock: String, Codable, CaseIterable, Identifiable {
        case digital, stacked, analog
        var id: String { rawValue }
        var title: String { switch self { case .digital: "Digital"; case .stacked: "Big"; case .analog: "Analog" } }
    }
    /// The clock's type.
    enum Face: String, Codable, CaseIterable, Identifiable {
        case rounded, plain, serif, mono, thin
        var id: String { rawValue }
        var title: String { switch self { case .mono: "Typewriter"; default: rawValue.capitalized } }
    }
    enum Size: String, Codable, CaseIterable, Identifiable {
        case small, medium, large
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var factor: Double { switch self { case .small: 0.8; case .medium: 1; case .large: 1.25 } }
    }
    /// How the album cover is cut.
    enum Cover: String, Codable, CaseIterable, Identifiable {
        case rounded, square, circle
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }
    /// Less light, less moving and less asking, so the battery lasts (4.5).
    enum Saver: String, Codable, CaseIterable, Identifiable {
        case off, battery, always
        var id: String { rawValue }
        var title: String { switch self { case .off: "Never"; case .battery: "When not charging"; case .always: "Always" } }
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

    static let startLeft: [StandByPart] = [.lyrics, .song, .next, .notices, .visualizer]
    static let startRight: [StandByPart] = [.cover, .clock, .calendar, .battery, .record]

    var on = true
    /// Opens by itself while it charges; the button opens it any time.
    var opens = true
    /// What each side holds, top to bottom. One may be empty: then the other has the whole screen.
    var left = Self.startLeft
    var right = Self.startRight
    /// Where each side was left.
    var atLeft: StandByPart?
    var atRight: StandByPart?
    var clock = Clock.digital
    var face = Face.rounded
    var tint = Tint.cover
    var cover = Cover.rounded
    /// The song's name under the cover.
    var names = true
    var lyrics = Size.medium
    var seconds = true
    var night = Night.night
    var glow = false            // black is the screen's pixels turned off; a glow lights all of them
    var saver = Saver.battery

    init() {}

    /// Anything missing or unknown (from another version) takes its standard value; the rest is kept.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) { if let v = try? c.decode(T.self, forKey: key) { value = v } }
        read(.on, &on); read(.opens, &opens); read(.clock, &clock); read(.face, &face); read(.tint, &tint); read(.cover, &cover)
        read(.names, &names); read(.lyrics, &lyrics); read(.seconds, &seconds); read(.night, &night); read(.saver, &saver)
        if c.contains(.saver) { read(.glow, &glow) }        // (4.5's first build had it on for everyone)
        func stack(_ key: CodingKeys) -> [StandByPart]? {
            (try? c.decode([String].self, forKey: key)).map { Self.unique($0.compactMap(StandByPart.init)) }
        }
        if let l = stack(.left), let r = stack(.right), !(l.isEmpty && r.isEmpty) { left = l; right = r }
        atLeft = (try? c.decodeIfPresent(StandByPart.self, forKey: .atLeft)) ?? nil
        atRight = (try? c.decodeIfPresent(StandByPart.self, forKey: .atRight)) ?? nil
    }

    private static func unique(_ parts: [StandByPart]) -> [StandByPart] {
        var seen = Set<StandByPart>()
        return parts.filter { seen.insert($0).inserted }
    }

    subscript(side: StandBySide) -> [StandByPart] {
        get { side == .left ? left : right }
        set {
            // Never both empty.
            guard !newValue.isEmpty || !self[side.other].isEmpty else { return }
            if side == .left { left = Self.unique(newValue) } else { right = Self.unique(newValue) }
        }
    }

    /// The one that shows on a side.
    func at(_ side: StandBySide) -> StandByPart? {
        let here = side == .left ? atLeft : atRight
        return here.flatMap { self[side].contains($0) ? $0 : nil } ?? self[side].first
    }
    mutating func go(_ side: StandBySide, _ part: StandByPart) {
        guard self[side].contains(part) else { return }
        if side == .left { atLeft = part } else { atRight = part }
    }
    /// Shows `part` on a side now; it joins the stack after the one that's there, if it isn't in it yet.
    mutating func show(_ side: StandBySide, _ part: StandByPart) {
        if !self[side].contains(part) {
            let i = at(side).flatMap { self[side].firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            self[side].insert(part, at: i)
        }
        go(side, part)
    }
    mutating func remove(_ side: StandBySide, _ part: StandByPart) {
        guard let i = self[side].firstIndex(of: part) else { return }
        let here = at(side) == part
        self[side].remove(at: i)
        if here, !self[side].isEmpty { go(side, self[side][min(i, self[side].count - 1)]) }
    }
    mutating func swapSides() {
        (left, right) = (right, left)
        (atLeft, atRight) = (atRight, atLeft)
    }

    /// What's really drawn for `part`. Without a song, or for a song without lyrics, something else instead of an empty
    /// box, and not what the other side shows.
    static func drawn(_ part: StandByPart, beside other: StandByPart?, song: Bool, lyrics: Bool) -> StandByPart {
        func has(_ p: StandByPart) -> Bool { (!p.needsSong || song) && (p != .lyrics || lyrics) }
        if has(part) { return part }
        let instead: [StandByPart] = song ? [.clock, .song, .calendar] : [.clock, .calendar, .battery]
        // The other side may have to make do as well: the left one picks first.
        return instead.first { $0 != other } ?? .clock
    }
    static func drawn(left: StandByPart?, right: StandByPart?, song: Bool, lyrics: Bool) -> (left: StandByPart?, right: StandByPart?) {
        func has(_ p: StandByPart) -> Bool { (!p.needsSong || song) && (p != .lyrics || lyrics) }
        let l = left.map { drawn($0, beside: right.flatMap { has($0) ? $0 : nil }, song: song, lyrics: lyrics) }
        return (l, right.map { drawn($0, beside: l, song: song, lyrics: lyrics) })
    }

    /// Whether to save the battery now.
    func saves(charging: Bool, lowPower: Bool) -> Bool {
        switch saver { case .off: lowPower; case .battery: !charging || lowPower; case .always: true }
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
        guard time - n.since >= 0.9 else { return false }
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
