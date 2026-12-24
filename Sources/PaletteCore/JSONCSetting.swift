import Foundation

/// Surgical edits to a JSON-with-comments settings file. VS Code's and Zed's
/// settings are user-owned and often contain comments, so they are never
/// round-tripped through JSONSerialization. Only one top-level key is replaced
/// or appended; every other byte stays where it was.
public enum JSONCSetting {
    /// Set a top-level string value. An empty file becomes a one-key object.
    public static func set(_ key: String, value: String, in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let literal = quote(value)
        if trimmed.isEmpty {
            return "{\n  \(quote(key)): \(literal)\n}\n"
        }
        let chars = Array(text)
        var index = 0
        guard skipTrivia(chars, &index) else { return nil }
        if index == chars.count {
            // A comment-only JSONC file is an empty object; keep the comments.
            let separator = text.hasSuffix("\n") ? "" : "\n"
            return text + separator + "{\n  \(quote(key)): \(literal)\n}\n"
        }
        guard chars[index] == "{" else { return nil }
        let open = index
        index += 1
        var rootClose: Int?
        var keyRange: Range<Int>?
        var valueRange: Range<Int>?
        var lastValueEnd: Int?
        var trailingComma = false

        while index < chars.count {
            guard skipTrivia(chars, &index) else { return nil }
            guard index < chars.count else { return nil }
            if chars[index] == "}" {
                rootClose = index
                break
            }
            guard chars[index] == "\"" else { return nil }
            let keyStart = index
            skipString(chars, &index)
            let keyEnd = index
            guard keyEnd >= keyStart + 2 else { return nil }
            let rawKey = String(chars[(keyStart + 1)..<(keyEnd - 1)])
            let decodedKey = decodeString(rawKey)
            guard skipTrivia(chars, &index) else { return nil }
            guard index < chars.count, chars[index] == ":" else { return nil }
            index += 1
            guard skipTrivia(chars, &index) else { return nil }
            guard index < chars.count else { return nil }
            let start = index
            skipValue(chars, &index)
            let end = index
            lastValueEnd = end
            trailingComma = false
            if decodedKey == key {
                keyRange = keyStart..<keyEnd
                valueRange = start..<end
            }
            guard skipTrivia(chars, &index) else { return nil }
            guard index < chars.count else { return nil }
            if chars[index] == "," {
                index += 1
                trailingComma = true
                continue
            }
            if chars[index] == "}" {
                rootClose = index
                break
            }
            return nil
        }

        guard let close = rootClose else { return nil }
        if valueRange != nil {
            guard let valueRange else { return nil }
            var updated = String(chars[..<valueRange.lowerBound])
            updated += literal
            updated += String(chars[valueRange.upperBound...])
            return updated
        }
        _ = keyRange
        _ = open

        let property = "\(quote(key)): \(literal)"
        var prefix = String(chars[..<close])
        if let lastValueEnd, !trailingComma {
            // Attach the comma to the last value, before any trailing comment.
            prefix.insert(",", at: prefix.index(prefix.startIndex, offsetBy: lastValueEnd))
        }
        let insertion = prefix.hasSuffix("\n")
            ? "  \(property)\n"
            : "\n  \(property)\n"
        return prefix + insertion + String(chars[close...])
    }

    private static func quote(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    private static func decodeString(_ raw: String) -> String {
        // Keys Palette cares about are plain ASCII; decode the common escapes
        // so an identical key written with escapes still matches.
        var out = ""
        var escaped = false
        for char in raw {
            if escaped {
                switch char {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r": out.append("\r")
                default: out.append(char)
                }
                escaped = false
            } else if char == "\\" {
                escaped = true
            } else {
                out.append(char)
            }
        }
        return out
    }

    @discardableResult
    private static func skipTrivia(_ chars: [Character], _ index: inout Int) -> Bool {
        while index < chars.count {
            let char = chars[index]
            if char.isWhitespace {
                index += 1
            } else if char == "/", index + 1 < chars.count, chars[index + 1] == "/" {
                index += 2
                while index < chars.count, chars[index] != "\n" { index += 1 }
            } else if char == "/", index + 1 < chars.count, chars[index + 1] == "*" {
                index += 2
                while index + 1 < chars.count, !(chars[index] == "*" && chars[index + 1] == "/") {
                    index += 1
                }
                guard index + 1 < chars.count else { return false }
                index += 2
            } else {
                break
            }
        }
        return true
    }

    private static func skipString(_ chars: [Character], _ index: inout Int) {
        guard index < chars.count, chars[index] == "\"" else { return }
        index += 1
        while index < chars.count {
            if chars[index] == "\\" {
                index += 2
            } else if chars[index] == "\"" {
                index += 1
                return
            } else {
                index += 1
            }
        }
    }

    private static func skipValue(_ chars: [Character], _ index: inout Int) {
        guard index < chars.count else { return }
        let first = chars[index]
        if first == "\"" {
            skipString(chars, &index)
            return
        }
        if first == "{" || first == "[" {
            var depth = 0
            while index < chars.count {
                let char = chars[index]
                if char == "\"" {
                    skipString(chars, &index)
                    continue
                }
                if char == "/", index + 1 < chars.count,
                   chars[index + 1] == "/" || chars[index + 1] == "*" {
                    if !skipTrivia(chars, &index) {
                        index = chars.count
                        return
                    }
                    continue
                }
                if char == "{" || char == "[" { depth += 1 }
                if char == "}" || char == "]" {
                    depth -= 1
                    index += 1
                    if depth == 0 { return }
                    continue
                }
                index += 1
            }
            return
        }
        while index < chars.count {
            let char = chars[index]
            if char == "," || char == "}" || char == "]" || char.isWhitespace { return }
            if char == "/", index + 1 < chars.count,
               chars[index + 1] == "/" || chars[index + 1] == "*" { return }
            index += 1
        }
    }
}
