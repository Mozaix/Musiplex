import SwiftUI

/// The song over the whole window (4.4): click it in the player bar, on Home in Poster, or its cover in the queue,
/// the mini player or the notch. Esc or the arrow brings the page back.
struct FullPlayer: View {
    @Environment(AppModel.self) private var model
    @AppStorage("visualizer") private var visualizer = false

    var body: some View {
        let state = model.shownState
        let track = model.shownTrack
        HStack(spacing: 0) {
            StagePlayer(track: track, state: state, position: { model.shownPosition },
                        send: { $0 == "smart" ? model.smartShuffle() : model.send($0, value: $1) }, close: close, top: 10) {
                Group {
                    if model.onlineHere { OnlineRecord(live: model.online.live) }
                    else { RecordView(id: track?.id, playing: state.isPlaying) }
                }
                .aspectRatio(1, contentMode: .fit)
            } bar: {
                StageButton(symbol: "list.bullet", label: "Up next", on: model.showQueue) {
                    withAnimation(.easeOut(duration: 0.2)) { model.showQueue.toggle() }
                }
                StageButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Fill the whole screen, or go back to a window") {
                    NSApp.keyWindow?.toggleFullScreen(nil)
                }
            } buttons: {
                if !model.onlineHere {
                    Menu {
                        if let track { AddToPlaylistMenu(ids: [track.id]) }
                        PlayerMenuItems(state: state, track: track,
                                        send: { a, v, t in model.session.perform(Command(action: a, value: v, text: t)) },
                                        radio: { if let track { model.startRadio(song: track.id) } },
                                        share: { model.sharing = track },
                                        together: { model.showTogether = true },
                                        edit: { model.editing = track },
                                        visualizer: $visualizer)
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(state.sleepAt != nil || state.jam != nil ? Theme.accent : Theme.text)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("Sleep timer, speed, song radio, Listen Together and more")
                }
            } foot: {
                if visualizer, track != nil { VisualizerView(playing: state.isPlaying).frame(height: 36) }
                HStack(spacing: 10) {
                    Image(systemName: state.volume == 0 ? "speaker.slash.fill" : "speaker.fill")
                    Slider(value: Binding(get: { state.volume }, set: { model.send("volume", value: $0) })).controlSize(.small).tint(Theme.accent)
                    Image(systemName: "speaker.wave.3.fill")
                }
                .font(.footnote).foregroundStyle(Theme.dim)
                if model.onlineHere, let now = model.online.live.nowPlaying {
                    Text("Playing on \(now.device) · Musiplex Online").font(.caption).foregroundStyle(Theme.dim)
                } else if state.activeDevice != "mac" {
                    Text("Playing on \(model.server.name(of: state.activeDevice)) · this Mac is mirroring, muted").font(.caption).foregroundStyle(Theme.dim)
                }
            }
            if model.showQueue { QueuePanel() }
        }
        .background(GlowView(id: model.onlineHere ? model.online.live.localArtID : track?.id))
        .contentShape(Rectangle())           // clicks don't reach the page behind it
    }

    private func close() { model.showPlayer = false }
}
