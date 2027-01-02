import ImageIO
import SwiftUI
import MediaPlayer

#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
extension NSImage {
    var cg: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }
}
extension Image {
    init(platform: PlatformImage) { self.init(nsImage: platform) }
}
#else
import UIKit
typealias PlatformImage = UIImage
extension UIImage {
    var cg: CGImage? { cgImage }
}
extension Image {
    init(platform: PlatformImage) { self.init(uiImage: platform) }
}
#endif

/// In-memory artwork cache in front of a platform-specific loader.
///
/// Covers are decoded off the main thread, at most 600 px, so drawing them never
/// stalls scrolling. The cache has a memory budget (by decoded size, not by count) and
/// is emptied when the system runs low on memory.
@MainActor
final class ArtCache {
    static let shared = ArtCache()
    var loader: @Sendable (String) async -> PlatformImage? = { _ in nil }
    private let cache = NSCache<NSString, PlatformImage>()
    private var tints: [String: Color] = [:]
    private var palettes: [String: [Color]] = [:]
    /// Covers that weren't there, and when we asked. Asked again after a while: a song that's
    /// new on the Mac, or a cover asked for while still connecting, shows up on its own.
    private var misses: [String: Date] = [:]
    /// Loads under way, so a cover shown in several places at once is read once.
    private var loading: [String: Task<PlatformImage?, Never>] = [:]
    static let retryNotification = Notification.Name("ArtCacheRetry")
    /// A song's cover was replaced (object: the song ID).
    static let changedNotification = Notification.Name("ArtCacheChanged")
    #if os(macOS)
    private var pressure: DispatchSourceMemoryPressure?
    #endif

    init() {
        cache.countLimit = 400
        #if os(macOS)
        cache.totalCostLimit = 64 << 20     // 64 MB of decoded covers
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { ArtCache.shared.purge() } }
        source.resume()
        pressure = source
        #else
        cache.totalCostLimit = 32 << 20     // 32 MB on iPhone and iPad
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ArtCache.shared.purge() }
        }
        #endif
    }

    /// Lets go of every cover in memory (they reload from disk when shown again).
    func purge() {
        cache.removeAllObjects()
        tints.removeAll()
        palettes.removeAll()
    }

    func cached(_ id: String) -> PlatformImage? { cache.object(forKey: id as NSString) }

    func image(_ id: String) async -> PlatformImage? {
        if let hit = cached(id) { return hit }
        if let missed = misses[id], Date().timeIntervalSince(missed) < 30 { return nil }
        if let running = loading[id] { return await running.value }
        let loader = self.loader
        let task = Task.detached(priority: .userInitiated) { await loader(id) }
        loading[id] = task
        let image = await task.value
        loading[id] = nil
        guard let image else {
            misses[id] = Date()
            return nil
        }
        let px = image.cg.map { $0.width * $0.height * 4 } ?? 300 * 300 * 4
        cache.setObject(image, forKey: id as NSString, cost: px)
        return image
    }

    /// Reads and fully decodes a cover on the calling (background) thread, shrunk to at most
    /// `max` pixels, so the main thread only has to draw it.
    nonisolated static func decode(_ source: CGImageSource?, max: Int = 600) -> PlatformImage? {
        guard let source else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        #if os(macOS)
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        #else
        return UIImage(cgImage: cg)
        #endif
    }

    nonisolated static func decode(file: URL) -> PlatformImage? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return decode(CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary))
    }

    nonisolated static func decode(data: Data) -> PlatformImage? {
        decode(CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary))
    }

    /// Forget the misses and let artwork showing a placeholder try again (after connecting,
    /// or when the Mac sends a new song list).
    func resetMisses() {
        misses.removeAll()
        NotificationCenter.default.post(name: Self.retryNotification, object: nil)
    }

    /// Two colours from a cover (its top-left and bottom-right), brightened enough to show on a
    /// dark menu bar: the menu bar icon and its popup card are drawn in this gradient.
    func palette(_ id: String?) async -> [Color]? {
        guard let id, let cg = await image(id)?.cg else { return nil }
        if let known = palettes[id] { return known }
        let colors = await Task.detached(priority: .utility) { () -> [Color]? in
            var px = [UInt8](repeating: 0, count: 16)
            let ok = px.withUnsafeMutableBytes { buf -> Bool in
                guard let ctx = CGContext(data: buf.baseAddress, width: 2, height: 2, bitsPerComponent: 8,
                                          bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                ctx.interpolationQuality = .medium
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 2, height: 2))
                return true
            }
            guard ok else { return nil }
            return [0, 12].map { i -> Color in
                var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0
                #if os(macOS)
                NSColor(red: CGFloat(px[i]) / 255, green: CGFloat(px[i + 1]) / 255, blue: CGFloat(px[i + 2]) / 255, alpha: 1)
                    .getHue(&h, saturation: &sat, brightness: &b, alpha: nil)
                #else
                UIColor(red: CGFloat(px[i]) / 255, green: CGFloat(px[i + 1]) / 255, blue: CGFloat(px[i + 2]) / 255, alpha: 1)
                    .getHue(&h, saturation: &sat, brightness: &b, alpha: nil)
                #endif
                return Color(hue: h, saturation: min(1, sat * 1.15), brightness: max(b, 0.72))
            }
        }.value
        if let colors {
            if palettes.count > 100 { palettes.removeAll() }
            palettes[id] = colors
        }
        return colors
    }

    /// Average colour of a track's artwork, used to tint backgrounds (worked out once per cover).
    func tint(_ id: String?) async -> Color {
        let fallback = Color(red: 0.36, green: 0.24, blue: 0.16)
        guard let id else { return fallback }
        if let known = tints[id] { return known }
        guard let cg = await image(id)?.cg else { return fallback }
        let color = await Task.detached(priority: .utility) { () -> Color? in
            var px = [UInt8](repeating: 0, count: 4)
            let ok = px.withUnsafeMutableBytes { buf -> Bool in
                guard let ctx = CGContext(data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                ctx.interpolationQuality = .medium
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                return true
            }
            return ok ? Color(red: Double(px[0]) / 255, green: Double(px[1]) / 255, blue: Double(px[2]) / 255) : nil
        }.value
        guard let color else { return fallback }
        if tints.count > 200 { tints.removeAll() }
        tints[id] = color
        return color
    }
}

