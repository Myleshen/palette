import CryptoKit
import Foundation
import TOMLKit

/// A user-editable template could not be rendered or would write a file the
/// target app cannot read. The message names the template so the status line
/// points at one file.
public enum ThemingTemplateError: Error, Equatable, LocalizedError {
    case unknownToken(String, file: String)
    case unreadable(file: String, reason: String)
    case invalid(file: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .unknownToken(let token, let file):
            return "\(file): unknown template token {{\(token)}}. Use a placeholder from THEMING.md or remove it."
        case .unreadable(let file, let reason):
            return "\(file): could not read template — \(reason)"
        case .invalid(let file, let reason):
            return "\(file): \(reason)"
        }
    }
}

/// Placeholder templates for the files Palette generates. A template is
/// rendered on every apply: placeholders are substituted, the Palette header is
/// prepended, the result is validated, then written. Colours therefore stay
/// live while the user edits structure.
public enum ThemingTemplates {
    public static let directoryName = "templates"

    /// One template per generated artifact. `starship-theme.toml` is derived
    /// from the user's own config, and the data exports are not templated.
    public static func fileName(for target: ThemingTarget) -> String? {
        switch target {
        case .kitty: return "kitty.conf"
        case .ghostty: return "ghostty.conf"
        case .zellij: return "zellij-theme.kdl"
        case .nvim: return "nvim.lua"
        case .fish: return "fish.fish"
        case .zsh: return "zsh.zsh"
        case .bat: return "bat.tmTheme"
        case .delta: return "delta.gitconfig"
        case .btop: return "btop.theme"
        case .yazi: return "yazi.toml"
        case .starship, .vscode, .zed, .intellij, .librewolf: return nil
        }
    }

    public static func builtIn(for target: ThemingTarget) -> String? {
        ThemingBuiltinTemplates.template(for: target)
    }

    static let manifestName = ".palette-manifest.json"

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Template text Palette shipped before the palette-aware nvim snap fix.
    /// An unedited copy of it is upgraded like any other stale built-in.
    static func isLegacyBuiltin(_ text: String, name: String) -> Bool {
        guard name == "nvim.lua" else { return false }
        return text.contains("for _, hex in ipairs(p.ansi) do allowed")
            && !text.contains("palette_colours")
    }

    static func loadManifest(in directory: URL, fileManager: FileManager) -> [String: String] {
        let url = directory.appendingPathComponent(manifestName)
        guard let data = try? Data(contentsOf: url),
              let value = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return value
    }

