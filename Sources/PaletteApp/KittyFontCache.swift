import AppKit
import CoreText
import Foundation

extension Notification.Name {
    static let paletteTerminalFontChanged = Notification.Name("palette.terminal.fontChanged")
}

/// Resolves the embedded terminal's font without touching disk on the SwiftUI
/// update path. `~/.config/kitty/kitty.conf` is read and parsed off-main on
/// first use and again only when its directory watcher fires with a changed
/// mtime/size stamp. The resolved `NSFont` is cached by the full input key.
@MainActor
final class KittyFontCache {
    static let shared = KittyFontCache()

    struct KittyFont: Equatable, Sendable {
        var family: String
        var size: Double
    }

    struct Snapshot: Equatable, Sendable {
        var stamp: FileStamp
        var font: KittyFont?
    }

    private struct ResolvedKey: Equatable {
        var configured: String
        var size: Double
        var mono: String
        var stamp: FileStamp
    }

    private var snapshot: Snapshot?
    private var refreshTask: Task<Void, Never>?
    private var watcher: FSEventsWatcher?
    private var started = false
    private var resolvedKey: ResolvedKey?
    private var resolvedFont: NSFont?

    nonisolated static var configURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".config/kitty/kitty.conf")
    }

    /// Starts the off-main first read and a recursive watcher for the config
    /// directory. Safe to call on every terminal creation; only the first
    /// call does work.
    func start() {
        guard !started else { return }
        started = true
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let configDir = home.appendingPathComponent(".config", isDirectory: true)
        let watchPath = FileManager.default.fileExists(atPath: configDir.path)
            ? configDir.path
            : home.path
        watcher = FSEventsWatcher(paths: [watchPath], latency: 0.5) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleRefresh()
            }
        }
        scheduleRefresh()
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        watcher?.stop()
        watcher = nil
        started = false
    }

    /// Pure cache lookup: never reads the filesystem. When the initial snapshot
    /// has not landed yet, uses the theme/fallback font and updates on the
    /// notification once the background read completes.
    func resolvedFont(configured: String, size: Double, mono: String) -> NSFont {
        let key = ResolvedKey(
            configured: configured,
            size: size,
            mono: mono,
            stamp: snapshot?.stamp ?? FileStamp(path: "", modified: nil, size: nil)
        )
        if key == resolvedKey, let resolvedFont { return resolvedFont }
        let font = Self.resolve(
            configured: configured,
            size: size,
            kitty: snapshot?.font,
            mono: mono
        )
        resolvedKey = key
        resolvedFont = font
        return font
    }

    private func scheduleRefresh() {
        guard refreshTask == nil else { return }
        let url = Self.configURL
        refreshTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .utility) {
                () -> Snapshot in
                let stamp = FileStamp.read(url)
                guard stamp.modified != nil,
                      let text = try? String(contentsOf: url, encoding: .utf8) else {
                    return Snapshot(stamp: stamp, font: nil)
                }
                return Snapshot(stamp: stamp, font: Self.parse(text))
            }.value
            guard !Task.isCancelled else { return }
            guard let self else { return }
            self.refreshTask = nil
            let previous = self.snapshot
            self.snapshot = loaded
            if previous != loaded {
                self.resolvedKey = nil
                self.resolvedFont = nil
                NotificationCenter.default.post(
                    name: .paletteTerminalFontChanged,
                    object: nil
                )
            }
        }
    }

    nonisolated static func parse(_ text: String) -> KittyFont? {
        var family: String?
        var size: Double?
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#") else { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "font_family":
                family = String(parts[1]).trimmingCharacters(in: .whitespaces)
            case "font_size":
                size = Double(parts[1].trimmingCharacters(in: .whitespaces))
            default:
                break
            }
        }
        guard let family else { return nil }
        return KittyFont(family: family, size: size ?? 13)
    }

    private static func resolve(
        configured rawConfigured: String,
        size: Double,
        kitty: KittyFont?,
        mono rawMono: String
    ) -> NSFont {
        let configured = rawConfigured.trimmingCharacters(in: .whitespacesAndNewlines)
        let pointSize = size > 0 ? size : (kitty?.size ?? 13)
        if !configured.isEmpty, let font = font(named: configured, size: pointSize) {
            return font
        }
        if let kitty, let font = font(named: kitty.family, size: pointSize) {
            return font
        }
        let mono = rawMono.trimmingCharacters(in: .whitespaces)
        if !mono.isEmpty, let font = font(named: mono, size: pointSize) {
            return font
        }
        return NSFont.monospacedSystemFont(ofSize: pointSize, weight: .regular)
    }

    private static func font(named name: String, size: Double) -> NSFont? {
        if let font = NSFont(name: name, size: size) { return font }
        if let font = NSFontManager.shared.font(
            withFamily: name,
            traits: [],
            weight: 5,
            size: size
        ) { return font }
        return nil
    }
}
