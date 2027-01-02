#if os(macOS) || os(iOS)
import SwiftUI

/// One page of the feature walkthrough.
struct WalkthroughPage: Identifiable {
    var id: String { title }
    let symbol: String
    let title: String
    var isNew = false
    let text: String
    var points: [String] = []
}

/// A short tour of what Musiplex can do, shown once per release (so new features
/// don't go unnoticed) and any time from Help (Mac), the sidebar (iPhone) or the ? button (iPad).
enum Walkthrough {
    /// Bump when the tour changes enough to show it again.
    static let version = "4.6"
    private static let key = "walkthroughSeen"

    static var isDue: Bool { UserDefaults.standard.string(forKey: key) != version }
    /// Someone who saw an earlier tour gets only what's new; opened from the menu it's the whole tour.
    static func shown(_ pages: [WalkthroughPage]) -> [WalkthroughPage] {
        guard isDue, UserDefaults.standard.string(forKey: key) != nil else { return pages }
        return pages.filter(\.isNew)
    }
    static func markSeen() { UserDefaults.standard.set(version, forKey: key) }

    #if os(macOS)
    static let pages: [WalkthroughPage] = [
        WalkthroughPage(symbol: "musiplex", title: "Welcome to Musiplex",
                        text: "Your music library and player, and the server your iPhone, iPad, Android and Apple Watch play from. Here's a quick look around.",
                        points: ["Drag music onto the window, or use Import Files or Folder… (⌘O).",
                                 "Songs saved to Documents → Songs → Floaters show up by themselves. File them into playlists from Settings → Floating."]),
        WalkthroughPage(symbol: "musiplex", title: "New in 4.6", isNew: true,
                        text: "Play all your songs or one genre, and get new suggestions every day.",
                        points: ["Songs has Play and Shuffle at the top, and a row of genres: pick one to hear only that.",
                                 "Home suggests songs from your library, and new ones from the internet that you can hear for 30 seconds. Hide either one with Edit Home.",
                                 "All the Made for You mixes change every day, Discover too.",
                                 "Smart Shuffle (✨) has its own button, next to Shuffle.",
                                 "Click a line in the lyrics and the song goes there at once. More songs have lyrics that follow along.",
                                 "Play a song on one device and all your others show it: the last one to play leads.",
                                 "Search is the magnifying glass at the top (⌘F). It opens into the field, and covers, switches and numbers move more naturally too."]),
        WalkthroughPage(symbol: "sparkles", title: "For You",
                        text: "Musiplex learns what you play, on every device.",
                        points: ["Surprise (in the sidebar) picks the next song as it plays.",
                                 "Guess makes a list for this moment of the day.",
                                 "Settings → Your Taste shows your genres, songs you haven't played that fit them, and Discover for new songs that aren't in your library yet."]),
        WalkthroughPage(symbol: "hifispeaker.and.homepod.fill", title: "Play it anywhere",
                        text: "The speaker button in the player bar picks where music plays: this Mac, AirPods, Bluetooth or AirPlay speakers, or one of your phones.",
                        points: ["The list button shows Up Next.",
                                 "Playback → Crossfade blends one song into the next.",
                                 "The mini player button shrinks Musiplex to a small player that floats on top."]),
        WalkthroughPage(symbol: "slider.vertical.3", title: "Sound",
                        text: "Sound in the sidebar shapes how music sounds on this Mac. Each device keeps its own settings.",
                        points: ["A ten-band equalizer with presets such as Bass Boost, Vocal and Podcast.",
                                 "Volume Boost goes up to 250 %, with a limiter that keeps loud songs clean.",
                                 "One earbud quieter? The Left–Right Check finds out, and Fix It evens them out."]),
        WalkthroughPage(symbol: "rectangle.topthird.inset.filled", title: "The notch",
                        text: "Rest your pointer at the top of the screen to open it. Each tab is a small tool:",
                        points: ["Music: the song, controls and volume. Calendar: your Workload tasks.",
                                 "File Box & AirDrop: park files, drag them out later, or AirDrop them.",
                                 "Clipboard history, Notes, and Money (a currency converter).",
                                 "Settings: how long to hover before it opens, and hiding it when nothing plays."]),
        WalkthroughPage(symbol: "scope", title: "Focus mode",
                        text: "Block distracting websites, IP addresses and apps while you work, on this Mac, your other computers and your phone.",
                        points: ["Add sites and apps in the notch's Focus tab or Settings → Focus, then Turn On.",
                                 "Only the device that turned Focus on can turn it off, so you can't sneak around it from another one.",
                                 "Install the website blocker once in Settings → Focus (it asks for your Mac password)."]),
        WalkthroughPage(symbol: "menubar.rectangle", title: "Menu bar",
                        text: "The Musiplex icon in the menu bar has the song, the controls and quick switches.",
                        points: ["The cup keeps your screen awake while Musiplex is open.",
                                 "Open the notch or its settings, or hide the notch."]),
        WalkthroughPage(symbol: "iphone.gen3.radiowaves.left.and.right", title: "Your phone",
                        text: "Install Musiplex on your iPhone, iPad or Android phone. It finds this Mac by itself.",
                        points: ["At home it connects over Wi‑Fi. No Wi‑Fi? Bluetooth.",
                                 "Plugged into this Mac with a cable, iPhone and iPad connect over USB, no network needed.",
                                 "The first time, enter the pairing PIN from Settings → Server.",
                                 "Away from home: turn on Tailscale (Settings → Listen From Anywhere)."]),
        WalkthroughPage(symbol: "globe", title: "Musiplex Online",
                        text: "Your own always-on server, with sign-in, so your music is there from anywhere, even when this Mac is off.",
                        points: ["No server yet? Android Server, Linux Server and Windows Server, in the sidebar, show every step to make a device at home your server. Set up two and one covers for the other.",
                                 "Settings → Musiplex Online → Send My Library sends your songs there, and keeps sending new ones.",
                                 "Invite friends and family: each gets their own account and their own music."]),
        WalkthroughPage(symbol: "music.note.list", title: "Playlists everywhere",
                        text: "Playlists you make anywhere show up on every device.",
                        points: ["Every change is saved as a version. Settings → Playlist Versions shows what changed and lets you go back.",
                                 "Send playlists to the Music app, or export them for Spotify."]),
        WalkthroughPage(symbol: "checklist", title: "Workload",
                        text: "Workload, the school tasks app that comes with Musiplex, keeps its list on this Mac.",
                        points: ["The notch's Calendar tab shows what's due today and tomorrow.",
                                 "Link Toddle in Settings → Workload to bring your deadlines in.",
                                 "Tasks turn yellow, then red, as their due date gets close."]),
        WalkthroughPage(symbol: "checkmark.circle.fill", title: "You're all set",
                        text: "See this tour again any time from Help → Musiplex Walkthrough or Settings."),
    ]
    #else
    static func pages(device: String) -> [WalkthroughPage] {
        let phone = device == "iPhone"   // pages are in the sidebar there, in tabs on iPad
        return [
            WalkthroughPage(symbol: "musiplex", title: "Welcome to Musiplex",
                            text: "Your whole music library from your Mac, on this \(device). Here's a quick look around.",
                            points: ["It finds your Mac by itself: home Wi‑Fi, Bluetooth when there's no Wi‑Fi, or a USB cable to the Mac.",
                                     "Away from home, turn on Tailscale on both and it still connects.",
                                     "The pill at the top shows how you're connected. Tap it to pair or change Mac."]),
            WalkthroughPage(symbol: "musiplex", title: "New in 4.6", isNew: true,
                            text: "Play all your songs or one genre, and get new suggestions every day.",
                            points: ["Songs has Play and Shuffle at the top, and a row of genres: pick one to hear only that.",
                                     "Home suggests songs from your library, and new ones from the internet that you can hear for 30 seconds. Hide either one with Edit Home.",
                                     "All the Made for You mixes change every day, Discover too, even while your Mac is off.",
                                     "Smart Shuffle (✨) has its own button, next to Shuffle.",
                                     "Tap a line in the lyrics and the song goes there at once. More songs have lyrics that follow along.",
                                     "Play a song on one device and all your others show it: the last one to play leads.",
                                     "Search is the magnifying glass at the top. It opens into the field, and covers, switches and numbers move more naturally too."]),
            WalkthroughPage(symbol: "platter.filled.bottom.iphone", title: "StandBy",
                            text: phone ? "Charge your iPhone on its side, and Musiplex becomes a clock, a cover and your lyrics."
                                        : "A clock, the cover and your lyrics across the whole screen.",
                            points: [phone ? "Not charging? The StandBy button in the player, next to lyrics, and in the menu opens it too."
                                           : "Tap the StandBy button at the top, or in the player. It also opens by itself when your iPad charges and nobody touches it for a minute.",
                                     "Two sides, each with its own stack: swipe up or down on one for the clock, the calendar, notifications and more. Settings › StandBy picks what's in them."]),
            WalkthroughPage(symbol: phone ? "sidebar.left" : "rectangle.split.3x1.fill", title: "Finding your way",
                            text: phone ? "Everything is in the new sidebar. Tap the menu button at the top left, or swipe in from the left edge."
                                        : "The tabs at the top take you around.",
                            points: ["Library: songs, albums, playlists, and what's saved for offline.",
                                     "Tools: Sound, Focus and your playlist history."]),
            WalkthroughPage(symbol: "hifispeaker.and.homepod.fill", title: "Play it anywhere",
                            text: "Open the player and pick where music plays: this \(device), your Mac, or another device. The others become remotes.",
                            points: ["Swipe down on the player to shrink it.",
                                     "Up Next, shuffle, repeat and crossfade are all in the player."]),
            WalkthroughPage(symbol: "slider.vertical.3", title: "Sound",
                            text: "\(phone ? "Sound & EQ, in the sidebar," : "The Sound tab") shapes how music sounds on this \(device). Each device keeps its own settings.",
                            points: ["A ten-band equalizer with presets such as Bass Boost, Vocal and Podcast.",
                                     "Volume Boost goes up to 250 %, with a limiter that keeps loud songs clean.",
                                     "One earbud quieter? The Left–Right Check finds out, and Fix It evens them out."]),
            WalkthroughPage(symbol: "arrow.down.circle.fill", title: "Take it offline",
                            text: "Tap the arrow next to a song, album or playlist to keep it on this \(device).",
                            points: ["Download Everything grabs your whole library.",
                                     "\(phone ? "Offline, in the sidebar," : "The Downloaded tab") shows what's here, and plays without your Mac.",
                                     "Covers come along, so offline songs still look right."]),
            WalkthroughPage(symbol: "tray.and.arrow.down.fill", title: "Floaters",
                            text: "Put songs in Files › On My \(device) › Musiplex › Floaters, or download them in the Browser.",
                            points: ["On Wi‑Fi they're sent to your Mac and join your library on every device.",
                                     "They stay on this \(device) for offline, without a second copy.",
                                     "Floaters, in \(phone ? "the sidebar" : "the tabs"), shows what's on its way and the Mac's Floating songs."]),
            WalkthroughPage(symbol: "globe", title: "Musiplex Online",
                            text: "Your own server online, so your music is here from anywhere, without your Mac.",
                            points: [phone ? "Open the menu and tap Musiplex Online, then sign in." : "Tap the cloud button at the top, then sign in.",
                                     "No server yet? The server guides\(phone ? ", in the menu," : ", at the top,") show every step to make a device at home your server. Set up two and one covers for the other.",
                                     "Got an invite code? Turn on \"I have an invite code\" to make your own account.",
                                     "Sign Out goes back to your Mac at home. Downloads stay."]),
            WalkthroughPage(symbol: "music.note.list", title: "Playlists and history",
                            text: "Make and edit playlists here and they show up on every device.",
                            points: ["History lists every change (1.1, 1.2, …) and lets you go back.",
                                     "Surprise picks songs as it plays, and Guess makes a list for this time of day."]),
            WalkthroughPage(symbol: "scope", title: "Focus mode",
                            text: "Focus blocks distracting websites and apps on your computers, and apps on this \(device).",
                            points: ["Turn it on from any device. Only the device that turned it on can turn it off.",
                                     "To block apps on this \(device), follow the Shortcuts steps in Focus once."]),
            WalkthroughPage(symbol: "mic.fill", title: "Siri and Shortcuts",
                            text: "Say “Play something on Musiplex”, “Play music on Musiplex” or “Stop Musiplex”.",
                            points: ["The same actions are in the Shortcuts app.",
                                     "With an Apple Watch, Musiplex on the watch is a remote for whatever's playing."]),
            WalkthroughPage(symbol: "checkmark.circle.fill", title: "You're all set",
                            text: phone ? "See this tour again any time: Walkthrough, at the bottom of the sidebar."
                                        : "See this tour again any time with the ? button at the top."),
        ]
    }
    #endif
}

