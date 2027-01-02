import AppKit
import SwiftUI

extension Discover {
    /// Saves "Musiplex · Genre.csv" (Track name, Artist name, Album) to Downloads and
    /// shows it in Finder; TuneMyMusic and Soundiiz turn it into a Spotify playlist.
    @discardableResult
    func exportCSV(_ genre: String) -> URL? {
        guard let songs = lists[genre], !songs.isEmpty else { return nil }
        func field(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let rows = ["Track name,Artist name,Album"] + songs.map { [field($0.title), field($0.artist), field($0.album)].joined(separator: ",") }
        let safe = genre.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Musiplex · \(safe).csv")
        guard (try? rows.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)) != nil else { return nil }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return url
    }

    /// "Artist - Title" lines, for pasting into TuneMyMusic's "Free text" source.
    func copyText(_ genre: String) {
        let text = (lists[genre] ?? []).map { "\($0.artist) - \($0.title)" }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// The Discover list for one genre.
struct DiscoverSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let genre: String
    @State private var copied = false

    var body: some View {
        let discover = model.discover
        let songs = discover.lists[genre] ?? []
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Discover · \(genre)").font(.title2.bold())
                    Text("New songs like yours: more from artists you play, plus what's popular in \(genre). None of them are in your library.")
                        .font(.caption).foregroundStyle(Theme.dim)
                }
                Spacer()
                Button("Done") { discover.stopPreview(); dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 8) {
                Button { model.discoverGenre(genre) } label: {
                    Label(songs.isEmpty ? "Find Songs" : "Find Different Songs", systemImage: "sparkle.magnifyingglass")
                }
                .disabled(discover.working != nil)
                if discover.working == genre { ProgressView().controlSize(.small) }
                Spacer()
                if !songs.isEmpty {
                    Button { discover.exportCSV(genre) } label: { Label("Save CSV", systemImage: "square.and.arrow.down") }
                        .help("Saves the list to Downloads for TuneMyMusic or Soundiiz")
                    Button {
                        discover.copyText(genre)
                        copied = true
                    } label: { Label(copied ? "Copied" : "Copy List", systemImage: copied ? "checkmark" : "doc.on.doc") }
                    Button { NSWorkspace.shared.open(URL(string: "https://www.tunemymusic.com/transfer")!) } label: {
                        Label("Open TuneMyMusic", systemImage: "arrow.up.right.square")
                    }
                }
            }
            if !songs.isEmpty {
                Text("To make it a Spotify playlist with a free account: press **Copy List**, open TuneMyMusic, choose **Free text** as the source, paste, pick Spotify as the destination. (Or **Save CSV** and upload the file there or on Soundiiz.)")
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            if songs.isEmpty {
                Spacer()
                Text(discover.working == genre ? "Looking…" : "Press Find Songs. Only genre and artist names are sent, to Apple's free music search.")
                    .foregroundStyle(Theme.dim).frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(songs) { song in DiscoverRow(song: song) }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 640, height: 560)
        .background(Theme.panel)
        .onDisappear { discover.stopPreview() }
    }
}

private struct DiscoverRow: View {
    @Environment(AppModel.self) private var model
    let song: Discover.Song

    var body: some View {
        let discover = model.discover
        let isPlaying = discover.playing == song.id
        HStack(spacing: 10) {
            AsyncImage(url: song.artwork.flatMap(URL.init(string:))) { image in
                image.resizable().scaledToFill()
            } placeholder: { Theme.raised }
            .frame(width: 36, height: 36).clipShape(RoundedRectangle(cornerRadius: 5))
            Button {
                if !isPlaying, model.session.state.isPlaying { model.send("pause") }
                discover.togglePreview(song)
            } label: {
                Image(systemName: isPlaying ? "stop.circle.fill" : "play.circle.fill").font(.system(size: 20))
            }
            .buttonStyle(.plain).foregroundStyle(song.preview == nil ? Theme.dim : Theme.accent)
            .disabled(song.preview == nil)
            .help("Play a 30-second preview")
            VStack(alignment: .leading, spacing: 1) {
                Text(song.title).lineLimit(1)
                Text(song.artist).font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Spacer()
            Text(song.album).font(.caption).foregroundStyle(Theme.dim).lineLimit(1).frame(maxWidth: 180, alignment: .trailing)
            Button { if let url = Discover.spotifySearch(song) { NSWorkspace.shared.open(url) } } label: {
                Image(systemName: "arrow.up.right.square")
            }
            .buttonStyle(.plain).foregroundStyle(Theme.dim)
            .help("Find it on Spotify")
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(isPlaying ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
}
