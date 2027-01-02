import SwiftUI
import CoreImage.CIFilterBuiltins
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// The player's ⋯ menu and what it opens: sleep timer, speed, song radio, the visualizer,
// a song card to share, Listen Together, and editing a song's info. Used on the Mac and iPhone/iPad.

/// A song's new details (empty fields are left as they are). `cover` is a JPEG.
struct TrackEdit: Codable {
    var title: String?
    var artist: String?
    var album: String?
    var genre: String?
    var cover: Data?
    /// When its cover was changed: devices ask for it again.
    var artV: Int? = nil
}

struct PlayerMenuItems: View {
    let state: SessionState
    let track: Track?
    let send: (String, Double?, String?) -> Void
    let radio: () -> Void
    let share: () -> Void
    let together: () -> Void
    var edit: (() -> Void)? = nil
    @Binding var visualizer: Bool

    var body: some View {
        if track != nil {
            Button(action: radio) { Label("Start Song Radio", systemImage: "dot.radiowaves.left.and.right") }
            Button(action: share) { Label("Share Song Card…", systemImage: "square.and.arrow.up") }
            if let edit { Button(action: edit) { Label("Edit Song Info…", systemImage: "pencil") } }
            Divider()
        }
        Menu {
            ForEach([15, 30, 45, 60, 90], id: \.self) { m in
                Button("\(m) minutes") { send("sleep", Double(m), nil) }
            }
            Button("End of this song") { send("sleep", -1, nil) }
            if state.sleepAt != nil {
                Divider()
                Button("Turn Off", role: .destructive) { send("sleep", 0, nil) }
            }
        } label: {
            Label(Self.sleepText(state), systemImage: "moon.zzz")
        }
        Menu {
            ForEach([0.5, 0.75, 1, 1.25, 1.5, 2], id: \.self) { r in
                Button { send("rate", r, nil) } label: {
                    if abs((state.rate ?? 1) - r) < 0.01 { Label(Self.rateText(r), systemImage: "checkmark") } else { Text(Self.rateText(r)) }
                }
            }
        } label: {
            Label("Speed: \(Self.rateText(state.rate ?? 1))", systemImage: "speedometer")
        }
        Toggle(isOn: $visualizer) { Label("Visualizer", systemImage: "waveform") }
        Divider()
        Button(action: together) {
            Label(state.jam == nil ? "Listen Together…" : "Listening Together…", systemImage: "person.2.wave.2")
        }
    }

    static func rateText(_ r: Double) -> String {
        r == 1 ? "Normal" : (r.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(r))×" : "\(r.formatted())×")
    }

    static func sleepText(_ s: SessionState) -> String {
        guard let at = s.sleepAt else { return "Sleep Timer" }
        if at < 0 { return "Sleep: end of song" }
        let left = max(0, Int(((at - Date().timeIntervalSince1970) / 60).rounded(.up)))
        return "Sleep: \(left) min left"
    }
}

/// "FLAC · Lossless", "MP3 · 320 kbps"
struct QualityBadge: View {
    let track: Track
    var body: some View {
        Text(track.quality)
            .font(.system(size: 10, weight: .bold)).monospacedDigit()
            .padding(.horizontal, 6).padding(.vertical, 2)
            .overlay(Capsule().stroke(.white.opacity(0.35), lineWidth: 1))
            .foregroundStyle(.white.opacity(0.75))
            .accessibilityLabel("Quality \(track.quality)")
    }
}

/// Bars that move with the music. When the sound plays on another device there's nothing to
/// measure here, so they sway gently instead.
struct VisualizerView: View {
    var playing: Bool
    var bars = 24
    var colors: [Color] = [Theme.accent, Theme.accent2]
    var fps = 30.0
    /// Listen to the song for it. Without, the bars only sway, which is much less work.
    var listens = true
    @State private var counted = false
    /// How many of these listen now (the player's, StandBy's).
    @MainActor private static var listening = 0 { didSet { SoundTuning.shared.settings.analyse = listening > 0 } }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / fps, paused: !playing)) { ctx in
            let bands = listens ? SoundTuning.shared.bands() : []
            let t = ctx.date.timeIntervalSinceReferenceDate
            // Drawn as one picture (4.5), not as a view per bar.
            Canvas { g, size in
                let w = max(1, (size.width - 3 * CGFloat(bars - 1)) / CGFloat(bars))
                for i in 0..<bars {
                    let h = max(4, size.height * level(i, bands, t))
                    let r = CGRect(x: CGFloat(i) * (w + 3), y: (size.height - h) / 2, width: w, height: h)
                    g.fill(Path(roundedRect: r, cornerRadius: w / 2),
                           with: .linearGradient(Gradient(colors: colors), startPoint: CGPoint(x: 0, y: r.maxY), endPoint: CGPoint(x: 0, y: r.minY)))
                }
            }
        }
        .onAppear { count(listens) }
        .onChange(of: listens) { _, on in count(on) }
        .onDisappear { count(false) }
        .accessibilityHidden(true)
    }

    private func count(_ on: Bool) {
        guard on != counted else { return }
        counted = on
        Self.listening += on ? 1 : -1
    }

    private func level(_ i: Int, _ bands: [Double], _ t: Double) -> Double {
        guard playing else { return 0.06 }
        let x = Double(i) / Double(max(bars - 1, 1))
        if bands.count == 7 {
            let p = x * 6, lo = Int(p), hi = min(lo + 1, 6), f = p - Double(lo)
            let v = bands[lo] * (1 - f) + bands[hi] * f
            return min(1, 0.06 + pow(v, 0.7) * 1.1 + 0.04 * sin(t * 9 + Double(i)))
        }
        return 0.18 + 0.14 * sin(t * 2.6 + Double(i) * 0.55) + 0.08 * sin(t * 4.1 + Double(i) * 1.3)
    }
}