struct ArtworkView: View {
    let id: String?
    var radius: CGFloat = 6
    @State private var image: PlatformImage?

    /// Round stays round; Poster's covers are square, and Studio's nearly.
    private var corner: CGFloat {
        guard radius < 40 else { return radius }
        return Theme.look == .poster ? 0 : Theme.look == .studio ? min(radius, 3) : radius
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                LinearGradient(colors: [Theme.text.opacity(0.13), Theme.text.opacity(0.06)],
                               startPoint: .top, endPoint: .bottom)
                if let image {
                    Image(platform: image).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: max(10, geo.size.width * 0.36), weight: .medium))
                        .foregroundStyle(Theme.text.opacity(0.3))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        }
        .aspectRatio(1, contentMode: .fit)
        .task(id: id) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: ArtCache.changedNotification)) { n in
            if n.object as? String == id { image = nil; Task { await load() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: ArtCache.retryNotification)) { _ in
            if image == nil { Task { await load() } }
        }
    }

    private func load() async {
        guard let id else { image = nil; return }
        image = ArtCache.shared.cached(id)
        if image == nil { image = await ArtCache.shared.image(id) }
    }
}

/// Once every so often, or (paused) just once. Unlike `.animation` it asks nothing of the screen in between.
struct Ticks: TimelineSchedule {
    let every: Double, paused: Bool
    func entries(from start: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        var n = 0
        return AnyIterator {
            defer { n += 1 }
            return paused && n > 0 ? nil : start.addingTimeInterval(Double(n) * every)
        }
    }
}

