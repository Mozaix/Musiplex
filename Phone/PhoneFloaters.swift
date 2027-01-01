import Foundation
import Observation
import UIKit

/// This device's Floaters folder (Files → On My iPhone → Musiplex → Floaters), like the
/// Mac's Documents › Songs › Floaters. Songs put there (from Files, AirDrop or the built-in
/// browser) are sent to the Mac's Floaters, so they join the library on every device and
/// sit in its Floating list. Once the Mac lists a song, the file moves into this device's
/// downloads, so it still plays offline and isn't stored twice.
@MainActor @Observable
final class PhoneFloaters: NSObject {
    static let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Floaters", isDirectory: true)
    static let audio: Set<String> = ["mp3", "m4a", "mp4", "m4v", "aac", "wav", "aif", "aiff", "flac", "mov", "caf"]

    enum Status: Equatable { case waiting, sending(Double), sent, failed }

    struct Item: Identifiable, Equatable {
        var id: String { name }
        let name: String
        let size: Int64
        var status: Status
    }

    /// Songs in the folder, oldest first (the order they're sent in).
    private(set) var items: [Item] = []

    /// Where to send a file (nil while the Mac can't be reached over Wi‑Fi). Set by PhoneModel.
    @ObservationIgnored var uploadURL: ((String) -> URL?)?
    /// Takes a sent file into downloads once the Mac lists its song; false if it doesn't yet.
    @ObservationIgnored var adopt: ((String, URL) -> Bool)?

    /// "name|size" → the song ID the Mac gave it (sent, waiting to show up in the library).
    @ObservationIgnored private var sent: [String: String] =
        UserDefaults.standard.dictionary(forKey: "floatersSent") as? [String: String] ?? [:]
    @ObservationIgnored private var current: URLSessionUploadTask?
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var progressWatch: NSKeyValueObservation?
    @ObservationIgnored private var recheck: Task<Void, Never>?

    override init() {
        super.init()
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        watch()
        scan()
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scan() }
        }
    }

    var pending: Int { items.count }

    private static func key(_ name: String, _ size: Int64) -> String { "\(name)|\(size)" }

    /// Reads the folder again, takes in whatever the Mac now lists, and sends the next song.
    func scan() {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.fileSizeKey, .creationDateKey],
                                                options: [.skipsHiddenFiles])) ?? []
        let files = urls.filter { Self.audio.contains($0.pathExtension.lowercased()) }
            .map { url -> (URL, Int64, Date) in
                let v = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
                return (url, Int64(v?.fileSize ?? 0), v?.creationDate ?? .distantPast)
            }
            .sorted { $0.2 < $1.2 }
        let old = Dictionary(items.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        items = files.map { url, size, _ in
            let name = url.lastPathComponent
            if sent[Self.key(name, size)] != nil { return Item(name: name, size: size, status: .sent) }
            if let prior = old[name], prior.size == size, prior.status != .sent { return prior }
            return Item(name: name, size: size, status: .waiting)
        }
        // Forget sent records whose file is gone (taken in, or deleted in Files).
        let present = Set(items.map { Self.key($0.name, $0.size) })
        let stale = sent.keys.filter { !present.contains($0) }
        if !stale.isEmpty { stale.forEach { sent[$0] = nil }; saveSent() }
        takeIn()
        pump()
    }

    /// Moves sent songs the Mac now lists into downloads.
    func takeIn() {
        guard let adopt else { return }
        var changed = false
        for item in items where item.status == .sent {
            let key = Self.key(item.name, item.size)
            guard let id = sent[key] else { continue }
            if adopt(id, Self.folder.appendingPathComponent(item.name)) {
                sent[key] = nil
                items.removeAll { $0.name == item.name }
                changed = true
            }
        }
        if changed { saveSent() }
    }

    /// Tries failed songs again (the Mac came back, or you tapped Retry).
    func retry() {
        for i in items.indices where items[i].status == .failed { items[i].status = .waiting }
        pump()
    }

    /// Sends the next waiting song, one at a time.
    func pump() {
        guard current == nil, let index = items.firstIndex(where: { $0.status == .waiting }) else { return }
        let item = items[index]
        guard let url = uploadURL?(item.name) else {
            // Not on Wi‑Fi with the Mac yet: look again in a while.
            if recheck == nil {
                recheck = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(15))
                    self?.recheck = nil
                    if UIApplication.shared.applicationState == .active { self?.pump() }
                }
            }
            return
        }
        let file = Self.folder.appendingPathComponent(item.name)
        var request = ServerKey.request(url)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60
        set(item.name, .sending(0))
        if backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "musiplex.floaters") { [weak self] in
                MainActor.assumeIsolated {
                    self?.current?.cancel()
                    self?.endBackground()
                }
            }
        }
        let task = URLSession.shared.uploadTask(with: request, fromFile: file) { [weak self] data, response, error in
            let id = (response as? HTTPURLResponse)?.statusCode == 200
                ? (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["id"] as? String) : nil
            Task { @MainActor in self?.finished(item, id: id) }
        }
        progressWatch = task.progress.observe(\.fractionCompleted) { [weak self] p, _ in
            let value = p.fractionCompleted
            Task { @MainActor in
                guard let self, case .sending(let old)? = self.items.first(where: { $0.name == item.name })?.status,
                      value - old > 0.02 || value >= 1 else { return }
                self.set(item.name, .sending(value))
            }
        }
        current = task
        task.resume()
    }

    private func finished(_ item: Item, id: String?) {
        current = nil
        progressWatch = nil
        if let id {
            sent[Self.key(item.name, item.size)] = id
            saveSent()
            set(item.name, .sent)
            takeIn()
        } else {
            set(item.name, .failed)
        }
        if items.contains(where: { $0.status == .waiting }) {
            pump()
        } else {
            endBackground()
        }
    }

    private func set(_ name: String, _ status: Status) {
        if let i = items.firstIndex(where: { $0.name == name }) { items[i].status = status }
    }

    private func saveSent() { UserDefaults.standard.set(sent, forKey: "floatersSent") }

    private func endBackground() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// New files arrive in pieces (AirDrop, Files, downloads): look once things settle.
    private func watch() {
        let fd = open(Self.folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.debounce?.cancel()
                self?.debounce = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { return }
                    self?.scan()
                }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    /// Opens the folder in the Files app.
    static func openInFiles() {
        if let url = URL(string: "shareddocuments://" + folder.path) { UIApplication.shared.open(url) }
    }

    /// Where the built-in browser saves a download: music to Floaters, anything else to Downloads.
    static func destination(for suggested: String) -> URL {
        let fm = FileManager.default
        let clean = (suggested as NSString).lastPathComponent
            .components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n")).joined(separator: " ")
        let name = clean.isEmpty ? "Download" : clean
        let isMusic = audio.contains((name as NSString).pathExtension.lowercased())
        let dir = isMusic ? folder : fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Downloads", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var target = dir.appendingPathComponent(name)
        var n = 1
        while fm.fileExists(atPath: target.path) {
            target = dir.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
            n += 1
        }
        return target
    }
}
