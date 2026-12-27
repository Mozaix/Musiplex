import SwiftUI
import UniformTypeIdentifiers

/// Made for You: a mix per favourite genre, Discover Weekly, moods, Forgotten Favorites, and Blend.
struct MadeForYouView: View {
    @Environment(AppModel.self) private var model
    @State private var note = ""

    var body: some View {
        let mixes = model.library.mixes
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Made for You").pageTitle()
                Text("New every day from what you play. Discover Weekly changes on Mondays.")
                    .font(.callout).foregroundStyle(Theme.dim)
            }
            if mixes.isEmpty {
                Text("Play some music first: mixes appear once Musiplex knows what you like.")
                    .foregroundStyle(Theme.dim)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: MixSleeve.width + 20, maximum: MixSleeve.width + 80), spacing: 16)], alignment: .leading, spacing: 16) {
                    ForEach(Array(mixes.enumerated()), id: \.element.id) { i, mix in
                        MixCard(mix: mix, index: i) {
                            model.search = ""
                            model.route = .playlist(mix.id)
                        } play: {
                            if let list = model.library.forYou.first(where: { $0.id == mix.id }) { model.play(list.tracks) }
                        }
                    }
                }
            }
            blend
        }
    }

    private var blend: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Blend", systemImage: "person.2.fill").font(.title3.bold())
            Text("Swap taste files with a friend and get one playlist from both of you, made from the songs in your library. The file only has song names, artists and play counts.")
                .font(.callout).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button { shareTaste() } label: { Label("Share My Taste…", systemImage: "square.and.arrow.up") }
                    .buttonStyle(PillButton(filled: false))
                Button { blendWithFriend() } label: { Label("Blend With a Friend…", systemImage: "plus.circle") }
                    .buttonStyle(PillButton(filled: true))
            }
            if !note.isEmpty { Text(note).font(.caption).foregroundStyle(Theme.dim) }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func shareTaste() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Musiplex taste.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try model.blendExport().write(to: url); note = "Saved. Send it to your friend, and ask for theirs." }
        catch { note = "Couldn't save it there." }
    }

    private func blendWithFriend() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        if let name = model.blendImport(data) { note = "Made “\(name)” in your playlists." }
        else { note = "That isn't a Musiplex taste file, or you have none of the same music." }
    }
}

struct MixCard: View {
    let mix: Mix
    let index: Int
    let open: () -> Void
    let play: () -> Void
    @State private var hover = false

    var body: some View {
        VStack(spacing: 0) {
            Button(action: open) {
                MixSleeve(name: mix.name, line: mix.subtitle, artID: mix.trackIDs.first, index: index)
            }
            .buttonStyle(.plain)
            .overlay(alignment: .topLeading) {
                PlayCircle(size: 34, action: play).padding(10).opacity(hover ? 1 : 0).help("Play \(mix.name)")
            }
            .offset(y: hover ? -3 : 0)
            ShelfBoard(gap: 16)
        }
        .animation(.easeOut(duration: 0.18), value: hover)
        .onHover { hover = $0 }
    }
}