/// Seek bar that polls the playhead and lets you drag to seek.
struct ScrubBar: View {
    let duration: Double
    let position: () -> Double
    let onSeek: (Double) -> Void
    var showTimes = true
    /// When false the bar stops redrawing entirely (nothing is moving).
    var playing = true
    /// Seconds between moves.
    var every = 0.5
    /// A drag began or ended.
    var onDrag: (Bool) -> Void = { _ in }
    @State private var drag: Double?
    @State private var hover = false

    var body: some View {
        TimelineView(Ticks(every: every, paused: !playing)) { _ in
            let pos = drag ?? min(position(), max(duration, 0))
            let active = hover || drag != nil
            HStack(spacing: 10) {
                if showTimes {
                    Text(timeString(pos)).frame(width: 44, alignment: .trailing)
                }
                GeometryReader { geo in
                    let frac = duration > 0 ? CGFloat(min(max(pos / duration, 0), 1)) : 0
                    ZStack(alignment: .leading) {
                        if Theme.look == .studio {
                            MeterTicks().fill(Theme.edge)
                            MeterTicks().fill(Theme.accent).mask(alignment: .leading) { Rectangle().frame(width: max(0, geo.size.width * frac)) }
                        } else {
                            Capsule().fill(Theme.text.opacity(0.16))
                            Capsule().fill(active ? AnyShapeStyle(Theme.gradient) : AnyShapeStyle(Theme.accent))
                                .frame(width: max(0, geo.size.width * frac))
                        }
                        Circle().fill(Theme.look == .daylight ? Theme.accent : .white).frame(width: 12, height: 12)
                            .offset(x: geo.size.width * frac - 6)
                            .opacity(active ? 1 : 0)
                    }
                    .frame(height: Theme.look == .studio ? 12 : showTimes ? 4 : 6)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            guard duration > 0 else { return }
                            if drag == nil { onDrag(true) }
                            drag = Double(min(max(v.location.x / max(geo.size.width, 1), 0), 1)) * duration
                        }
                        .onEnded { _ in
                            if let drag { onSeek(drag); onDrag(false) }
                            drag = nil
                        })
                }
                .frame(height: showTimes ? 18 : 22)
                if showTimes {
                    Text(timeString(duration)).frame(width: 44, alignment: .leading)
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(Theme.dim)
        }
        .onHover { hover = $0 }
    }
}

/// Publishes the current track to the system (lock screen, media keys) and
/// routes system transport controls back into the session.
@MainActor
final class NowPlayingBridge {
    init(send: @escaping @MainActor (Command) -> Void) {
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: String) {
            command.addTarget { _ in
                // Media keys arrive on the main thread: act right away rather
                // than queueing another hop.
                if Thread.isMainThread {
                    MainActor.assumeIsolated { send(Command(action: action)) }
                } else {
                    DispatchQueue.main.async { MainActor.assumeIsolated { send(Command(action: action)) } }
                }
                return .success
            }
        }
        on(center.playCommand, "resume")
        on(center.pauseCommand, "pause")
        on(center.togglePlayPauseCommand, "toggle")
        on(center.nextTrackCommand, "next")
        on(center.previousTrackCommand, "prev")
        center.changePlaybackPositionCommand.addTarget { event in
            let t = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime ?? 0
            Task { @MainActor in send(Command(action: "seek", value: t)) }
            return .success
        }
    }

    func update(track: Track?, position: Double, playing: Bool) {
        let center = MPNowPlayingInfoCenter.default()
        guard let track else {
            center.nowPlayingInfo = nil
            #if os(macOS)
            center.playbackState = .stopped
            #endif
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: track.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
        ]
        if let image = ArtCache.shared.cached(track.id) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        center.nowPlayingInfo = info
        #if os(macOS)
        center.playbackState = playing ? .playing : .paused
        #endif
    }
}

/// Studio's progress bar: a row of thin ticks, like a level meter.
private struct MeterTicks: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path(), x = rect.minX
        while x < rect.maxX { p.addRect(CGRect(x: x, y: rect.minY, width: 2, height: rect.height)); x += 5 }
        return p
    }
}
