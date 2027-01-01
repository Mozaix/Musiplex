import AVFoundation
import CryptoKit
import ImageIO
import iTunesLibrary
import Observation
import UniformTypeIdentifiers

struct Album: Identifiable, Hashable {
    var id: String
    var title: String
    var artist: String
    var tracks: [Track]
    var addedAt: Double
    var artID: String? { tracks.first?.id }
}

struct Artist: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var tracks: [Track]
    var artID: String? { tracks.first?.id }
}

struct LibraryPlaylist: Identifiable, Hashable {
    var id: String
    var name: String
    var tracks: [Track]
    /// Made in Musiplex (can be edited); otherwise from Apple Music or an .m3u file.
    var editable = false
    var artID: String? { tracks.first?.id }
}

@MainActor @Observable
final class LibraryStore {
    private(set) var tracks: [Track] = []
    private(set) var albums: [Album] = []
    private(set) var recentAlbums: [Album] = []
    private(set) var artists: [Artist] = []
    private(set) var playlists: [LibraryPlaylist] = []
    private(set) var sources: [String] = UserDefaults.standard.stringArray(forKey: "sources") ?? []
    private(set) var scanning = false
    @ObservationIgnored private var rescanAgain = false
    private(set) var scanStatus = ""
    /// Duplicates hidden from the library: hidden track ID → the copy that was kept.
    /// Files are never touched.
    private(set) var hidden: [String: String] = UserDefaults.standard.dictionary(forKey: "hiddenDupes") as? [String: String] ?? [:]

    @ObservationIgnored private(set) var paths: [String: String] = [:]
    @ObservationIgnored private var byID: [String: Track] = [:]
    @ObservationIgnored private var entries: [Entry] = []
    @ObservationIgnored private var rawPlaylists: [Playlist] = []
    /// Playlists you made in Musiplex. IDs start with "my-".
    private(set) var userPlaylists: [Playlist] = []
    /// Track ID → the Music app's persistent ID, for sending playlists to Apple Music.
    @ObservationIgnored private(set) var musicIDs: [String: String] = [:]
    @ObservationIgnored private let userPlaylistsURL: URL
    /// "Surprise" (no songs: picks as it goes) and "Guess" (for this time of day).
    private(set) var forYou: [LibraryPlaylist] = []

    func setForYou(guess: [String], moment: String, mixes: [Mix] = []) {
        let guessTracks = guess.compactMap { byID[$0] }
        forYou = [
            LibraryPlaylist(id: "auto-surprise", name: "Surprise", tracks: []),
            LibraryPlaylist(id: "auto-guess", name: "Guess", tracks: guessTracks),
        ] + mixes.map { LibraryPlaylist(id: $0.id, name: $0.name, tracks: $0.trackIDs.compactMap { byID[$0] }) }
        self.mixes = mixes
        guessMoment = moment
        onChange?()
    }
    /// Daily Mixes, Discover Weekly, moods and Forgotten Favorites (Made for You).
    private(set) var mixes: [Mix] = []

    // MARK: Edited song info and volume leveling

    /// Your edits to songs' details, by song (the files aren't touched).
    @ObservationIgnored private var overrides: [String: TrackEdit] = [:]
    @ObservationIgnored private var overridesURL: URL { artDir.deletingLastPathComponent().appendingPathComponent("song-edits.json") }
    /// Volume leveling, in dB, by song.
    @ObservationIgnored private var gains: [String: Double] = [:]

    func setGains(_ g: [String: Double]) {
        gains = g
        if !entries.isEmpty { install(entries, save: false) }
    }

    func edit(_ id: String, _ e: TrackEdit) {
        var o = overrides[id] ?? TrackEdit()
        if let v = e.title { o.title = v }
        if let v = e.artist { o.artist = v }
        if let v = e.album { o.album = v }
        if let v = e.genre { o.genre = v }
        if e.cover != nil { o.artV = Int(Date().timeIntervalSince1970) }
        overrides[id] = o
        if let cover = e.cover {
            try? cover.write(to: artDir.appendingPathComponent("\(id).jpg"), options: .atomic)
            ArtCache.shared.purge()
            NotificationCenter.default.post(name: ArtCache.changedNotification, object: id)
        }
        if let data = try? JSONEncoder().encode(overrides) { try? data.write(to: overridesURL, options: .atomic) }
        install(entries, save: false)
        onArtChanged?(id)
    }
    @ObservationIgnored var onArtChanged: ((String) -> Void)?
    private(set) var guessMoment = ""

    /// Every playlist edit, newest first (1.1, 1.2, …).
    private(set) var history: [PlaylistVersion] = []
    @ObservationIgnored private let historyURL: URL
    @ObservationIgnored var onChange: (() -> Void)?

    let artDir: URL
    private let indexURL: URL

    struct Entry: Codable, Sendable {
        var track: Track
        var path: String
        var mtime: Double
        var musicID: String? = nil
        /// The file's tags were checked for a genre (so it isn't re-read every scan).
        var genreChecked: Bool? = nil
    }

    private struct Index: Codable {
        var entries: [Entry]
        var playlists: [Playlist]
    }

