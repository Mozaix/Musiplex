import SwiftUI

struct PlayerBar: View {
    @Environment(AppModel.self) private var model
    @State private var showDevices = false
    @AppStorage("visualizer") private var visualizer = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let live = model.online.live
        if live.attached, live.nowPlaying != nil {
            OnlinePlayerBar(live: live)          // your phone's song, moved into the player bar (3.3.8)
        } else {
            localBar
        }
    }

    @ViewBuilder private var localBar: some View {
        let session = model.session
        let state = session.state
        let track = model.currentTrack
        VStack(spacing: 0) {
        // What your phone (or another device) is playing through Musiplex Online (3.3.8), while
        // this Mac isn't playing anything itself.
        if !state.isPlaying, let now = model.online.live.nowPlaying, model.online.live.hiddenSong != now.song.id {
            OnlineLiveStrip(live: model.online.live)
        }
        HStack(spacing: 16) {
            // Now playing
            // Click the song and it fills the window, with its lyrics (4.4). The queue is the list button's.
            Button { model.openPlayer() } label: {
                HStack(spacing: 12) {
                    RecordView(id: track?.id, playing: state.isPlaying, small: true).frame(width: 62, height: 62)
                    VStack(alignment: .leading, spacing: 3) {
                        MorphText(track?.title ?? "Nothing playing").font(.callout.weight(.semibold)).lineLimit(1)
                        MorphText(track?.artist ?? "Pick a song to start").font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
                        if let track {
                            HStack(spacing: 6) {
                                QualityBadge(track: track)
                                if state.sleepAt != nil {
                                    Label(PlayerMenuItems.sleepText(state), systemImage: "moon.zzz.fill")
                                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent).lineLimit(1)
                                }
                                if let r = state.rate { Text(PlayerMenuItems.rateText(r)).font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.accent) }
                            }
                        }
                    }
                    if visualizer, track != nil {
                        VisualizerView(playing: state.isPlaying, bars: 14).frame(width: 70, height: 30)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Full screen, with lyrics")
            .frame(maxWidth: .infinity, alignment: .leading)

            // Transport
            VStack(spacing: 4) {
                HStack(spacing: 22) {
                    HStack(spacing: 14) {
                        icon("shuffle", active: state.shuffle) { model.send("shuffle") }
                            .help(state.shuffle ? "Turn Shuffle off" : "Shuffle").accessibilityLabel("Shuffle")
                        icon("sparkles", active: state.smart == true) { model.smartShuffle() }
                            .help(state.smart == true ? "Turn Smart Shuffle off" : "Smart Shuffle: every few songs it adds one that fits")
                            .accessibilityLabel("Smart Shuffle")
                    }
                    icon("backward.fill") { model.send("prev") }
                    Button { model.send("toggle") } label: {
                        SwapIcon(state.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Theme.playInk)
                            .frame(width: 36, height: 36)
                            .background(Theme.play, in: Theme.round(36))
                    }
                    .buttonStyle(.plain)
                    icon("forward.fill") { model.send("next") }
                    HStack(spacing: 14) {
                        icon(state.repeatMode == .one ? "repeat.1" : "repeat", active: state.repeatMode != .off) {
                            model.send("repeat")
                        }
                        icon("sparkles") {}.hidden().accessibilityHidden(true)           // Play stays in the middle
                    }
                }
                ScrubBar(duration: track?.duration ?? 0, position: { session.livePosition },
                         onSeek: { model.send("seek", value: $0) }, playing: state.isPlaying)
            }
            .frame(maxWidth: 560)
            .layoutPriority(1)

            // Extras
            HStack(spacing: 14) {
                icon("list.bullet", active: model.showQueue) {
                    withAnimation(.easeOut(duration: 0.2)) { model.showQueue.toggle() }
                }
                .arcTarget()
                Menu {
                    if let track { AddToPlaylistMenu(ids: [track.id]) }     // 3.3.8
                    PlayerMenuItems(state: state, track: track,
                                    send: { a, v, t in model.session.perform(Command(action: a, value: v, text: t)) },
                                    radio: { if let track { model.startRadio(song: track.id) } },
                                    share: { model.sharing = track },
                                    together: { model.showTogether = true },
                                    edit: { model.editing = track },
                                    visualizer: $visualizer)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(state.sleepAt != nil || state.jam != nil ? Theme.accent : Theme.dim)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Sleep timer, speed, song radio, Listen Together and more")
                icon("pip.enter") { model.showMiniPlayer(openWindow) }
                    .help("Mini player: hide this window and show a small floating player")
                Button { showDevices.toggle() } label: {
                    Image(systemName: state.activeDevice == "mac" ? "hifispeaker.and.homepod" : "iphone.radiowaves.left.and.right")
                        .foregroundStyle(model.server.listeners.isEmpty ? Theme.dim : Theme.accent)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showDevices, arrowEdge: .top) { devicePicker }
                SwapIcon(state.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .foregroundStyle(Theme.dim).frame(width: 20)
                Slider(value: Binding(get: { state.volume }, set: { model.send("volume", value: $0) }))
                    .controlSize(.small)
                    .tint(Theme.accent)
                    .frame(width: 100)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.leading, 10).padding(.trailing, 20)
        .frame(height: 80)
        .side(.top, Theme.look == .glass ? 40 : 26)
        .padding(.horizontal, Theme.floats ? 5 : 0).padding(.vertical, Theme.floats ? 6 : 0)
        .overlay(alignment: .top) {
            if state.activeDevice != "mac" {
                Text("Playing on \(model.server.name(of: state.activeDevice)) · this Mac is mirroring, muted")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(Theme.accent, in: Capsule())
                    .foregroundStyle(Theme.ink)
                    .offset(y: -2)
            }
        }
        }
    }

    private func icon(_ name: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SwapIcon(name)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(active ? Theme.accent : Theme.dim)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var devicePicker: some View {
        let active = model.session.state.activeDevice
        return VStack(alignment: .leading, spacing: 6) {
            Text("Listen on").font(.headline).padding(.bottom, 4)
            deviceRow("This Mac", "laptopcomputer", selected: active == "mac") { model.send("device", text: "mac") }
            ForEach(model.server.listeners) { phone in
                deviceRow(phone.name, phone.info.symbol, selected: active == phone.deviceID) {
                    model.send("device", text: phone.deviceID)
                }
            }
            if model.server.listeners.isEmpty {
                Text("No iPhone or iPad connected").font(.caption).foregroundStyle(Theme.dim)
            }
            if model.online.account != nil {
                Divider().padding(.vertical, 4)
                let live = model.online.live
                if live.split {
                    Button { live.join() } label: {
                        Label("Join your other devices", systemImage: "link")
                    }
                    .buttonStyle(.plain)
                    Text("Split: what your phone plays through Musiplex Online doesn't show here, until you join again or open Musiplex again.")
                        .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                } else {
                    Button { live.leave() } label: {
                        Label("Split from your other devices", systemImage: "rectangle.split.2x1")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.dim)
                }
            }
        }
        .padding(16)
        .frame(width: 240, alignment: .leading)
    }

    private func deviceRow(_ name: String, _ symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 22)
                Text(name).lineLimit(1)
                Spacer()
                if selected { Image(systemName: "speaker.wave.2.fill").font(.caption) }
            }
            .foregroundStyle(selected ? Theme.accent : Theme.text)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A thin row above the player bar: the song another device is playing through Musiplex Online,
/// where, and buttons that act on it. Click it to move the song into the player bar; × hides it.
struct OnlineLiveStrip: View {
    let live: OnlineLive

    var body: some View {
        if let now = live.nowPlaying {
            HStack(spacing: 10) {
                Button { withAnimation(.snappy(duration: 0.25)) { live.attached = true } } label: {
                HStack(spacing: 10) {
                OnlineCover(live: live, size: 28, radius: 4)
                VStack(alignment: .leading, spacing: 1) {
                    Text(now.song.artist.isEmpty ? now.song.title : "\(now.song.title) · \(now.song.artist)")
                        .font(.caption.weight(.semibold)).lineLimit(1)
                    Text("\(live.isPlaying ? "Playing" : "Paused") on \(now.device) · Musiplex Online")
                        .font(.caption2).foregroundStyle(Theme.dim).lineLimit(1)
                }
                Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show it in the player bar, and pick where it plays")
                button("backward.fill", "Previous song") { live.send("prev") }
                button(live.isPlaying ? "pause.fill" : "play.fill", live.isPlaying ? "Pause on \(now.device)" : "Play on \(now.device)") {
                    live.send("toggle")
                }
                button("forward.fill", "Next song") { live.send("next") }
                button("xmark", "Hide (\(now.device) keeps playing)") {
                    withAnimation(.snappy(duration: 0.25)) { live.hiddenSong = live.state?.currentID }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(Theme.accent.opacity(0.12))
        }
    }

    private func button(_ name: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 12, weight: .semibold)).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// The player bar, showing the song your phone (or another device) plays through Musiplex Online:
/// its buttons act on that music, the speaker button picks where it plays (this Mac or your phone),
/// and Split disconnects this Mac from your other devices.
struct OnlinePlayerBar: View {
    @Environment(AppModel.self) private var model
    let live: OnlineLive
    @State private var showDevices = false

    var body: some View {
        if let now = live.nowPlaying {
            HStack(spacing: 16) {
                Button { model.openPlayer() } label: { HStack(spacing: 12) {
                    OnlineRecord(live: live, small: true).frame(width: 62, height: 62)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(now.song.title).font(.callout.weight(.semibold)).lineLimit(1)
                        Text(now.song.artist).font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
                        Label("\(live.isPlaying ? "Playing" : "Paused") on \(now.device)", systemImage: "dot.radiowaves.left.and.right")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent).lineLimit(1)
                    }
                }.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help("Full screen, with lyrics")
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(spacing: 4) {
                    HStack(spacing: 22) {
                        icon("backward.fill", "Previous song") { live.send("prev") }
                        Button { live.send("toggle") } label: {
                            SwapIcon(live.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.playInk)
                                .frame(width: 36, height: 36).background(Theme.play, in: Theme.round(36))
                        }
                        .buttonStyle(.plain)
                        icon("forward.fill", "Next song") { live.send("next") }
                    }
                    ScrubBar(duration: now.song.duration, position: { live.livePosition },
                             onSeek: { live.send("seek", value: $0) }, playing: live.isPlaying)
                }
                .frame(maxWidth: 560)
                .layoutPriority(1)

                HStack(spacing: 14) {
                    Button { showDevices.toggle() } label: {
                        Image(systemName: live.isAudibleHere ? "laptopcomputer" : "iphone.radiowaves.left.and.right")
                            .foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                    .help("Pick where it plays")
                    .popover(isPresented: $showDevices, arrowEdge: .top) { picker }
                    // The volume where it plays (this Mac, or your phone: under the phone's own volume).
                    Image(systemName: (live.state?.volume ?? 0.8) == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .foregroundStyle(Theme.dim).frame(width: 20)
                    Slider(value: Binding(get: { live.state?.volume ?? 0.8 }, set: { live.setVolume($0) }))
                        .controlSize(.small).tint(Theme.accent).frame(width: 90)
                    Button { withAnimation(.snappy(duration: 0.25)) { live.leave() } } label: {
                        Label("Split", systemImage: "rectangle.split.2x1")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.dim)
                    .help("Split: this Mac and \(now.device == "this Mac" ? "your other devices" : now.device) each play their own music")
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.leading, 10).padding(.trailing, 20)
            .frame(height: 80)
            .side(.top, Theme.look == .glass ? 40 : 26)
            .padding(.horizontal, Theme.floats ? 5 : 0).padding(.vertical, Theme.floats ? 6 : 0)
        }
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Play on").font(.headline).padding(.bottom, 4)
            if live.canPlay {
                row("This Mac", "laptopcomputer", selected: live.isAudibleHere) { live.play(on: live.deviceID) }
            }
            ForEach(live.others) { d in
                row(d.name, d.symbol, selected: live.state?.activeDevice == d.id) { live.play(on: d.id) }
            }
            if !live.canPlay {
                Text("Update your Musiplex Online server to play it on this Mac.")
                    .font(.caption).foregroundStyle(Theme.dim).frame(width: 220, alignment: .leading)
            }
        }
        .padding(14)
        .frame(minWidth: 240)
    }

    private func row(_ name: String, _ symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 22)
                Text(name).lineLimit(1)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
            }
            .padding(.vertical, 6).padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func icon(_ name: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.dim)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// The cover of the song your phone plays: this Mac's own copy when the song is in your library,
/// else fetched once from the server (and kept, 3.3.8).
/// The cover of the song that's shown: the Mac's own, or the online session's.
struct ShownCover: View {
    @Environment(AppModel.self) private var model
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        if model.onlineHere {
            OnlineCover(live: model.online.live, size: size, radius: radius)
        } else {
            ArtworkView(id: model.currentTrack?.id, radius: radius).frame(width: size, height: size)
        }
    }
}

/// The record for a song another device plays: it turns when the cover is on this Mac.
struct OnlineRecord: View {
    let live: OnlineLive
    var small = false

    var body: some View {
        if let id = live.localArtID {
            RecordView(id: id, playing: live.isPlaying, small: small)
        } else {
            let cover = AsyncImage(url: live.artURL) { $0.resizable().scaledToFill() } placeholder: { Theme.panel }
            if Theme.look == .shelf { Disc { cover } }
            else { cover.clipShape(RoundedRectangle(cornerRadius: small && Theme.look == .glass ? 400 : small ? min(Theme.cover, 8) : Theme.cover * 1.4, style: .continuous)) }
        }
    }
}

struct OnlineCover: View {
    let live: OnlineLive
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        Group {
            if let id = live.localArtID {
                ArtworkView(id: id, radius: radius)
            } else {
                AsyncImage(url: live.artURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Image(systemName: "music.note").foregroundStyle(Theme.dim)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.raised)
                }
                .clipShape(RoundedRectangle(cornerRadius: radius))
            }
        }
        .frame(width: size, height: size)
    }
}
