#!/usr/bin/env swift
// Live-harness checker. Compares the generated palette files, the live Neovim
// highlight state, kitty's live colours, fish/Starship, the provider dumps and
// (when Screen Recording is granted) real window capture pixels.
//
// Usage:
//   checker.swift palette <themeDir> --home <sandboxHome> [--source theme|wallpaper]
//       [--variant faithful|vivid] [--theme-id <id>] [--faithful-json <palette.json>]
//   checker.swift nvim <socket> <themeDir> [label]
//   checker.swift kitty <kittyBinary> <socket> <themeDir> [label]
//   checker.swift fish <sandboxHome> <themeDir> [label]
//   checker.swift pixels <png> <themeDir> [--variant faithful|vivid]
//   checker.swift provider <dump.json> <providerID> [--title-regex <re>] [--allow-empty]
//   checker.swift scope <dump.json> <regex> [label]
//   checker.swift changed <themeDirA> <themeDirB> [label]
//   checker.swift blank <png>   (exit 0 when blank/black capture)
import AppKit
import Foundation

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    let suffix = detail.isEmpty ? "" : " — \(detail)"
    print("\(ok ? "PASS" : "FAIL") \(name)\(suffix)")
    if !ok { failures += 1 }
}
func finish() -> Never {
    exit(failures == 0 ? 0 : 1)
}

struct Color {
    var r: Double
    var g: Double
    var b: Double

    init?(hex raw: String) {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let number = Int(value, radix: 16) else { return nil }
        r = Double((number >> 16) & 0xff) / 255
        g = Double((number >> 8) & 0xff) / 255
        b = Double(number & 0xff) / 255
    }

    init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    var hex: String {
        String(format: "#%02x%02x%02x",
               Int((min(1, max(0, r)) * 255).rounded()),
               Int((min(1, max(0, g)) * 255).rounded()),
               Int((min(1, max(0, b)) * 255).rounded()))
    }