    static func saveManifest(_ manifest: [String: String], in directory: URL, fileManager: FileManager) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(manifest)
        try data.write(to: directory.appendingPathComponent(manifestName), options: .atomic)
    }

    /// Seeds the directory and refreshes built-ins the user has not edited.
    /// A template Palette wrote itself (hash recorded in the manifest) is
    /// replaced when the built-in changes; an edited one is never touched.
    @discardableResult
    public static func writeMissing(
        to directory: URL,
        fileManager: FileManager = .default
    ) throws -> [String] {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var created: [String] = []
        var manifest = loadManifest(in: directory, fileManager: fileManager)
        var manifestChanged = false
        for target in ThemingTarget.allCases {
            guard let name = fileName(for: target), let contents = builtIn(for: target) else { continue }
            let text = normalized(contents)
            let url = directory.appendingPathComponent(name)
            if !fileManager.fileExists(atPath: url.path) {
                try Data(text.utf8).write(to: url, options: .atomic)
                manifest[name] = digest(text)
                manifestChanged = true
                created.append(name)
                continue
            }
            guard let existing = try? String(contentsOf: url, encoding: .utf8) else { continue }
            if let recorded = manifest[name] {
                // Unedited Palette copy: keep it current with the built-in.
                if existing != text, digest(existing) == recorded {
                    try Data(text.utf8).write(to: url, options: .atomic)
                    manifest[name] = digest(text)
                    manifestChanged = true
                    created.append(name)
                }
            } else if existing == text {
                manifest[name] = digest(text)
                manifestChanged = true
            } else if isLegacyBuiltin(existing, name: name) {
                try Data(text.utf8).write(to: url, options: .atomic)
                manifest[name] = digest(text)
                manifestChanged = true
                created.append(name)
            }
        }
        if manifestChanged { try saveManifest(manifest, in: directory, fileManager: fileManager) }
        return created
    }

    /// Restores every template to the built-in content, discarding edits.
    @discardableResult
    public static func resetAll(
        to directory: URL,
        fileManager: FileManager = .default
    ) throws -> [String] {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var restored: [String] = []
        var manifest = loadManifest(in: directory, fileManager: fileManager)
        for target in ThemingTarget.allCases {
            guard let name = fileName(for: target), let contents = builtIn(for: target) else { continue }
            let text = normalized(contents)
            try Data(text.utf8).write(
                to: directory.appendingPathComponent(name),
                options: .atomic
            )
            manifest[name] = digest(text)
            restored.append(name)
        }
        try saveManifest(manifest, in: directory, fileManager: fileManager)
        return restored
    }

    public static func read(
        _ target: ThemingTarget,
        directory: URL,
        fileManager: FileManager = .default
    ) throws -> (name: String, contents: String)? {
        guard let name = fileName(for: target) else { return nil }
        let url = directory.appendingPathComponent(name)
        guard fileManager.fileExists(atPath: url.path) else {
            return builtIn(for: target).map { (name, normalized($0)) }
        }
        do {
            return (name, try String(contentsOf: url, encoding: .utf8))
        } catch {
            throw ThemingTemplateError.unreadable(file: name, reason: error.localizedDescription)
        }
    }

    /// Read (user copy or built-in) → substitute → header → validate. Throwing
    /// keeps the previous generated file untouched when a template is broken.
    public static func render(
        for target: ThemingTarget,
        palette: PalettePalette,
        metadata: PaletteMetadata,
        directory: URL?,
        fileManager: FileManager = .default
    ) throws -> String? {
        guard let name = fileName(for: target) else { return nil }
        let template: String
        if let directory {
            template = try read(target, directory: directory, fileManager: fileManager)?.contents
                ?? normalized(builtIn(for: target) ?? "")
        } else {
            template = normalized(builtIn(for: target) ?? "")
        }
        let values = ThemingRenderer.templateValues(for: target, palette: palette, metadata: metadata)
        var body = try substitute(template, values: values, file: name)
        if !body.hasSuffix("\n") { body += "\n" }
        let output = withHeader(body, for: target, metadata: metadata)
        try validate(output, for: target, file: name)
        return output
    }

    static func normalized(_ text: String) -> String {
        text.hasSuffix("\n") ? text : text + "\n"
    }

    /// Literal `{{token}}` substitution. Any token not in `values` fails rather
    /// than leaking braces into a config the target app then rejects.
    static func substitute(
        _ template: String,
        values: [String: String],
        file: String
    ) throws -> String {
        let pattern = #"\{\{([^{}]*)\}\}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return template }
        let range = NSRange(template.startIndex..<template.endIndex, in: template)
        var output = ""
        var cursor = template.startIndex
        for match in regex.matches(in: template, range: range) {
            guard let whole = Range(match.range, in: template),
                  let tokenRange = Range(match.range(at: 1), in: template) else { continue }
            let token = template[tokenRange].trimmingCharacters(in: .whitespaces)
            guard let value = values[token] else {
                throw ThemingTemplateError.unknownToken(token, file: file)
            }
            output += template[cursor..<whole.lowerBound]
            output += value
            cursor = whole.upperBound
        }
        output += template[cursor...]
        return output
    }

    private static func withHeader(
        _ body: String,
        for target: ThemingTarget,
        metadata: PaletteMetadata
    ) -> String {
        // XML declares its encoding first; every other format takes the header
        // at the top. Both keep Palette metadata out of user-editable content.
        if target == .bat {
            let xmlHeader = metadata.header(comment: "#")
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { line -> String in
                    let text = line.hasPrefix("# ") ? String(line.dropFirst(2)) : String(line)
                    return "<!-- \(text) -->"
                }
                .joined(separator: "\n")
            guard body.hasPrefix("<?xml"), let newline = body.firstIndex(of: "\n") else {
                return xmlHeader + "\n" + body
            }
            let first = body[..<newline]
            let rest = body[body.index(after: newline)...]
            return first + "\n" + xmlHeader + "\n" + rest
        }
        let comment = target == .zellij ? "//" : (target == .nvim ? "--" : "#")
        // btop's theme file has no blank line between the header and the
        // first key; the other formats do.
        return metadata.header(comment: comment) + (target == .btop ? "\n" : "\n\n") + body
    }

    // MARK: - Validation

    /// The native parsers are not on CI, so the checks mirror what they reject:
    /// XML well-formedness, TOML structure, balanced KDL/Lua delimiters and
    /// line shapes for the flat formats. They are deliberately permissive about
    /// content so a user's own directive is not called invalid.
    static func validate(_ text: String, for target: ThemingTarget, file: String) throws {
        if text.contains("\0") {
            throw ThemingTemplateError.invalid(file: file, reason: "contains a NUL byte")
        }
        switch target {
        case .bat:
            do {
                _ = try XMLDocument(xmlString: text)
            } catch {
                throw ThemingTemplateError.invalid(file: file, reason: "not well-formed XML — \(error.localizedDescription)")
            }
        case .yazi:
            do {
                _ = try TOMLTable(string: text)
            } catch {
                throw ThemingTemplateError.invalid(file: file, reason: "not valid TOML — \(error.localizedDescription)")
            }
        case .zellij:
            try checkBalanced(text, lineComment: "//", file: file, language: "KDL")
            for (index, line) in text.components(separatedBy: "\n").enumerated()
            where line.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
                throw ThemingTemplateError.invalid(
                    file: file,
                    reason: "line \(index + 1) starts with #; KDL comments use //"
                )
            }
        case .nvim:
            try checkBalanced(text, lineComment: "--", file: file, language: "Lua")
            for (index, line) in text.components(separatedBy: "\n").enumerated()
            where line.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
                throw ThemingTemplateError.invalid(
                    file: file,
                    reason: "line \(index + 1) starts with #; Lua comments use --"
                )
            }
        case .ghostty:
            for (index, line) in text.components(separatedBy: "\n").enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
                guard trimmed.contains("=") else {
                    throw ThemingTemplateError.invalid(
                        file: file, reason: "line \(index + 1) is not a key = value directive"
                    )
                }
            }
        case .btop:
            for (index, line) in text.components(separatedBy: "\n").enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
                guard trimmed.hasSuffix("\"") || trimmed.hasPrefix("theme[") else {
                    throw ThemingTemplateError.invalid(
                        file: file, reason: "line \(index + 1) is not a theme[key]=\"value\" line"
                    )
                }
            }
        case .delta:
            for (index, line) in text.components(separatedBy: "\n").enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix("[") else { continue }
                guard trimmed.contains("=") else {
                    throw ThemingTemplateError.invalid(
                        file: file, reason: "line \(index + 1) is not a git config key = value line"
                    )
                }
            }
        case .kitty, .fish, .zsh:
            for (index, line) in text.components(separatedBy: "\n").enumerated() {
                guard !line.trimmingCharacters(in: .whitespaces).hasPrefix("#") else { continue }
                guard balancedQuotes(line) else {
                    throw ThemingTemplateError.invalid(file: file, reason: "line \(index + 1) has an unterminated quote")
                }
            }
        default:
            break
        }
    }

    /// Braces and quotes outside strings and line comments. A deleted closing
    /// brace is the common hand-edit failure in KDL and Lua.
    private static func checkBalanced(
        _ text: String,
        lineComment: String,
        file: String,
        language: String
    ) throws {
        var depth = 0
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            var inString = false
            var quote: Character = "\""
            var escaped = false
            var cursor = line.startIndex
            while cursor < line.endIndex {
                let character = line[cursor]
                if !inString {
                    if line[cursor...].hasPrefix(lineComment) { break }
                    if character == "\"" || character == "'" {
                        inString = true
                        quote = character
                    } else if character == "{" {
                        depth += 1
                    } else if character == "}" {
                        depth -= 1
                        if depth < 0 {
                            throw ThemingTemplateError.invalid(
                                file: file, reason: "line \(index + 1) closes a block that was not opened"
                            )
                        }
                    }
                } else if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == quote {
                    inString = false
                }
                cursor = line.index(after: cursor)
            }
            if inString {
                throw ThemingTemplateError.invalid(
                    file: file, reason: "line \(index + 1) has an unterminated string"
                )
            }
        }
        if depth != 0 {
            throw ThemingTemplateError.invalid(
                file: file, reason: "unbalanced braces in \(language) — \(depth) block\(depth == 1 ? "" : "s") still open"
            )
        }
    }

    private static func balancedQuotes(_ line: String) -> Bool {
        var inString = false
        var quote: Character = "\""
        var escaped = false
        for character in line {
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == quote {
                    inString = false
                }
            } else if character == "\"" || character == "'" {
                inString = true
                quote = character
            }
        }
        return !inString
    }
}
