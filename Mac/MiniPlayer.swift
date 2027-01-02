import AppKit
import SwiftUI

/// The small floating player: artwork, controls, and the queue on a side panel.
/// Opened from the player bar (it hides the big window); the expand button
/// brings the big window back.
struct MiniPlayerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var showQueue = false

    var body: some View {
        let state = model.shownState
        let track = model.shownTrack
        HStack(spacing: 0) {
            VStack(spacing: 14) {
                Group {
                    if model.onlineHere { OnlineRecord(live: model.online.live) }
                    else { RecordView(id: track?.id, playing: state.isPlaying) }
                }
                .frame(width: 236, height: 236)
                .onTapGesture { model.openPlayer(); model.showFullWindow(openWindow) }
                    .shadow(color: .black.opacity(0.5), radius: 18, y: 8)
                    .padding(.top, 30)

                VStack(spacing: 3) {
                    Text(track?.title ?? "Nothing playing").font(.system(size: 16, weight: .bold)).lineLimit(1)
                    Text(track?.artist ?? "Pick a song in Musiplex").font(.system(size: 12))
                        .foregroundStyle(Theme.text.opacity(0.75)).lineLimit(1)
                }
                .frame(maxWidth: .infinity)

                ScrubBar(duration: track?.duration ?? 0, position: { model.shownPosition },
                         onSeek: { model.send("seek", value: $0) }, playing: state.isPlaying)

                HStack(spacing: 0) {
                    small("shuffle", active: state.shuffle) { model.send("shuffle") }
                    small("sparkles", active: state.smart == true, help: "Smart Shuffle") { model.smartShuffle() }
                    Spacer()
                    big("backward.fill") { model.send("prev") }
                    Spacer()
                    Button { model.send("toggle") } label: {
                        Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .bold)).foregroundStyle(Theme.playInk)
                            .frame(width: 50, height: 50).background(Theme.play, in: Theme.round(50))
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    big("forward.fill") { model.send("next") }
                    Spacer()
                    small(state.repeatMode == .one ? "repeat.1" : "repeat", active: state.repeatMode != .off) { model.send("repeat") }
                }

                HStack {
                    small("arrow.up.left.and.arrow.down.right", active: false, help: "Open the full Musiplex window") {
                        model.showFullWindow(openWindow)
                    }
                    Spacer()
                    small("list.bullet", active: showQueue, help: showQueue ? "Hide the queue" : "Show the queue") {
                        withAnimation(.spring(duration: 0.3)) { showQueue.toggle() }
                    }
                }
                .padding(.bottom, 14)
            }
            .padding(.horizontal, 18)
            .frame(width: 272)

            if showQueue {
                QueuePanel()
                    .padding(.vertical, 8).padding(.trailing, 8)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .frame(height: 520)
        .foregroundStyle(Theme.text)
        .background(GlowView(id: model.onlineHere ? model.online.live.localArtID : state.currentID))
        .background(FloatingWindow())
    }

    private func small(_ name: String, active: Bool, help: String = "", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(active ? Theme.text : Theme.text.opacity(0.6))
                .frame(width: 32, height: 32)
                .background(active ? Theme.text.opacity(0.18) : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func big(_ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 20, weight: .semibold))
                .frame(width: 40, height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Keeps the mini player above other windows, on every Space.
private struct FloatingWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.level = .floating
            window.collectionBehavior.insert(.canJoinAllSpaces)
            window.isMovableByWindowBackground = true
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