    nonisolated static let extensions: Set<String> = ["mp3", "m4a", "mp4", "m4v", "aac", "wav", "aif", "aiff", "flac", "mov", "caf"]
    nonisolated static let playlistExtensions: Set<String> = ["m3u", "m3u8"]

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Musiplex")
        artDir = support.appendingPathComponent("art")
        indexURL = support.appendingPathComponent("library-v2.json")
        userPlaylistsURL = support.appendingPathComponent("playlists.json")
        historyURL = support.appendingPathComponent("history.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: historyURL), let saved = try? decoder.decode([PlaylistVersion].self, from: data) {
            history = saved
        }
        if let data = try? Data(contentsOf: userPlaylistsURL),
           let saved = try? JSONDecoder().decode([Playlist].self, from: data) {
            userPlaylists = saved
        }
        try? FileManager.default.createDirectory(at: artDir, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: overridesURL), let saved = try? JSONDecoder().decode([String: TrackEdit].self, from: data) {
            overrides = saved
        }
        if let data = try? Data(contentsOf: indexURL), let index = try? JSONDecoder().decode(Index.self, from: data) {
            rawPlaylists = index.playlists
            install(index.entries, save: false)
        }
        if !sources.isEmpty { rescan() }
    }

    func track(_ id: String?) -> Track? { id.flatMap { byID[$0] } }
    func url(for id: String) -> URL? { paths[id].map { URL(fileURLWithPath: $0) } }

    /// Stable track ID for a file path (normalised so the Music app's paths and
    /// the file system's agree).
    nonisolated static func id(for path: String) -> String {
        let normal = path.precomposedStringWithCanonicalMapping
        return SHA256.hash(data: Data(normal.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Sources

    static var appleMusicFolder: URL? {
        let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
        let candidates = ["Music/Media.localized/Music", "Music/Media/Music", "Music/Media.localized",
                          "iTunes/iTunes Media/Music"]
        return candidates.map { music.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    var appleMusicConnected: Bool {
        guard let folder = Self.appleMusicFolder else { return false }
        return sources.contains(folder.path)
    }

    func add(_ urls: [URL]) {
        let new = urls.map(\.path).filter { !sources.contains($0) }
        guard !new.isEmpty else { return }
        sources += new
        UserDefaults.standard.set(sources, forKey: "sources")
        rescan()
    }

    func remove(source: String) {
        sources.removeAll { $0 == source }
        UserDefaults.standard.set(sources, forKey: "sources")
        rescan()
    }

    // MARK: Duplicates

    func findDuplicates() -> [String: String] { Musiplex.findDuplicates(in: tracks) }

    /// Hides duplicates from Musiplex. The files themselves are left alone.
    func hideDuplicates(_ dupes: [String: String]) {
        hidden.merge(dupes) { _, new in new }
        UserDefaults.standard.set(hidden, forKey: "hiddenDupes")
        install(entries, save: false)
    }

    func restoreHidden() {
        hidden = [:]
        UserDefaults.standard.removeObject(forKey: "hiddenDupes")
        install(entries, save: false)
    }

    // MARK: Scanning

    /// What the Music app knows about a file, so we don't have to open it.
    private struct MusicItem: Sendable {
        var title: String
        var artist: String
        var album: String
        var duration: Double
        var added: Double?
        var artwork: Data?
        var musicID: String
        var genre: String?
    }

    func rescan() {
        // Asked again mid-scan (a song landed in Floaters while scanning): scan once more
        // afterwards, or that song wouldn't show up until something else triggers a scan.
        guard !scanning else { rescanAgain = true; return }
        scanning = true
        scanStatus = "Scanning…"
        let sources = sources
        let useMusicApp = appleMusicConnected
        let known = Dictionary(entries.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let artDir = artDir
        Task.detached(priority: .utility) {
            let fm = FileManager.default

            // 1. The Apple Music library: metadata, files kept outside its folder, playlists.
            var musicItems: [String: MusicItem] = [:]
            var musicOrder: [String] = []
            var musicPlaylists: [(name: String, paths: [String])] = []
            if useMusicApp, let lib = try? ITLibrary(apiVersion: "1.0") {
                // Asking the Music app where a song's file is takes milliseconds each, so minutes for a big
                // library: ask only for songs that are new, or whose file isn't where it was last time.
                var lastPath: [String: String] = [:]
                for entry in known.values { if let id = entry.musicID { lastPath[id] = entry.path } }
                var paths: [UInt64: String] = [:]
                for item in lib.allMediaItems {
                    let number = item.persistentID.uint64Value, musicID = String(format: "%016llX", number)
                    let path: String
                    if let last = lastPath[musicID], fm.fileExists(atPath: last) {
                        path = last
                    } else if let url = item.location {
                        path = url.path
                    } else { continue }
                    paths[number] = path
                    guard Self.extensions.contains((path as NSString).pathExtension.lowercased()) else { continue }
                    let needsArt = item.hasArtworkAvailable && known[path] == nil
                        && !fm.fileExists(atPath: artDir.appendingPathComponent("\(Self.id(for: path)).jpg").path)
                    musicItems[path.precomposedStringWithCanonicalMapping] = MusicItem(
                        title: item.title, artist: item.artist?.name ?? "Unknown Artist",
                        album: item.album.title ?? "Unknown Album", duration: Double(item.totalTime) / 1000,
                        added: item.addedDate?.timeIntervalSince1970,
                        artwork: needsArt ? item.artwork?.imageData : nil,
                        musicID: musicID,
                        genre: item.genre.isEmpty ? nil : item.genre)
                    musicOrder.append(path)
                }
                for list in lib.allPlaylists where !list.isMaster && list.distinguishedKind == .kindNone
                    && list.kind != .folder && list.isVisible && !list.items.isEmpty {
                    musicPlaylists.append((list.name, list.items.compactMap { paths[$0.persistentID.uint64Value] }))
                }
            }

            // 2. Files in the imported folders, plus the Music app's own files.
            var files: [(url: URL, root: String?)] = []
            var m3us: [URL] = []
            for source in sources {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: source, isDirectory: &isDir) else { continue }
                let root = URL(fileURLWithPath: source)
                if isDir.boolValue {
                    let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                               options: [.skipsHiddenFiles, .skipsPackageDescendants])
                    while let url = walker?.nextObject() as? URL {
                        let ext = url.pathExtension.lowercased()
                        if Self.extensions.contains(ext) { files.append((url, source)) }
                        else if Self.playlistExtensions.contains(ext) { m3us.append(url) }
                    }
                } else {
                    let ext = root.pathExtension.lowercased()
                    if Self.extensions.contains(ext) { files.append((root, nil)) }
                    else if Self.playlistExtensions.contains(ext) { m3us.append(root) }
                }
            }
            for path in musicOrder { files.append((URL(fileURLWithPath: path), nil)) }

            var result: [Entry] = []
            var seen = Set<String>()
            var fresh = 0
            for (n, file) in files.enumerated() {
                let path = file.url.path
                let normal = path.precomposedStringWithCanonicalMapping
                guard seen.insert(normal).inserted else { continue }
                guard let values = try? file.url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .creationDateKey])
                else { continue }
                let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
                if var hit = known[path], hit.mtime == mtime {
                    hit.musicID = musicItems[normal]?.musicID ?? hit.musicID
                    if let info = musicItems[normal] {
                        hit.track.genre = info.genre
                    } else if hit.genreChecked != true {
                        // Added before genres were read: read just the genre tag once.
                        hit.track.genre = await Self.genre(of: file.url)
                        hit.genreChecked = true
                    }
                    result.append(hit)
                    continue
                }
                let size = Int64(values.fileSize ?? 0)
                let added = values.creationDate?.timeIntervalSince1970 ?? mtime
                let entry: Entry?
                if let info = musicItems[normal] {
                    entry = Self.entry(from: info, path: path, mtime: mtime, size: size, added: added, artDir: artDir)
                } else {
                    entry = await Self.read(file.url, root: file.root, mtime: mtime, size: size, added: added, artDir: artDir)
                }
                if let entry {
                    result.append(entry)
                    fresh += 1
                    if fresh % 60 == 0 {
                        let partial = result
                        let status = "Importing \(n + 1) of \(files.count)"
                        await MainActor.run {
                            self.scanStatus = status
                            self.install(partial, save: false)
                        }
                    }
                }
            }

            // 3. Playlists: Apple Music first, then .m3u files in imported folders.
            var lists: [Playlist] = []
            for (name, paths) in musicPlaylists {
                lists.append(Playlist(id: "am-" + Self.id(for: name), name: name, trackIDs: paths.map(Self.id(for:))))
            }
            for url in m3us {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                let dir = url.deletingLastPathComponent()
                let ids = text.split(whereSeparator: \.isNewline).compactMap { raw -> String? in
                    let line = raw.trimmingCharacters(in: .whitespaces)
                    guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
                    let target: URL
                    if line.hasPrefix("/") {
                        target = URL(fileURLWithPath: line)
                    } else if let url = URL(string: line), url.isFileURL {
                        target = url
                    } else {
                        target = dir.appendingPathComponent(line)
                    }
                    return Self.id(for: target.standardizedFileURL.path)
                }
                if !ids.isEmpty {
                    lists.append(Playlist(id: "m3u-" + Self.id(for: url.path),
                                          name: url.deletingPathExtension().lastPathComponent, trackIDs: ids))
                }
            }

            let final = result
            let finalLists = lists
            await MainActor.run {
                self.rawPlaylists = finalLists
                self.install(final, save: true)
                self.scanning = false
                self.scanStatus = ""
                if self.rescanAgain {
                    self.rescanAgain = false
                    self.rescan()
                }
            }
        }
    }

    private nonisolated static func entry(from info: MusicItem, path: String, mtime: Double, size: Int64,
                                          added: Double, artDir: URL) -> Entry {
        let id = id(for: path)
        if let art = info.artwork { writeThumbnail(art, to: artDir.appendingPathComponent("\(id).jpg")) }
        let track = Track(id: id, title: info.title, artist: info.artist, album: info.album,
                          duration: info.duration, ext: (path as NSString).pathExtension.lowercased(),
                          size: size, addedAt: info.added ?? added, genre: info.genre)
        return Entry(track: track, path: path, mtime: mtime, musicID: info.musicID, genreChecked: true)
    }

    private nonisolated static func read(_ url: URL, root: String?, mtime: Double, size: Int64,
                                         added: Double, artDir: URL) async -> Entry? {
        let asset = AVURLAsset(url: url)
        guard let playable = try? await asset.load(.isPlayable), playable,
              let duration = try? await asset.load(.duration) else { return nil }
        let meta = (try? await asset.load(.commonMetadata)) ?? []

        func string(_ key: AVMetadataKey) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: meta, withKey: key, keySpace: .common).first,
                  let value = try? await item.load(.stringValue) else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        // Fall back to the Artist/Album/Song folder layout the Music app uses.
        var folderArtist: String?, folderAlbum: String?
        if let root {
            let rel = url.path.dropFirst(root.count).split(separator: "/").map(String.init)
            if rel.count >= 3 {
                folderArtist = rel[rel.count - 3]
                folderAlbum = rel[rel.count - 2]
            }
        }

        let id = id(for: url.path)
        // No title tag: use the file name, minus a leading track number ("01 ", "1-02 ").
        let fileTitle = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: #"^(\d+-)?\d{1,3}[\s._-]+(?=\S)"#, with: "", options: .regularExpression)
        let title = await string(.commonKeyTitle) ?? fileTitle
        let artist = await string(.commonKeyArtist) ?? folderArtist ?? "Unknown Artist"
        let album = await string(.commonKeyAlbumName) ?? folderAlbum ?? "Unknown Album"

        if !FileManager.default.fileExists(atPath: artDir.appendingPathComponent("\(id).jpg").path),
           let item = AVMetadataItem.metadataItems(from: meta, withKey: AVMetadataKey.commonKeyArtwork, keySpace: .common).first,
           let data = try? await item.load(.dataValue) {
            writeThumbnail(data, to: artDir.appendingPathComponent("\(id).jpg"))
        }

        let seconds = duration.seconds
        let track = Track(id: id, title: title, artist: artist, album: album,
                          duration: seconds.isFinite ? seconds : 0,
                          ext: url.pathExtension.lowercased(), size: size, addedAt: added,
                          genre: await genre(of: url))
        return Entry(track: track, path: url.path, mtime: mtime, genreChecked: true)
    }

    /// The genre tag (ID3 TCON, iTunes ©gen / gnre, QuickTime genre).
    private nonisolated static func genre(of url: URL) async -> String? {
        let asset = AVURLAsset(url: url)
        guard let meta = try? await asset.load(.metadata) else { return nil }
        let ids: [AVMetadataIdentifier] = [.id3MetadataContentType, .iTunesMetadataUserGenre, .quickTimeMetadataGenre,
                                           .iTunesMetadataPredefinedGenre]
        for id in ids {
            guard let item = AVMetadataItem.metadataItems(from: meta, filteredByIdentifier: id).first else { continue }
            if let text = try? await item.load(.stringValue) {
                // ID3 sometimes stores "(13)" or "(13)Pop": keep the words, drop numeric codes.
                let clean = text.replacingOccurrences(of: #"\(\d+\)"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { return clean }
            }
        }
        return nil
    }

    private nonisolated static func writeThumbnail(_ data: Data, to url: URL) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(dest, thumb, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        CGImageDestinationFinalize(dest)
    }

    /// The genre looked up for a song without one in its file.
    @ObservationIgnored var lookedUp: ((Track) -> String?)?
    /// How energetic each song sounds (4.1.1).
    @ObservationIgnored var energies: [String: Double] = [:]
    /// New genres or sounds are in: every song gets them.
    func detailsChanged() {
        if !entries.isEmpty { install(entries, save: false) }
    }
    /// Songs whose file says no genre (and you haven't typed one).
    var withoutGenre: [Track] {
        entries.compactMap { $0.track.genre == nil && overrides[$0.track.id]?.genre == nil ? byID[$0.track.id] : nil }
    }

    private func install(_ new: [Entry], save: Bool) {
        entries = new
        paths = Dictionary(new.map { ($0.track.id, $0.path) }, uniquingKeysWith: { a, _ in a })
        let all = Dictionary(new.map { e -> (String, Track) in
            var t = e.track
            if let o = overrides[t.id] {
                if let v = o.title { t.title = v }
                if let v = o.artist { t.artist = v }
                if let v = o.album { t.album = v }
                if let v = o.genre { t.genre = v }
                t.artV = o.artV
            }
            if t.genre == nil { t.genre = lookedUp?(t) }
            t.gain = gains[t.id]
            if let e = energies[t.id], e >= 0 { t.energy = e }
            return (t.id, t)
        }, uniquingKeysWith: { a, _ in a })
        byID = all
        // Ignore hides whose kept copy has gone missing, so a song is never lost.
        let hidden = self.hidden.filter { all[$0.value] != nil }
        tracks = all.values.filter { hidden[$0.id] == nil }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

        let paths = paths
        func inFileOrder(_ list: [Track]) -> [Track] {
            list.sorted { (paths[$0.id] ?? "").localizedStandardCompare(paths[$1.id] ?? "") == .orderedAscending }
        }

        let albumGroups = Dictionary(grouping: tracks) { t in
            t.album == "Unknown Album" ? "?|\(t.artist)" : t.album.lowercased()
        }
        albums = albumGroups.map { key, list in
            let names = Set(list.map(\.artist))
            return Album(id: key, title: list[0].album,
                         artist: names.count == 1 ? list[0].artist : "Various Artists",
                         tracks: inFileOrder(list), addedAt: list.map(\.addedAt).max() ?? 0)
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        recentAlbums = albums.sorted { $0.addedAt > $1.addedAt }

        artists = Dictionary(grouping: tracks, by: \.artist).map { Artist(name: $0, tracks: inFileOrder($1)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        musicIDs = Dictionary(new.compactMap { e in e.musicID.map { (e.track.id, $0) } }, uniquingKeysWith: { a, _ in a })

        // Playlists point at the kept copy of any hidden duplicate. Yours come first.
        func resolve(_ list: Playlist, editable: Bool) -> LibraryPlaylist? {
            var seen = Set<String>()
            let items = list.trackIDs.compactMap { id -> Track? in
                let real = hidden[id] ?? id
                guard seen.insert(real).inserted else { return nil }
                return all[real]
            }
            if items.isEmpty, !editable { return nil }
            return LibraryPlaylist(id: list.id, name: list.name, tracks: items, editable: editable)
        }
        let byName: (LibraryPlaylist, LibraryPlaylist) -> Bool = { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        // An Apple Music (or .m3u) playlist with the same name as one of yours is
        // the same playlist synced in from your iPhone: show it once, as yours.
        func key(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let mine = Set(userPlaylists.map { key($0.name) })
        let natural = userPlaylists.compactMap { resolve($0, editable: true) }.sorted(by: byName)
            + rawPlaylists.filter { !mine.contains(key($0.name)) }.compactMap { resolve($0, editable: false) }.sorted(by: byName)
        if order.isEmpty {
            // First time: your playlists newest-first (from the version history), then the rest.
            var created: [String: Date] = [:]
            for v in history { for c in v.changes where c.kind == .created { if let id = c.playlistID, created[id] == nil { created[id] = v.date } } }
            let mineSorted = natural.filter(\.editable).sorted { (created[$0.id] ?? .distantPast) > (created[$1.id] ?? .distantPast) }
            order = mineSorted.map(\.id) + natural.filter { !$0.editable }.map(\.id)
        }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        // Ones not placed yet (new) go first.
        playlists = natural.enumerated().sorted { a, b in
            (rank[a.element.id] ?? -1_000_000 + a.offset, a.offset) < (rank[b.element.id] ?? -1_000_000 + b.offset, b.offset)
        }.map(\.element)

        if save, let data = try? JSONEncoder().encode(Index(entries: new, playlists: rawPlaylists)) {
            try? data.write(to: indexURL, options: .atomic)
        }
        onChange?()
    }

    // MARK: Your playlists
    // Every edit says where it came from ("This Mac", a phone's name, or
    // "Apple Music on …") and is written to the version history.

    @discardableResult
    func createPlaylist(named name: String, with ids: [String] = [], id given: String? = nil,
                        source: String = "This Mac") -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = given ?? "my-" + UUID().uuidString
        if userPlaylists.contains(where: { $0.id == id }) {
            add(ids, toPlaylist: id, source: source)
            return id
        }
        let finalName = clean.isEmpty ? "New Playlist" : clean
        userPlaylists.append(Playlist(id: id, name: finalName, trackIDs: []))
        putOnTop(id)
        record([PlaylistChange(playlist: finalName, kind: .created, playlistID: id)], source: source)
        if ids.isEmpty { saveUserPlaylists() } else { add(ids, toPlaylist: id, source: source) }
        return id
    }

    /// Adds songs to the end of one of your playlists, skipping ones already in it.
    func add(_ ids: [String], toPlaylist id: String, source: String = "This Mac") {
        guard let i = userPlaylists.firstIndex(where: { $0.id == id }) else { return }
        putOnTop(id)   // the playlist you just added to goes to the top
        var existing = Set(userPlaylists[i].trackIDs.map { hidden[$0] ?? $0 })
        var added: [String] = []
        for id in ids.map({ hidden[$0] ?? $0 }) where existing.insert(id).inserted {
            userPlaylists[i].trackIDs.append(id)
            added.append(id)
        }
        guard !added.isEmpty else { return }
        // Floaters put in a playlist from any device leave the Floating list.
        let floating = added.filter { paths[$0]?.hasPrefix(Self.floatersFolder.path + "/") == true && !settled.contains($0) }
        if !floating.isEmpty {
            settled.formUnion(floating)
            UserDefaults.standard.set(Array(settled), forKey: "settledFloaters")
        }
        record([PlaylistChange(playlist: userPlaylists[i].name, kind: .added, songs: added.map(label), playlistID: id, ids: added)], source: source)
        saveUserPlaylists()
    }

    func remove(_ trackID: String, fromPlaylist id: String, source: String = "This Mac") {
        remove([trackID], fromPlaylist: id, source: source)
    }

    func remove(_ trackIDs: [String], fromPlaylist id: String, source: String = "This Mac") {
        guard let i = userPlaylists.firstIndex(where: { $0.id == id }) else { return }
        let gone = Set(trackIDs.map { hidden[$0] ?? $0 })
        let removed = userPlaylists[i].trackIDs.filter { gone.contains(hidden[$0] ?? $0) }
        guard !removed.isEmpty else { return }
        userPlaylists[i].trackIDs.removeAll { gone.contains(hidden[$0] ?? $0) }
        record([PlaylistChange(playlist: userPlaylists[i].name, kind: .removed, songs: removed.map(label), playlistID: id, ids: removed)], source: source)
        saveUserPlaylists()
    }

    func renamePlaylist(_ id: String, to name: String, source: String = "This Mac") {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let i = userPlaylists.firstIndex(where: { $0.id == id }),
              userPlaylists[i].name != clean else { return }
        let old = userPlaylists[i].name
        userPlaylists[i].name = clean
        record([PlaylistChange(playlist: clean, kind: .renamed, detail: old, playlistID: id)], source: source)
        saveUserPlaylists()
    }

    func deletePlaylist(_ id: String, source: String = "This Mac") {
        guard let list = userPlaylists.first(where: { $0.id == id }) else { return }
        userPlaylists.removeAll { $0.id == id }
        record([PlaylistChange(playlist: list.name, kind: .deleted, songs: list.trackIDs.map(label), playlistID: id, ids: list.trackIDs)], source: source)
        saveUserPlaylists()
    }

    @ObservationIgnored private var pendingRevert: Int?
    /// Called with the IDs of your playlists that just changed (for auto-push to Apple Music).
    @ObservationIgnored var onPlaylistsEdited: (([String]) -> Void)?

    // MARK: Playlist order
    // Newest playlists, and ones you just played or added to, go to the top; drag to rearrange. The order is saved
    // and shared with your devices.

    @ObservationIgnored private var order: [String] = UserDefaults.standard.stringArray(forKey: "playlistOrder") ?? []

    /// Moves `id` so it sits just before `target` (or to the end when nil).
    func movePlaylist(_ id: String, before target: String?) {
        var ids = playlists.map(\.id)
        guard let from = ids.firstIndex(of: id) else { return }
        ids.remove(at: from)
        if let target, let to = ids.firstIndex(of: target) { ids.insert(id, at: to) } else { ids.append(id) }
        setOrder(ids)
    }

    func setOrder(_ ids: [String]) {
        order = ids
        UserDefaults.standard.set(order, forKey: "playlistOrder")
        install(entries, save: false)
    }

    private func putOnTop(_ id: String) {
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
        UserDefaults.standard.set(order, forKey: "playlistOrder")
    }

    // MARK: Musiplex Online

    /// Every song with the place it goes on your online server: inside Documents › Songs it keeps
    /// its path (Floaters/Song.m4a, Artist/Album/Song.m4a); from other folders it goes under the
    /// folder's name (Music/Artist/Song.m4a).
    func onlineSongs() -> [(url: URL, path: String)] {
        var seen = Set<String>()
        var out: [(url: URL, path: String)] = []
        for t in tracks {
            guard let path = paths[t.id], let rel = onlinePath(path) else { continue }
            guard seen.insert(rel).inserted else { continue }
            out.append((URL(fileURLWithPath: path), rel))
        }
        return out
    }

    /// Where a song goes on the online server: its place inside Songs, or inside an imported
    /// folder (under that folder's name).
    private func onlinePath(_ path: String) -> String? {
        let songs = Self.songsFolder.path
        let roots = ([songs] + sources).map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
            .sorted { $0.count > $1.count }
        guard let root = roots.first(where: { path.hasPrefix($0 + "/") }) else { return nil }
        var rel = String(path.dropFirst(root.count + 1))
        if root != songs { rel = (root as NSString).lastPathComponent + "/" + rel }
        return rel.precomposedStringWithCanonicalMapping
    }

    /// Which Musiplex Online playlist each of yours is, when it isn't simply its own (3.3.6): "id:…" for a
    /// playlist made on another device, "key:…" for your copy of an Apple Music or .m3u playlist.
    @ObservationIgnored private var onlineLinks: [String: String] =
        UserDefaults.standard.dictionary(forKey: "onlineLinks") as? [String: String] ?? [:]

    /// Your playlists (Apple Music, .m3u and your own), for Musiplex Online: each song by where it
    /// goes on the server. The made-for-you mixes go separately (`onlineMixes`).
    func onlinePlaylists() -> [(key: String, id: String?, name: String, paths: [String])] {
        playlists.map { list in
            let paths = list.tracks.compactMap { t in paths[t.id].flatMap(onlinePath) }
            switch onlineLinks[list.id] {
            case let link? where link.hasPrefix("id:"): return (key: "", id: String(link.dropFirst(3)), name: list.name, paths: paths)
            case let link? where link.hasPrefix("key:"): return (key: String(link.dropFirst(4)), id: nil, name: list.name, paths: paths)
            default: return (key: list.id, id: nil, name: list.name, paths: paths)
            }
        }
    }

    /// Your Made for You mixes for Musiplex Online (4.1): the server can't make them itself, because it
    /// doesn't have the genres looked up here.
    func onlineMixes() -> [(mix: Mix, paths: [String])] {
        mixes.map { mix in (mix: mix, paths: mix.trackIDs.compactMap { paths[$0].flatMap(onlinePath) }) }
    }

    /// Each song's genre and how energetic it sounds, for Musiplex Online (4.1.1): its files don't say.
    func onlineDetails() -> [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        for t in tracks where t.genre != nil || t.energy != nil {
            guard let rel = paths[t.id].flatMap(onlinePath) else { continue }
            var d: [String: Any] = [:]
            if let g = t.genre { d["genre"] = g }
            if let e = t.energy { d["energy"] = e }
            out[rel] = d
        }
        return out
    }

    /// Which of these songs, by where they are on the online server, this Mac doesn't have (4.4.1).
    func lacking(_ online: [String]) -> [String] {
        let here = Set(paths.values.compactMap(onlinePath))
        return online.filter { !here.contains($0) }
    }

    /// Whether a song by that title and artist is in the library, wherever it's kept.
    func has(_ title: String, _ artist: String) -> Bool {
        entries.contains {
            $0.track.title.compare(title, options: .caseInsensitive) == .orderedSame
                && $0.track.artist.compare(artist, options: .caseInsensitive) == .orderedSame
        }
    }

    /// Reads in songs that just arrived, and waits until they're in the library.
    func takeIn() async {
        rescan()
        for _ in 0..<600 where scanning || rescanAgain { try? await Task.sleep(for: .milliseconds(500)) }
    }

    /// Changes made to your playlists on your other devices (sent back by Musiplex Online), made
    /// here too: songs added and removed, new playlists, new names. An Apple Music or .m3u playlist
    /// gets your own copy (same name) that takes its place. Returns how many playlists changed.
    func applyOnline(_ changes: [[String: Any]]) -> Int {
        guard !changes.isEmpty else { return 0 }
        var byPath: [String: String] = [:]
        for (id, path) in paths { if let rel = onlinePath(path) { byPath[rel] = id } }
        func ids(_ any: Any?) -> [String] {
            (any as? [String] ?? []).compactMap { byPath[$0.precomposedStringWithCanonicalMapping] }
        }
        let source = "Musiplex Online"
        var count = 0
        for item in changes {
            guard let onlineID = item["id"] as? String, let name = item["name"] as? String else { continue }
            let key = item["key"] as? String
            var mine = onlineLinks.first { $0.value == "id:" + onlineID }?.key
            if mine == nil, let key {
                mine = onlineLinks.first { $0.value == "key:" + key }?.key ?? (playlists.contains { $0.id == key } ? key : nil)
            }
            if item["new"] as? Bool == true {
                let songs = ids(item["paths"])
                if let mine, userPlaylists.contains(where: { $0.id == mine }) {
                    add(songs, toPlaylist: mine, source: source)
                } else {
                    let made = createPlaylist(named: name, with: songs, id: onlineID.hasPrefix("my-") ? onlineID : nil, source: source)
                    onlineLinks[made] = "id:" + onlineID
                }
                count += 1
                continue
            }
            guard var target = mine else { continue }
            if !userPlaylists.contains(where: { $0.id == target }) {
                guard let list = playlists.first(where: { $0.id == target }) else { continue }
                let copy = createPlaylist(named: list.name, with: list.tracks.map(\.id), source: source)
                onlineLinks[copy] = "key:" + (key ?? target)
                target = copy
            }
            let added = ids(item["add"]), removed = ids(item["remove"])
            if !added.isEmpty { add(added, toPlaylist: target, source: source) }
            if !removed.isEmpty { remove(removed, fromPlaylist: target, source: source) }
            if let now = userPlaylists.first(where: { $0.id == target })?.name, now != name {
                renamePlaylist(target, to: name, source: source)
            }
            count += 1
        }
        UserDefaults.standard.set(onlineLinks, forKey: "onlineLinks")
        return count
    }

    // MARK: Floaters
    // ~/Documents/Songs/Floaters is watched: anything dropped in shows up in
    // Musiplex and sits in the "Floating" playlist (shown in Settings, not the
    // sidebar) until you move it into a playlist.

    nonisolated static let songsFolder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Songs", isDirectory: true)
    nonisolated static let floatersFolder = songsFolder.appendingPathComponent("Floaters", isDirectory: true)

    /// Floater songs you've moved into a playlist (they leave the Floating list).
    private(set) var settled: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "settledFloaters") ?? [])
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var watchDebounce: Task<Void, Never>?

    /// Songs in the Floaters folder that haven't been moved into a playlist yet, newest first.
    var floaters: [Track] {
        let prefix = Self.floatersFolder.path + "/"
        return tracks.filter { t in
            guard !settled.contains(t.id), let path = paths[t.id] else { return false }
            return path.hasPrefix(prefix)
        }
        .sorted { $0.addedAt > $1.addedAt }
    }

    /// Moves a floating song into one of your playlists (it leaves the Floating list).
    func settle(_ ids: [String], into playlistID: String, source: String = "This Mac") {
        add(ids, toPlaylist: playlistID, source: source)
        settled.formUnion(ids)
        UserDefaults.standard.set(Array(settled), forKey: "settledFloaters")
    }

    /// Takes a song off the Floating list without adding it anywhere.
    func dismissFloater(_ id: String) {
        settled.insert(id)
        UserDefaults.standard.set(Array(settled), forKey: "settledFloaters")
    }

    /// Makes Documents/Songs/Floaters, adds Documents/Songs to the library and
    /// starts watching Floaters for new files.
    func setUpSongsFolders() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.floatersFolder, withIntermediateDirectories: true)
        if !sources.contains(Self.songsFolder.path) {
            sources.append(Self.songsFolder.path)
            UserDefaults.standard.set(sources, forKey: "sources")
            rescan()
        }
        let fd = open(Self.floatersFolder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                // Files arrive in pieces (downloads); wait until things settle.
                self?.watchDebounce?.cancel()
                self?.watchDebounce = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled else { return }
                    self?.rescan()
                }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    /// Undoes one version: songs it added are taken out, songs it removed go
    /// back in, a rename is renamed back, a created playlist is deleted and a
    /// deleted one comes back. The undo is saved as a new version.
    @discardableResult
    func revert(_ number: Int, source: String = "This Mac") -> Bool {
        guard let version = history.first(where: { $0.number == number }) else { return false }
        // Resolve songs for versions saved before IDs were stored, by "Title — Artist".
        let byLabel = Dictionary(tracks.map { ("\($0.title) — \($0.artist)", $0.id) }, uniquingKeysWith: { a, _ in a })
        func ids(_ c: PlaylistChange) -> [String] { c.ids ?? c.songs.compactMap { byLabel[$0] } }
        func playlistID(_ c: PlaylistChange) -> String? {
            if let id = c.playlistID, userPlaylists.contains(where: { $0.id == id }) { return id }
            return userPlaylists.first { $0.name == c.playlist }?.id
        }
        // Apply as one new version.
        let before = history.first?.number
        pendingRevert = number
        let label = "\(source) · undo 1.\(number)"
        for change in version.changes.reversed() {
            switch change.kind {
            case .added:
                if let id = playlistID(change) { remove(ids(change), fromPlaylist: id, source: label) }
            case .removed:
                if let id = playlistID(change) { add(ids(change), toPlaylist: id, source: label) }
            case .renamed:
                if let id = playlistID(change), let old = change.detail { renamePlaylist(id, to: old, source: label) }
            case .created:
                if let id = playlistID(change) { deletePlaylist(id, source: label) }
            case .deleted:
                createPlaylist(named: change.playlist, with: ids(change), id: change.playlistID, source: label)
            }
            // Later changes in the same undo fold into the version just made.
            if history.first?.number != before { pendingRevert = nil }
        }
        let changed = history.first?.number != before
        pendingRevert = nil
        return changed
    }

    private func label(_ id: String) -> String {
        guard let t = byID[hidden[id] ?? id] ?? entries.first(where: { $0.track.id == id })?.track else { return "Unknown song" }
        return "\(t.title) — \(t.artist)"
    }

    /// Adds changes to the history. Quick edits from the same device (within
    /// two minutes) fold into one version instead of one version per song.
    private func record(_ changes: [PlaylistChange], source: String) {
        guard !changes.isEmpty else { return }
        let folding = pendingRevert == nil && history.first.map {
            $0.source == source && Date().timeIntervalSince($0.date) < 120 && ($0.reverts == nil || source.contains("undo"))
        } ?? false
        if folding, var last = history.first {
            for change in changes {
                if change.kind == .added || change.kind == .removed,
                   let j = last.changes.firstIndex(where: { $0.playlist == change.playlist && $0.kind == change.kind }) {
                    last.changes[j].songs += change.songs
                    last.changes[j].ids = (last.changes[j].ids ?? []) + (change.ids ?? [])
                } else {
                    last.changes.append(change)
                }
            }
            last.date = Date()
            history[0] = last
        } else {
            let next = (history.first?.number ?? 0) + 1
            history.insert(PlaylistVersion(number: next, date: Date(), source: source, changes: changes, reverts: pendingRevert), at: 0)
            pendingRevert = nil
            if history.count > 500 { history.removeLast(history.count - 500) }
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(history) { try? data.write(to: historyURL, options: .atomic) }
        let edited = changes.compactMap(\.playlistID)
        if !edited.isEmpty { onPlaylistsEdited?(edited) }
    }

    private func saveUserPlaylists() {
        if let data = try? JSONEncoder().encode(userPlaylists) { try? data.write(to: userPlaylistsURL, options: .atomic) }
        install(entries, save: false)
    }

    /// What devices get: visible songs, albums in track order, and playlists.
    var catalog: Catalog {
        Catalog(tracks: tracks,
                albums: albums.map { Playlist(id: $0.id, name: $0.title, subtitle: $0.artist, trackIDs: $0.tracks.map(\.id)) },
                playlists: forYou.map { list in
                    let line = list.id == "auto-guess" ? guessMoment : mixes.first { $0.id == list.id }?.subtitle
                    return Playlist(id: list.id, name: list.name, subtitle: line.map { "auto · \($0)" } ?? "auto",
                                    trackIDs: list.tracks.map(\.id))
                }
                    + playlists.map { Playlist(id: $0.id, name: $0.name, subtitle: $0.editable ? "mine" : nil, trackIDs: $0.tracks.map(\.id)) },
                history: Array(history.prefix(100)),
                floating: floaters.map(\.id))
    }
}
