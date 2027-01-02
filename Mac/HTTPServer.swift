import Foundation
import Network
import zlib


/// Minimal HTTP file server (library JSON, artwork, audio with Range support).
/// Runs on its own queue and streams files in chunks, never loading them whole.
final class HTTPServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "musiplex.http", qos: .userInitiated)
    private let lock = NSLock()
    private var listener: NWListener?
    private var paths: [String: String] = [:]
    private var library = Data("[]".utf8)
    /// The same, gzip-compressed once per change: phones download about a fifth as much.
    private var libraryGzip: Data?
    private var focus = Data("{}".utf8)
    /// Where Workload on this Mac should sync (the linked Linux server, or this Mac): set by the app.
    private var hub: [String: Any] = [:]
    /// Keys also accepted for /tasks: the linked server's, so a phone paired with it
    /// (or nearby over Bluetooth) can sync with this Mac too.
    private var taskKeys: Set<String> = []
    private let token: String
    private let artDir: URL

    // Listen Together: guests with the code can pause, skip, browse your songs, albums and playlists, play and add.
    private var jamCode: String?
    private var jamState = Data("{}".utf8)
    private var jamSongs: [(id: String, title: String, artist: String, text: String)] = []
    private var jamAlbums: [Playlist] = []
    private var jamPlaylists: [Playlist] = []
    private var lastAdd: [String: Date] = [:]
    private var lastTap: [String: Date] = [:]
    /// A guest's add, pause, skip or play (called on the main thread).
    var onJamCommand: ((Command) -> Void)?
    /// Blend: your taste file, and making a playlist from a friend's (main thread; returns its name).
    var onBlendExport: (() -> Data)?
    /// Your listening, for the web player's Your Stats (main thread).
    var onStats: (() -> Data)?
    var onSuggested: ((Bool) -> Data)?
    var onBlendImport: ((Data) -> String?)?

    /// A paired iPhone is on this Wi‑Fi: its ID and address (any thread).
    var onHome: (@Sendable (String, String) -> Void)?

    func setJam(code: String?, state: Data) {
        lock.lock(); jamCode = code; jamState = state; lock.unlock()
    }

    init(token: String, artDir: URL) {
        self.token = token
        self.artDir = artDir
    }

    func update(paths: [String: String], library: Data) {
        lock.lock()
        self.paths = paths
        self.library = library
        self.libraryGzip = nil
        lock.unlock()
        queue.async { [weak self] in
            let packed = Self.gzip(library)
            struct Lite: Decodable { let tracks: [Track]; let albums: [Playlist]?; let playlists: [Playlist]? }
            let lite = try? JSONDecoder().decode(Lite.self, from: library)
            let songs = (lite?.tracks ?? []).map {
                (id: $0.id, title: $0.title, artist: $0.artist, text: "\($0.title) \($0.artist) \($0.album)".lowercased())
            }
            guard let self else { return }
            self.lock.lock()
            if self.library == library {
                self.libraryGzip = packed; self.jamSongs = songs
                self.jamAlbums = lite?.albums ?? []; self.jamPlaylists = lite?.playlists ?? []
            }
            self.lock.unlock()
        }
    }

    /// gzip (RFC 1952) with zlib.
    static func gzip(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        var stream = z_stream()
        guard deflateInit2_(&stream, 6, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY,
                            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { deflateEnd(&stream) }
        var out = Data(count: Int(deflateBound(&stream, uLong(data.count))) + 32)
        let status: Int32 = data.withUnsafeBytes { src in
            out.withUnsafeMutableBytes { dst in
                stream.next_in = UnsafeMutablePointer(mutating: src.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(data.count)
                stream.next_out = dst.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(dst.count)
                return deflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END else { return nil }
        out.count = Int(stream.total_out)
        return out
    }

    func setFocus(_ json: Data) {
        lock.lock(); focus = json; lock.unlock()
    }

    func setHub(_ value: [String: Any], taskKeys keys: Set<String> = []) {
        lock.lock(); hub = value; taskKeys = keys; lock.unlock()
    }

    func acceptsTaskKey(_ key: String?) -> Bool {
        guard let key, !key.isEmpty else { return false }
        lock.lock(); defer { lock.unlock() }
        return key == token || taskKeys.contains(key)
    }

    func start(port: Int, onFailed: @escaping @Sendable (Error) -> Void = { _ in }) throws {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        params.serviceClass = .responsiveData
        let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: UInt16(port))!)
        listener.newConnectionHandler = { [weak self] conn in
            guard let self else { return }
            guard HomeOnly.allows(conn.endpoint) else { return conn.cancel() }      // only from home (4.4.1)
            conn.start(queue: self.queue)
            // Half a question that never ends doesn't stay either.
            let asked = Asked()
            self.queue.asyncAfter(deadline: .now() + 20) { if !asked.whole { conn.cancel() } }
            self.readHead(conn, Data(), asked)
        }
        listener.stateUpdateHandler = { if case .failed(let e) = $0 { onFailed(e) } }     // the port is taken, usually
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.stateUpdateHandler = nil
        listener?.cancel()
        listener = nil
    }

    /// Whether a connection has said what it wants (only touched on `queue`).
    private final class Asked: @unchecked Sendable { var whole = false }

    private func readHead(_ conn: NWConnection, _ buffer: Data, _ asked: Asked) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                asked.whole = true
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                let length = head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
                // A song from a phone's Floaters folder: streamed to disk, never held whole.
                if head.hasPrefix("POST /floaters/add") {
                    return self.receiveFloater(conn, head, Data(buffer[end.upperBound...]), length)
                }
                guard length > 0 else { return self.handle(conn, head, Data()) }
                guard length <= 4 << 20 else { return self.respond(conn, 413, "Payload Too Large") }
                self.readBody(conn, head, Data(buffer[end.upperBound...]), length)
            } else if error != nil || done || buffer.count > 65536 {
                conn.cancel()
            } else {
                self.readHead(conn, buffer, asked)
            }
        }
    }

    private func readBody(_ conn: NWConnection, _ head: String, _ body: Data, _ length: Int) {
        if body.count >= length { return handle(conn, head, body.prefix(length)) }
        conn.receive(minimumIncompleteLength: 1, maximumLength: length - body.count) { [weak self] data, _, done, error in
            guard let self else { return }
            var body = body
            if let data { body.append(data) }
            if error != nil || (done && body.count < length) { conn.cancel(); return }
            self.readBody(conn, head, body, length)
        }
    }

    /// This Mac only (and through its own address, so web pages can't reach it).
    private func isLocal(_ conn: NWConnection, _ lines: [String]) -> Bool {
        guard case .hostPort(let host, let port) = conn.endpoint else { return false }
        // A phone plugged in over USB arrives from 127.0.0.1 too; it still needs its PIN.
        if USBLink.shared.isTunnel(localPort: port.rawValue) { return false }
        let remote = "\(host)".split(separator: "%").first.map(String.init) ?? ""
        guard remote == "127.0.0.1" || remote == "::1" || remote == "::ffff:127.0.0.1" else { return false }
        let hostHeader = lines.first { $0.lowercased().hasPrefix("host:") }?.dropFirst(5).trimmingCharacters(in: .whitespaces) ?? ""
        let name = hostHeader.hasPrefix("[") ? String(hostHeader.split(separator: "]").first?.dropFirst() ?? "")
            : String(hostHeader.split(separator: ":").first ?? "")
        return ["127.0.0.1", "localhost", "::1"].contains(name)
    }

    private func json(_ conn: NWConnection, _ object: Any) {
        respond(conn, 200, "OK", type: "application/json",
                body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8))
    }

    private func handle(_ conn: NWConnection, _ head: String, _ body: Data) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ")
        guard parts.count >= 2, let comps = URLComponents(string: String(parts[1])) else {
            return respond(conn, 400, "Bad Request")
        }
        let method = String(parts[0])
        guard ["GET", "HEAD", "POST"].contains(method) else { return respond(conn, 405, "Method Not Allowed") }
        var range: String?
        for line in lines.dropFirst() where line.lowercased().hasPrefix("range:") {
            range = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
        }
        let path = comps.path
        // /ping, artwork and songs may be read by the Musiplex page on Windows, Linux and Android
        // (its Sound tab processes the music, which needs CORS). Everything else stays same-origin.
        if path == "/ping" { return respond(conn, 200, "OK", body: Data("musiplex".utf8), cors: true) }
        // Your iPhone says it's home (4.4.1).
        if path == "/home" {
            func given(_ name: String) -> String { comps.queryItems?.first { $0.name == name }?.value ?? "" }
            let id = given("id")
            guard !id.isEmpty, id.count < 80, given("k") == Net.homeProof(token: token, device: id),
                  case .hostPort(let host, _) = conn.endpoint else { return respond(conn, 401, "Unauthorized") }
            onHome?(id, "\(host)")
            return respond(conn, 200, "OK", body: Data("ok".utf8))
        }

        // Workload on this Mac: where to sync (no PIN), the task list, and the Toddle link.
        if path.hasPrefix("/local/") {
            guard isLocal(conn, lines) else { return respond(conn, 403, "Forbidden") }
            let writeOK = lines.contains { $0.lowercased().replacingOccurrences(of: " ", with: "") == "x-musiplex:1" }
            switch (path, method) {
            case ("/local/workload", "GET"):
                lock.lock(); var h = hub; lock.unlock()
                if h["via"] as? String == "local" { h["toddle"] = !TaskHub.shared.toddleLink.isEmpty }
                return json(conn, h)
            case ("/local/tasks", "GET"):
                return respond(conn, 200, "OK", type: "application/json", body: TaskHub.shared.snapshot())
            case ("/local/tasks", "POST"):
                guard writeOK, let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return respond(conn, 403, "Forbidden") }
                let items = (obj["tasks"] as? [[String: Any]] ?? []).map { $0.compactMapValues { $0 as? String } }
                let r = TaskHub.shared.importFeed(items, complete: obj["complete"] as? Bool ?? false)
                return json(conn, ["added": r.added, "removed": r.removed])
            case ("/local/toddle", "GET"):
                return json(conn, TaskHub.shared.toddleInfo())
            case ("/local/toddle", "POST"):
                guard writeOK, let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return respond(conn, 403, "Forbidden") }
                TaskHub.shared.setToddle(obj["url"] as? String ?? "")
                return json(conn, TaskHub.shared.toddleInfo())
            default:
                return respond(conn, 404, "Not Found")
            }
        }
        if path == "/jam" || path.hasPrefix("/jam/") { return jam(conn, path, comps, method, lines) }
        let key = comps.queryItems?.first(where: { $0.name == "t" })?.value
        if path == "/tasks" {
            guard acceptsTaskKey(key) else { return respond(conn, 401, "Unauthorized") }
            if method == "POST" {
                guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return respond(conn, 400, "Bad Request") }
                TaskHub.shared.merge(obj["tasks"] as? [[String: Any]] ?? [])
            }
            return respond(conn, 200, "OK", type: "application/json", body: TaskHub.shared.snapshot())
        }
        guard key == token else { return respond(conn, 401, "Unauthorized") }

        if path == "/focus" {
            lock.lock(); let body = focus; lock.unlock()
            respond(conn, 200, "OK", type: "application/json", body: body)
        } else if path == "/catalog" {
            let gzipOK = lines.contains { $0.lowercased().hasPrefix("accept-encoding:") && $0.lowercased().contains("gzip") }
            lock.lock(); let body = library, packed = libraryGzip; lock.unlock()
            if gzipOK, let packed {
                respond(conn, 200, "OK", type: "application/json", body: packed, extra: "Content-Encoding: gzip\r\n")
            } else {
                respond(conn, 200, "OK", type: "application/json", body: body)
            }
        } else if path.hasPrefix("/art/") {
            let id = String(path.dropFirst(5)).filter { $0.isHexDigit }
            sendFile(conn, artDir.appendingPathComponent("\(id).jpg").path, type: "image/jpeg", range: nil, headOnly: method == "HEAD")
        } else if path.hasPrefix("/file/") {
            let name = String(path.dropFirst(6))
            let id = name.split(separator: ".").first.map(String.init) ?? name
            lock.lock(); let file = paths[id]; lock.unlock()
            guard let file else { return respond(conn, 404, "Not Found") }
            if comps.queryItems?.first(where: { $0.name == "q" })?.value == "low" {
                // Data saver: a small copy, made on a background queue the first time.
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    guard let self else { return }
                    let small = LowQuality.file(id: id, source: file)
                    self.queue.async {
                        if let small { self.sendFile(conn, small.path, type: "audio/mp4", range: range, headOnly: method == "HEAD") }
                        else { self.sendFile(conn, file, type: Self.mime((file as NSString).pathExtension), range: range, headOnly: method == "HEAD") }
                    }
                }
                return
            }
            sendFile(conn, file, type: Self.mime((file as NSString).pathExtension), range: range, headOnly: method == "HEAD")
        } else if path == "/stats" {              // Your Stats and "Play again" in the web player (4.2)
            respond(conn, 200, "OK", type: "application/json", body: DispatchQueue.main.sync { onStats?() } ?? Data("{}".utf8))
        } else if path == "/suggested" {          // Home's suggestions in the web player (4.6)
            let internet = comps.queryItems?.contains { $0.name == "internet" } == true
            respond(conn, 200, "OK", type: "application/json", body: DispatchQueue.main.sync { onSuggested?(internet) } ?? Data("{}".utf8))
        } else if path == "/blend/mine" {
            let data = DispatchQueue.main.sync { onBlendExport?() } ?? Data()
            respond(conn, 200, "OK", type: "application/json", body: data,
                    extra: "Content-Disposition: attachment; filename=\"Musiplex taste.json\"\r\n")
        } else if path == "/blend", method == "POST" {
            let name = DispatchQueue.main.sync { onBlendImport?(body) }
            if let name { json(conn, ["name": name]) } else { respond(conn, 400, "Bad Request", body: Data("Not a Musiplex taste file".utf8)) }
        } else {
            respond(conn, 404, "Not Found")
        }
    }

    // MARK: Floaters from phones

    /// Saves a song sent from a phone's Floaters folder into Documents/Songs/Floaters,
    /// where the library picks it up. Answers with the ID the song will have.
    private func receiveFloater(_ conn: NWConnection, _ head: String, _ first: Data, _ length: Int) {
        let target = head.components(separatedBy: "\r\n")[0].split(separator: " ")
        guard target.count >= 2, let comps = URLComponents(string: String(target[1])),
              comps.queryItems?.first(where: { $0.name == "t" })?.value == token else {
            return respond(conn, 401, "Unauthorized")
        }
        let raw = comps.queryItems?.first(where: { $0.name == "name" })?.value ?? ""
        let name = String((raw as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines).prefix(180))
        let ext = (name as NSString).pathExtension.lowercased()
        guard !name.hasPrefix("."), LibraryStore.extensions.contains(ext), length > 0, length <= 4 << 30 else {
            return respond(conn, 400, "Bad Request")
        }
        let fm = FileManager.default
        let folder = LibraryStore.floatersFolder
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let part = folder.appendingPathComponent(".incoming-\(UUID().uuidString)")
        guard fm.createFile(atPath: part.path, contents: nil), let out = FileHandle(forWritingAtPath: part.path) else {
            return respond(conn, 500, "Internal Server Error")
        }
        let piece = first.prefix(length)
        guard (try? out.write(contentsOf: piece)) != nil else {
            try? out.close(); try? fm.removeItem(at: part)
            return respond(conn, 507, "Insufficient Storage")
        }
        pumpFloater(conn, out, part, name, remaining: length - piece.count)
    }

    private func pumpFloater(_ conn: NWConnection, _ out: FileHandle, _ part: URL, _ name: String, remaining: Int) {
        guard remaining > 0 else { return finishFloater(conn, out, part, name) }
        conn.receive(minimumIncompleteLength: 1, maximumLength: min(remaining, 1 << 20)) { [weak self] data, _, done, error in
            guard let self else { return }
            var left = remaining
            if let data, !data.isEmpty {
                let piece = data.prefix(left)
                guard (try? out.write(contentsOf: piece)) != nil else {
                    try? out.close(); try? FileManager.default.removeItem(at: part)
                    return self.respond(conn, 507, "Insufficient Storage")
                }
                left -= piece.count
            }
            if left <= 0 { return self.finishFloater(conn, out, part, name) }
            if error != nil || done {
                try? out.close(); try? FileManager.default.removeItem(at: part)
                conn.cancel()
                return
            }
            self.pumpFloater(conn, out, part, name, remaining: left)
        }
    }

    private func finishFloater(_ conn: NWConnection, _ out: FileHandle, _ part: URL, _ name: String) {
        try? out.close()
        let fm = FileManager.default
        let folder = part.deletingLastPathComponent()
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var final = folder.appendingPathComponent(name)
        var n = 1
        while fm.fileExists(atPath: final.path) {
            final = folder.appendingPathComponent("\(stem) (\(n)).\(ext)")
            n += 1
        }
        guard (try? fm.moveItem(at: part, to: final)) != nil else {
            try? fm.removeItem(at: part)
            return respond(conn, 500, "Internal Server Error")
        }
        json(conn, ["id": LibraryStore.id(for: final.path), "name": final.lastPathComponent])
    }

    // MARK: Listen Together

    private func jam(_ conn: NWConnection, _ path: String, _ comps: URLComponents, _ method: String, _ lines: [String]) {
        if path == "/jam" {
            return respond(conn, 200, "OK", type: "text/html; charset=utf-8", body: Data(JamPage.html.utf8))
        }
        let code = comps.queryItems?.first(where: { $0.name == "c" })?.value
        lock.lock(); let live = jamCode, state = jamState, songs = jamSongs, albums = jamAlbums, playlists = jamPlaylists; lock.unlock()
        guard let live, code == live else { return respond(conn, 403, "Forbidden") }
        func item(_ name: String) -> String? { comps.queryItems?.first(where: { $0.name == name })?.value }
        let q = item("q")?.lowercased().trimmingCharacters(in: .whitespaces) ?? ""
        let byID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let song = { (s: (id: String, title: String, artist: String, text: String)) in ["id": s.id, "title": s.title, "artist": s.artist] }
        let subtitle = { (p: Playlist) in p.subtitle.map { $0 == "mine" || $0.hasPrefix("auto") ? "" : $0 } ?? "" }
        func listed(_ kind: String?, _ id: String?) -> Playlist? {
            (kind == "album" ? albums : kind == "playlist" ? playlists : []).first { $0.id == id }
        }
        let who: String = {
            if case .hostPort(let host, _) = conn.endpoint { return "\(host)" }
            return "?"
        }()
        /// A guest can do this now (and it's noted), or did it too recently.
        func spaced(_ log: ReferenceWritableKeyPath<HTTPServer, [String: Date]>, _ gap: TimeInterval) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if let last = self[keyPath: log][who], Date().timeIntervalSince(last) < gap { return false }
            self[keyPath: log][who] = Date()
            return true
        }
        let run = { (c: Command) in DispatchQueue.main.async { [weak self] in self?.onJamCommand?(c) } }
        switch path {
        case "/jam/state":
            // The time now, so the page can move the progress bar on its own.
            var obj = (try? JSONSerialization.jsonObject(with: state)) as? [String: Any] ?? [:]
            obj["clock"] = Date().timeIntervalSince1970
            obj["audio"] = true                        // friends can listen along (3.3.9)
            json(conn, obj)
        case "/jam/search":
            let words = q.split(separator: " ").map(String.init)
            let hits = (words.isEmpty ? Array(songs.shuffled().prefix(30)) : Array(songs.filter { s in words.allSatisfy { s.text.contains($0) } }.prefix(40)))
            json(conn, ["songs": hits.map(song)])
        case "/jam/browse":
            // Albums and playlists (3.3.8): friends can look through them and play from them.
            let pick = { (lists: [Playlist]) in lists.filter { !$0.trackIDs.isEmpty }.map {
                ["id": $0.id, "name": $0.name, "subtitle": subtitle($0), "count": $0.trackIDs.count, "cover": $0.trackIDs[0]] as [String: Any]
            } }
            json(conn, ["albums": pick(albums), "playlists": pick(playlists)])
        case "/jam/list":
            guard let found = listed(item("kind"), item("id")) else { return respond(conn, 404, "Not Found") }
            json(conn, ["name": found.name, "subtitle": subtitle(found), "songs": found.trackIDs.compactMap { byID[$0] }.map(song)])
        case "/jam/control":
            guard method == "POST", let a = item("a"), ["toggle", "next", "prev"].contains(a) else { return respond(conn, 400, "Bad Request") }
            guard spaced(\.lastTap, 0.7) else { return respond(conn, 429, "Too Many Requests") }
            run(Command(action: a))
            json(conn, ["ok": true])
        case "/jam/play":
            guard method == "POST" else { return respond(conn, 400, "Bad Request") }
            let ids: [String], index: Int
            if item("kind") == "song" {
                guard let id = item("id"), byID[id] != nil else { return respond(conn, 400, "Bad Request") }
                ids = [id]; index = 0
            } else {
                ids = listed(item("kind"), item("id"))?.trackIDs.filter { byID[$0] != nil } ?? []
                guard !ids.isEmpty else { return respond(conn, 404, "Not Found") }
                index = item("song").flatMap { ids.firstIndex(of: $0) } ?? 0
            }
            guard spaced(\.lastTap, 0.7) else { return respond(conn, 429, "Too Many Requests") }
            run(Command(action: "play", ids: ids, index: index))
            json(conn, ["ok": true])
        case "/jam/add":
            guard method == "POST", let id = item("id"), byID[id] != nil else { return respond(conn, 400, "Bad Request") }
            // One song every few seconds per guest, so nobody floods the queue.
            guard spaced(\.lastAdd, 4) else { return respond(conn, 429, "Too Many Requests") }
            run(Command(action: "enqueue", ids: [id]))
            json(conn, ["ok": true])
        case let p where p.hasPrefix("/jam/file/"):
            // The song itself (3.3.9), so a friend can listen along on their own phone.
            let id = String(p.dropFirst(10)).filter { $0.isHexDigit }
            lock.lock(); let file = paths[id]; lock.unlock()
            guard let file, byID[id] != nil else { return respond(conn, 404, "Not Found") }
            let range = lines.dropFirst().first { $0.lowercased().hasPrefix("range:") }.map { $0.dropFirst(6).trimmingCharacters(in: .whitespaces) }
            sendFile(conn, file, type: Self.mime((file as NSString).pathExtension), range: range, headOnly: method == "HEAD")
        case let p where p.hasPrefix("/jam/art/"):
            let id = String(p.dropFirst(9)).filter { $0.isHexDigit }
            sendFile(conn, artDir.appendingPathComponent("\(id).jpg").path, type: "image/jpeg", range: nil, headOnly: false)
        default:
            respond(conn, 404, "Not Found")
        }
    }

    private static func mime(_ ext: String) -> String {
        switch ext.lowercased() {
        case "mp3": "audio/mpeg"
        case "m4a", "aac": "audio/mp4"
        case "mp4", "m4v": "video/mp4"
        case "mov": "video/quicktime"
        case "wav": "audio/wav"
        case "aif", "aiff": "audio/aiff"
        case "flac": "audio/flac"
        default: "application/octet-stream"
        }
    }

    private func respond(_ conn: NWConnection, _ code: Int, _ reason: String,
                         type: String = "text/plain", body: Data = Data(), cors: Bool = false, extra: String = "") {
        let allow = cors ? "Access-Control-Allow-Origin: *\r\n" : ""
        var out = Data("HTTP/1.1 \(code) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n\(allow)\(extra)Connection: close\r\n\r\n".utf8)
        out.append(body)
        conn.send(content: out, contentContext: .finalMessage, isComplete: true,
                  completion: .contentProcessed { _ in conn.cancel() })
    }

    private func sendFile(_ conn: NWConnection, _ path: String, type: String, range: String?, headOnly: Bool) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              let handle = FileHandle(forReadingAtPath: path) else {
            return respond(conn, 404, "Not Found")
        }
        var start: Int64 = 0, end = size - 1, partial = false
        if let range, range.hasPrefix("bytes="), size > 0 {
            let spec = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            if spec.count == 2 {
                if spec[0].isEmpty, let suffix = Int64(spec[1]) {
                    start = max(0, size - suffix)
                } else if let s = Int64(spec[0]) {
                    start = s
                    if let e = Int64(spec[1]) { end = min(e, size - 1) }
                }
                partial = true
            }
            if start > end || start >= size {
                try? handle.close()
                return respond(conn, 416, "Range Not Satisfiable")
            }
        }
        let length = max(0, end - start + 1)
        var head = "HTTP/1.1 \(partial ? "206 Partial Content" : "200 OK")\r\nContent-Type: \(type)\r\nContent-Length: \(length)\r\nAccept-Ranges: bytes\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n"
        if partial { head += "Content-Range: bytes \(start)-\(end)/\(size)\r\n" }
        head += "\r\n"
        try? handle.seek(toOffset: UInt64(start))
        conn.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] error in
            if error != nil || headOnly || length == 0 {
                try? handle.close()
                self?.finish(conn)
            } else {
                self?.pump(conn, handle, remaining: length)
            }
        })
    }

    private func pump(_ conn: NWConnection, _ handle: FileHandle, remaining: Int64) {
        let count = Int(min(remaining, 1024 * 1024))
        guard let chunk = try? handle.read(upToCount: count), !chunk.isEmpty else {
            try? handle.close()
            return finish(conn)
        }
        let left = remaining - Int64(chunk.count)
        conn.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error == nil, left > 0 {
                self?.pump(conn, handle, remaining: left)
            } else {
                try? handle.close()
                self?.finish(conn)
            }
        })
    }

    private func finish(_ conn: NWConnection) {
        conn.send(content: nil, contentContext: .finalMessage, isComplete: true,
                  completion: .contentProcessed { _ in conn.cancel() })
    }
}

