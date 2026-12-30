import Foundation

/// When an app you built yourself stops opening: 7 days after its certificate profile was made, with a free
/// Apple account (4.2). A profile is a signed envelope around a plain list, which is all that's read here.
enum AppExpiry {
    private static func list(_ file: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: file), let from = data.range(of: Data("<?xml".utf8)),
              let to = data.range(of: Data("</plist>".utf8), in: from.lowerBound..<data.endIndex),
              let p = try? PropertyListSerialization.propertyList(from: data[from.lowerBound..<to.upperBound], format: nil) as? [String: Any]
        else { return nil }
        return p
    }

    /// The devices it's for (nil: it doesn't say, so any).
    static func devices(_ file: URL) -> [String]? { list(file)?["ProvisionedDevices"] as? [String] }

    static func read(_ file: URL) -> (app: String, free: Bool, ends: Date)? {
        guard let p = list(file), let ends = p["ExpirationDate"] as? Date,
              let id = (p["Entitlements"] as? [String: Any])?["application-identifier"] as? String else { return nil }
        return (id.split(separator: ".", maxSplits: 1).last.map(String.init) ?? id, p["LocalProvision"] as? Bool ?? false, ends)
    }

    /// The app stops when the first of its parts does (the app itself, its widget, the Watch app).
    static func of(_ app: URL) -> Date? {
        let parts = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return parts.filter { $0.lastPathComponent == "embedded.mobileprovision" }.compactMap { read($0)?.ends }.min()
    }

    /// This iPhone app's own (nil in the App Store, TestFlight or the simulator).
    static let mine: Date? = {
        #if os(iOS)
        of(Bundle.main.bundleURL)
        #else
        nil
        #endif
    }()

    static func line(_ ends: Date) -> String {
        "\(ends.formatted(.dateTime.weekday(.wide).month(.wide).day())), \(ends.formatted(date: .omitted, time: .shortened))"
    }
}