// MARK: - Share a song card

struct SongCard: View {
    let track: Track
    let art: PlatformImage?
    let colors: [Color]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Group {
                if let art { Image(platform: art).resizable().scaledToFill() }
                else { Color.white.opacity(0.15).overlay(Image(systemName: "music.note").font(.system(size: 80)).foregroundStyle(.white.opacity(0.5))) }
            }
            .frame(width: 300, height: 300)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
            VStack(alignment: .leading, spacing: 4) {
                Text(track.title).font(.system(size: 26, weight: .heavy)).lineLimit(2)
                Text(track.artist).font(.system(size: 18, weight: .semibold)).opacity(0.85).lineLimit(1)
            }
            HStack(spacing: 6) {
                LogoMark(size: 20)
                Text("Musiplex").font(.system(size: 14, weight: .bold))
            }
            .opacity(0.8)
        }
        .foregroundStyle(.white)
        .padding(30)
        .frame(width: 360, height: 500, alignment: .topLeading)
        .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

/// Shows the card and lets you share it, copy it or save it.
struct ShareCardSheet: View {
    let track: Track
    var close: () -> Void
    @State private var image: PlatformImage?
    @State private var file: URL?
    @State private var note = ""

    var body: some View {
        VStack(spacing: 16) {
            Text("Share Song Card").font(.headline)
            if let image {
                Image(platform: image).resizable().scaledToFit().frame(maxHeight: 420)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                ProgressView().frame(height: 300)
            }
            HStack(spacing: 10) {
                if let file {
                    ShareLink(item: file, preview: SharePreview(track.title, image: Image(systemName: "music.note"))) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                }
                Button { copy() } label: { Label("Copy", systemImage: "doc.on.doc") }.buttonStyle(.bordered)
                #if os(macOS)
                Button { save() } label: { Label("Save to Downloads", systemImage: "arrow.down.circle") }.buttonStyle(.bordered)
                #endif
            }
            .disabled(image == nil)
            if !note.isEmpty { Text(note).font(.caption).foregroundStyle(Theme.dim) }
            Button("Done", action: close).keyboardShortcut(.cancelAction)
        }
        .padding(24)
        .frame(minWidth: 380)
        .task { await render() }
    }

    @MainActor private func render() async {
        let art = await ArtCache.shared.image(track.id)
        let colors = await ArtCache.shared.palette(track.id) ?? [Theme.accent, Theme.accent2]
        let renderer = ImageRenderer(content: SongCard(track: track, art: art, colors: colors.map { $0.opacity(0.95) }))
        renderer.scale = 3
        #if os(macOS)
        guard let img = renderer.nsImage, let tiff = img.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        #else
        guard let img = renderer.uiImage, let png = img.pngData() else { return }
        #endif
        image = img
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(Self.safe(track.title)) - Musiplex.png")
        if (try? png.write(to: url)) != nil { file = url }
    }

    private func copy() {
        guard let image else { return }
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
        #else
        UIPasteboard.general.image = image
        #endif
        note = "Copied. Paste it anywhere."
    }

