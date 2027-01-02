import SwiftUI

/// The current song over the whole window (4.4), on the Mac and the iPad: a big cover and the buttons on one
/// side, the lyrics in big type on the other. Held upright, or in a tall window, the lyrics go under the cover.
/// Without lyrics the cover gets the room. Click or tap the song in the player bar to open it.
struct StagePlayer<Cover: View, Bar: View, Buttons: View, Foot: View>: View {
    let track: Track?
    let state: SessionState
    let position: () -> Double
    let send: (String, Double?) -> Void
    let close: () -> Void
    /// Room above for the window's own buttons, or the status bar.
    var top: CGFloat = 0
    @ViewBuilder let cover: Cover
    /// Beside the lyrics button, at the top.
    @ViewBuilder let bar: Bar
    /// Beside the song's name.
    @ViewBuilder let buttons: Buttons
    /// Under the play buttons: where it plays, how loud.
    @ViewBuilder let foot: Foot
    @AppStorage("showLyrics") private var showLyrics = true
    /// How tall `foot` is: the iPad has more there than the Mac, and the cover makes room for it.
    @State private var footHeight: CGFloat = 40
    private var lyrics: LyricsStore { .shared }

    /// Why there are no words, once that's known.
    private var missing: String? {
        guard showLyrics, let track, lyrics.trackID == track.id else { return nil }
        switch lyrics.status {
        case .none: return "No lyrics for this song"
        case .offline: return "Lyrics load on Wi‑Fi"
        default: return nil
        }
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let sung = showLyrics && track != nil && missing == nil
            let across = size.width > size.height
            VStack(spacing: 0) {
                topBar.padding(.top, top).padding(.horizontal, 28)
                Group {
                    if sung, across {
                        let side = max(220, min(size.width * 0.36, size.height - top - 340 - footHeight))
                        HStack(spacing: size.width * 0.05) {
                            VStack(spacing: 20) {
                                Spacer(minLength: 0)
                                art(side)
                                name
                                controls
                                Spacer(minLength: 0)
                            }
                            .frame(width: max(side, 340))
                            words(min(max(size.width * 0.027, 25), 46))
                        }
                    } else if sung {
                        VStack(spacing: 18) {
                            HStack(spacing: 24) { art(min(size.width * 0.28, 230)); name }
                            words(min(max(size.width * 0.043, 25), 40))
                            controls
                        }
                        .padding(.top, 8)
                    } else {
                        let side = max(200, min(size.width * 0.62, size.height - top - 340 - footHeight, 720))
                        VStack(spacing: 22) {
                            Spacer(minLength: 0)
                            art(side)
                            name
                            controls
                            Spacer(minLength: 0)
                        }
                        .frame(width: min(max(side, 420), size.width - 56))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, across ? size.width * 0.05 : 36)
                .padding(.bottom, 24)
            }
        }
        .foregroundStyle(Theme.text)
        // The words also have to be looked up while the cover has their room.
        .task(id: showLyrics ? track?.id : nil) { if showLyrics { lyrics.load(track) } }
    }

    private var topBar: some View {
        HStack(spacing: 6) {
            Spacer()
            StageButton(symbol: "music.mic", label: showLyrics ? "Hide lyrics" : "Show lyrics", on: showLyrics) {
                withAnimation(.spring(duration: 0.4)) { showLyrics.toggle() }
            }
            bar
            StageButton(symbol: "chevron.down", label: "Close the full-screen player", action: close)
                .keyboardShortcut(.cancelAction)
        }
        .frame(height: 44)
    }

    private func art(_ side: CGFloat) -> some View {
        cover.frame(width: side, height: side).shadow(color: .black.opacity(0.4), radius: 26, y: 14)
    }

    private func words(_ size: CGFloat) -> some View {
        LyricsView(track: track, position: position, playing: state.isPlaying, onSeek: { send("seek", $0) }, fontSize: size)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var name: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(track?.title ?? "Nothing playing").pageTitle(28).lineLimit(2).minimumScaleFactor(0.7)
                Text(track?.artist ?? "").font(.title3).foregroundStyle(Theme.dim).lineLimit(1)
                if let track {
                    HStack(spacing: 6) {
                        QualityBadge(track: track)
                        if state.sleepAt != nil {
                            Label(PlayerMenuItems.sleepText(state), systemImage: "moon.zzz.fill")
                                .font(.caption2.weight(.semibold)).foregroundStyle(Theme.accent).lineLimit(1)
                        }
                        if let r = state.rate { Text(PlayerMenuItems.rateText(r)).font(.caption2.bold()).foregroundStyle(Theme.accent) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            buttons
        }
    }

    private var controls: some View {
        VStack(spacing: 14) {
            ScrubBar(duration: track?.duration ?? 0, position: position, onSeek: { send("seek", $0) }, playing: state.isPlaying)
            HStack(spacing: 10) {
                HStack(spacing: 0) {
                    control("shuffle", "Shuffle", 19, on: state.shuffle) { send("shuffle", nil) }
                    control("sparkles", "Smart Shuffle", 19, on: state.smart == true) { send("smart", nil) }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
                control("backward.fill", "Previous song", 26) { send("prev", nil) }
                Button { send("toggle", nil) } label: {
                    Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 26, weight: .bold)).foregroundStyle(Theme.playInk)
                        .frame(width: 66, height: 66).background(Theme.play, in: Theme.round(66))
                }
                .accessibilityLabel(state.isPlaying ? "Pause" : "Play")
                control("forward.fill", "Next song", 26) { send("next", nil) }
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    control(state.repeatMode == .one ? "repeat.1" : "repeat", "Repeat", 19, on: state.repeatMode != .off) { send("repeat", nil) }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            VStack(spacing: 14) { foot }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { footHeight = $0 }
            if let missing { Text(missing).font(.caption).foregroundStyle(Theme.dim) }
        }
        .frame(maxWidth: 560)
    }

    private func control(_ symbol: String, _ label: String, _ size: CGFloat, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold)).foregroundStyle(on ? Theme.accent : Theme.text)
                .frame(width: 46, height: 46).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
        #if os(macOS)
        .help(label)
        #endif
    }
}

/// A round button at the top of the full-screen player.
struct StageButton: View {
    let symbol: String, label: String
    var on = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(on ? Theme.accent : Theme.text)
                .frame(width: 42, height: 42).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
