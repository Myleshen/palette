import Foundation
import PaletteCore

/// Installs the include line for each app inside a marked block in that app's
/// own config, and removes it again. The generated palette files stay under
/// `themeDir`; this type is the only code that touches an app's config.
public struct ThemingIncludes: Sendable {
    public enum Format: String, Sendable, Equatable {
        case hash
        case kdl
        case lua
        case vim

        /// `#` for conf/fish/TOML, KDL and Lua get their own comment tokens so
        /// the inserted block never makes the app's config invalid, and Vim
        /// uses a double quote.
        public var comment: String {
            switch self {
            case .hash: return "#"
            case .kdl: return "//"
            case .lua: return "--"
            case .vim: return "\""
            }
        }
    }

    public struct Plan: Sendable, Equatable {
        public var target: ThemingTarget
        public var path: String
        public var format: Format
    }

    public struct Outcome: Sendable, Equatable {
        public enum Action: String, Sendable, Equatable {
            case installed, removed, restored, unchanged, failed
        }
        public var target: ThemingTarget
        public var path: String?
        public var action: Action
        public var error: String?
        /// True when this install first put kitty's `allow_remote_control` in
        /// the config, so the running kitty needs one restart to start its
        /// socket.
        public var addedRemoteControl: Bool = false
    }

    public struct Status: Sendable, Equatable {
        public var available: Bool
        public var installed: Bool
        /// Absolute path, or the tilde form for display.
        public var path: String?
        public var note: String
    }

    public let home: String
    public let themeDir: URL
    public let resources: URL?
    public let executablePath: String
    private var fileManager: FileManager { .default }

    public init(
        home: String,
        themeDir: URL,
        resources: URL? = nil,
        executablePath: String? = nil
    ) {
        self.home = home
        self.themeDir = themeDir
        if let resources {
            self.resources = resources
        } else {
            let candidate = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Resources", isDirectory: true)
            self.resources = FileManager.default.fileExists(atPath: candidate.appendingPathComponent("Themes").path)
                ? candidate
                : nil
        }
        self.executablePath = executablePath
            ?? Bundle.main.executableURL?.path
            ?? CommandLine.arguments.first
            ?? "Palette"
    }

    public var zedThemePath: String { home + "/.config/zed/themes/palette.json" }
    public var zedSettingsPath: String { home + "/.config/zed/settings.json" }
    public var vscodeExtensionDir: String { home + "/.vscode/extensions/palette.palette-theme-1.0.0" }
    public var vscodeSettingsPath: String { home + "/Library/Application Support/Code/User/settings.json" }
    public var librewolfSupportDir: String { home + "/Library/Application Support/librewolf" }
    public var librewolfNativeHostPath: String {
        librewolfSupportDir + "/NativeMessagingHosts/dev.palette.theme.json"
    }
    public var librewolfProfilesDir: String { librewolfSupportDir + "/Profiles" }
    /// LibreWolf launches the manifest's `path` with no arguments, so it points
    /// at this wrapper, which starts Palette's native-host mode.
    public var librewolfNativeHostScriptPath: String {
        themeDir.deletingLastPathComponent()
            .appendingPathComponent("librewolf-native-host.sh")
            .standardizedFileURL.path
    }
    /// User-facing copy of the bundled LibreWolf extension, so the Settings
    /// prompt can point at a stable path to pick in about:addons.
    public var librewolfExtensionPath: String {
        themeDir.deletingLastPathComponent()
            .appendingPathComponent("palette-theme@palette.dev.xpi")
            .standardizedFileURL.path
    }
    public var intellijWatchDir: URL { themeDir.appendingPathComponent("intellij", isDirectory: true) }

    public var previousDir: URL {
        themeDir.appendingPathComponent("previous", isDirectory: true)
    }

    /// The colour-remapped copy Starship is pointed at, and the fish snippet
    /// that exports STARSHIP_CONFIG. Both are generated files owned by Palette.
    public var starshipThemeURL: URL {
        themeDir.appendingPathComponent(StarshipTheme.fileName)
    }

    public var starshipSnippetURL: URL {
        themeDir.appendingPathComponent(StarshipTheme.snippetFileName)
    }

    /// btop reads a named theme from its own themes directory. Palette links it
    /// but never edits btop.conf: btop deletes a marker block on save.
    public var btopThemeLink: String {
        home + "/.config/btop/themes/palette.theme"
    }

    /// bat only sees a new theme after its cache is rebuilt. Public so the
    /// engine and its tests name the same command.
    public static let batCacheArguments = ["bat", "cache", "--build"]

    // MARK: - Per-target mappings

    public func plan(for target: ThemingTarget) -> Plan? {
        let homeDir = home
        switch target {
        case .kitty:
            return Plan(target: target, path: homeDir + "/.config/kitty/kitty.conf", format: .hash)
        case .ghostty:
            return Plan(target: target, path: homeDir + "/.config/ghostty/config", format: .hash)
        case .zellij:
            return Plan(target: target, path: homeDir + "/.config/zellij/config.kdl", format: .kdl)
        case .nvim:
            let lua = Plan(target: target, path: homeDir + "/.config/nvim/init.lua", format: .lua)
            let vim = Plan(target: target, path: homeDir + "/.config/nvim/init.vim", format: .vim)
            // A block Palette installed in init.vim must still be found after
            // the user creates an init.lua, or Remove/Revert would miss it.
            if hasMarker(lua) { return lua }
            if hasMarker(vim) { return vim }
            if !fileManager.fileExists(atPath: lua.path), fileManager.fileExists(atPath: vim.path) {
                return vim
            }
            return lua
        case .fish:
            return Plan(target: target, path: homeDir + "/.config/fish/config.fish", format: .hash)
        case .zsh:
            return Plan(target: target, path: homeDir + "/.zshrc", format: .hash)
        case .starship:
            return Plan(target: target, path: homeDir + "/.config/starship.toml", format: .hash)
        case .bat:
            return Plan(target: target, path: homeDir + "/.config/bat/config", format: .hash)
        case .btop:
            return Plan(target: target, path: homeDir + "/.config/btop/btop.conf", format: .hash)
        case .delta:
            // `~/.gitconfig` wins because git reads it first; otherwise use the
            // XDG file and create it. Never both.
            let legacy = homeDir + "/.gitconfig"
            let xdg = homeDir + "/.config/git/config"
            let path = fileManager.fileExists(atPath: legacy) ? legacy : xdg
            return Plan(target: target, path: path, format: .hash)
        case .yazi:
            // Not auto-merged: yazi's theme.toml is a table-per-section file,
            // so appending a second [mgr]/[status] block is invalid TOML.
            // The generated file stays available as a manual merge.
            return nil
        case .vscode, .zed, .intellij, .librewolf:
            return nil
        }
    }

