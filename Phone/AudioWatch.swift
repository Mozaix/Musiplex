import AVFoundation
import UIKit

/// Phone calls, Siri, alarms, and headphones or the car coming and going (4.4.1).
///
/// A call takes the sound away from every app. Before, Musiplex didn't listen for that: it pressed Play again
/// during the call, stayed silent after it, and iOS then closed the silent app. Now the music stops for the call
/// and goes on after it. A car (or AirPods) also switches to its call mode and back, which used to look like a
/// new speaker and paused the music.
@MainActor
final class AudioWatch {
    /// Something else has the sound.
    private(set) var busy = false
    /// The music plays out loud on this device.
    var playsHere: () -> Bool = { false }
    /// Nothing may play here (true), or it may again.
    var hold: (Bool) -> Void = { _ in }
    var pause: () -> Void = {}
    var resume: () -> Void = {}
    /// iOS restarted its sound system: every player has to start over.
    var restart: () -> Void = {}

    private var on = false                              // the sound is ours
    private var along = false                           // on mute, next to other apps (the music is on another device)
    private var playedOn = ""                           // where the music last played
    private var resumeAfter = false
    private var output = ""                             // where the music played when the call came
    private var endedAt = Date.distantPast
    private var lost: (output: String, at: Date)?       // the headphones or car that just went away
    private var ending: Task<Void, Never>?

    func start() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = AVAudioSession.InterruptionOptions(rawValue: n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            let reason = (n.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt).flatMap(AVAudioSession.InterruptionReason.init)
            MainActor.assumeIsolated {
                PlaybackLog.add("interruption \(type == .began ? "began" : "ended"), reason \(reason?.rawValue ?? 0), resume \(options.contains(.shouldResume))")
                switch type {
                case .began where reason == .routeDisconnected: self?.unplugged()
                case .began: self?.began()
                case .ended: self?.ended(goOn: options.contains(.shouldResume))
                default: break
                }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            guard let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw),
                  reason == .oldDeviceUnavailable || reason == .newDeviceAvailable else { return }
            let before = (n.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription).map(Self.name)
            MainActor.assumeIsolated { self?.moved(from: before, gone: reason == .oldDeviceUnavailable) }
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.on = false
                self.busy = false
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
                self.hold(false)
                self.restart()
            }
        }
    }

    /// Where the sound goes. A car or headset has one name for music and one for calls; here they're the same.
    nonisolated static func name(_ route: AVAudioSessionRouteDescription) -> String {
        route.outputs.map { name(type: $0.portType, uid: $0.uid) }.sorted().joined(separator: "+")
    }

    nonisolated static func name(type: AVAudioSession.Port, uid: String) -> String {
        switch type {
        case .builtInSpeaker, .builtInReceiver: "phone"
        case .carAudio: "car"
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE: uid.split(separator: "-").first.map(String.init) ?? uid
        default: uid
        }
    }

    private var now: String { Self.name(AVAudioSession.sharedInstance().currentRoute) }

    /// Takes the sound for Musiplex. Asked for by a tap (`wanted`), it's tried even during a call.
    @discardableResult
    func activate(wanted: Bool = false) -> Bool {
        if wanted, busy { resumeAfter = true; output = now }
        guard wanted || !busy else { return false }
        if on, !busy { return true }
        if along { along = false; try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default) }
        guard (try? AVAudioSession.sharedInstance().setActive(true)) != nil else { return false }
        on = true
        playedOn = now
        if busy { busy = false; ending?.cancel(); hold(false) }
        return true
    }

    /// The music is on another device: this one leaves the sound alone, so AirPods stay where the music is.
    func rest() {
        guard !busy, on || along else { return }
        on = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if along { along = false; try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default) }
        PlaybackLog.add("sound given back")
    }

    /// Locked, with the music on another device: iOS keeps the app awake for the Live Activity only while it plays.
    /// On mute and mixed with other apps, it isn't the one that's "playing".
    func playAlong() {
        guard !busy, !along else { return }
        if on { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        on = false
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: .mixWithOthers)
        along = (try? AVAudioSession.sharedInstance().setActive(true)) != nil
    }

    /// The AirPods went to another device, and iOS calls that an interruption. Nobody has the sound here, so it isn't
    /// held back like in a call, and when they come back the music goes on.
    private func unplugged() {
        on = false
        guard !busy, playsHere() else { return }
        pause()
        if !playedOn.isEmpty, playedOn != "phone" { lost = (playedOn, Date()) }
    }

    /// You paused it yourself: it stays paused after the call, and when the headphones come back.
    func stay() {
        resumeAfter = false
        lost = nil
        stoppedAt = Date()
    }
    private var stoppedAt = Date.distantPast

    private func began() {
        ending?.cancel()
        on = false
        guard !busy else { return }
        // A car can drop its music link, or press pause, a moment before the call itself is announced.
        let justLost = lost.map { Date().timeIntervalSince($0.at) < 5 } ?? false
        resumeAfter = playsHere() || justLost || Date().timeIntervalSince(stoppedAt) < 2
        output = justLost ? lost?.output ?? now : now
        lost = nil
        if playsHere() { pause() }
        busy = true
        hold(true)
    }

    private func ended(goOn: Bool) {
        guard busy else { return }
        let night = Night("after a call")
        ending?.cancel()
        ending = Task { [weak self] in
            defer { night.over() }
            // Right after a call the sound isn't free yet, and the car is still switching back to music.
            for wait in [0, 300, 700, 1000, 2000, 3000] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard let self, !Task.isCancelled, self.busy else { return }
                guard (try? AVAudioSession.sharedInstance().setActive(true)) != nil else { continue }
                self.on = true
                // You left the car during the call: not out loud on the phone.
                if goOn, self.resumeAfter, self.now != self.output, wait < 3000 { continue }
                break
            }
            guard let self, !Task.isCancelled, self.busy else { return }
            let play = goOn && self.resumeAfter && self.on && self.now == self.output
            self.busy = false
            self.resumeAfter = false
            self.endedAt = Date()
            self.hold(false)
            if play { self.resume() }
        }
    }

    private func moved(from before: String?, gone: Bool) {
        let now = now
        PlaybackLog.add("\(gone ? "output gone" : "new output"), \(now == "phone" ? "speaker" : now == "car" ? "car" : "other") now, \(playsHere() ? "playing" : "silent")")
        defer { if !gone { playedOn = now } }
        guard !busy, Date().timeIntervalSince(endedAt) > 4, before != now else { return }
        // The car or headphones dropped out for a moment and are back.
        if !gone, let l = lost, l.output == now, Date().timeIntervalSince(l.at) < 45 {
            lost = nil
            if !playsHere() { resume() }
            return
        }
        guard playsHere() else { return }
        pause()
        lost = gone ? before.map { ($0, Date()) } : nil
    }
}

/// Asks iOS for a little more time awake (about half a minute), and always gives it back: an app that doesn't
/// is closed.
@MainActor
final class Night {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: "musiplex." + name) { [weak self] in
            MainActor.assumeIsolated { self?.over() }
        }
    }

    func over() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Why the music started or stopped lately, kept on this device only, without song names: a few hundred short lines,
/// for finding out what went wrong.
@MainActor
enum PlaybackLog {
    private static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("playback.log")
    private static var lines: [String] = (try? String(contentsOf: file, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
    private static var save: Task<Void, Never>?

    static func add(_ what: String) {
        lines = (lines + [Date().formatted(.iso8601) + " " + what]).suffix(300)
        guard save == nil else { return }
        save = Task {
            try? await Task.sleep(for: .seconds(2))
            save = nil
            try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        }
    }
}
