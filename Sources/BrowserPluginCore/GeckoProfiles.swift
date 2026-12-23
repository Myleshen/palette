import Foundation

/// A discovered Gecko (Firefox-family) profile directory.
public struct GeckoProfile: Equatable, Sendable {
    public let browser: BrowserSource
    public let root: URL
    public let directory: URL
    public let isDefault: Bool

    public init(browser: BrowserSource, root: URL, directory: URL, isDefault: Bool = false) {
        self.browser = browser
        self.root = root
        self.directory = directory
        self.isDefault = isDefault
    }

    public var name: String {
        directory.lastPathComponent
    }
}

extension BrowserSource {
    /// Case-insensitive directory names under `Application Support` that hold
    /// this Gecko browser's profiles.
    public var geckoRootNames: [String] {
        switch self {
        case .firefox: return ["firefox"]
        case .zen: return ["zen"]
        case .librewolf: return ["librewolf"]
        case .waterfox: return ["waterfox"]
        case .floorp: return ["floorp"]
        case .safari, .chrome, .chromium, .brave, .edge, .arc, .helium: return []
        }
    }
}

extension BrowserPaths {
    public var applicationSupportDirectory: URL {
        home.appendingPathComponent("Library/Application Support", isDirectory: true)
    }

    /// Case-tolerant scan of `Application Support` for a Gecko browser's root.
    public func geckoRoots(for browser: BrowserSource) -> [URL] {
        let names = browser.geckoRootNames
        guard !names.isEmpty else { return [] }
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: applicationSupportDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else { return [] }
        return children.filter { child in
            guard names.contains(child.lastPathComponent.lowercased()) else { return false }
            var isDirectory: ObjCBool = false
            return fm.fileExists(atPath: child.path, isDirectory: &isDirectory)
                && isDirectory.boolValue
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// All discovered profiles for a Gecko browser. `profiles.ini` entries are
    /// honoured (relative or absolute paths, `Default=1`, and `[Install*]`
    /// defaults), then any extra `Profiles/*` directories are included.
    /// Default profiles are ordered first.
    public func geckoProfiles(for browser: BrowserSource) -> [GeckoProfile] {
        var result: [GeckoProfile] = []
        for root in geckoRoots(for: browser) {
            var entries: [(url: URL, isDefault: Bool)] = []
            if let iniURL = profilesIniURL(in: root) {
                entries.append(contentsOf: parseProfilesIni(at: iniURL, root: root))
            }
            var seenPaths = Set<String>()
            var merged: [(url: URL, isDefault: Bool)] = []
            func add(_ url: URL, isDefault: Bool) {
                let standardized = url.standardizedFileURL
                let key = standardized.path
                if let index = merged.firstIndex(where: { $0.url.standardizedFileURL.path == key }) {
                    merged[index].isDefault = merged[index].isDefault || isDefault
                    return
                }
                guard !seenPaths.contains(key),
                      isDirectory(standardized),
                      seenPaths.insert(key).inserted else { return }
                merged.append((standardized, isDefault))
            }
            for entry in entries {
                add(entry.url, isDefault: entry.isDefault)
            }
            for directory in scannedProfileDirectories(in: root) {
                add(directory, isDefault: false)
            }
            let ordered = merged.filter(\.isDefault) + merged.filter { !$0.isDefault }
            for entry in ordered {
                result.append(GeckoProfile(
                    browser: browser,
                    root: root,
                    directory: entry.url,
                    isDefault: entry.isDefault
                ))
            }
        }
        return result
    }

    /// Existing `places.sqlite` files across all discovered profiles.
    public func geckoDatabaseFiles(for browser: BrowserSource, named name: String = "places.sqlite") -> [URL] {
        let fm = FileManager.default
        return geckoProfiles(for: browser)
            .map { $0.directory.appendingPathComponent(name) }
            .filter { fm.fileExists(atPath: $0.path) }
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    private func profilesIniURL(in root: URL) -> URL? {
        let direct = root.appendingPathComponent("profiles.ini")
        if FileManager.default.fileExists(atPath: direct.path) { return direct }
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil,
            options: []
        ) else { return nil }
        return children.first { $0.lastPathComponent.lowercased() == "profiles.ini" }
    }

    private func scannedProfileDirectories(in root: URL) -> [URL] {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else { return [] }
        let profilesDirs = children.filter {
            $0.lastPathComponent.lowercased() == "profiles" && isDirectory($0)
        }.sorted { ($0.lastPathComponent == "Profiles" ? 0 : 1) < ($1.lastPathComponent == "Profiles" ? 0 : 1) }
        var result: [URL] = []
        for profilesDir in profilesDirs {
            guard let profileChildren = try? fm.contentsOfDirectory(
                at: profilesDir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: []
            ) else { continue }
            result.append(contentsOf: profileChildren
                .filter { self.isDirectory($0) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent })
        }
        return result
    }

    private func parseProfilesIni(at url: URL, root: URL) -> [(url: URL, isDefault: Bool)] {
        guard let text = (try? String(contentsOf: url, encoding: .utf8))
            ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else { return [] }
        var sections: [(name: String, values: [String: String])] = []
        var currentName = ""
        var currentValues: [String: String] = [:]
        func flush() {
            if !currentValues.isEmpty {
                sections.append((currentName, currentValues))
            }
            currentValues = [:]
        }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                flush()
                currentName = String(line.dropFirst().dropLast())
                continue
            }
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            currentValues[key] = value
        }
        flush()

        var installDefaults = Set<String>()
        for section in sections where section.name.lowercased().hasPrefix("install") {
            guard let rawPath = section.values["default"], !rawPath.isEmpty else { continue }
            let resolved = resolveProfilePath(rawPath, isRelative: true, root: root)
            installDefaults.insert(resolved.standardizedFileURL.path)
        }

        var entries: [(url: URL, isDefault: Bool)] = []
        for section in sections where section.name.lowercased().hasPrefix("profile") {
            guard let rawPath = section.values["path"], !rawPath.isEmpty else { continue }
            let isRelative = (section.values["isrelative"] ?? "1") != "0"
            let resolved = resolveProfilePath(rawPath, isRelative: isRelative, root: root)
            let isDefault = section.values["default"] == "1"
                || installDefaults.contains(resolved.standardizedFileURL.path)
            entries.append((resolved, isDefault))
        }
        return entries
    }

    private func resolveProfilePath(_ rawPath: String, isRelative: Bool, root: URL) -> URL {
        if rawPath.hasPrefix("/") {
            return URL(fileURLWithPath: rawPath).standardizedFileURL
        }
        if isRelative {
            return root.appendingPathComponent(rawPath).standardizedFileURL
        }
        return URL(fileURLWithPath: rawPath).standardizedFileURL
    }
}