    public func status(for target: ThemingTarget) -> Status {
        if target.isIntegration {
            return integrationStatus(for: target)
        }
        if target.isManual {
            if target == .btop {
                let link = btopThemeLink
                let linked = fileManager.fileExists(atPath: link)
                return Status(
                    available: true,
                    installed: linked,
                    path: link,
                    note: linked
                        ? "Manual — theme file linked; set color_theme = \"palette\" in btop.conf"
                        : "Manual — apply to link the theme file, then set color_theme = \"palette\" in btop.conf"
                )
            }
            return Status(
                available: false,
                installed: false,
                path: nil,
                note: "Manual — \(target.includeHint)"
            )
        }
        // Starship has no include directive and Palette never edits its config,
        // so installed means "the themed copy exists". Whether fish exports
        // STARSHIP_CONFIG changes the note, not the file itself.
        if target == .starship, plan(for: target) != nil {
            let themed = fileManager.fileExists(atPath: starshipThemeURL.path)
            guard themed else {
                return Status(available: true, installed: false, path: starshipThemeURL.path, note: "Not installed")
            }
            let wired = fishExportsStarship
            return Status(
                available: true,
                installed: true,
                path: starshipThemeURL.path,
                note: wired
                    ? "Installed — fish sets STARSHIP_CONFIG"
                    : "Generated — export STARSHIP_CONFIG=\(shortPath(starshipThemeURL.path))"
            )
        }
        guard let plan = plan(for: target) else {
            let reason = target.unavailableReason ?? target.includeHint
            return Status(available: false, installed: false, path: nil, note: "Unavailable — \(reason)")
        }
        guard let text = try? String(contentsOfFile: plan.path, encoding: .utf8) else {
            return Status(available: true, installed: false, path: plan.path, note: "Not installed")
        }
        let installed = text.contains(startMarker(plan.format))
        return Status(
            available: true,
            installed: installed,
            path: plan.path,
            note: installed ? "Installed in \(shortPath(plan.path))" : "Not installed"
        )
    }

    public var hasBackups: Bool {
        ThemingTarget.allCases.contains { target in
            guard let plan = plan(for: target) else { return false }
            return fileManager.fileExists(atPath: backupURL(for: plan).path)
                || fileManager.fileExists(atPath: createdURL(for: plan).path)
        }
    }

    // MARK: - Install

    public func install(
        _ target: ThemingTarget,
        palette: PalettePalette,
        metadata: PaletteMetadata
    ) -> Outcome {
        if target.isIntegration {
            return installIntegration(target, palette: palette, metadata: metadata)
        }
        if target.isManual {
            do {
                try installAuxiliary(target)
                // An older build injected a block into btop.conf; btop deletes
                // markers when it saves, so strip any leftover on every apply.
                if let plan = plan(for: target) {
                    try removeLegacyBlock(plan)
                }
                return Outcome(target: target, path: nil, action: .unchanged, error: nil)
            } catch {
                return Outcome(target: target, path: nil, action: .failed, error: error.localizedDescription)
            }
        }
        guard let plan = plan(for: target) else {
            return Outcome(target: target, path: nil, action: .unchanged, error: nil)
        }
        if target == .starship {
            // The engine writes the colour-remapped copy; Palette never edits
            // the user's starship.toml, so there is no include to install.
            return Outcome(target: target, path: plan.path, action: .unchanged, error: nil)
        }
        guard let body = blockBody(for: plan, palette: palette, metadata: metadata) else {
            return Outcome(target: target, path: plan.path, action: .failed, error: "No block body for \(target.title).")
        }
        let resolved = resolve(plan.path)
        let existing = (try? String(contentsOfFile: resolved, encoding: .utf8)) ?? ""
        let existed = fileManager.fileExists(atPath: resolved)
        let addedRemoteControl = target == .kitty && (
            !hasRemoteControlDirective(existing) || !hasManagedListenOn(existing)
        )
        do {
            try backupIfNeeded(plan, resolved: resolved, existed: existed)
            let updated = appendingBlock(to: removingBlock(from: existing, format: plan.format), format: plan.format, body: body)
            if updated != existing {
                try write(updated, to: resolved)
            }
            if target == .kitty {
                writeQuickAccessKitty(body)
            }
            try installAuxiliary(target)
            return Outcome(
                target: target,
                path: plan.path,
                action: updated == existing ? .unchanged : .installed,
                error: nil,
                addedRemoteControl: addedRemoteControl
            )
        } catch {
            return Outcome(target: target, path: plan.path, action: .failed, error: error.localizedDescription)
        }
    }

    // MARK: - Remove

