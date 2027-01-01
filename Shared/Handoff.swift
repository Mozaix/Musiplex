import Foundation

/// Back on the server after playing without it (4.4.1): what to tell it, so the music here just goes on.
/// Before, this device did what the server last knew, which was "paused": the music stopped when Wi‑Fi came back.
enum Handoff {
    /// - Parameters:
    ///   - mine: what this device plays, with its position.
    ///   - server: what the server has.
    ///   - known: the queue from when the connection was lost, if there was one.
    /// Empty: do what the server says.
    static func plan(mine: SessionState, server: SessionState, known: [String]?, device: String) -> [Command] {
        guard let song = mine.currentID else { return [] }
        // Someone picked another device meanwhile: that's where the music is.
        if server.isPlaying, server.activeDevice != device { return [] }
        // Paused here: only if nobody used the server since. Then it learns where you stopped.
        if !mine.isPlaying, known == nil || server.queue != known { return [] }
        var out: [Command] = []
        if server.activeDevice != device { out.append(Command(action: "device", text: device)) }
        var at = server.position
        if server.queue != mine.queue {
            out.append(Command(action: "play", ids: mine.queue, index: mine.index, text: mine.radio))
            at = 0
        } else if server.currentID != song || server.index != mine.index {
            out.append(Command(action: "jump", index: mine.index))
            at = 0
        } else if mine.isPlaying, !server.isPlaying {
            out.append(Command(action: "resume"))
        }
        if abs(at - mine.position) > 2 { out.append(Command(action: "seek", value: mine.position)) }
        // ("play" and "jump" start the music.)
        if !mine.isPlaying, server.isPlaying || out.contains(where: { $0.action == "play" || $0.action == "jump" }) {
            out.append(Command(action: "pause"))
        }
        return out
    }

    /// The server has it: from here on it leads again.
    static func arrived(_ s: SessionState, mine: SessionState, device: String) -> Bool {
        s.activeDevice == device && s.currentID == mine.currentID && s.isPlaying == mine.isPlaying && abs(s.position - mine.position) < 5
    }
}
