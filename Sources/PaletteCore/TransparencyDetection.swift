import Foundation

/// What the user's terminal and Neovide actually blend, read from the real
/// config under `home`. One global bool was wrong: kitty's opacity only
/// affects terminal Neovim, and Neovide's `neovide_normal_opacity` blends the
/// editor's own Normal background rather than requiring it to be removed.
public struct TransparencyProfile: Sendable, Equatable {
    public var kittyOpacity: Double?
    public var ghosttyOpacity: Double?
    public var neovideOpacity: Double?
    public var neovideNormalOpacity: Double?
    /// `transparent = on` in config: force transparency even with no detected
    /// host opacity.
    public var forced: Bool

    /// Opacity used for contrast when `transparent = on` is forced with no
    /// detected host opacity. A middle-of-the-road translucent terminal.
    public static let forcedOpacity = 0.6
    public static let opaque = TransparencyProfile()

    public init(
        kittyOpacity: Double? = nil,
        ghosttyOpacity: Double? = nil,
        neovideOpacity: Double? = nil,
        neovideNormalOpacity: Double? = nil,
        forced: Bool = false
    ) {
        self.kittyOpacity = kittyOpacity
        self.ghosttyOpacity = ghosttyOpacity
        self.neovideOpacity = neovideOpacity
        self.neovideNormalOpacity = neovideNormalOpacity
        self.forced = forced
    }

    private var activeTerminalOpacities: [Double] {
        [kittyOpacity, ghosttyOpacity].compactMap { value in
            guard let value, value < 1 else { return nil }
            return value
        }
    }

    private var activeNeovideWindowOpacity: Double? {
        guard let value = neovideOpacity, value < 1 else { return nil }
        return value
    }

    private var activeNeovideNormalOpacity: Double? {
        guard let value = neovideNormalOpacity, value < 1 else { return nil }
        return value
    }

    /// Any host is translucent, including Neovide's normal-background opacity.
    public var isTransparent: Bool {
        forced || !activeTerminalOpacities.isEmpty
            || activeNeovideWindowOpacity != nil || activeNeovideNormalOpacity != nil
    }

    /// The terminal paints nvim's cells over the wallpaper, so panels must
    /// drop their background there.
    public var stripsInTerminal: Bool {
        forced || !activeTerminalOpacities.isEmpty
    }

    /// Neovide's whole-window opacity makes the entire editor see-through;
    /// `neovide_normal_opacity` alone keeps Normal's bg so Neovide can blend
    /// the palette background colour itself.
    public var stripsInNeovide: Bool {
        forced || activeNeovideWindowOpacity != nil
    }

    public var stripsBackgrounds: Bool { stripsInTerminal || stripsInNeovide }

    /// Lowest opacity among active hosts = largest blend of the wallpaper
    /// into the palette background, the demandest case the shared palette
    /// must stay readable against. Nil when opaque.
    public var blendOpacity: Double? {
        guard isTransparent else { return nil }
        var candidates = activeTerminalOpacities
        if let value = activeNeovideWindowOpacity { candidates.append(value) }
        if let value = activeNeovideNormalOpacity { candidates.append(value) }
        if let value = candidates.min() { return value }
        return forced ? Self.forcedOpacity : nil
    }

    /// Short diagnostic, e.g. "kitty 0.6"; empty when opaque.
    public var reason: String {
        if forced { return "transparent = on" }
        var parts: [String] = []
        if let kittyOpacity, kittyOpacity < 1 { parts.append("kitty \(kittyOpacity)") }
        if let ghosttyOpacity, ghosttyOpacity < 1 { parts.append("ghostty \(ghosttyOpacity)") }
        if let neovideOpacity, neovideOpacity < 1 {
            parts.append("neovide opacity \(neovideOpacity)")
        }
        if let neovideNormalOpacity, neovideNormalOpacity < 1 {
            parts.append("neovide normal_opacity \(neovideNormalOpacity)")
        }
        return parts.joined(separator: ", ")
    }
}

extension TransparencyProfile {
    /// `auto` reads the user's real config; `on` forces stripping and still
    /// uses any detected opacity for the contrast blend.
    public static func from(home: String, forced: Bool = false) -> TransparencyProfile {
        var profile = TransparencyDetection.detect(home: home)
        if forced, !profile.forced { profile.forced = true }
        return profile
    }
}

/// Whether the user's terminal or Neovide is already translucent. Reads the
/// real config under `home`; anything missing or unreadable counts as opaque.
public enum TransparencyDetection {
    /// Kept as a source-compatible alias for older callers.
    public typealias Result = TransparencyProfile

    public static func detect(home: String) -> TransparencyProfile {
        let root = URL(fileURLWithPath: home, isDirectory: true)
        var profile = TransparencyProfile()

        let kitty = root.appendingPathComponent(".config/kitty")
        let kittyValues = ["kitty.conf", "quick-access-terminal.conf"].compactMap { name in
            lastConfigValue("background_opacity", at: kitty.appendingPathComponent(name))
        }
        profile.kittyOpacity = kittyValues.filter { $0 < 1 }.min() ?? kittyValues.last

        let ghostty = root.appendingPathComponent(".config/ghostty/config")
        profile.ghosttyOpacity = lastConfigValue("background-opacity", at: ghostty)

        let lua = neovideOpacities(root: root)
        profile.neovideOpacity = lua.window
        profile.neovideNormalOpacity = lua.normal
        return profile
    }

    /// The last assignment wins, as it does in kitty and Ghostty. Accepts
    /// `key value` and `key = value`, ignores comments.
    private static func lastConfigValue(_ key: String, at url: URL) -> Double? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var value: Double?
        for line in text.split(whereSeparator: \.isNewline) {
            let body = line.prefix { $0 != "#" }
            let parts = body.split(whereSeparator: { $0 == "=" || $0.isWhitespace })
            guard parts.count >= 2, parts[0] == key[...], let parsed = Double(parts[1]) else { continue }
            value = parsed
        }
        return value
    }

    private static func neovideOpacities(root: URL) -> (window: Double?, normal: Double?) {
        let directory = root.appendingPathComponent(".config/nvim/lua", isDirectory: true)
        guard let walker = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return (nil, nil) }
        let files = walker.compactMap { $0 as? URL }
            .filter { $0.pathExtension == "lua" }
            .sorted { $0.path < $1.path }
        var window: Double?
        var normal: Double?
        for file in files {
            guard let pattern = opacityPattern,
                  let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            for match in pattern.matches(in: text, range: range) {
                guard let captured = Range(match.range(at: 2), in: text),
                      let parsed = Double(text[captured]) else { continue }
                let isNormal = Range(match.range(at: 1), in: text) != nil
                if isNormal {
                    normal = parsed
                } else {
                    window = parsed
                }
            }
        }
        return (window, normal)
    }

    private static let opacityPattern = try? NSRegularExpression(
        pattern: "neovide_(normal_)?opacity\\s*=\\s*([0-9]*\\.?[0-9]+)"
    )
}