    public func remove(_ target: ThemingTarget) -> Outcome {
        if target.isIntegration {
            return removeIntegration(target)
        }
        guard let plan = plan(for: target) else {
            return Outcome(target: target, path: nil, action: .unchanged, error: nil)
        }
        if target == .starship {
            return removeStarship(plan)
        }
        removeAuxiliary(target)
        if target == .kitty { removeQuickAccessKitty() }
        let resolved = resolve(plan.path)
        guard let existing = try? String(contentsOfFile: resolved, encoding: .utf8),
              existing.contains(startMarker(plan.format)) else {
            return Outcome(target: target, path: plan.path, action: .unchanged, error: nil)
        }
        do {
            var updated = removingBlock(from: existing, format: plan.format)
            if target == .starship {
                updated = starshipRemoving(updated)
            }
            let created = fileManager.fileExists(atPath: createdURL(for: plan).path)
            if created, updated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Palette created the whole file, so there is nothing left to keep.
                try fileManager.removeItem(atPath: resolved)
            } else {
                try write(updated, to: resolved)
            }
            try? fileManager.removeItem(at: backupURL(for: plan))
            try? fileManager.removeItem(at: createdURL(for: plan))
            return Outcome(target: target, path: plan.path, action: .removed, error: nil)
        } catch {
            return Outcome(target: target, path: plan.path, action: .failed, error: error.localizedDescription)
        }
    }

    @discardableResult
    public func removeAll() -> [Outcome] {
        ThemingTarget.allCases.compactMap { target in
            guard target.isIntegration || plan(for: target) != nil else { return nil }
            let outcome = remove(target)
            return outcome.action == .unchanged ? nil : outcome
        }
    }

    // MARK: - Revert

    @discardableResult
    public func revert() -> [Outcome] {
        var outcomes: [Outcome] = []
        for target in ThemingTarget.allCases {
            if target.isIntegration {
                let outcome = revertIntegration(target)
                if outcome.action != .unchanged { outcomes.append(outcome) }
                continue
            }
            guard let plan = plan(for: target) else { continue }
            removeAuxiliary(target)
            let backup = backupURL(for: plan)
            let created = createdURL(for: plan)
            let resolved = resolve(plan.path)
            let hasBackup = fileManager.fileExists(atPath: backup.path)
            let hasCreated = fileManager.fileExists(atPath: created.path)
            guard hasBackup || hasCreated else { continue }
            do {
                let current = try? String(contentsOfFile: resolved, encoding: .utf8)
                if let current, current.contains(startMarker(plan.format)) {
                    // Strip only Palette's block: settings the user added after
                    // the first Apply stay. Same rule as `remove()`.
                    let updated = removingBlock(from: current, format: plan.format)
                    if hasCreated, updated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        // Palette created the whole file and nothing else is in it.
                        try fileManager.removeItem(atPath: resolved)
                        outcomes.append(Outcome(target: target, path: plan.path, action: .removed, error: nil))
                    } else {
                        try write(updated, to: resolved)
                        outcomes.append(Outcome(target: target, path: plan.path, action: .restored, error: nil))
                    }
                } else if hasBackup {
                    // No block left to strip, so the snapshot is the only copy.
                    try fileManager.createDirectory(
                        at: URL(fileURLWithPath: resolved).deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    if fileManager.fileExists(atPath: resolved) {
                        try fileManager.removeItem(atPath: resolved)
                    }
                    try fileManager.copyItem(at: backup, to: URL(fileURLWithPath: resolved))
                    outcomes.append(Outcome(target: target, path: plan.path, action: .restored, error: nil))
                } else {
                    // Palette created the file; keep whatever the user wrote.
                    if let current, current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        try fileManager.removeItem(atPath: resolved)
                    }
                    outcomes.append(Outcome(target: target, path: plan.path, action: .removed, error: nil))
                }
                try? fileManager.removeItem(at: backup)
                try? fileManager.removeItem(at: created)
            } catch {
                outcomes.append(Outcome(target: target, path: plan.path, action: .failed, error: error.localizedDescription))
            }
        }
        return outcomes
    }

    // MARK: - Block text

    public func startMarker(_ format: Format) -> String {
        "\(format.comment) >>> palette theme >>>"
    }

    public func endMarker(_ format: Format) -> String {
        "\(format.comment) <<< palette theme <<<"
    }

    /// The quick-access panel is a separate kitty process with its own config,
    /// so it never sees kitty.conf's include or listener. Give it the same
    /// managed block, or the drop-down keeps the previous palette forever.
    private var quickAccessKittyPath: String? {
        let path = home + "/.config/kitty/quick-access-terminal.conf"
        return fileManager.fileExists(atPath: path) ? path : nil
    }

    private func writeQuickAccessKitty(_ body: String) {
        guard let path = quickAccessKittyPath else { return }
        let resolved = resolve(path)
        let existing = (try? String(contentsOfFile: resolved, encoding: .utf8)) ?? ""
        let updated = appendingBlock(
            to: removingBlock(from: existing, format: .hash),
            format: .hash,
            body: body
        )
        if updated != existing { try? write(updated, to: resolved) }
    }

    private func removeQuickAccessKitty() {
        guard let path = quickAccessKittyPath else { return }
        let resolved = resolve(path)
        guard let existing = try? String(contentsOfFile: resolved, encoding: .utf8),
              existing.contains(startMarker(.hash)) else { return }
        let updated = removingBlock(from: existing, format: .hash)
        if updated != existing { try? write(updated, to: resolved) }
    }

    private func blockBody(
        for plan: Plan,
        palette: PalettePalette,
        metadata: PaletteMetadata
    ) -> String? {
        // Kitty documents `~` in its config, so it keeps the portable form.
        // Every other app gets the absolute path: Ghostty's `config-file`,
        // fish's `source` and git's `include.path` are not guaranteed to
        // expand `~` on every version.
        switch plan.target {
        case .kitty:
            // socket-only keeps remote control on the local unix socket and
            // off TCP. Palette's listen_on is intentionally after the user's
            // line: kitty keeps the last one, so the managed block overrides it
            // for live recolour, and removing the block restores the original.
            return [
                "allow_remote_control socket-only",
                "# Palette overrides listen_on so it can recolour this window live; unchecking restores your own line.",
                "listen_on unix:${TMPDIR}palette-kitty-{kitty_pid}",
                "include \(shortPath(themeFile(.kitty).path))",
            ].joined(separator: "\n")
        case .ghostty:
            return "config-file = \(themeFile(.ghostty).path)"
        case .zellij:
            guard let raw = ThemingRenderer.contents(for: .zellij, palette: palette, metadata: metadata) else {
                return nil
            }
            return stripHeader(raw)
                + "\ntheme \"palette\"\ntheme_dark \"palette\"\ntheme_light \"palette\""
        case .nvim:
            let path = themeFile(.nvim).path
            return plan.format == .vim
                ? "source \(path)"
                : "dofile(\"\(path)\")"
        case .fish:
            // One block line: either the palette snippet, or the wrapper that
            // also exports STARSHIP_CONFIG for the themed copy.
            return fishBody()
        case .zsh:
            // One block line; ~/.zshrc is created when the user has none.
            return "source \(themeFile(.zsh).path)"
        case .starship:
            // Never inlined: the engine writes the colour-remapped copy and fish
            // exports STARSHIP_CONFIG. A second `[palettes.palette]` table would
            // fight a user's own palette names (their styles reference them).
            return nil
        case .bat:
            return "--theme=palette"
        case .delta:
            return "[include]\n    path = \(themeFile(.delta).path)"
        case .btop:
            // Manual only: see `plan(for:)`. btop deletes a marker block the
            // next time it saves btop.conf.
            return nil
        case .yazi:
            // Manual only: see `plan(for:)`.
            return nil
        case .vscode, .zed, .intellij, .librewolf:
            return nil
        }
    }

    private func themeFile(_ target: ThemingTarget) -> URL {
        themeDir.appendingPathComponent(target.fileName)
    }

    private func appendingBlock(to text: String, format: Format, body: String) -> String {
        let block = [
            startMarker(format),
            body,
            endMarker(format),
        ].joined(separator: "\n")
        if text.isEmpty {
            return block + "\n"
        }
        if text.hasSuffix("\n") {
            return text + block + "\n"
        }
        // shortcut: a config that did not end with a newline gains one, because
        // the block cannot be separated otherwise. Configs end with newlines.
        return text + "\n" + block + "\n"
    }

    /// A comment mentioning the directive is not a setting; only a real line
    /// counts, so the one-restart hint is not silently skipped.
    private func hasRemoteControlDirective(_ text: String) -> Bool {
        text.components(separatedBy: .newlines).contains { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#") else { return false }
            return trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).first == "allow_remote_control"
        }
    }

    /// An install from the version that only wrote `allow_remote_control` has
    /// no managed listener yet, so its running kitty needs one restart too.
    private func hasManagedListenOn(_ text: String) -> Bool {
        text.components(separatedBy: .newlines).contains { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed == "listen_on unix:${TMPDIR}\(KittyRemoteControl.managedListenTemplate)"
        }
    }

    private func hasMarker(_ plan: Plan) -> Bool {
        guard let text = try? String(contentsOfFile: resolve(plan.path), encoding: .utf8) else { return false }
        return text.contains(startMarker(plan.format))
    }

    private func removingBlock(from text: String, format: Format) -> String {
        let start = startMarker(format)
        let end = endMarker(format)
        var lines = text.components(separatedBy: "\n")
        guard let begin = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == start }),
              let finish = lines[begin...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == end })
        else { return text }
        lines.removeSubrange(begin...finish)
        return lines.joined(separator: "\n")
    }

    /// Applies the same block removal an older Palette wrote, without touching
    /// anything else. Used when a target became manual.
    private func removeLegacyBlock(_ plan: Plan) throws {
        let resolved = resolve(plan.path)
        guard let existing = try? String(contentsOfFile: resolved, encoding: .utf8),
              existing.contains(startMarker(plan.format)) else { return }
        try write(removingBlock(from: existing, format: plan.format), to: resolved)
    }

    public func stripHeader(_ raw: String) -> String {
        var lines = raw.components(separatedBy: "\n")
        // Every comment marker the renderers use: `#` shell/conf, `//` KDL,
        // `--` Lua. A leftover header would otherwise land inside the inlined
        // block as app syntax.
        while let first = lines.first {
            let trimmed = first.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty
                || trimmed.hasPrefix("# ")
                || trimmed.hasPrefix("// ")
                || trimmed.hasPrefix("-- ") {
                lines.removeFirst()
            } else {
                break
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Starship

    private func fishBody() -> String {
        if fileManager.fileExists(atPath: starshipSnippetURL.path) {
            return "source \(starshipSnippetURL.path)"
        }
        return "source \(themeFile(.fish).path)"
    }

    /// True when the fish config's managed block points at Palette's starship
    /// snippet, i.e. STARSHIP_CONFIG will be set in a new shell.
    private var fishExportsStarship: Bool {
        guard let plan = plan(for: .fish),
              let text = try? String(contentsOfFile: resolve(plan.path), encoding: .utf8),
              text.contains(startMarker(plan.format)) else { return false }
        return text.contains(starshipSnippetURL.path)
    }

    private func removeStarship(_ plan: Plan) -> Outcome {
        var changed = false
        try? fileManager.removeItem(at: themeDir.appendingPathComponent("starship.toml"))
        for url in [starshipThemeURL, starshipSnippetURL] where fileManager.fileExists(atPath: url.path) {
            try? fileManager.removeItem(at: url)
            changed = true
        }
        let resolved = resolve(plan.path)
        if let existing = try? String(contentsOfFile: resolved, encoding: .utf8),
           existing.contains(startMarker(plan.format)) {
            // Legacy block from the version that inlined the palette table.
            var updated = removingBlock(from: existing, format: plan.format)
            updated = starshipRemoving(updated)
            let created = fileManager.fileExists(atPath: createdURL(for: plan).path)
            if created, updated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try? fileManager.removeItem(atPath: resolved)
            } else {
                try? write(updated, to: resolved)
            }
            changed = true
        }
        try? fileManager.removeItem(at: backupURL(for: plan))
        try? fileManager.removeItem(at: createdURL(for: plan))
        refreshFishBlock()
        return Outcome(
            target: .starship,
            path: plan.path,
            action: changed ? .removed : .unchanged,
            error: nil
        )
    }

    /// Keeps a one-line fish block pointing at the right file when the snippet
    /// disappears outside an Apply (direct remove, Disable).
    private func refreshFishBlock() {
        guard let plan = plan(for: .fish) else { return }
        let resolved = resolve(plan.path)
        guard let existing = try? String(contentsOfFile: resolved, encoding: .utf8),
              existing.contains(startMarker(plan.format)) else { return }
        let updated = appendingBlock(
            to: removingBlock(from: existing, format: plan.format),
            format: plan.format,
            body: fishBody()
        )
        if updated != existing { try? write(updated, to: resolved) }
    }

    private func starshipRemoving(_ text: String) -> String {
        // shortcut: the block is gone, so a root `palette = "palette"` would
        // point at nothing. Removing it also removes a user-set identical line,
        // which is the only value that can end up here.
        guard !text.contains("[palettes.palette]") else { return text }
        var lines = text.components(separatedBy: "\n")
        if let index = topLevelPaletteIndex(in: lines), paletteValue(lines[index]) == "\"palette\"" {
            lines.remove(at: index)
        }
        return lines.joined(separator: "\n")
    }

    private func topLevelPaletteIndex(in lines: [String]) -> Int? {
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") { return nil }
            if trimmed.hasPrefix("palette"), trimmed.dropFirst("palette".count)
                .trimmingCharacters(in: .whitespaces).hasPrefix("=") {
                return index
            }
        }
        return nil
    }

    private func paletteValue(_ line: String) -> String? {
        guard let equals = line.firstIndex(of: "=") else { return nil }
        return line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Auxiliary theme files

    /// bat and btop read a theme by name from their own themes directory, so
    /// the generated file is linked there. Remove/revert unlinks it.
    private func installAuxiliary(_ target: ThemingTarget) throws {
        let pair: (link: String, source: URL)?
        switch target {
        case .bat:
            pair = (home + "/.config/bat/themes/palette.tmTheme", themeFile(.bat))
        case .btop:
            pair = (btopThemeLink, themeFile(.btop))
        default:
            pair = nil
        }
        guard let pair else { return }
        guard fileManager.fileExists(atPath: pair.source.path) else { return }
        let linkURL = URL(fileURLWithPath: pair.link)
        try fileManager.createDirectory(at: linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let destination = try? fileManager.destinationOfSymbolicLink(atPath: pair.link) {
            if destination == pair.source.path { return }
            // Some other Palette-era link; replace it.
            try fileManager.removeItem(at: linkURL)
        } else if fileManager.fileExists(atPath: pair.link) {
            throw IncludeError(
                "\(shortPath(pair.link)) already exists and is not Palette's. Move it away and apply again."
            )
        }
        try fileManager.createSymbolicLink(at: linkURL, withDestinationURL: pair.source)
    }

    private func removeAuxiliary(_ target: ThemingTarget) {
        if target == .starship {
            try? fileManager.removeItem(at: starshipThemeURL)
            try? fileManager.removeItem(at: starshipSnippetURL)
            return
        }
        let pair: (link: String, source: URL)?
        switch target {
        case .bat:
            pair = (home + "/.config/bat/themes/palette.tmTheme", themeFile(.bat))
        case .btop:
            pair = (btopThemeLink, themeFile(.btop))
        default:
            pair = nil
        }
        guard let pair,
              let destination = try? fileManager.destinationOfSymbolicLink(atPath: pair.link),
              destination == pair.source.path else { return }
        try? fileManager.removeItem(atPath: pair.link)
    }

    // MARK: - App integrations (VS Code, Zed, IntelliJ, LibreWolf)

    private func integrationStatus(for target: ThemingTarget) -> Status {
        switch target {
        case .zed:
            let installed = fileManager.fileExists(atPath: zedThemePath)
            return Status(
                available: true,
                installed: installed,
                path: zedThemePath,
                note: installed
                    ? "Installed in ~/.config/zed/themes/palette.json — Zed uses the Palette theme"
                    : "Not installed — Apply installs Palette in ~/.config/zed/themes and selects it"
            )
        case .vscode:
            let manifest = vscodeExtensionDir + "/package.json"
            let installed = fileManager.fileExists(atPath: manifest)
                && fileManager.fileExists(atPath: vscodeExtensionDir + "/themes/palette-dark.json")
            return Status(
                available: true,
                installed: installed,
                path: vscodeExtensionDir,
                note: installed
                    ? "Installed in ~/.vscode/extensions/palette.palette-theme-1.0.0"
                    : "Not installed — Apply installs Palette's VS Code theme extension"
            )
        case .intellij:
            let themed = fileManager.fileExists(atPath: intellijWatchDir.appendingPathComponent("palette.theme.json").path)
                && fileManager.fileExists(atPath: intellijWatchDir.appendingPathComponent("palette.icls").path)
            let plugin = !jetbrainsConfigDirs().filter(hasIntellijPlugin).isEmpty
            let installed = themed && plugin
            let note: String
            if installed {
                note = "Installed — Palette Theme Sync plugin and watched theme files"
            } else if themed, jetbrainsConfigDirs().isEmpty {
                note = "Theme files ready; open IntelliJ once, then Apply again to install the Palette Theme Sync plugin"
            } else if themed {
                note = "Theme files ready; the Palette Theme Sync plugin is not installed in an IntelliJ config directory"
            } else {
                note = "Not installed — Apply writes theme files and installs the Palette Theme Sync plugin"
            }
            return Status(
                available: true,
                installed: installed,
                path: intellijWatchDir.path,
                note: note
            )
        case .librewolf:
            let manifest = fileManager.fileExists(atPath: librewolfNativeHostPath)
            let hasXPI = librewolfProfiles().contains { profile in
                fileManager.fileExists(atPath: profile + "/extensions/palette-theme@palette.dev.xpi")
            }
            let installed = manifest && hasXPI
            let extensionPath = shortPath(librewolfExtensionPath)
            let note: String
            if installed {
                note = "Installed — Palette Theme extension and native host"
            } else if hasXPI {
                note = "Extension installed — Apply installs the Palette native host"
            } else if fileManager.fileExists(atPath: librewolfExtensionPath) {
                note = "Install the Palette Theme extension in LibreWolf: about:addons → gear icon → Install Add-on From File… → \(extensionPath), then restart LibreWolf"
            } else {
                note = "Not installed — Apply prepares the Palette Theme extension at \(extensionPath) and the native host"
            }
            let staged = !installed && !hasXPI && fileManager.fileExists(atPath: librewolfExtensionPath)
            return Status(
                available: true,
                installed: installed,
                path: staged ? librewolfExtensionPath : nil,
                note: note
            )
        default:
            return Status(available: false, installed: false, path: nil, note: "Not an integration target")
        }
    }

    private func installIntegration(
        _ target: ThemingTarget,
        palette: PalettePalette,
        metadata: PaletteMetadata
    ) -> Outcome {
        do {
            switch target {
            case .zed: return try installZed()
            case .vscode: return try installVSCode(metadata: metadata)
            case .intellij: return try installIntellij(metadata: metadata)
            case .librewolf: return try installLibreWolf()
            default:
                return Outcome(target: target, path: nil, action: .unchanged, error: nil)
            }
        } catch {
            return Outcome(target: target, path: nil, action: .failed, error: error.localizedDescription)
        }
    }

    private func removeIntegration(_ target: ThemingTarget) -> Outcome {
        switch target {
        case .zed:
            let had = fileManager.fileExists(atPath: zedThemePath)
            try? fileManager.removeItem(atPath: resolvePossiblyMissing(zedThemePath))
            return Outcome(target: target, path: zedThemePath, action: had ? .removed : .unchanged, error: nil)
        case .vscode:
            let dir = resolvePossiblyMissing(vscodeExtensionDir)
            let had = fileManager.fileExists(atPath: dir)
            if had { try? fileManager.removeItem(atPath: dir) }
            return Outcome(target: target, path: vscodeExtensionDir, action: had ? .removed : .unchanged, error: nil)
        case .intellij:
            var had = false
            if fileManager.fileExists(atPath: intellijWatchDir.path) {
                try? fileManager.removeItem(at: intellijWatchDir)
                had = true
            }
            for dir in jetbrainsConfigDirs() {
                let plugin = dir + "/plugins/\(Self.intellijPluginFolder)"
                if fileManager.fileExists(atPath: resolvePossiblyMissing(plugin)) {
                    try? fileManager.removeItem(atPath: resolvePossiblyMissing(plugin))
                    had = true
                }
            }
            return Outcome(target: target, path: intellijWatchDir.path, action: had ? .removed : .unchanged, error: nil)
        case .librewolf:
            var had = false
            if fileManager.fileExists(atPath: librewolfNativeHostPath) {
                try? fileManager.removeItem(atPath: resolvePossiblyMissing(librewolfNativeHostPath))
                had = true
            }
            if fileManager.fileExists(atPath: librewolfNativeHostScriptPath) {
                try? fileManager.removeItem(atPath: resolvePossiblyMissing(librewolfNativeHostScriptPath))
                had = true
            }
            if fileManager.fileExists(atPath: librewolfExtensionPath) {
                try? fileManager.removeItem(atPath: librewolfExtensionPath)
                had = true
            }
            for profile in librewolfProfiles() {
                let userJS = profile + "/user.js"
                let resolvedUserJS = resolvePossiblyMissing(userJS)
                guard let existing = try? String(contentsOfFile: resolvedUserJS, encoding: .utf8) else { continue }
                let updated = Self.librewolfUserJS(removingPrefsFrom: existing)
                guard updated != existing else { continue }
                do {
                    if updated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        try fileManager.removeItem(atPath: resolvedUserJS)
                    } else {
                        try writeIntegrationFile(updated, to: userJS)
                    }
                    had = true
                } catch {
                    continue
                }
            }
            return Outcome(target: target, path: librewolfNativeHostPath, action: had ? .removed : .unchanged, error: nil)
        default:
            return Outcome(target: target, path: nil, action: .unchanged, error: nil)
        }
    }

    /// Revert has already swapped the generated files back. Push the restored
    /// generated files into the app integration, or remove it when the previous
    /// palette set did not include that target.
    private func revertIntegration(_ target: ThemingTarget) -> Outcome {
        let hasGenerated: Bool
        switch target {
        case .intellij:
            hasGenerated = fileManager.fileExists(atPath: themeDir.appendingPathComponent("intellij.icls").path)
        default:
            hasGenerated = fileManager.fileExists(atPath: themeFile(target).path)
        }
        guard hasGenerated else { return removeIntegration(target) }
        do {
            switch target {
            case .zed:
                let contents = try String(contentsOf: themeFile(.zed), encoding: .utf8)
                try writeIntegrationFile(contents, to: zedThemePath)
                return Outcome(target: target, path: zedThemePath, action: .restored, error: nil)
            case .vscode:
                let contents = try String(contentsOf: themeFile(.vscode), encoding: .utf8)
                try writeVSCodeFiles(contents, metadataAppearance: nil)
                return Outcome(target: target, path: vscodeExtensionDir, action: .restored, error: nil)
            case .intellij:
                _ = try writeIntellijWatchFiles()
                return Outcome(target: target, path: intellijWatchDir.path, action: .restored, error: nil)
            case .librewolf:
                // The native host reads themeDir/librewolf.json directly.
                return Outcome(target: target, path: librewolfNativeHostPath, action: .restored, error: nil)
            default:
                return Outcome(target: target, path: nil, action: .unchanged, error: nil)
            }
        } catch {
            return Outcome(target: target, path: nil, action: .failed, error: error.localizedDescription)
        }
    }

    private func installZed() throws -> Outcome {
        let contents = try String(contentsOf: themeFile(.zed), encoding: .utf8)
        let settingsBefore = try settingsText(zedSettingsPath)
        guard let settingsAfter = JSONCSetting.set("theme", value: "Palette", in: settingsBefore) else {
            throw IncludeError("Could not update \(shortPath(zedSettingsPath)); fix its JSON and apply again.")
        }
        let before = fileManager.fileExists(atPath: resolvePossiblyMissing(zedThemePath))
            ? try? String(contentsOfFile: resolvePossiblyMissing(zedThemePath), encoding: .utf8)
            : nil
        try writeIntegrationFile(contents, to: zedThemePath)
        try writeSettingsIfChanged(settingsAfter, from: settingsBefore, to: zedSettingsPath)
        let changed = before != contents || settingsAfter != settingsBefore
        return Outcome(
            target: .zed,
            path: zedThemePath,
            action: changed ? .installed : .unchanged,
            error: nil
        )
    }

    private static let vscodePackageJSON = """
    {
      "name": "palette-theme",
      "displayName": "Palette Theme",
      "description": "Palette's live colour theme for VS Code.",
      "version": "1.0.0",
      "publisher": "palette",
      "engines": { "vscode": "^1.75.0" },
      "categories": ["Themes"],
      "contributes": {
        "themes": [
          {
            "label": "Palette Dark",
            "uiTheme": "vs-dark",
            "path": "./themes/palette-dark.json",
            "_watch": true
          },
          {
            "label": "Palette Light",
            "uiTheme": "vs",
            "path": "./themes/palette-light.json",
            "_watch": true
          }
        ]
      }
    }

    """

    private func installVSCode(metadata: PaletteMetadata) throws -> Outcome {
        let contents = try String(contentsOf: themeFile(.vscode), encoding: .utf8)
        let label = metadata.appearance.lowercased() == "light" ? "Palette Light" : "Palette Dark"
        let settingsBefore = try settingsText(vscodeSettingsPath)
        guard let settingsAfter = JSONCSetting.set("workbench.colorTheme", value: label, in: settingsBefore) else {
            throw IncludeError("Could not update \(shortPath(vscodeSettingsPath)); fix its JSON and apply again.")
        }
        let manifestPath = vscodeExtensionDir + "/package.json"
        let manifestBefore = (try? String(contentsOfFile: resolvePossiblyMissing(manifestPath), encoding: .utf8))
        let darkPath = vscodeExtensionDir + "/themes/palette-dark.json"
        let lightPath = vscodeExtensionDir + "/themes/palette-light.json"
        let darkBefore = (try? String(contentsOfFile: resolvePossiblyMissing(darkPath), encoding: .utf8))
        let lightBefore = (try? String(contentsOfFile: resolvePossiblyMissing(lightPath), encoding: .utf8))
        try writeVSCodeFiles(contents, metadataAppearance: metadata.appearance)
        try writeSettingsIfChanged(settingsAfter, from: settingsBefore, to: vscodeSettingsPath)
        let changed = manifestBefore != Self.vscodePackageJSON
            || darkBefore != contents
            || lightBefore != contents
            || settingsAfter != settingsBefore
        return Outcome(
            target: .vscode,
            path: vscodeExtensionDir,
            action: changed ? .installed : .unchanged,
            error: nil
        )
    }

    private func writeVSCodeFiles(_ contents: String, metadataAppearance: String?) throws {
        let themesDir = vscodeExtensionDir + "/themes"
        try writeIntegrationFile(Self.vscodePackageJSON, to: vscodeExtensionDir + "/package.json")
        // VS Code watches the active theme file for FileChangeType.UPDATED, so
        // the theme JSON is truncated and rewritten in the same inode. Writing
        // both variants keeps a dark/light switch ready without another apply.
        for name in ["palette-dark.json", "palette-light.json"] {
            try writeIntegrationFileInPlace(contents, to: themesDir + "/" + name)
        }
    }

    private func installIntellij(metadata: PaletteMetadata) throws -> Outcome {
        guard let resources else {
            throw IncludeError("Palette's bundled Resources are missing; rebuild the app with make app.")
        }
        let jar = resources.appendingPathComponent("Integrations/intellij/palette-theme-sync.jar")
        guard fileManager.fileExists(atPath: jar.path) else {
            throw IncludeError("The Palette Theme Sync plugin JAR is missing from Resources/Integrations/intellij.")
        }
        let dirs = jetbrainsConfigDirs()
        guard !dirs.isEmpty else {
            throw IncludeError("No IntelliJ config directory found under ~/Library/Application Support/JetBrains. Open IntelliJ once, then Apply again.")
        }
        var changed = try writeIntellijWatchFiles()
        let jarData = try Data(contentsOf: jar)
        for dir in dirs {
            let target = dir + "/plugins/\(Self.intellijPluginFolder)/lib/palette-theme-sync.jar"
            let current = try? Data(contentsOf: URL(fileURLWithPath: target))
            if current != jarData {
                try writeDataAtPath(jarData, to: target)
                changed = true
            }
        }
        _ = metadata
        return Outcome(
            target: .intellij,
            path: intellijWatchDir.path,
            action: changed ? .installed : .unchanged,
            error: nil
        )
    }

    /// Stable across launches, unlike Swift's randomized String.hashValue.
    private static func intellijRefreshToken(theme: String, scheme: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in (theme + "\u{0}" + scheme).utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: max(0, 16 - hex.count)) + hex
    }

    private func writeIntellijWatchFiles() throws -> Bool {
        let theme = try String(contentsOf: themeFile(.intellij), encoding: .utf8)
        let scheme = try String(contentsOf: themeDir.appendingPathComponent("intellij.icls"), encoding: .utf8)
        let themePath = intellijWatchDir.appendingPathComponent("palette.theme.json").path
        let schemePath = intellijWatchDir.appendingPathComponent("palette.icls").path
        let tokenPath = intellijWatchDir.appendingPathComponent("refresh.token").path
        let token = Self.intellijRefreshToken(theme: theme, scheme: scheme)

        let themeChanged = (try? String(contentsOfFile: resolvePossiblyMissing(themePath), encoding: .utf8)) != theme
        let schemeChanged = (try? String(contentsOfFile: resolvePossiblyMissing(schemePath), encoding: .utf8)) != scheme
        let tokenChanged = (try? String(contentsOfFile: resolvePossiblyMissing(tokenPath), encoding: .utf8)) != token
        if themeChanged { try writeIntegrationFile(theme, to: themePath) }
        if schemeChanged { try writeIntegrationFile(scheme, to: schemePath) }
        // The token is written last: the plugin reacts to this change only
        // after both theme files are in place.
        if tokenChanged { try writeIntegrationFile(token, to: tokenPath) }
        return themeChanged || schemeChanged || tokenChanged
    }

    private func installLibreWolf() throws -> Outcome {
        guard let resources else {
            throw IncludeError("Palette's bundled Resources are missing; rebuild the app with make app.")
        }
        let xpi = resources.appendingPathComponent("Integrations/librewolf/palette-theme@palette.dev.xpi")
        guard fileManager.fileExists(atPath: xpi.path) else {
            throw IncludeError("The LibreWolf extension XPI is missing from Resources/Integrations/librewolf.")
        }
        let profiles = librewolfProfiles()
        guard !profiles.isEmpty else {
            throw IncludeError("No LibreWolf profile found under ~/Library/Application Support/librewolf/Profiles. Open LibreWolf once, then Apply again.")
        }
        let exe: String
        if executablePath.hasPrefix("/") {
            exe = URL(fileURLWithPath: executablePath).standardizedFileURL.path
        } else {
            exe = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                .appendingPathComponent(executablePath)
                .standardizedFileURL.path
        }
        let script = "#!/bin/sh\nexec \(Self.shellQuoted(exe)) --librewolf-native-host \"$@\"\n"
        // Write the wrapper first so the manifest never points at a missing or
        // non-executable script.
        var changed = try writeLibreWolfWrapper(script, to: librewolfNativeHostScriptPath)
        let manifest: [String: Any] = [
            "name": "dev.palette.theme",
            "description": "Palette theme bridge",
            "path": librewolfNativeHostScriptPath,
            "type": "stdio",
            "allowed_extensions": ["palette-theme@palette.dev"],
        ]
        let manifestData = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        let manifestText = String(decoding: manifestData, as: UTF8.self) + "\n"
        let manifestBefore = try? String(contentsOfFile: resolvePossiblyMissing(librewolfNativeHostPath), encoding: .utf8)
        try writeIntegrationFile(manifestText, to: librewolfNativeHostPath)
        if manifestBefore != manifestText { changed = true }
        let xpiData = try Data(contentsOf: xpi)
        let currentXPI = try? Data(contentsOf: URL(fileURLWithPath: librewolfExtensionPath))
        if currentXPI != xpiData {
            try writeDataAtPath(xpiData, to: librewolfExtensionPath)
            changed = true
        }
        for profile in profiles {
            let userJS = profile + "/user.js"
            let existingUserJS: String?
            if fileManager.fileExists(atPath: userJS) {
                existingUserJS = try? String(contentsOfFile: resolvePossiblyMissing(userJS), encoding: .utf8)
            } else {
                existingUserJS = ""
            }
            if let existingUserJS,
               let updated = Self.librewolfUserJS(addingPrefsTo: existingUserJS),
               updated != existingUserJS {
                try writeIntegrationFile(updated, to: userJS)
                changed = true
            }
        }
        return Outcome(
            target: .librewolf,
            path: librewolfNativeHostPath,
            action: changed ? .installed : .unchanged,
            error: nil
        )
    }

    private static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Atomically writes an executable script and guarantees mode 0755; returns
    /// true when its contents or mode changed.
    private func writeLibreWolfWrapper(_ text: String, to path: String) throws -> Bool {
        let target = try writablePath(path)
        let url = URL(fileURLWithPath: target)
        let data = Data(text.utf8)
        let beforeData = try? Data(contentsOf: url)
        let beforeMode = (try? fileManager.attributesOfItem(atPath: target))?[.posixPermissions] as? NSNumber
        let changed = beforeData != data || (beforeMode?.intValue ?? 0) & 0o777 != 0o755
        guard changed else { return false }
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target)
        return true
    }

    private static let librewolfPrefsStart = "// >>> palette librewolf prefs >>>"
    private static let librewolfPrefsEnd = "// <<< palette librewolf prefs <<<"
    /// The manually installed XPI is unsigned, so LibreWolf must allow unsigned
    /// add-ons; `extensions.autoDisableScopes=0` keeps older sideloaded copies
    /// from being auto-disabled on startup.
    private static let librewolfPrefs: [(key: String, value: String)] = [
        ("xpinstall.signatures.required", "false"),
        ("extensions.autoDisableScopes", "0"),
    ]

    static func librewolfUserJS(addingPrefsTo existing: String) -> String? {
        let stripped = librewolfUserJS(removingPrefsFrom: existing)
        let set = librewolfPrefKeys(in: stripped)
        let missing = Self.librewolfPrefs.filter { !set.contains($0.key) }
        let nl = existing.contains("\r\n") ? "\r\n" : "\n"
        let updated: String
        if missing.isEmpty {
            updated = stripped
        } else {
            let block = ([Self.librewolfPrefsStart]
                + missing.map { "user_pref(\"\($0.key)\", \($0.value));" }
                + [Self.librewolfPrefsEnd]).joined(separator: nl)
            if stripped.isEmpty {
                updated = block + nl
            } else if stripped.utf8.last == UInt8(ascii: "\n") {
                updated = stripped + block + nl
            } else {
                updated = stripped + nl + block + nl
            }
        }
        return updated == existing ? nil : updated
    }

    static func librewolfUserJS(removingPrefsFrom text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        guard let begin = lines.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespacesAndNewlines) == Self.librewolfPrefsStart
        }), let finish = lines[begin...].firstIndex(where: {
            $0.trimmingCharacters(in: .whitespacesAndNewlines) == Self.librewolfPrefsEnd
        }) else { return text }
        lines.removeSubrange(begin...finish)
        return lines.joined(separator: "\n")
    }

    private static func librewolfPrefKeys(in text: String) -> Set<String> {
        var keys = Set<String>()
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.hasPrefix("//"), !trimmed.hasPrefix("/*"),
                  trimmed.contains("user_pref") else { continue }
            guard let open = trimmed.firstIndex(of: "\""),
                  let close = trimmed[trimmed.index(after: open)...].firstIndex(of: "\"") else { continue }
            keys.insert(String(trimmed[trimmed.index(after: open)..<close]))
        }
        return keys
    }

    private func librewolfProfiles() -> [String] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: librewolfProfilesDir) else { return [] }
        return names.sorted().compactMap { name in
            let dir = librewolfProfilesDir + "/" + name
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else { return nil }
            return dir
        }
    }

    private static let intellijPluginFolder = "dev.palette.theme-sync"
    private static let jetbrainsConfigRegex = try? NSRegularExpression(
        pattern: #"^(IntelliJIdea|IdeaIC|WebStorm|PyCharmCE|PyCharm|PhpStorm|GoLand|CLion|RubyMine|Rider|DataGrip|RustRover|Aqua)(\d{4})\.(\d+)$"#
    )

    private func isSupportedJetbrainsConfigName(_ name: String) -> Bool {
        guard let regex = Self.jetbrainsConfigRegex else { return false }
        let range = NSRange(name.startIndex..<name.endIndex, in: name)
        guard let match = regex.firstMatch(in: name, range: range),
              let majorRange = Range(match.range(at: 2), in: name),
              let minorRange = Range(match.range(at: 3), in: name),
              let major = Int(name[majorRange]),
              let minor = Int(name[minorRange]) else { return false }
        return major > 2024 || (major == 2024 && minor >= 3)
    }

    private func jetbrainsConfigDirs() -> [String] {
        let base = home + "/Library/Application Support/JetBrains"
        guard let names = try? fileManager.contentsOfDirectory(atPath: base) else { return [] }
        return names.sorted().compactMap { name in
            guard isSupportedJetbrainsConfigName(name) else { return nil }
            let dir = base + "/" + name
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else { return nil }
            let options = dir + "/options"
            if fileManager.fileExists(atPath: options) { return dir }
            if fileManager.fileExists(atPath: dir + "/plugins") { return dir }
            return nil
        }
    }

    private func hasIntellijPlugin(_ dir: String) -> Bool {
        fileManager.fileExists(
            atPath: dir + "/plugins/\(Self.intellijPluginFolder)/lib/palette-theme-sync.jar"
        )
    }

    // MARK: Integration file helpers

    private func resolvePossiblyMissing(_ path: String) -> String {
        if fileManager.fileExists(atPath: path) {
            return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        }
        return path
    }

    /// Throws when a symlink points at a file that does not exist: writing to
    /// the link path with an atomic rename would replace the user's symlink.
    private func writablePath(_ path: String) throws -> String {
        if let destination = try? fileManager.destinationOfSymbolicLink(atPath: path) {
            let target = destination.hasPrefix("/")
                ? destination
                : URL(fileURLWithPath: path).deletingLastPathComponent()
                    .appendingPathComponent(destination).path
            let normalized = URL(fileURLWithPath: target).standardizedFileURL.path
            guard fileManager.fileExists(atPath: normalized) else {
                throw IncludeError("\(shortPath(path)) is a symlink to a missing file; fix the symlink and apply again.")
            }
            return URL(fileURLWithPath: normalized).resolvingSymlinksInPath().path
        }
        return resolvePossiblyMissing(path)
    }

    private func settingsText(_ path: String) throws -> String {
        let target = try writablePath(path)
        return (try? String(contentsOfFile: target, encoding: .utf8)) ?? ""
    }

    private func writeSettingsIfChanged(_ text: String, from old: String, to path: String) throws {
        guard text != old else { return }
        try write(text, to: try writablePath(path))
    }

    private func writeIntegrationFile(_ text: String, to path: String) throws {
        try write(text, to: try writablePath(path))
    }

    private func writeIntegrationFileInPlace(_ text: String, to path: String) throws {
        let target = try writablePath(path)
        let url = URL(fileURLWithPath: target)
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data(text.utf8)
        if fileManager.fileExists(atPath: target),
           (try? Data(contentsOf: url)) == data {
            return
        }
        if fileManager.fileExists(atPath: target) {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: data)
            try handle.synchronize()
        } else {
            try data.write(to: url, options: .atomic)
        }
    }

    private func writeDataAtPath(_ data: Data, to path: String) throws {
        let target = try writablePath(path)
        let url = URL(fileURLWithPath: target)
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    // MARK: - Files

    private func resolve(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    private func write(_ text: String, to path: String) throws {
        let url = URL(fileURLWithPath: path)
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mode = (try? fileManager.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber
        try Data(text.utf8).write(to: url, options: .atomic)
        if let mode {
            try? fileManager.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
        }
    }

    private func backupIfNeeded(_ plan: Plan, resolved: String, existed: Bool) throws {
        let backup = backupURL(for: plan)
        let created = createdURL(for: plan)
        if existed {
            guard !fileManager.fileExists(atPath: backup.path) else { return }
            try fileManager.createDirectory(at: previousDir, withIntermediateDirectories: true)
            try fileManager.copyItem(at: URL(fileURLWithPath: resolved), to: backup)
        } else {
            guard !fileManager.fileExists(atPath: backup.path),
                  !fileManager.fileExists(atPath: created.path) else { return }
            try fileManager.createDirectory(at: previousDir, withIntermediateDirectories: true)
            try Data().write(to: created)
        }
    }

    private func backupURL(for plan: Plan) -> URL {
        previousDir.appendingPathComponent("\(recordName(plan)).orig")
    }

    private func createdURL(for plan: Plan) -> URL {
        previousDir.appendingPathComponent("\(recordName(plan)).created")
    }

    private func recordName(_ plan: Plan) -> String {
        "\(plan.target.rawValue)-\((plan.path as NSString).lastPathComponent)"
    }

    /// `~` form so status text and includes stay portable across machines.
    public func shortPath(_ path: String) -> String {
        guard path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }
}

private struct IncludeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
