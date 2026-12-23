import Foundation

/// A tag like `v2.18.1` or `2.19.0-beta.2`, compared the semver way. Tags are
/// not required to carry three numbers: `2.18` reads as `2.18.0`.
public struct SemanticVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    /// Empty means a normal release, which sorts above every prerelease.
    public let prerelease: [String]

    public init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first == "v" || text.first == "V" {
            text.removeFirst()
        }
        guard !text.isEmpty else { return nil }
        // Build metadata never takes part in precedence, and it is validated
        // before being dropped so `1.0.0+foo-bar` does not look like a
        // prerelease.
        if let plus = text.firstIndex(of: "+") {
            let build = text[text.index(after: plus)...]
            let identifiers = build.split(separator: ".", omittingEmptySubsequences: false)
            guard !identifiers.isEmpty,
                  identifiers.allSatisfy({ identifier in
                      !identifier.isEmpty
                          && identifier.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
                  }) else { return nil }
            text = String(text[..<plus])
        }
        var prereleaseText: String?
        if let dash = text.firstIndex(of: "-") {
            prereleaseText = String(text[text.index(after: dash)...])
            text = String(text[..<dash])
        }

        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let major = Int(parts[0]) else { return nil }
        let minor = parts.count > 1 ? Int(parts[1]) : 0
        let patch = parts.count > 2 ? Int(parts[2]) : 0
        guard let minor, let patch else { return nil }

        var identifiers: [String] = []
        if let prereleaseText {
            identifiers = prereleaseText
                .split(separator: ".", omittingEmptySubsequences: false)
                .map(String.init)
            guard !identifiers.isEmpty,
                  identifiers.allSatisfy({ identifier in
                      guard !identifier.isEmpty,
                            identifier.allSatisfy({
                                $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-")
                            }) else { return false }
                      // SemVer forbids leading zeros on numeric identifiers;
                      // rejecting them keeps comparison a strict total order.
                      if identifier.allSatisfy({ $0.isASCII && $0.isNumber }),
                         identifier.count > 1,
                         identifier.first == "0" {
                          return false
                      }
                      return true
                  })
            else { return nil }
        }

        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = identifiers
    }

    public var description: String {
        let core = "\(major).\(minor).\(patch)"
        return prerelease.isEmpty ? core : core + "-" + prerelease.joined(separator: ".")
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        // A release outranks any prerelease of the same core version.
        if lhs.prerelease.isEmpty { return false }
        if rhs.prerelease.isEmpty { return true }

        for (left, right) in zip(lhs.prerelease, rhs.prerelease) where left != right {
            let leftNumeric = left.allSatisfy { $0.isASCII && $0.isNumber }
            let rightNumeric = right.allSatisfy { $0.isASCII && $0.isNumber }
            switch (leftNumeric, rightNumeric) {
            case (true, true):
                // Numeric identifiers compare by value, not string length.
                if left.count != right.count { return left.count < right.count }
                return left < right
            case (true, false):
                return true                      // numeric identifiers sort first
            case (false, true):
                return false
            case (false, false):
                return left < right
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }
}

/// Which Homebrew cask and GitHub release list a user follows. The installed
/// build's channel comes from its version; Settings may select the other one.
public enum UpdateChannel: String, Sendable, Equatable, CaseIterable {
    case stable
    case beta

    public var title: String {
        switch self {
        case .stable: return "Stable"
        case .beta: return "Beta"
        }
    }
}

/// What a GitHub release response needs: the version and the page to read.
public struct ReleaseInfo: Equatable, Sendable {
    public let version: SemanticVersion
    public let tag: String
    public let url: URL

    public init(version: SemanticVersion, tag: String, url: URL) {
        self.version = version
        self.tag = tag
        self.url = url
    }
}

/// The decisions a release check makes, kept free of networking and UI so they
/// can be tested directly.
public enum UpdatePolicy {
    public static let releasesAPI = URL(string: "https://api.github.com/repos/Myleshen/palette/releases/latest")!
    public static let releasesListAPI = URL(string: "https://api.github.com/repos/Myleshen/palette/releases?per_page=30")!
    /// Automatic checks wait this long between attempts. A launch inside the
    /// window reuses the cached answer instead of hitting GitHub.
    public static let checkInterval: TimeInterval = 12 * 60 * 60

    /// Beta builds install from the `palette@beta` cask; stable builds use
    /// `palette`. Homebrew stays the update mechanism; Palette only runs this.
    public static func isPrerelease(_ version: String) -> Bool {
        guard let parsed = SemanticVersion(version) else { return false }
        return !parsed.prerelease.isEmpty
    }

    public static func installedChannel(for version: String) -> UpdateChannel {
        isPrerelease(version) ? .beta : .stable
    }

    public static func effectiveChannel(
        configured: UpdateChannel?,
        currentVersion: String
    ) -> UpdateChannel {
        configured ?? installedChannel(for: currentVersion)
    }

    public static func caskName(for channel: UpdateChannel) -> String {
        channel == .beta ? "palette@beta" : "palette"
    }

    public static func caskName(for version: String) -> String {
        caskName(for: installedChannel(for: version))
    }

    private static func upgradeCommand(for channel: UpdateChannel, includeUpdate: Bool) -> String {
        let prefix = includeUpdate ? "brew update && " : ""
        return prefix + "brew upgrade --cask \(caskName(for: channel))"
    }

    private static func switchCommand(
        from installed: UpdateChannel,
        to target: UpdateChannel,
        includeUpdate: Bool
    ) -> String {
        let prefix = includeUpdate ? "brew update && " : ""
        return prefix
            + "brew uninstall --cask \(caskName(for: installed))"
            + " && brew install --cask Myleshen/tap/\(caskName(for: target))"
    }

    /// The same-channel upgrade or cross-channel switch command for a target.
    public static func command(
        from currentVersion: String,
        to targetVersion: String,
        includeUpdate: Bool = true
    ) -> String {
        command(
            from: currentVersion,
            toChannel: installedChannel(for: targetVersion),
            includeUpdate: includeUpdate
        )
    }

    public static func command(
        from currentVersion: String,
        toChannel targetChannel: UpdateChannel,
        includeUpdate: Bool = true
    ) -> String {
        let installed = installedChannel(for: currentVersion)
        if installed == targetChannel {
            return upgradeCommand(for: targetChannel, includeUpdate: includeUpdate)
        }
        return switchCommand(from: installed, to: targetChannel, includeUpdate: includeUpdate)
    }

    public static func isChannelSwitch(currentVersion: String, targetVersion: String) -> Bool {
        installedChannel(for: currentVersion) != installedChannel(for: targetVersion)
    }

    /// Newer releases always qualify. A channel switch also qualifies when the
    /// target lives on the selected channel, even if it is older or the same
    /// version. Stable never offers a prerelease target.
    public static func shouldOffer(
        currentVersion: String,
        selectedChannel: UpdateChannel,
        targetVersion: String
    ) -> Bool {
        guard let current = SemanticVersion(currentVersion),
              let target = SemanticVersion(targetVersion) else { return false }
        let targetChannel = installedChannel(for: targetVersion)
        if selectedChannel == .stable, targetChannel == .beta { return false }
        if target > current { return true }
        return targetChannel != installedChannel(for: currentVersion)
            && selectedChannel == targetChannel
    }

    public static func brewCommand(for version: String) -> String {
        command(from: version, to: version)
    }

    public static func copyBrewCommand(for version: String) -> String {
        command(from: version, to: version, includeUpdate: false)
    }

    public static func isCheckDue(lastCheck: Date?, now: Date = Date()) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= checkInterval
    }

    /// A failed automatic check must not retry on every launch: 15 minutes,
    /// doubling, capped at the normal check interval.
    public static func retryDelay(failures: Int) -> TimeInterval {
        guard failures > 0 else { return 0 }
        let exponent = min(failures - 1, 8)
        return min(checkInterval, 15 * 60 * pow(2, Double(exponent)))
    }

    public static func isRetryAllowed(retryAfter: Date?, now: Date = Date()) -> Bool {
        guard let retryAfter else { return true }
        return now >= retryAfter
    }

    /// One banner per version; relaunching or checking again stays quiet.
    public static func shouldNotify(version: String, lastNotified: String?) -> Bool {
        version != lastNotified
    }

    /// The status menu notice stays hidden once dismissed for a version; a
    /// different version brings it back.
    public static func shouldShowNotice(version: String, dismissedVersion: String?) -> Bool {
        version != dismissedVersion
    }

    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let candidate = SemanticVersion(candidate),
              let current = SemanticVersion(current) else { return false }
        return candidate > current
    }

    public static func parseRelease(_ data: Data) -> ReleaseInfo? {
        guard let raw = try? JSONSerialization.jsonObject(with: data),
              let object = raw as? [String: Any],
              object["draft"] as? Bool != true,
              object["prerelease"] as? Bool != true,
              let tag = object["tag_name"] as? String,
              let version = SemanticVersion(tag),
              version.prerelease.isEmpty,
              let page = object["html_url"] as? String,
              let url = URL(string: page) else { return nil }
        return ReleaseInfo(version: version, tag: tag, url: url)
    }

    /// Parses GitHub's `/releases` list: drafts are always skipped, prereleases
    /// are skipped unless `includePrereleases` is true, malformed entries are
    /// ignored, and the highest semantic version wins.
    public static func parseReleases(_ data: Data, includePrereleases: Bool) -> ReleaseInfo? {
        guard let raw = try? JSONSerialization.jsonObject(with: data),
              let objects = raw as? [[String: Any]] else { return nil }
        var best: ReleaseInfo?
        for object in objects {
            if object["draft"] as? Bool == true { continue }
            if !includePrereleases, object["prerelease"] as? Bool == true { continue }
            guard let tag = object["tag_name"] as? String,
                  let version = SemanticVersion(tag),
                  let page = object["html_url"] as? String,
                  let url = URL(string: page) else { continue }
            if !includePrereleases, !version.prerelease.isEmpty { continue }
            if let best, best.version >= version { continue }
            best = ReleaseInfo(version: version, tag: tag, url: url)
        }
        return best
    }
}