struct WalkthroughView: View {
    let pages: [WalkthroughPage]
    let done: () -> Void
    @State private var index = 0
    /// Before the tour, on a device where nobody has picked a look yet.
    @State private var picking = Looks.shared.isDue

    var body: some View {
        Group {
            if picking { LookWelcome { if pages.isEmpty { finish() } else { withAnimation { picking = false } } } } else { tour }
        }
        .foregroundStyle(Theme.text)
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(Theme.scheme)
    }

    private var tour: some View {
        VStack(spacing: 0) {
            HStack {
                Text(pages.count > 1 ? "\(index + 1) of \(pages.count)" : "What's new in \(Walkthrough.version)").font(.caption.weight(.semibold)).foregroundStyle(Theme.dim)
                Spacer()
                if index < pages.count - 1 {
                    Button("Skip", action: finish).buttonStyle(.plain).foregroundStyle(Theme.dim)
                }
            }
            .padding(.horizontal, 24).padding(.top, 18)

            #if os(iOS)
            TabView(selection: $index) {
                ForEach(pages.indices, id: \.self) { i in
                    ScrollView { pageView(pages[i]) }.tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            #else
            pageView(pages[index])
                .id(index)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .opacity))
                .frame(maxHeight: .infinity)
            #endif

            HStack(spacing: 6) {
                ForEach(pages.count > 1 ? Array(pages.indices) : [], id: \.self) { i in
                    Circle().fill(i == index ? Theme.text : Theme.text.opacity(0.25)).frame(width: 6, height: 6)
                }
            }
            .padding(.bottom, 16)

            HStack {
                if index > 0 {
                    Button("Back") { withAnimation { index -= 1 } }
                        .buttonStyle(.plain).foregroundStyle(Theme.dim)
                }
                Spacer()
                Button {
                    if index < pages.count - 1 { withAnimation { index += 1 } } else { finish() }
                } label: {
                    Text(index < pages.count - 1 ? "Next" : "Done")
                        .font(.headline).foregroundStyle(Theme.ink)
                        .padding(.horizontal, 28).padding(.vertical, 11)
                        .background(Theme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24).padding(.bottom, 22)
        }
    }

    private func pageView(_ page: WalkthroughPage) -> some View {
        VStack(spacing: 16) {
            Group {
                if page.symbol == "musiplex" {
                    LogoMark(size: 76)
                } else {
                    Image(systemName: page.symbol).font(.system(size: 54, weight: .semibold)).foregroundStyle(Theme.gradient)
                }
            }
            .padding(.top, 20)
            HStack(spacing: 8) {
                Text(page.title).font(.title.bold())
                if page.isNew {
                    Text("NEW").font(.caption2.weight(.heavy))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Theme.accent, in: Capsule()).foregroundStyle(Theme.ink)
                }
            }
            .multilineTextAlignment(.center)
            Text(page.text).font(.body).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if !page.points.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(page.points, id: \.self) { point in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).font(.callout)
                            Text(point).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.text.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }

    private func finish() {
        Walkthrough.markSeen()
        done()
    }
}
#endif
