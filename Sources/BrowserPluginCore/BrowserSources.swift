import Foundation

/// Browsers the bundled `browser` plugin can read from. The raw value is used
/// in row ids and payloads; `displayName` is the `.app` name and user label.
public enum BrowserSource: String, CaseIterable, Sendable, Codable {
    case safari
    case chrome
    case chromium
    case brave
    case edge
    case arc
    case helium
    case firefox
    case zen
    case librewolf
    case waterfox
    case floorp

    public static let chromiumFamily: [BrowserSource] = [
        .chrome, .chromium, .brave, .edge, .arc, .helium,
    ]

    public static let geckoFamily: [BrowserSource] = [
        .firefox, .zen, .librewolf, .waterfox, .floorp,
    ]

    public static let appleScriptSources: [BrowserSource] = [.safari] + chromiumFamily

    public static let allSources: [BrowserSource] = appleScriptSources + geckoFamily

    public var isGecko: Bool {
        Self.geckoFamily.contains(self)
    }

    public var displayName: String {
        switch self {
        case .safari: return "Safari"
        case .chrome: return "Google Chrome"
        case .chromium: return "Chromium"
        case .brave: return "Brave Browser"
        case .edge: return "Microsoft Edge"
        case .arc: return "Arc"
        case .helium: return "Helium"
        case .firefox: return "Firefox"
        case .zen: return "Zen"
        case .librewolf: return "LibreWolf"
        case .waterfox: return "Waterfox"
        case .floorp: return "Floorp"
        }
    }

    public var bundleIdentifier: String {
        switch self {
        case .safari: return "com.apple.Safari"
        case .chrome: return "com.google.Chrome"
        case .chromium: return "org.chromium.Chromium"
        case .brave: return "com.brave.Browser"
        case .edge: return "com.microsoft.edgemac"
        case .arc: return "company.thebrowser.Browser"
        case .helium: return "net.imput.helium"
        case .firefox: return "org.mozilla.firefox"
        case .zen: return "app.zen-browser.zen"
        case .librewolf: return "io.gitlab.librewolf-community"
        case .waterfox: return "net.waterfox.waterfox"
        case .floorp: return "one.ablaze.floorp"
        }
    }

    public var order: Int {
        Self.allSources.firstIndex(of: self) ?? 0
    }
}

/// Profile and file locations under a home directory. Tests point `home` at a
/// temporary fixture tree so no real browser profiles are touched.
public struct BrowserPaths: Sendable {
    public let home: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    public var safariHistoryFile: URL {
        home.appendingPathComponent("Library/Safari/History.db")
    }

    public var safariBookmarksFile: URL {
        home.appendingPathComponent("Library/Safari/Bookmarks.plist")
    }

    /// Chromium user-data roots per browser. Arc has used both layouts; Helium
    /// stores its profile under `net.imput.helium`.
    public func chromiumProfileRoots(for browser: BrowserSource) -> [URL] {
        let relatives: [String]
        switch browser {
        case .safari: return []
        case .chrome: relatives = ["Library/Application Support/Google/Chrome"]
        case .chromium: relatives = ["Library/Application Support/Chromium"]
        case .brave: relatives = ["Library/Application Support/BraveSoftware/Brave-Browser"]
        case .edge: relatives = ["Library/Application Support/Microsoft Edge"]
        case .arc: relatives = [
            "Library/Application Support/Arc/User Data",
            "Library/Application Support/Arc",
        ]
        case .helium: relatives = [
            "Library/Application Support/net.imput.helium",
            "Library/Application Support/Helium",
        ]
        case .firefox, .zen, .librewolf, .waterfox, .floorp:
            relatives = []
        }
        return relatives.map { home.appendingPathComponent($0, isDirectory: true) }
    }

    /// Immediate profile directories under each existing user-data root.
    public func profileDirectories(for browser: BrowserSource) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []
        var seen = Set<String>()
        for root in chromiumProfileRoots(for: browser) {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDirectory),
                  isDirectory.boolValue,
                  let children = try? fm.contentsOfDirectory(
                      at: root,
                      includingPropertiesForKeys: [.isDirectoryKey],
                      options: [.skipsHiddenFiles]
                  ) else { continue }
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                var childIsDirectory: ObjCBool = false
                guard fm.fileExists(atPath: child.path, isDirectory: &childIsDirectory),
                      childIsDirectory.boolValue,
                      seen.insert(child.standardizedFileURL.path).inserted else { continue }
                result.append(child)
            }
        }
        return result
    }

    /// Existing files named `History` or `Bookmarks` in this browser's profiles.
    public func chromiumFiles(named name: String, for browser: BrowserSource) -> [URL] {
        let fm = FileManager.default
        return profileDirectories(for: browser)
            .map { $0.appendingPathComponent(name) }
            .filter { fm.fileExists(atPath: $0.path) }
    }
}

public enum BrowserQuery {
    public static func terms(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map { String($0).lowercased() }
    }

    public static func matches(terms: [String], fields: [String]) -> Bool {
        guard !terms.isEmpty else { return true }
        let haystack = fields.joined(separator: " ").lowercased()
        return terms.allSatisfy { haystack.contains($0) }
    }
}

public enum BrowserURL {
    /// Mirrors the schemes Palette's `open_url` launcher accepts for normal
    /// browser rows, so every returned row has a working open action.
    public static let openableSchemes: Set<String> = ["http", "https", "mailto"]

    public static func isOpenable(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.allSatisfy({ $0 >= 0x20 && $0 != 0x7F }) else { return false }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              openableSchemes.contains(scheme) else { return false }
        if scheme == "mailto" {
            return trimmed.count > "mailto:".count
        }
        return !(url.host ?? "").isEmpty
    }
}

public enum BrowserText {
    public static func title(_ raw: String, fallback: String) -> String {
        let collapsed = raw.split(whereSeparator: \.isNewline)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.isEmpty ? fallback : collapsed
    }

    public static func displayQuery(_ query: String) -> String {
        let collapsed = query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard collapsed.count > 80 else { return collapsed }
        return String(collapsed.prefix(80)) + "…"
    }

    public static func relativeTime(from now: Date, to date: Date) -> String {
        let delta = date.timeIntervalSince(now)
        let magnitude = abs(delta)
        if magnitude < 60 {
            return "just now"
        }
        if magnitude < 3_600 {
            let minutes = Int(magnitude / 60)
            return delta > 0 ? "in \(minutes)m" : "\(minutes)m ago"
        }
        if magnitude < 86_400 {
            let hours = Int(magnitude / 3_600)
            return delta > 0 ? "in \(hours)h" : "\(hours)h ago"
        }
        if magnitude < 7 * 86_400 {
            let days = Int(magnitude / 86_400)
            return delta > 0 ? "in \(days)d" : "\(days)d ago"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = .current
        return formatter.string(from: date)
    }
}
