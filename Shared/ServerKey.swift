import Foundation

/// How the sign-in key goes to a server (4.4.1). In a header, where no log or history keeps it. Only a song that's
/// being streamed has a key in its address, and that one is for songs and covers only and ends within a day.
enum ServerKey {
    /// A request for `url`. A key in the address (t=…) moves to a header when it's an online server; a Mac or a
    /// computer at home reads it from the address, on your own network.
    static func request(_ url: URL, timeout: TimeInterval = 60) -> URLRequest {
        guard !isHomeServer(url), var c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let token = c.queryItems?.first(where: { $0.name == "t" })?.value, !token.isEmpty, !token.hasPrefix("s1.") else {
            return URLRequest(url: url, timeoutInterval: timeout)
        }
        // (The rest of the address stays exactly as it was written: a + in a song's name, for one.)
        let rest = (c.percentEncodedQuery ?? "").split(separator: "&").filter { !$0.hasPrefix("t=") }.joined(separator: "&")
        c.percentEncodedQuery = rest.isEmpty ? nil : rest
        var request = URLRequest(url: c.url ?? url, timeoutInterval: timeout)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }

    private static func isHomeServer(_ url: URL) -> Bool { url.scheme?.lowercased() != "https" && url.port == Net.httpPort }
}

/// The short-lived key for songs and covers, one for each server (4.4.1). A server from before that gives none.
@MainActor
final class MediaTicket {
    private var kept: [String: (ticket: String, until: Date)] = [:]
    private var asking: Set<String> = []

    func take(_ ticket: String?, until: Double?, from origin: String) {
        guard let ticket, let until else { return }
        kept[origin] = (ticket, Date(timeIntervalSince1970: until))
    }

    /// The one to use now, else `key`. Asks for the next in good time.
    func key(for origin: String, else key: String) -> String {
        guard let t = kept[origin] else { return key }
        let left = t.until.timeIntervalSinceNow
        if left < 11 * 3600, asking.insert(origin).inserted {
            Task {
                defer { asking.remove(origin) }
                guard let url = URL(string: origin + "/account/ticket") else { return }
                var request = URLRequest(url: url, timeoutInterval: 15)
                request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
                guard let (data, response) = try? await URLSession.shared.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
                      let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
                take(json["ticket"] as? String, until: (json["until"] as? NSNumber)?.doubleValue, from: origin)
            }
        }
        return left > 60 ? t.ticket : key
    }

    func forget() { kept = [:] }
}
