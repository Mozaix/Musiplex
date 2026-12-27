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
                Text("Made for You").font(.system(size: 26, weight: .bold))
                Text("New every day from what you play. Discover Weekly changes on Mondays.")
                    .font(.callout).foregroundStyle(Theme.dim)
            }
            if mixes.isEmpty {
                Text("Play some music first: mixes appear once Musiplex knows what you like.")
                    .foregroundStyle(Theme.dim)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 240), spacing: 16)], alignment: .leading, spacing: 16) {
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

    private static let palettes: [[Color]] = [
        [Color(red: 0.64, green: 0.54, blue: 1.0), Color(red: 1.0, green: 0.43, blue: 0.64)],
        [Color(red: 0.13, green: 0.8, blue: 0.6), Color(red: 0.1, green: 0.45, blue: 0.95)],
        [Color(red: 1.0, green: 0.62, blue: 0.2), Color(red: 0.95, green: 0.25, blue: 0.35)],
        [Color(red: 0.35, green: 0.3, blue: 0.95), Color(red: 0.1, green: 0.75, blue: 0.95)],
        [Color(red: 0.95, green: 0.35, blue: 0.75), Color(red: 0.55, green: 0.2, blue: 0.9)],
        [Color(red: 0.9, green: 0.55, blue: 0.08), Color(red: 0.15, green: 0.6, blue: 0.3)],
    ]

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: mix.symbol).font(.title2.weight(.bold))
                    Spacer()
                    Button(action: play) {
                        Image(systemName: "play.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(.black)
                            .frame(width: 34, height: 34).background(.white, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .opacity(hover ? 1 : 0.85)
                    .help("Play \(mix.name)")
                }
                Spacer(minLength: 18)
                Text(mix.name).font(.title3.weight(.heavy)).lineLimit(1)
                Text(mix.subtitle).font(.caption.weight(.semibold)).opacity(0.85).lineLimit(2)
            }
            .foregroundStyle(.white)
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .background(LinearGradient(colors: Self.palettes[index % Self.palettes.count], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.black.opacity(0.1)).allowsHitTesting(false))
            .scaleEffect(hover ? 1.02 : 1)
            .animation(.snappy(duration: 0.2), value: hover)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
