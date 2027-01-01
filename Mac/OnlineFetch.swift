import Foundation

/// Songs in your playlists that this Mac doesn't have, because they were added on your phone or
/// another computer (4.4.1): fetched from your online server, so a playlist is the same everywhere.
/// They're kept at the same place inside Documents › Songs, so they aren't sent back as new ones.
enum OnlineFetch {
    struct Song: Equatable {
        let id: String, title: String, artist: String, ext: String
        let size: Int
    }
    struct Item: Equatable {
        let song: Song
        let path: String
    }
    static let audio: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "aif", "aiff", "caf", "mp4"]
    /// Always left free on the disk.
    static let spare = 1_000_000_000

    /// The songs the server says to add to playlists here, by where they are on it, each once.
    static func added(_ changes: [[String: Any]]) -> [String] {
        var seen = Set<String>()
        return changes.flatMap { ($0["add"] as? [String] ?? []) + ($0["new"] as? Bool == true ? $0["paths"] as? [String] ?? [] : []) }
            .map(\.precomposedStringWithCanonicalMapping)
            .filter { seen.insert($0).inserted }
    }

    static func songs(_ catalog: [String: Any]) -> [Song] {
        (catalog["tracks"] as? [[String: Any]] ?? []).compactMap { t in
            guard let id = t["id"] as? String, let size = (t["size"] as? NSNumber)?.intValue, size > 0 else { return nil }
            return Song(id: id, title: t["title"] as? String ?? "", artist: t["artist"] as? String ?? "",
                        ext: (t["ext"] as? String ?? "").lowercased(), size: size)
        }
    }

    /// Which song on the server each place is. The server lists songs by ID and files by place; a
    /// file's exact size links the two. When two files share a size, neither is guessed at.
    static func plan(_ wanted: [String], files: [String: Int], songs: [Song], have: (Song) -> Bool) -> [Item] {
        let paths = Dictionary(grouping: files.keys, by: { files[$0]! })
        let bySize = Dictionary(grouping: songs, by: \.size)
        return wanted.compactMap { path in
            guard let size = files[path], paths[size]?.count == 1, let song = bySize[size], song.count == 1,
                  song[0].ext == (path as NSString).pathExtension.lowercased(), !have(song[0]) else { return nil }
            return Item(song: song[0], path: path)
        }
    }

    /// Where a song goes here, or nil for a place outside the folder, a hidden one or not a song.
    static func place(_ path: String, in folder: URL) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.count <= 7, parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains("\0") }),
              audio.contains((path as NSString).pathExtension.lowercased()) else { return nil }
        return parts.reduce(folder) { $0.appendingPathComponent($1) }
    }

    /// Gets one song. A file that's already there is never replaced, and one cut short isn't kept.
    static func get(_ item: Item, from request: URLRequest, into folder: URL, session: URLSession) async -> Bool {
        let fm = FileManager.default
        guard let target = place(item.path, in: folder), !fm.fileExists(atPath: target.path) else { return false }
        let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        if let free, free < Int64(item.song.size + spare) { return false }
        guard let (temp, response) = try? await session.download(for: request) else { return false }
        defer { try? fm.removeItem(at: temp) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              (try? fm.attributesOfItem(atPath: temp.path)[.size] as? NSNumber)?.intValue == item.song.size else { return false }
        do {
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: temp, to: target)
            return true
        } catch {
            return false
        }
    }
}