    #if os(macOS)
    private func save() {
        guard let file, let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        let dest = downloads.appendingPathComponent(file.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        if (try? FileManager.default.copyItem(at: file, to: dest)) != nil { note = "Saved to Downloads." }
    }
    #endif

    static func safe(_ s: String) -> String {
        String(s.map { "/:\\?%*|\"<>".contains($0) ? "-" : $0 }).prefix(60).description
    }
}

// MARK: - Listen Together

/// Friends open a link (or scan the code), listen along and add songs to what's playing.
struct TogetherSheet: View {
    let state: SessionState
    /// The link for a code, or nil when this device can't host (offline phone).
    let link: (String) -> String?
    let send: (String, Double?, String?) -> Void
    var close: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(spacing: 16) {
            Label("Listen Together", systemImage: "person.2.wave.2").font(.title3.bold())
            if let code = state.jam, let url = link(code) {
                Text("Friends \(url.hasPrefix("https") ? "anywhere" : "on the same Wi‑Fi") scan this or open the link, then tap Listen on this phone to hear it too. They can also pause and skip, and play or add songs from your albums and playlists.")
                    .font(.callout).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
                if let qr = Self.qr(url) {
                    Image(decorative: qr, scale: 1).interpolation(.none).resizable().frame(width: 200, height: 200)
                        .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 14))
                }
                Text(url).font(.callout.monospaced()).textSelection(.enabled)
                HStack {
                    Button { copyLink(url) } label: { Label(copied ? "Copied" : "Copy Link", systemImage: "doc.on.doc") }
                        .buttonStyle(.bordered)
                    Button(role: .destructive) { send("jam", nil, nil) } label: { Label("End", systemImage: "xmark") }
                        .buttonStyle(.bordered)
                }
            } else if link("x") == nil {
                Text("Connect to your Musiplex server first: friends join through it.")
                    .font(.callout).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
            } else {
                Text("Friends listen along on their own phone, and can control and add to what's playing, in their browser. No app or account needed.")
                    .font(.callout).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
                Button {
                    let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
                    send("jam", nil, String((0..<6).map { _ in letters.randomElement()! }))
                } label: { Label("Start", systemImage: "play.fill").frame(minWidth: 120) }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
            }
            Button("Done", action: close).keyboardShortcut(.cancelAction)
        }
        .padding(24)
        .frame(minWidth: 360)
    }

    private func copyLink(_ url: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
        #else
        UIPasteboard.general.string = url
        #endif
        copied = true
    }

    static func qr(_ text: String) -> CGImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        return CIContext().createCGImage(out, from: out.extent)
    }
}

// MARK: - Edit song info

struct EditInfoSheet: View {
    let track: Track
    let save: (TrackEdit) -> Void
    var close: () -> Void
    @State private var title = ""
    @State private var artist = ""
    @State private var album = ""
    @State private var genre = ""
    @State private var cover: Data?
    #if os(iOS)
    @State private var picking = false
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit Song Info").font(.title3.bold())
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 8) {
                    Group {
                        if let cover, let img = ArtCache.decode(data: cover) { Image(platform: img).resizable().scaledToFill() }
                        else { ArtworkView(id: track.id, radius: 10) }
                    }
                    .frame(width: 120, height: 120).clipShape(RoundedRectangle(cornerRadius: 10))
                    Button("Change Cover…") { pickCover() }.font(.caption)
                }
                VStack(spacing: 10) {
                    field("Title", $title)
                    field("Artist", $artist)
                    field("Album", $album)
                    field("Genre", $genre)
                }
            }
            Text("Changes show everywhere in Musiplex. Your music files aren't rewritten.")
                .font(.caption).foregroundStyle(Theme.dim)
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Save") {
                    func v(_ new: String, _ old: String?) -> String? {
                        let t = new.trimmingCharacters(in: .whitespaces)
                        return t.isEmpty || t == old ? nil : t
                    }
                    save(TrackEdit(title: v(title, track.title), artist: v(artist, track.artist), album: v(album, track.album),
                                   genre: v(genre, track.genre), cover: cover))
                    close()
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(Theme.accent)
            }
        }
        .padding(22)
        .frame(minWidth: 460)
        .onAppear {
            title = track.title; artist = track.artist; album = track.album; genre = track.genre ?? ""
        }
        #if os(iOS)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.image]) { result in
            if case .success(let url) = result { load(url) }
        }
        #endif
    }

    private func field(_ label: String, _ text: Binding<String>) -> some View {
        HStack {
            Text(label).font(.callout).foregroundStyle(Theme.dim).frame(width: 52, alignment: .leading)
            TextField(label, text: text).textFieldStyle(.roundedBorder)
        }
    }

    private func pickCover() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { load(url) }
        #else
        picking = true
        #endif
    }

    private func load(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let img = ArtCache.decode(data: data) else { return }
        cover = Self.jpeg(img)
    }

    /// Up to 600 px, JPEG.
    static func jpeg(_ img: PlatformImage) -> Data? {
        #if os(macOS)
        guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        #else
        return img.jpegData(compressionQuality: 0.85)
        #endif
    }
}

/// Your Stats (and Wrapped in December): pick a period, see your top songs, artists and genres.
struct StatsView: View {
    let recommender: Recommender
    let tracks: [Track]
    let play: ([String]) -> Void
    var close: (() -> Void)?
    var scrolls = true
    @State private var period = Wrapped.isOpen() ? 0 : 1

