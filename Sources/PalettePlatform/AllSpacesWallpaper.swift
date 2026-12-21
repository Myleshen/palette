import Foundation

/// `NSWorkspace.setDesktopImageURL` only touches the Space that is active on
/// each display. macOS keeps the per-Space picture in a single store, so an
/// apply has to copy the chosen picture's entry to every Space as well.
public enum AllSpacesWallpaper {
    public static var storeURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
    }

    /// The store stores the picture as a file URL; percent-encoding is what
    /// keeps spaces and non-ASCII names valid on disk.
    public static func fileURLString(forPath path: String) -> String {
        URL(fileURLWithPath: path).absoluteString
    }

    /// Decodes both the current percent-encoded URL string and the unencoded
    /// `file://<path>` strings older builds wrote.
    static func filePath(fromRelative relative: String) -> String? {
        guard relative.lowercased().hasPrefix("file://") else { return nil }
        var path = String(relative.dropFirst("file://".count))
        if path.lowercased().hasPrefix("localhost/") {
            path = String(path.dropFirst("localhost".count))
        }
        let decoded = path.removingPercentEncoding ?? path
        return decoded.isEmpty ? nil : decoded
    }

    /// True when at least one Desktop entry exists and any entry no longer
    /// points at `picturePath`. The watcher uses this before rewriting so a
    /// Space switch with nothing to fix performs no write and no agent restart.
    public static func needsSpread(_ data: Data, picturePath: String) -> Bool {
        guard let root = try? PropertyListSerialization.propertyList(
            from: data, options: [], format: nil
        ) as? [String: Any] else { return false }

        var sawDesktop = false
        var mismatch = false
        func inspect(_ raw: Any) {
            guard let entry = raw as? [String: Any],
                  let desktop = entry["Desktop"] as? [String: Any] else { return }
            sawDesktop = true
            guard let content = desktop["Content"] as? [String: Any],
                  let choices = content["Choices"] as? [[String: Any]] else {
                mismatch = true
                return
            }
            let fileChoice = choices.first { choice in
                guard let blob = choice["Configuration"] as? Data,
                      let configuration = try? PropertyListSerialization.propertyList(
                          from: blob, options: [], format: nil
                      ) as? [String: Any],
                      let url = configuration["url"] as? [String: Any],
                      let relative = url["relative"] as? String else { return false }
                return filePath(fromRelative: relative) != nil
            }
            guard let blob = fileChoice?["Configuration"] as? Data,
                  let configuration = try? PropertyListSerialization.propertyList(
                      from: blob, options: [], format: nil
                  ) as? [String: Any],
                  let url = configuration["url"] as? [String: Any],
                  let relative = url["relative"] as? String,
                  let path = filePath(fromRelative: relative),
                  path == picturePath else {
                mismatch = true
                return
            }
        }

        if let spaces = root["Spaces"] as? [String: Any] {
            for case let body as [String: Any] in spaces.values {
                for raw in (body["Displays"] as? [String: Any] ?? [:]).values {
                    inspect(raw)
                }
            }
        }
        if let displays = root["Displays"] as? [String: Any] {
            for raw in displays.values {
                inspect(raw)
            }
        }
        return sawDesktop && mismatch
    }

    /// Returns the number of Spaces rewritten, or nil when the store has no
    /// entry for this picture (nothing useful to copy).
    @discardableResult
    public static func spread(
        picture: URL,
        store: URL = storeURL,
        restart: () -> Void = restartAgent
    ) throws -> Int? {
        guard FileManager.default.fileExists(atPath: store.path) else { return nil }
        let data = try Data(contentsOf: store)
        guard let rewritten = try rewrite(data, picturePath: picture.path) else { return nil }
        let spaces = count(in: rewritten)
        guard rewritten != data else { return spaces }
        try rewritten.write(to: store, options: .atomic)
        restart()
        // The agent can write its cached picture back right after the first
        // write; a second pass a moment later settles the store.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) {
            if let current = try? Data(contentsOf: store),
               let again = try? rewrite(current, picturePath: picture.path),
               again != current {
                try? again.write(to: store, options: .atomic)
            }
        }
        return spaces
    }

    /// Points every Space's picture entry at `picturePath`. Every entry is
    /// retargeted from its own Configuration so per-display fields such as
    /// LastSet survive; only entries that cannot be retargeted, and entries
    /// with no file choice at all, adopt a canonical Desktop copied from the
    /// first retargetable entry.
    public static func rewrite(_ data: Data, picturePath: String) throws -> Data? {
        guard var root = try PropertyListSerialization.propertyList(
            from: data, options: [], format: nil
        ) as? [String: Any] else { return nil }

        let replacement = fileURLString(forPath: picturePath)

        func retargetDesktop(_ desktop: [String: Any]) -> [String: Any]? {
            guard var content = desktop["Content"] as? [String: Any],
                  var choices = content["Choices"] as? [[String: Any]],
                  !choices.isEmpty else { return nil }
            let fileIndex = choices.firstIndex { choice in
                guard let blob = choice["Configuration"] as? Data,
                      let configuration = try? PropertyListSerialization.propertyList(
                          from: blob, options: [], format: nil
                      ) as? [String: Any],
                      let url = configuration["url"] as? [String: Any],
                      let relative = url["relative"] as? String else { return false }
                return filePath(fromRelative: relative) != nil
            }
            guard let index = fileIndex else { return nil }
            var choice = choices[index]
            guard let blob = choice["Configuration"] as? Data,
                  var configuration = try? PropertyListSerialization.propertyList(
                      from: blob, options: [], format: nil
                  ) as? [String: Any],
                  var url = configuration["url"] as? [String: Any] else { return nil }
            url["relative"] = replacement
            configuration["url"] = url
            guard let encoded = try? PropertyListSerialization.data(
                fromPropertyList: configuration, format: .binary, options: 0
            ) else { return nil }
            choice["Configuration"] = encoded
            choices[index] = choice
            content["Choices"] = choices
            var updated = desktop
            updated["Content"] = content
            return updated
        }

        func retargetEntry(_ entry: inout [String: Any]) -> [String: Any]? {
            guard let desktop = entry["Desktop"] as? [String: Any],
                  let updated = retargetDesktop(desktop) else { return nil }
            entry["Desktop"] = updated
            return updated
        }

        var canonical: [String: Any]?
        if let spaces = root["Spaces"] as? [String: Any] {
            outer: for space in spaces.keys.sorted() {
                guard let body = spaces[space] as? [String: Any],
                      let displays = body["Displays"] as? [String: Any] else { continue }
                for id in displays.keys.sorted() {
                    guard var entry = displays[id] as? [String: Any] else { continue }
                    if let desktop = retargetEntry(&entry) {
                        canonical = desktop
                        break outer
                    }
                }
            }
        }
        if canonical == nil, let displays = root["Displays"] as? [String: Any] {
            for id in displays.keys.sorted() {
                guard var entry = displays[id] as? [String: Any] else { continue }
                if let desktop = retargetEntry(&entry) { canonical = desktop; break }
            }
        }
        guard let canonical else { return nil }

        if var spaces = root["Spaces"] as? [String: Any] {
            for (space, body) in spaces {
                guard var body = body as? [String: Any] else { continue }
                var displays = body["Displays"] as? [String: Any] ?? [String: Any]()
                for (id, raw) in displays {
                    guard var entry = raw as? [String: Any] else { continue }
                    if retargetEntry(&entry) == nil {
                        entry["Desktop"] = canonical
                    }
                    displays[id] = entry
                }
                body["Displays"] = displays
                spaces[space] = body
            }
            root["Spaces"] = spaces
        }
        if var displays = root["Displays"] as? [String: Any] {
            for (id, raw) in displays {
                guard var entry = raw as? [String: Any] else { continue }
                if retargetEntry(&entry) == nil {
                    entry["Desktop"] = canonical
                }
                displays[id] = entry
            }
            root["Displays"] = displays
        }
        return try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
    }

    static func count(in data: Data) -> Int? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let spaces = root["Spaces"] as? [String: Any] else { return nil }
        return spaces.count
    }

    /// The agent caches the store at launch; restarting it makes the rewrite
    /// take effect without logging the user out.
    public static func restartAgent() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        process.arguments = ["WallpaperAgent"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}
