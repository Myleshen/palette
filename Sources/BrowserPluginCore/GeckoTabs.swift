import Foundation

/// Reads Gecko open tabs from `sessionstore-backups` without writing or
/// launching any browser. Session files are either `mozLz4` compressed or
/// plain JSON.
public enum GeckoTabsReader {
    public static let candidateFileNames = [
        "recovery.jsonlz4",
        "sessionstore.jsonlz4",
        "recovery.baklz4",
        "previous.jsonlz4",
    ]
    public static let maxTabs = 200

    /// Existing sessionstore candidates in a profile, newest first. Ties are
    /// broken by the candidate priority order above.
    public static func candidateFiles(inProfile profile: URL) -> [URL] {
        let fm = FileManager.default
        var candidates: [(url: URL, priority: Int, modified: Date)] = []
        var seen = Set<String>()
        let locations = [
            profile.appendingPathComponent("sessionstore-backups", isDirectory: true),
            profile,
        ]
        for location in locations {
            for (priority, name) in candidateFileNames.enumerated() {
                let url = location.appendingPathComponent(name)
                let key = url.standardizedFileURL.path
                var isDirectory: ObjCBool = false
                guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory),
                      !isDirectory.boolValue,
                      seen.insert(key).inserted else { continue }
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
                candidates.append((url, priority, modified))
            }
        }
        candidates.sort { lhs, rhs in
            if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return lhs.url.path < rhs.url.path
        }
        return candidates.map(\.url)
    }

    public static func decodeSessionData(_ data: Data) throws -> Data {
        try MozLz4.decode(data)
    }

    public static func tabs(
        fromSessionFile file: URL,
        browser: BrowserSource,
        maxTabs: Int = GeckoTabsReader.maxTabs
    ) throws -> [BrowserTab] {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            throw BrowserReadError.unreadable(
                "could not read \(file.lastPathComponent): \(error.localizedDescription)"
            )
        }
        return try tabs(fromSessionData: data, browser: browser, maxTabs: maxTabs)
    }

    public static func tabs(
        fromSessionData data: Data,
        browser: BrowserSource,
        maxTabs: Int = GeckoTabsReader.maxTabs
    ) throws -> [BrowserTab] {
        let json = try decodeSessionData(data)
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: json, options: [])
        } catch {
            throw BrowserReadError.malformed("session data is not valid JSON: \(error.localizedDescription)")
        }
        return try tabs(fromSessionObject: object, browser: browser, maxTabs: maxTabs)
    }

    public static func tabs(
        fromSessionJSON data: Data,
        browser: BrowserSource,
        maxTabs: Int = GeckoTabsReader.maxTabs
    ) throws -> [BrowserTab] {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw BrowserReadError.malformed("session JSON is not valid: \(error.localizedDescription)")
        }
        return try tabs(fromSessionObject: object, browser: browser, maxTabs: maxTabs)
    }

    private static func tabs(
        fromSessionObject object: Any,
        browser: BrowserSource,
        maxTabs: Int
    ) throws -> [BrowserTab] {
        let cap = max(1, min(maxTabs, Self.maxTabs))
        guard let root = object as? [String: Any] else {
            throw BrowserReadError.malformed("session JSON is not an object")
        }
        guard let windows = root["windows"] as? [[String: Any]] else {
            throw BrowserReadError.malformed("session JSON has no windows array")
        }
        let multipleWindows = windows.count > 1
        var tabs: [BrowserTab] = []

        for (windowIndex, window) in windows.enumerated() {
            if flag(window["isPrivate"]) || flag(window["private"]) || flag(window["incognito"]) {
                continue
            }
            let rawTitle = (window["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let windowLabel = rawTitle.isEmpty ? "Window \(windowIndex + 1)" : rawTitle
            let group = multipleWindows ? windowLabel : nil
            guard let rawTabs = window["tabs"] as? [[String: Any]] else { continue }
            for tab in rawTabs {
                if tabs.count >= cap { return tabs }
                if flag(tab["hidden"]) || flag(tab["isPrivate"]) || flag(tab["private"]) || flag(tab["incognito"]) {
                    continue
                }
                guard let entries = tab["entries"] as? [[String: Any]], !entries.isEmpty else { continue }
                let rawIndex = (tab["index"] as? NSNumber)?.intValue
                    ?? (tab["index"] as? Int)
                    ?? entries.count
                let selected = (rawIndex >= 1 && rawIndex <= entries.count)
                    ? entries[rawIndex - 1]
                    : entries[entries.count - 1]
                guard let rawURL = selected["url"] as? String else { continue }
                let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !url.isEmpty, BrowserURL.isOpenable(url) else { continue }
                let title = (selected["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                tabs.append(BrowserTab(browser: browser, title: title, url: url, window: group))
            }
        }
        return tabs
    }

    private static func flag(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        return false
    }
}

/// Reads open tabs for every discovered Gecko browser. The newest valid
/// session file across a browser's profiles is used; corrupt candidates fall
/// back to older valid ones. Read-only: no browser is launched or activated.
public struct GeckoSessionTabReader: BrowserTabReading {
    public var home: URL
    public var maxTabsPerBrowser: Int

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        maxTabsPerBrowser: Int = GeckoTabsReader.maxTabs
    ) {
        self.home = home
        self.maxTabsPerBrowser = maxTabsPerBrowser
    }

    public func readOpenTabs() async -> BrowserTabReadResult {
        let paths = BrowserPaths(home: home)
        var result = BrowserTabReadResult()
        for browser in BrowserSource.geckoFamily {
            let profiles = paths.geckoProfiles(for: browser)
            guard !profiles.isEmpty else { continue }

            var best: (tabs: [BrowserTab], modified: Date, priority: Int, profile: String)?
            var sawCandidate = false
            var lastError: Error?
            for profile in profiles {
                let candidates = GeckoTabsReader.candidateFiles(inProfile: profile.directory)
                if !candidates.isEmpty { sawCandidate = true }
                for (priority, candidate) in candidates.enumerated() {
                    do {
                        let tabs = try GeckoTabsReader.tabs(
                            fromSessionFile: candidate,
                            browser: browser,
                            maxTabs: maxTabsPerBrowser
                        )
                        let modified = (try? candidate.resourceValues(forKeys: [.contentModificationDateKey])
                            .contentModificationDate) ?? .distantPast
                        let isNewer = best.map { modified > $0.modified } ?? true
                        if isNewer {
                            best = (tabs, modified, priority, candidate.lastPathComponent)
                        }
                        // Candidates are newest-first, so the first valid file
                        // in a profile is that profile's best session.
                        break
                    } catch {
                        lastError = error
                    }
                }
            }

            if let best {
                result.runningBrowsers.append(browser)
                result.tabs.append(contentsOf: best.tabs)
            } else if sawCandidate, let lastError {
                let detail = (lastError as? BrowserReadError)?.errorDescription
                    ?? lastError.localizedDescription
                result.failures.append(BrowserTabFailure(
                    browser: browser,
                    kind: .unreadable,
                    message: detail
                ))
            }
        }
        return result
    }
}

/// Merges AppleScript (Safari/Chromium) and Gecko sessionstore tab readers.
public struct CompositeTabReader: BrowserTabReading {
    public var appleScript: any BrowserTabReading
    public var gecko: any BrowserTabReading

    public init(appleScript: any BrowserTabReading, gecko: any BrowserTabReading) {
        self.appleScript = appleScript
        self.gecko = gecko
    }

    public func readOpenTabs() async -> BrowserTabReadResult {
        async let appleResult = appleScript.readOpenTabs()
        async let geckoResult = gecko.readOpenTabs()
        let (apple, gecko) = await (appleResult, geckoResult)
        let running = (apple.runningBrowsers + gecko.runningBrowsers)
            .sorted { $0.order < $1.order }
        return BrowserTabReadResult(
            runningBrowsers: running,
            tabs: apple.tabs + gecko.tabs,
            failures: apple.failures + gecko.failures
        )
    }
}