    var body: some View {
        let genres = recommender.genres(tracks)
        let year = Wrapped.year()
        let report = period == 0
            ? Wrapped.report(recommender, tracks: tracks, genres: genres, year: year)
            : Wrapped.stats(recommender, tracks: tracks, genres: genres, allTime: period == 2)
        VStack(spacing: 0) {
            Picker("Period", selection: $period) {
                if Wrapped.isOpen() { Text("Wrapped \(String(year))").tag(0) }
                Text("Last 4 weeks").tag(1)
                Text("All time").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 440)
            .padding(.top, close == nil ? 0 : 16)
            .padding(.horizontal, 20)
            WrappedView(report: report, year: year, play: play, close: close, scrolls: scrolls)
        }
        .background(scrolls ? Theme.bg : .clear)
    }
}

// MARK: - Sort and filter the song list

enum SongSort: String, CaseIterable, Identifiable {
    case title = "Title", artist = "Artist", album = "Album", added = "Recently Added", plays = "Most Played", length = "Length"
    var id: String { rawValue }

    func apply(_ tracks: [Track], _ recommender: Recommender) -> [Track] {
        switch self {
        case .title: return tracks.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .artist: return tracks.sorted { ($0.artist, $0.album, $0.title).0.localizedStandardCompare($1.artist) == .orderedAscending }
        case .album: return tracks.sorted { $0.album.localizedStandardCompare($1.album) == .orderedAscending }
        case .added: return tracks.sorted { $0.addedAt > $1.addedAt }
        case .plays: return tracks.sorted { (recommender.stat($0.id)?.p ?? 0) > (recommender.stat($1.id)?.p ?? 0) }
        case .length: return tracks.sorted { $0.duration > $1.duration }
        }
    }

    /// Sorted, and only one genre family when `genre` isn't empty.
    static func list(_ tracks: [Track], sort: String, genre: String, _ recommender: Recommender) -> [Track] {
        let map = recommender.genres(tracks)
        let filtered = genre.isEmpty ? tracks : tracks.filter { map[$0.id] == genre }
        return (SongSort(rawValue: sort) ?? .title).apply(filtered, recommender)
    }
}

/// The top of Songs (4.6): play or shuffle everything that's listed, sort it, and pick a genre to hear only that.
struct SongsBar: View {
    @Binding var sort: String
    @Binding var genre: String
    let genres: [String]
    let count: Int
    /// Space at the sides, which the row of genres scrolls through.
    var edge: CGFloat = 0
    /// True: shuffled.
    let play: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                big("Play", "play.fill", main: true) { play(false) }
                big("Shuffle", "shuffle", main: false) { play(true) }
                Spacer(minLength: 0)
                Menu {
                    Picker("Sort By", selection: $sort) {
                        ForEach(SongSort.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }
                } label: {
                    // Only the arrows where the name has no room.
                    ViewThatFits(in: .horizontal) {
                        Label(sort, systemImage: "arrow.up.arrow.down").fixedSize()
                        Image(systemName: "arrow.up.arrow.down").padding(.horizontal, 6)
                    }
                    .font(.callout.weight(.semibold)).lineLimit(1).frame(minHeight: 40).contentShape(Rectangle())
                }
                #if os(macOS)
                .fixedSize()
                #endif
                .accessibilityLabel("Sort by \(sort)")
            }
            .padding(.horizontal, edge)
            if !genres.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip("All", "")
                        ForEach(genres, id: \.self) { chip($0, $0) }
                    }
                    .padding(.horizontal, edge)
                }
            }
        }
    }

    private var what: String { genres.contains(genre) ? "\(count) \(genre) songs" : "all \(count) songs" }

    private func big(_ title: String, _ symbol: String, main: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize()
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(main ? AnyShapeStyle(Theme.gradient) : AnyShapeStyle(Theme.raised), in: Capsule())
                .foregroundStyle(main ? Theme.ink : Theme.text)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(count == 0)
        .opacity(count == 0 ? 0.5 : 1)
        .accessibilityLabel("\(title) \(what)")
        #if os(macOS)
        .help("\(title) \(what)")
        #endif
    }

    private func chip(_ title: String, _ value: String) -> some View {
        let on = value == (genres.contains(genre) ? genre : "")
        return Button { genre = on ? "" : value } label: {
            Text(title).font(.footnote.weight(.semibold)).lineLimit(1)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(on ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.raised), in: Capsule())
                .foregroundStyle(on ? Theme.ink : Theme.text)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// "Musiplex 3.3.6 (23)" for the bottom of Settings.
enum AppVersion {
    static var number: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }
    static var line: String { "Musiplex \(number)" + (build.isEmpty ? "" : " (\(build))") }
}