    var luminance: Double {
        func linear(_ v: Double) -> Double {
            v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    func contrast(with other: Color) -> Double {
        let a = luminance
        let b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    var saturation: Double {
        let hi = max(r, g, b)
        let lo = min(r, g, b)
        return hi <= 0 ? 0 : (hi - lo) / hi
    }

    var lightness: Double { (max(r, g, b) + min(r, g, b)) / 2 }
    var distance: Double { sqrt(pow(max(r, g, b) - min(r, g, b), 2)) }
}

func parseHex(_ value: String) -> String? {
    Color(hex: value)?.hex
}

func read(_ path: String) -> String? {
    try? String(contentsOfFile: path, encoding: .utf8)
}

func regexGroups(_ pattern: String, in text: String) -> [[String]] {
    guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
    let range = NSRange(text.startIndex..., in: text)
    return re.matches(in: text, range: range).map { match in
        (0..<match.numberOfRanges).compactMap { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }
}

func firstGroup(_ pattern: String, in text: String) -> String? {
    guard let match = regexGroups(pattern, in: text).first else { return nil }
    return match.count > 1 ? match[1] : match[0]
}

func colorByte(_ value: Any?) -> String? {
    guard let number = value as? NSNumber else { return nil }
    let v = number.intValue
    guard v >= 0 else { return nil }
    return String(format: "#%06x", v & 0xffffff)
}

// MARK: - Generated files

struct GeneratedTheme {
    let dir: String
    let palette: [String: Any]
    var background: Color { Color(hex: palette["background"] as? String ?? "")! }
    var foreground: Color { Color(hex: palette["foreground"] as? String ?? "")! }
    var accent: Color { Color(hex: palette["accent"] as? String ?? "")! }
    var ansi: [String] { palette["ansi"] as? [String] ?? [] }
    var source: String { palette["source"] as? String ?? "" }
    var theme: String { palette["theme"] as? String ?? "" }
    var themeID: String { palette["theme_id"] as? String ?? "" }
    var variant: String { palette["wallpaper_variant"] as? String ?? "" }
    var kitty: [String: String] = [:]
    var nvimStrings: [String: String] = [:]
    var nvimAnsi: [String] = []
    var fish: [String] = []
    var selectionBackground: Color?
    var selectionForeground: Color?
    var muted: Color?

    init?(dir: String) {
        self.dir = dir
        guard let data = FileManager.default.contents(atPath: dir + "/palette.json"),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        palette = object
        guard let ansi = object["ansi"] as? [String], ansi.count == 16 else { return nil }
        if let text = read(dir + "/kitty.conf") {
            for line in text.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
                let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
                guard parts.count == 2 else { continue }
                kitty[String(parts[0]).lowercased()] = String(parts[1]).trimmingCharacters(in: .whitespaces)
            }
        }
        if let text = read(dir + "/nvim.lua") {
            for key in ["bg", "fg", "selection", "selectionFg", "muted", "surface", "elevated", "border", "cursor", "cursorText"] {
                if let value = regexGroups("\\b\(key)\\s*=\\s*\"(#[0-9a-fA-F]{6})\"", in: text).first {
                    nvimStrings[key] = value[1].lowercased()
                }
            }
            if let block = firstGroup("ansi\\s*=\\s*\\{([^}]*)\\}", in: text) {
                nvimAnsi = regexGroups("#[0-9a-fA-F]{6}", in: block).compactMap { $0.first?.lowercased() }
            }
        }
        if let text = read(dir + "/fish.fish") {
            fish = text.components(separatedBy: .newlines)
        }
        if let value = nvimStrings["selection"] { selectionBackground = Color(hex: value) }
        if let value = nvimStrings["selectionFg"] { selectionForeground = Color(hex: value) }
        if let value = nvimStrings["muted"] { muted = Color(hex: value) }
    }

    func fishLine(_ key: String) -> String? {
        fish.first { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.hasPrefix("set -g \(key) ") || trimmed.hasPrefix("set -g \(key)\t")
        }
    }

    func fishColor(_ key: String) -> String? {
        guard let line = fishLine(key) else { return nil }
        return line.split(whereSeparator: { $0 == " " || $0 == "\t" }).last.map(String.init)
    }
}

func requireEqual(_ name: String, _ actual: String?, _ expected: String, caseInsensitive: Bool = true) {
    guard let actual else {
        check(name, false, "missing (expected \(expected))")
        return
    }
    let equal = caseInsensitive ? actual.lowercased() == expected.lowercased() : actual == expected
    check(name, equal, equal ? actual : "got \(actual), expected \(expected)")
}

func checkPalette(_ args: [String]) -> Never {
    guard args.count >= 2 else { print("palette: missing themeDir"); exit(2) }
    let dir = args[1]
    var home = ""
    var expectedSource = ""
    var expectedVariant = ""
    var expectedThemeID = ""
    var faithfulPath = ""
    var i = 2
    while i < args.count {
        switch args[i] {
        case "--home": home = args[i + 1]; i += 2
        case "--source": expectedSource = args[i + 1]; i += 2
        case "--variant": expectedVariant = args[i + 1]; i += 2
        case "--theme-id": expectedThemeID = args[i + 1]; i += 2
        case "--faithful-json", "--faithful-dir": faithfulPath = args[i + 1]; i += 2
        default: print("palette: unknown argument \(args[i])"); exit(2)
        }
    }
    guard let theme = GeneratedTheme(dir: dir) else {
        check("palette.json", false, "unreadable or invalid at \(dir)")
        finish()
    }
    let ansi = theme.ansi
    check("palette.json shape", ansi.count == 16 && Color(hex: theme.palette["background"] as? String ?? "") != nil,
          "source=\(theme.source) theme=\(theme.theme) variant=\(theme.variant)")
    if !expectedSource.isEmpty {
        check("palette.source", theme.source == expectedSource, "got '\(theme.source)', expected '\(expectedSource)'")
    }
    if !expectedVariant.isEmpty {
        check("palette.variant", theme.variant == expectedVariant, "got '\(theme.variant)', expected '\(expectedVariant)'")
    }
    if !expectedThemeID.isEmpty {
        check("palette.theme_id", theme.themeID == expectedThemeID, "got '\(theme.themeID)', expected '\(expectedThemeID)'")
    }
    guard let bg = Color(hex: theme.palette["background"] as? String ?? ""),
          let fg = Color(hex: theme.palette["foreground"] as? String ?? ""),
          let accent = Color(hex: theme.palette["accent"] as? String ?? ""),
          let kittyBg = theme.kitty["background"].flatMap(Color.init(hex:)),
          let kittyFg = theme.kitty["foreground"].flatMap(Color.init(hex:)),
          let selectionBg = theme.selectionBackground,
          let selectionFg = theme.selectionForeground,
          let kittySelectionBg = theme.kitty["selection_background"].flatMap(Color.init(hex:)),
          let kittySelectionFg = theme.kitty["selection_foreground"].flatMap(Color.init(hex:)),
          let muted = theme.muted else {
        check("palette.colours", false, "missing background/foreground/selection")
        finish()
    }

    // Generated files agree with palette.json.
    requireEqual("theme.kitty.background", theme.kitty["background"], bg.hex)
    requireEqual("theme.kitty.foreground", theme.kitty["foreground"], fg.hex)
    requireEqual("theme.kitty.cursor", theme.kitty["cursor"], accent.hex)
    requireEqual("theme.kitty.selection_background", theme.kitty["selection_background"], selectionBg.hex)
    requireEqual("theme.kitty.selection_foreground", theme.kitty["selection_foreground"], selectionFg.hex)
    var kittyAnsiOK = true
    for index in 0..<16 where parseHex(theme.kitty["color\(index)"] ?? "") != ansi[index].lowercased() {
        kittyAnsiOK = false
    }
    check("theme.kitty.ansi", kittyAnsiOK, "color0...color15 match palette.json")
    requireEqual("theme.nvim.bg", theme.nvimStrings["bg"], bg.hex)
    requireEqual("theme.nvim.fg", theme.nvimStrings["fg"], fg.hex)
    requireEqual("theme.nvim.selection", theme.nvimStrings["selection"], selectionBg.hex)
    requireEqual("theme.nvim.selectionFg", theme.nvimStrings["selectionFg"], selectionFg.hex)
    check("theme.nvim.ansi", theme.nvimAnsi == ansi.map { $0.lowercased() }, "\(theme.nvimAnsi.count) slots")
    let nvimText = read(dir + "/nvim.lua") ?? ""
    check("theme.nvim.VisualPair",
          nvimText.contains("Visual = { fg = p.selectionFg, bg = p.selection }")
            && nvimText.contains("VisualNOS = { fg = p.selectionFg, bg = p.selection }"),
          "Visual and VisualNOS use the selection pair")
    let noHash: (String) -> String = { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#")).lowercased() }
    requireEqual("theme.fish.normal", theme.fishColor("fish_color_normal"), noHash(fg.hex))
    requireEqual("theme.fish.command", theme.fishColor("fish_color_command"), noHash(ansi[4]))
    requireEqual("theme.fish.string", theme.fishColor("fish_color_string"), noHash(ansi[2]))
    requireEqual("theme.fish.param", theme.fishColor("fish_color_param"), noHash(ansi[6]))
    requireEqual("theme.fish.error", theme.fishColor("fish_color_error"), noHash(ansi[1]))
    requireEqual("theme.fish.comment", theme.fishColor("fish_color_comment"), noHash(muted.hex))
    let searchLine = theme.fishLine("fish_color_search_match") ?? ""
    check("theme.fish.searchMatch",
          searchLine.lowercased().contains(noHash(selectionFg.hex))
            && searchLine.lowercased().contains("--background=\(noHash(selectionBg.hex))"),
          searchLine.isEmpty ? "missing" : searchLine)

    // Zellij generated theme.
    let zellijText = read(dir + "/zellij.kdl") ?? ""
    let zellijExpected: [(String, String)] = [
        ("fg", fg.hex), ("bg", bg.hex), ("black", ansi[0]), ("red", ansi[1]),
        ("green", ansi[2]), ("yellow", ansi[3]), ("blue", ansi[4]), ("magenta", ansi[5]),
        ("cyan", ansi[6]), ("white", ansi[7]), ("orange", ansi[3]), ("gray", muted.hex),
    ]
    var zellijOK = true
    for (key, expected) in zellijExpected {
        let value = firstGroup("(?m)^\\s*\(key)\\s+\"(#[0-9a-fA-F]{6})\"", in: zellijText)
        if value?.lowercased() != expected.lowercased() { zellijOK = false }
    }
    check("theme.zellij.colours", zellijOK, "themes.palette matches palette.json roles")

    // Starship copy and fish snippet.
    let starship = (read(dir + "/starship-theme.toml") ?? "").lowercased()
    let needed = [ansi[1], ansi[2], ansi[3], ansi[4], ansi[5]]
    check("theme.starship.colours",
          !starship.isEmpty && starship.contains("generated by palette")
            && needed.allSatisfy { starship.contains($0.lowercased()) },
          "starship-theme.toml carries the palette ANSI hex values")
    let snippet = read(dir + "/starship-palette.fish") ?? ""
    check("theme.starship.snippet",
          snippet.contains("set -gx STARSHIP_CONFIG ")
            && snippet.contains("/starship-theme.toml")
            && snippet.contains("/fish.fish"),
          "starship-palette.fish exports STARSHIP_CONFIG")

    // Contrast contract.
    let selectionBand = selectionBg.contrast(with: bg)
    let selectionText = selectionFg.contrast(with: selectionBg)
    let bodyText = fg.contrast(with: bg)
    check("contrast.selectionBand", selectionBand >= 2.0,
          String(format: "%.2f:1 (>= 2.0) %@ on %@", selectionBand, selectionBg.hex, bg.hex))
    check("contrast.selectionText", selectionText >= 4.5 - 0.0001,
          String(format: "%.2f:1 (>= 4.5) %@ on %@", selectionText, selectionFg.hex, selectionBg.hex))
    check("contrast.bodyText", bodyText >= 4.5 - 0.0001,
          String(format: "%.2f:1 (>= 4.5) %@ on %@", bodyText, fg.hex, bg.hex))
    check("theme.kittySelectionMatchesNvim",
          kittySelectionBg.hex == selectionBg.hex && kittySelectionFg.hex == selectionFg.hex,
          "\(kittySelectionBg.hex)/\(kittySelectionFg.hex)")
    _ = (kittyBg, kittyFg, accent)

    var minAnsiContrast = Double.infinity
    for slot in 1...14 {
        guard let color = Color(hex: ansi[slot]) else { minAnsiContrast = 0; continue }
        minAnsiContrast = min(minAnsiContrast, color.contrast(with: bg))
    }
    // Faithful is pywal-accurate and may keep a dark picture's low-contrast
    // slots; the readability and separation gates apply to curated themes and
    // to Vivid's contrast/saturation contract.
    let faithfulWallpaper = expectedSource == "wallpaper" && expectedVariant == "faithful"
    if !faithfulWallpaper {
        let ansiMinimum = expectedVariant == "vivid" ? 4.4 : 2.5
        check("contrast.ansi", minAnsiContrast >= ansiMinimum - 0.0001,
              String(format: "min %.2f:1 over slots 1...14 (>= %.1f)", minAnsiContrast, ansiMinimum))
        let distinct = Set(ansi[1...14].map { $0.lowercased() }).count
        check("palette.ansiDistinct", distinct >= 10, "\(distinct) distinct slots among 1...14")
    }

    if expectedVariant == "vivid" {
        let dark = bg.luminance < 0.2
        check("vivid.darkBackground", dark, String(format: "background %@ luminance %.3f", bg.hex, bg.luminance))
        let pastel = ansi[1...14].compactMap(Color.init(hex:)).filter {
            $0.lightness > 0.8 && $0.saturation < 0.3
        }.count
        check("vivid.noPastelWashout", pastel <= 3, "\(pastel) pastel-white slots (<= 3)")
        let meanSaturation = ansi[1...14].compactMap(Color.init(hex:)).map(\.saturation).reduce(0, +) / 14
        check("vivid.saturationFloor", meanSaturation > 0.2,
              String(format: "mean ANSI saturation %.2f", meanSaturation))
        if !faithfulPath.isEmpty {
            guard let faithful = GeneratedTheme(dir: faithfulPath) else {
                check("vivid.vsFaithful", false, "unreadable faithful palette")
                finish()
            }
            let fAnsi = faithful.ansi
            let changed = ansi != fAnsi
            check("vivid.differsFromFaithful", changed, "ANSI arrays differ")
            let faithfulSat = fAnsi[1...14].compactMap(Color.init(hex:)).map(\.saturation).reduce(0, +) / 14
            check("vivid.moreSaturated",
                  meanSaturation > faithfulSat + 0.005,
                  String(format: "%.2f > %.2f", meanSaturation, faithfulSat))
            let fBg = faithful.background
            let fMin = (1...14).compactMap { slot in
                Color(hex: fAnsi[slot]).map { $0.contrast(with: fBg) }
            }.min() ?? 0
            check("vivid.contrastNotLower", minAnsiContrast >= fMin - 0.01,
                  String(format: "%.2f >= %.2f", minAnsiContrast, fMin))
        }
    }

    // Sandbox managed blocks installed exactly once.
    if !home.isEmpty {
        let blocks: [(String, String, String, String)] = [
            ("kitty", home + "/.config/kitty/kitty.conf", "# >>> palette theme >>>", "# <<< palette theme <<<"),
            ("ghostty", home + "/.config/ghostty/config", "# >>> palette theme >>>", "# <<< palette theme <<<"),
            ("zellij", home + "/.config/zellij/config.kdl", "// >>> palette theme >>>", "// <<< palette theme <<<"),
            ("nvim", home + "/.config/nvim/init.lua", "-- >>> palette theme >>>", "-- <<< palette theme <<<"),
            ("fish", home + "/.config/fish/config.fish", "# >>> palette theme >>>", "# <<< palette theme <<<"),
            ("zsh", home + "/.zshrc", "# >>> palette theme >>>", "# <<< palette theme <<<"),
        ]
        for (name, path, start, end) in blocks {
            let text = read(path) ?? ""
            let starts = text.components(separatedBy: start).count - 1
            let ends = text.components(separatedBy: end).count - 1
            check("include.\(name)", starts == 1 && ends == 1,
                  "\(starts) start / \(ends) end marker(s)")
        }
        let zellijConfig = read(home + "/.config/zellij/config.kdl") ?? ""
        check("include.zellij.themeKeys",
              zellijConfig.contains("theme \"palette\"")
                && zellijConfig.contains("theme_dark \"palette\"")
                && zellijConfig.contains("theme_light \"palette\""),
              "theme/theme_dark/theme_light point at palette")
        let kittyConfig = read(home + "/.config/kitty/kitty.conf") ?? ""
        check("include.kitty.themeInclude",
              (kittyConfig.contains("include ~/.config/palette/theme/kitty.conf")
                || kittyConfig.contains("include \(dir)/kitty.conf"))
                && kittyConfig.contains("listen_on unix:${TMPDIR}palette-kitty-{kitty_pid}"),
              "include and managed listener present")
    }
    finish()
}

// MARK: - Live Neovim

func runProcess(_ arguments: [String], environment: [String: String]? = nil, timeout: Double = 8) -> (Int32, String, String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: arguments[0])
    process.arguments = Array(arguments.dropFirst())
    if let environment {
        var env = ProcessInfo.processInfo.environment
        for (key, value) in environment { env[key] = value }
        process.environment = env
    }
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    do { try process.run() } catch { return (-1, "", error.localizedDescription) }
    let deadline = Date().addingTimeInterval(timeout)
    while process.isRunning, Date() < deadline {
        Thread.sleep(forTimeInterval: 0.02)
    }
    if process.isRunning {
        process.terminate()
        return (-2, "", "timed out")
    }
    let stdout = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let stderr = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return (process.terminationStatus, stdout, stderr)
}

func checkNvim(_ args: [String]) -> Never {
    guard args.count >= 3 else { print("nvim: missing socket/themeDir"); exit(2) }
    let socket = args[1]
    let dir = args[2]
    let label = args.count > 3 ? args[3] : "nvim"
    guard let theme = GeneratedTheme(dir: dir),
          let normalBg = Color(hex: theme.nvimStrings["bg"] ?? ""),
          let normalFg = Color(hex: theme.nvimStrings["fg"] ?? ""),
          let selectionBg = theme.selectionBackground,
          let selectionFg = theme.selectionForeground,
          let muted = theme.muted,
          theme.ansi.count == 16 else {
        check("\(label).theme", false, "unreadable generated theme")
        finish()
    }
    let expr = """
    luaeval('vim.json.encode({normal=vim.api.nvim_get_hl(0,{name="Normal"}),visual=vim.api.nvim_get_hl(0,{name="Visual"}),visualnos=vim.api.nvim_get_hl(0,{name="VisualNOS"}),comment=vim.api.nvim_get_hl(0,{name="Comment"}),string=vim.api.nvim_get_hl(0,{name="String"}),number=vim.api.nvim_get_hl(0,{name="Number"}),keyword=vim.api.nvim_get_hl(0,{name="Keyword"}),type=vim.api.nvim_get_hl(0,{name="Type"}),func=vim.api.nvim_get_hl(0,{name="Function"}),diagError=vim.api.nvim_get_hl(0,{name="DiagnosticError"}),diagWarn=vim.api.nvim_get_hl(0,{name="DiagnosticWarn"}),colorsName=vim.g.colors_name or ""})')
    """
    let nvim = "/opt/homebrew/bin/nvim"
    let result = runProcess([nvim, "--server", socket, "--remote-expr", expr])
    guard result.0 == 0,
          let data = result.1.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        check("\(label).rpc", false, "remote-expr failed: \(result.2.trimmingCharacters(in: .whitespacesAndNewlines)) \(result.1)")
        finish()
    }
    let normal = object["normal"] as? [String: Any] ?? [:]
    let visual = object["visual"] as? [String: Any] ?? [:]
    let visualNOS = object["visualnos"] as? [String: Any] ?? [:]
    check("\(label).rpc", true, "socket \(socket)")
    check("\(label).colorsName", (object["colorsName"] as? String) == "palette",
          "colors_name=\((object["colorsName"] as? String) ?? "")")
    requireEqual("\(label).Normal.fg", colorByte(normal["fg"]), normalFg.hex)
    requireEqual("\(label).Normal.bg", colorByte(normal["bg"]), normalBg.hex)
    requireEqual("\(label).Visual.bg", colorByte(visual["bg"]), selectionBg.hex)
    requireEqual("\(label).Visual.fg", colorByte(visual["fg"]), selectionFg.hex)
    requireEqual("\(label).VisualNOS.bg", colorByte(visualNOS["bg"]), selectionBg.hex)
    let visualBg = colorByte(visual["bg"]).flatMap(Color.init(hex:))
    let visualFg = colorByte(visual["fg"]).flatMap(Color.init(hex:))
    check("\(label).Visual.contrast",
          (visualBg?.contrast(with: normalBg) ?? 0) >= 2.0 && (visualFg.map { $0.contrast(with: visualBg!) } ?? 0) >= 4.5,
          "band \(String(format: "%.2f", visualBg?.contrast(with: normalBg) ?? 0)):1, text \(String(format: "%.2f", (visualFg.map { $0.contrast(with: visualBg!) } ?? 0))):1")
    let expectedGroups: [(String, String, Color)] = [
        ("comment", "Comment", muted),
        ("string", "String", Color(hex: theme.ansi[2])!),
        ("number", "Number", Color(hex: theme.ansi[3])!),
        ("keyword", "Keyword", Color(hex: theme.ansi[5])!),
        ("type", "Type", Color(hex: theme.ansi[6])!),
        ("func", "Function", Color(hex: theme.ansi[4])!),
        ("diagError", "DiagnosticError", Color(hex: theme.ansi[1])!),
        ("diagWarn", "DiagnosticWarn", Color(hex: theme.ansi[3])!),
    ]
    var groupColors = Set<String>()
    var groupsOK = true
    for (key, name, expected) in expectedGroups {
        let group = object[key] as? [String: Any] ?? [:]
        let actual = colorByte(group["fg"])
        if actual?.lowercased() != expected.hex { groupsOK = false }
        if let actual { groupColors.insert(actual.lowercased()) }
        _ = name
    }
    check("\(label).syntax", groupsOK && groupColors.count >= 4,
          "groups match palette roles (\(groupColors.count) distinct colours)")
    finish()
}

// MARK: - Live kitty

func checkKitty(_ args: [String]) -> Never {
    guard args.count >= 4 else { print("kitty: missing binary/socket/themeDir"); exit(2) }
    let binary = args[1]
    let socket = args[2]
    let dir = args[3]
    let label = args.count > 4 ? args[4] : "kitty"
    guard let theme = GeneratedTheme(dir: dir),
          let bg = Color(hex: theme.palette["background"] as? String ?? ""),
          let fg = Color(hex: theme.palette["foreground"] as? String ?? ""),
          let selectionBg = theme.selectionBackground,
          let selectionFg = theme.selectionForeground else {
        check("\(label).theme", false, "unreadable generated theme")
        finish()
    }
    let result = runProcess([binary, "@", "--to", "unix:" + socket, "get-colors"])
    guard result.0 == 0 else {
        check("\(label).rpc", false, "kitty get-colors failed: \(result.2.trimmingCharacters(in: .whitespacesAndNewlines))")
        finish()
    }
    var colours: [String: String] = [:]
    for line in result.1.components(separatedBy: .newlines) {
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard parts.count >= 2 else { continue }
        colours[parts[0].lowercased()] = parts[1].lowercased()
    }
    check("\(label).rpc", !colours.isEmpty, "socket \(socket)")
    requireEqual("\(label).background", colours["background"], bg.hex)
    requireEqual("\(label).foreground", colours["foreground"], fg.hex)
    requireEqual("\(label).selection_background", colours["selection_background"], selectionBg.hex)
    requireEqual("\(label).selection_foreground", colours["selection_foreground"], selectionFg.hex)
    var ansiOK = true
    for index in 0..<16 where colours["color\(index)"] != theme.ansi[index].lowercased() {
        ansiOK = false
    }
    check("\(label).ansi", ansiOK, "color0...color15 match palette.json")
    _ = (selectionBg.contrast(with: bg), selectionFg.contrast(with: selectionBg))
    finish()
}

// MARK: - Fish + Starship

func checkFish(_ args: [String]) -> Never {
    guard args.count >= 3 else { print("fish: missing home/themeDir"); exit(2) }
    let home = args[1]
    let dir = args[2]
    let label = args.count > 3 ? args[3] : "fish"
    guard let theme = GeneratedTheme(dir: dir),
          let bg = Color(hex: theme.palette["background"] as? String ?? ""),
          let fg = Color(hex: theme.palette["foreground"] as? String ?? ""),
          let selectionBg = theme.selectionBackground,
          let selectionFg = theme.selectionForeground else {
        check("\(label).theme", false, "unreadable generated theme")
        finish()
    }
    _ = bg
    let command = """
    source "$HOME/.config/fish/config.fish"; echo "normal=$fish_color_normal"; echo "command=$fish_color_command"; echo "string=$fish_color_string"; echo "error=$fish_color_error"; echo "selection=$fish_color_selection"; echo "search=$fish_color_search_match"; echo "starship=$STARSHIP_CONFIG"
    """
    let env = [
        "HOME": home,
        "XDG_CONFIG_HOME": home + "/.config",
        "XDG_DATA_HOME": home + "/.local/share",
        "XDG_CACHE_HOME": home + "/.cache",
        "PATH": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
    ]
    let result = runProcess(["/opt/homebrew/bin/fish", "--no-config", "-c", command], environment: env)
    guard result.0 == 0 else {
        check("\(label).source", false, "fish failed: \(result.2)")
        finish()
    }
    var values: [String: String] = [:]
    for line in result.1.components(separatedBy: .newlines) {
        if let eq = line.firstIndex(of: "=") {
            values[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
    }
    let noHash: (String) -> String = { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#")).lowercased() }
    requireEqual("\(label).normal", values["normal"]?.lowercased(), noHash(fg.hex))
    requireEqual("\(label).command", values["command"]?.lowercased(), noHash(theme.ansi[4]))
    requireEqual("\(label).string", values["string"]?.lowercased(), noHash(theme.ansi[2]))
    requireEqual("\(label).error", values["error"]?.lowercased(), noHash(theme.ansi[1]))
    check("\(label).selection",
          (values["selection"] ?? "").lowercased().contains("--background=\(noHash(selectionBg.hex))"),
          values["selection"] ?? "missing")
    check("\(label).searchMatch",
          (values["search"] ?? "").lowercased().contains(noHash(selectionFg.hex))
            && (values["search"] ?? "").lowercased().contains("--background=\(noHash(selectionBg.hex))"),
          values["search"] ?? "missing")
    let starshipConfig = values["starship"] ?? ""
    check("\(label).STARSHIP_CONFIG", starshipConfig == dir + "/starship-theme.toml", starshipConfig)
    let starshipText = (read(dir + "/starship-theme.toml") ?? "").lowercased()
    check("\(label).starshipPalette",
          [theme.ansi[1], theme.ansi[2], theme.ansi[3], theme.ansi[4], theme.ansi[5]]
            .allSatisfy { starshipText.contains($0.lowercased()) },
          "generated Starship config carries palette ANSI colours")
    // Starship's own renderer resolves the generated config; the prompt line
    // must emit truecolor from the palette rather than a default ANSI slot.
    let prompt = runProcess(["/opt/homebrew/bin/starship", "module", "character"], environment: [
        "STARSHIP_CONFIG": dir + "/starship-theme.toml",
        "PATH": "/opt/homebrew/bin:/usr/bin:/bin",
        "TERM": "xterm-256color",
    ])
    let escape = resultBytes(prompt.1)
    let rgb = expectedTruecolor(hex: theme.ansi[2]) + expectedTruecolor(hex: theme.ansi[1])
    check("\(label).starshipRenders",
          prompt.0 == 0 && (escape.contains(expectedTruecolor(hex: theme.ansi[2])) || escape.contains(expectedTruecolor(hex: theme.ansi[1]))),
          "starship module character uses palette truecolor")
    _ = rgb
    finish()
}

func resultBytes(_ text: String) -> [UInt8] { Array(text.utf8) }

func expectedTruecolor(hex: String) -> [UInt8] {
    guard let color = Color(hex: hex) else { return [] }
    let r = Int((color.r * 255).rounded())
    let g = Int((color.g * 255).rounded())
    let b = Int((color.b * 255).rounded())
    return Array("38;2;\(r);\(g);\(b)".utf8)
}

// MARK: - Pixel sampling

func checkPixels(_ args: [String]) -> Never {
    guard args.count >= 3 else { print("pixels: missing png/themeDir"); exit(2) }
    let png = args[1]
    let dir = args[2]
    var variant = ""
    var label = "pixels"
    var pidFile = ""
    var i = 3
    while i < args.count {
        if args[i] == "--variant", i + 1 < args.count { variant = args[i + 1]; i += 2 }
        else if args[i] == "--label", i + 1 < args.count { label = args[i + 1]; i += 2 }
        else if args[i] == "--pidfile", i + 1 < args.count { pidFile = args[i + 1]; i += 2 }
        else { i += 1 }
    }
    guard let theme = GeneratedTheme(dir: dir),
          let bg = Color(hex: theme.palette["background"] as? String ?? ""),
          let selectionBg = theme.selectionBackground,
          let muted = theme.muted,
          theme.ansi.count == 16 else {
        check("\(label).theme", false, "unreadable generated theme")
        finish()
    }
    guard let data = FileManager.default.contents(atPath: png),
          let source = NSBitmapImageRep(data: data),
          var image = source.cgImage else {
        check("\(label).read", false, "cannot read \(png)")
        finish()
    }
    if !pidFile.isEmpty {
        guard let raw = read(pidFile),
              let pid = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let window = windowBounds(pid: pid) else {
            check("\(label).window", false, "no on-screen window for pid in \(pidFile)")
            finish()
        }
        let displayWidth = Double(CGDisplayBounds(CGMainDisplayID()).width)
        let scale = displayWidth > 0 ? Double(source.pixelsWide) / displayWidth : 2
        let crop = CGRect(
            x: Double(window.x) * scale,
            y: Double(window.y) * scale,
            width: Double(window.width) * scale,
            height: Double(window.height) * scale
        ).integral
        guard let cropped = image.cropping(to: crop) else {
            check("\(label).crop", false, "could not crop \(crop) from \(source.pixelsWide)x\(source.pixelsHigh)")
            finish()
        }
        image = cropped
    }
    let imageWidth = image.width
    let imageHeight = image.height
    let targetWidth = min(2000, max(1, imageWidth))
    let targetHeight = max(1, Int(Double(imageHeight) * Double(targetWidth) / Double(imageWidth)))
    guard let context = CGContext(
        data: nil,
        width: targetWidth,
        height: targetHeight,
        bitsPerComponent: 8,
        bytesPerRow: targetWidth * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { check("\(label).context", false, "CGContext failed"); finish() }
    context.interpolationQuality = .none
    context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
    guard let raw = context.data else { check("\(label).data", false, "no bitmap data"); finish() }
    let bytes = raw.bindMemory(to: UInt8.self, capacity: targetWidth * targetHeight * 4)
    var samples: [Color] = []
    samples.reserveCapacity(targetWidth * targetHeight)
    for y in 0..<targetHeight {
        for x in 0..<targetWidth {
            let offset = (y * targetWidth + x) * 4
            let alpha = Double(bytes[offset + 3]) / 255
            if alpha > 0.5 {
                samples.append(Color(
                    r: Double(bytes[offset]) / 255,
                    g: Double(bytes[offset + 1]) / 255,
                    b: Double(bytes[offset + 2]) / 255
                ))
            }
        }
    }
    func near(_ sample: Color, _ target: Color, tolerance: Double = 0.09) -> Bool {
        abs(sample.r - target.r) <= tolerance
            && abs(sample.g - target.g) <= tolerance
            && abs(sample.b - target.b) <= tolerance
    }
    let total = max(1, samples.count)
    let bgCount = samples.filter { near($0, bg, tolerance: 0.06) }.count
    let bgFraction = Double(bgCount) / Double(total)
    check("\(label).background", bgFraction >= 0.20,
          String(format: "%@ %.0f%% of window", bg.hex, bgFraction * 100))
    let selectionSamples = samples.filter { near($0, selectionBg, tolerance: 0.09) }
    let selectionFraction = Double(selectionSamples.count) / Double(total)
    check("\(label).selectionBand", selectionSamples.count >= 30 && selectionFraction >= 0.0001,
          String(format: "%@ %.2f%% of window (%d px)", selectionBg.hex, selectionFraction * 100, selectionSamples.count))
    if let first = selectionSamples.first {
        let avg = Color(
            r: selectionSamples.map(\.r).reduce(0, +) / Double(selectionSamples.count),
            g: selectionSamples.map(\.g).reduce(0, +) / Double(selectionSamples.count),
            b: selectionSamples.map(\.b).reduce(0, +) / Double(selectionSamples.count)
        )
        let measured = avg.contrast(with: bg)
        check("\(label).selectionContrast", measured >= 2.0,
              String(format: "%.2f:1 sampled band %@ on %@", measured, avg.hex, bg.hex))
        _ = first
    }
    let syntaxTargets: [(String, Color)] = [
        ("comment", muted),
        ("string", Color(hex: theme.ansi[2])!),
        ("number", Color(hex: theme.ansi[3])!),
        ("keyword", Color(hex: theme.ansi[5])!),
        ("function", Color(hex: theme.ansi[4])!),
        ("type", Color(hex: theme.ansi[6])!),
    ]
    var present: [String] = []
    for (name, target) in syntaxTargets {
        let count = samples.filter { near($0, target, tolerance: 0.11) }.count
        if count >= 8 { present.append(name) }
    }
    check("\(label).syntaxColours", present.count >= 3,
          "\(present.count) of \(syntaxTargets.count) syntax colours present (\(present.joined(separator: ",")))")
    let whiteFraction = Double(samples.filter { $0.r > 0.82 && $0.g > 0.82 && $0.b > 0.82 }.count) / Double(total)
    let pastelFraction = Double(samples.filter {
        min($0.r, $0.g, $0.b) > 0.6 && $0.saturation < 0.25
    }.count) / Double(total)
    if variant == "vivid" {
        check("\(label).vividBackgroundDark", bg.luminance < 0.2,
              String(format: "luminance %.3f", bg.luminance))
        check("\(label).vividNoWashout", whiteFraction < 0.20 && pastelFraction < 0.25,
              String(format: "near-white %.1f%%, pastel %.1f%%", whiteFraction * 100, pastelFraction * 100))
    }
    finish()
}

func windowBounds(pid: Int) -> (x: Int, y: Int, width: Int, height: Int)? {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
        return nil
    }
    for info in windows {
        guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.intValue == pid else { continue }
        let bounds = info[kCGWindowBounds as String] as? [String: Any] ?? [:]
        let x = (bounds["X"] as? NSNumber)?.intValue ?? 0
        let y = (bounds["Y"] as? NSNumber)?.intValue ?? 0
        let width = (bounds["Width"] as? NSNumber)?.intValue ?? 0
        let height = (bounds["Height"] as? NSNumber)?.intValue ?? 0
        if width > 20, height > 20 { return (x, y, width, height) }
    }
    return nil
}

// MARK: - Provider dumps

func checkProvider(_ args: [String]) -> Never {
    guard args.count >= 3 else { print("provider: missing dump/id"); exit(2) }
    let dump = args[1]
    let provider = args[2]
    var titleRegex = ""
    var allowEmpty = false
    var label = "provider.\(provider)"
    var i = 3
    while i < args.count {
        if args[i] == "--title-regex", i + 1 < args.count { titleRegex = args[i + 1]; i += 2 }
        else if args[i] == "--allow-empty" { allowEmpty = true; i += 1 }
        else if args[i] == "--label", i + 1 < args.count { label = args[i + 1]; i += 2 }
        else { i += 1 }
    }
    guard let data = FileManager.default.contents(atPath: dump),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let items = object["items"] as? [[String: Any]] else {
        check(label, false, "unreadable dump \(dump)")
        finish()
    }
    let matching = items.filter { ($0["providerID"] as? String) == provider }
    if matching.isEmpty && allowEmpty {
        check(label, true, "empty state (0 rows) accepted")
        finish()
    }
    var candidates = matching
    if !titleRegex.isEmpty, let re = try? NSRegularExpression(pattern: titleRegex, options: [.caseInsensitive]) {
        candidates = matching.filter { item in
            let title = item["title"] as? String ?? ""
            return re.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) != nil
        }
    }
    let firstTitle = candidates.first?["title"] as? String ?? ""
    check(label, !candidates.isEmpty,
          candidates.isEmpty ? "no matching row in \(dump) (\(matching.count) rows for provider)" : "row '\(firstTitle)'")
    finish()
}

func checkSelection(_ args: [String]) -> Never {
    guard args.count >= 5, let expectedSelected = Int(args[2]), let expectedSelectable = Int(args[3]) else {
        print("selection: missing dump/counts/label")
        exit(2)
    }
    let dump = args[1]
    let label = args[4]
    guard let data = FileManager.default.contents(atPath: dump),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let items = object["items"] as? [[String: Any]] else {
        check(label, false, "unreadable dump \(dump)")
        finish()
    }
    let selected = items.filter { ($0["selected"] as? Bool) == true }
    let selectable = items.filter { ($0["selectable"] as? Bool) == true }
    let selectedCount = object["selectedCount"] as? Int ?? -1
    let onlySelectableSelected = selected.allSatisfy { ($0["selectable"] as? Bool) == true }
    let ok = selectedCount == expectedSelected
        && selected.count == expectedSelected
        && selectable.count == expectedSelectable
        && onlySelectableSelected
    let top = items.first?["title"] as? String ?? ""
    check(label, ok, "selected=\(selected.count) selectable=\(selectable.count) top='\(top)'")
    finish()
}

func checkArgv(_ args: [String]) -> Never {
    guard args.count >= 4 else { print("argv: missing log/label/expected"); exit(2) }
    let log = args[1]
    let label = args[2]
    let expected = Array(args.dropFirst(3))
    guard let text = try? String(contentsOfFile: log, encoding: .utf8) else {
        check(label, false, "missing log \(log)")
        finish()
    }
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    check(label, lines == expected, lines.joined(separator: " "))
    finish()
}

func checkScope(_ args: [String]) -> Never {
    guard args.count >= 3 else { print("scope: missing dump/regex"); exit(2) }
    let dump = args[1]
    let pattern = args[2]
    let label = args.count > 3 ? args[3] : "scope"
    guard let data = FileManager.default.contents(atPath: dump),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let scope = object["scopeLabel"] as? String,
          let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
        check(label, false, "unreadable dump")
        finish()
    }
    let ok = re.firstMatch(in: scope, range: NSRange(scope.startIndex..., in: scope)) != nil
    check(label, ok, "scopeLabel='\(scope)'")
    finish()
}

func checkChanged(_ args: [String]) -> Never {
    guard args.count >= 3 else { print("changed: missing dirs"); exit(2) }
    let label = args.count > 3 ? args[3] : "changed"
    guard let first = GeneratedTheme(dir: args[1]), let second = GeneratedTheme(dir: args[2]) else {
        check("\(label).read", false, "unreadable palette directories")
        finish()
    }
    let bgChanged = first.palette["background"] as? String != second.palette["background"] as? String
    let ansiChanged = first.ansi != second.ansi
    let selectionChanged = first.nvimStrings["selection"] != second.nvimStrings["selection"]
    check("\(label).paletteChanged", bgChanged && ansiChanged && selectionChanged,
          "background/ANSI/selection changed between applies")
    finish()
}

func checkBlank(_ args: [String]) -> Never {
    guard args.count >= 2 else { print("blank: missing png"); exit(2) }
    guard let data = FileManager.default.contents(atPath: args[1]),
          let source = NSBitmapImageRep(data: data),
          let image = source.cgImage else {
        print("blank: unreadable \(args[1])")
        exit(2)
    }
    let width = min(200, max(1, source.pixelsWide))
    let height = max(1, Int(Double(source.pixelsHigh) * Double(width) / Double(source.pixelsWide)))
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { print("blank: context failed"); exit(2) }
    context.interpolationQuality = .none
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let raw = context.data else { print("blank: no data"); exit(2) }
    let bytes = raw.bindMemory(to: UInt8.self, capacity: width * height * 4)
    var nonBlack = 0
    var colours = Set<Int>()
    let total = width * height
    for i in 0..<total {
        let offset = i * 4
        let r = Int(bytes[offset]), g = Int(bytes[offset + 1]), b = Int(bytes[offset + 2])
        if max(r, max(g, b)) > 8 { nonBlack += 1 }
        colours.insert((r >> 4) << 8 | (g >> 4) << 4 | (b >> 4))
    }
    let fraction = Double(nonBlack) / Double(total)
    print(String(format: "nonblack=%.1f%% unique=%d", fraction * 100, colours.count))
    exit(fraction < 0.01 || colours.count < 8 ? 0 : 1)
}

let argv = CommandLine.arguments
guard argv.count >= 2 else {
    print("usage: checker.swift <palette|nvim|kitty|fish|pixels|provider|selection|argv|scope> ...")
    exit(2)
}
switch argv[1] {
case "palette": checkPalette(Array(argv.dropFirst()))
case "nvim": checkNvim(Array(argv.dropFirst()))
case "kitty": checkKitty(Array(argv.dropFirst()))
case "fish": checkFish(Array(argv.dropFirst()))
case "pixels": checkPixels(Array(argv.dropFirst()))
case "provider": checkProvider(Array(argv.dropFirst()))
case "selection": checkSelection(Array(argv.dropFirst()))
case "argv": checkArgv(Array(argv.dropFirst()))
case "scope": checkScope(Array(argv.dropFirst()))
case "changed": checkChanged(Array(argv.dropFirst()))
case "blank": checkBlank(Array(argv.dropFirst()))
default:
    print("unknown mode \(argv[1])")
    exit(2)
}
