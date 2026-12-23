import CryptoKit
import Foundation
import PaletteCore
import PalettePluginSDK

/// Pure command implementations for the bundled `utils` plugin. Every trigger
/// is declared in `Resources/Plugins/utils/plugin.toml` with
/// `capability = "command"`; the host passes the matched word as the search
/// trigger hint. Nothing here reads the clipboard, files, environment or
/// network, and the query text is never logged.
public enum UtilsCore {
    public static let triggers: [String] = ["uuid", "hash", "epoch", "base64", "jwt", "url"]

    public static let declaration = PluginDeclaration(
        id: "utils",
        name: "Utilities",
        version: "3.2.0",
        capabilities: ["command"],
        triggers: [
            PluginTriggerDeclaration(trigger: "uuid", capability: "command", label: "UUID"),
            PluginTriggerDeclaration(trigger: "hash", capability: "command", label: "Hash"),
            PluginTriggerDeclaration(trigger: "epoch", capability: "command", label: "Epoch"),
            PluginTriggerDeclaration(trigger: "base64", capability: "command", label: "Base64"),
            PluginTriggerDeclaration(trigger: "jwt", capability: "command", label: "JWT"),
            PluginTriggerDeclaration(trigger: "url", capability: "command", label: "URL Encode"),
        ]
    )

    public static func search(request: PluginSearchRequest, now: Date = Date()) -> [PluginRow] {
        search(trigger: request.trigger, query: request.query, limit: request.limit, now: now)
    }

    public static func search(
        trigger: String?,
        query: String,
        limit: Int = 20,
        now: Date = Date()
    ) -> [PluginRow] {
        let resolved = resolvedTrigger(trigger: trigger, query: query)
        let rows: [PluginRow]
        switch resolved.trigger {
        case "uuid":
            rows = uuidRows()
        case "hash":
            rows = hashRows(query: resolved.query)
        case "epoch":
            rows = epochRows(query: resolved.query, now: now)
        case "base64":
            rows = base64Rows(query: resolved.query)
        case "jwt":
            rows = jwtRows(query: resolved.query, now: now)
        case "url":
            rows = urlRows(query: resolved.query)
        default:
            rows = []
        }
        return Array(rows.prefix(max(0, limit)))
    }

    public static func invoke(actionID: String, actionValue: JSONValue? = nil) -> PluginInvokeResult {
        switch actionID {
        case "copy":
            return PluginInvokeResult(ok: true, message: "Copied")
        case "paste":
            return PluginInvokeResult(ok: true, message: "Ready to paste")
        default:
            return PluginInvokeResult(ok: false, message: "Unknown action '\(actionID)'")
        }
    }

    // MARK: - Trigger resolution

    private static func resolvedTrigger(trigger: String?, query: String) -> (trigger: String?, query: String) {
        if let trigger {
            let word = trigger.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if triggers.contains(word) { return (word, query) }
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var first = trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        if first.hasPrefix("/") { first.removeFirst() }
        let word = first.lowercased()
        guard triggers.contains(word) else { return (nil, query) }
        let remainder = trimmed.dropFirst(trimmed.split(whereSeparator: \.isWhitespace).first.map { String($0).count } ?? 0)
        return (word, String(remainder).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - /uuid

    private static func uuidRows() -> [PluginRow] {
        let value = UUID().uuidString.lowercased()
        return [valueRow(
            id: "utils:uuid",
            value: value,
            subtitle: "Version 4 (random) UUID",
            icon: "number",
            badge: "UUID",
            trigger: "uuid",
            kind: "uuid"
        )]
    }

    // MARK: - /hash

    private static func hashRows(query: String) -> [PluginRow] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return [usageRow(
                id: "utils:hash:usage",
                title: "Hash text",
                subtitle: "Type text after /hash to get its SHA-256, SHA-1 and MD5 digests.",
                badge: "HASH",
                icon: "number"
            )]
        }
        let data = Data(query.utf8)
        let count = query.count
        let digests: [(String, String, String)] = [
            ("sha256", "SHA-256", hex(SHA256.hash(data: data))),
            ("sha1", "SHA-1", hex(Insecure.SHA1.hash(data: data))),
            ("md5", "MD5", hex(Insecure.MD5.hash(data: data))),
        ]
        return digests.enumerated().map { index, entry in
            valueRow(
                id: "utils:hash:\(entry.0)",
                value: entry.2,
                subtitle: "\(entry.1) of \(count) \(count == 1 ? "character" : "characters")",
                icon: "number",
                badge: "HASH",
                trigger: "hash",
                kind: entry.0,
                score: 1_000 - Double(index)
            )
        }
    }

    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - /epoch

    private static func epochRows(query: String, now: Date) -> [PluginRow] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let seconds = Int64(now.timeIntervalSince1970.rounded(.down))
            let milliseconds = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
            let iso = isoString(now)
            return [
                valueRow(
                    id: "utils:epoch:now-seconds",
                    value: String(seconds),
                    subtitle: "Current Unix timestamp (seconds)",
                    icon: "clock",
                    badge: "EPOCH",
                    trigger: "epoch",
                    kind: "now-seconds",
                    score: 1_000
                ),
                valueRow(
                    id: "utils:epoch:now-milliseconds",
                    value: String(milliseconds),
                    subtitle: "Current Unix timestamp (milliseconds)",
                    icon: "clock",
                    badge: "EPOCH",
                    trigger: "epoch",
                    kind: "now-milliseconds",
                    score: 999
                ),
                valueRow(
                    id: "utils:epoch:now-iso",
                    value: iso,
                    subtitle: "Current time (ISO 8601, UTC)",
                    icon: "clock",
                    badge: "EPOCH",
                    trigger: "epoch",
                    kind: "now-iso",
                    score: 998
                ),
            ]
        }
        guard let date = parseEpochOrDate(trimmed) else {
            return [usageRow(
                id: "utils:epoch:invalid",
                title: "Invalid timestamp",
                subtitle: "Use Unix seconds (1700000000), milliseconds (1700000000000) or an ISO 8601 date (2024-01-02T03:04:05Z).",
                badge: "EPOCH",
                icon: "exclamationmark.triangle"
            )]
        }
        let seconds = Int64(date.timeIntervalSince1970.rounded(.down))
        let milliseconds = Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
        let iso = isoString(date)
        return [
            valueRow(
                id: "utils:epoch:iso",
                value: iso,
                subtitle: "ISO 8601 (UTC), from \(trimmed)",
                icon: "clock",
                badge: "EPOCH",
                trigger: "epoch",
                kind: "iso",
                score: 1_000
            ),
            valueRow(
                id: "utils:epoch:seconds",
                value: String(seconds),
                subtitle: "Unix seconds",
                icon: "clock",
                badge: "EPOCH",
                trigger: "epoch",
                kind: "seconds",
                score: 999
            ),
            valueRow(
                id: "utils:epoch:milliseconds",
                value: String(milliseconds),
                subtitle: "Unix milliseconds",
                icon: "clock",
                badge: "EPOCH",
                trigger: "epoch",
                kind: "milliseconds",
                score: 998
            ),
        ]
    }

    /// Accepts Unix seconds, Unix milliseconds (12+ digits) or an ISO 8601
    /// date. Rejects values outside years 1...9999 instead of guessing.
    private static func parseEpochOrDate(_ raw: String) -> Date? {
        let numericOnly = raw.unicodeScalars.allSatisfy { scalar in
            let value = scalar.value
            return (value >= 48 && value <= 57) || scalar == "." || scalar == "+" || scalar == "-"
        }
        let digitCount = raw.filter(\.isNumber).count
        if numericOnly, digitCount > 0, let value = Double(raw), value.isFinite {
            let isMilliseconds = digitCount >= 12 && !raw.contains(".")
            let seconds = isMilliseconds ? value / 1000 : value
            guard seconds >= -62_135_596_800, seconds <= 253_402_300_799 else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: raw) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: raw) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.isLenient = false
        for format in ["yyyy-MM-dd", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) { return date }
        }
        return nil
    }

    private static func isoString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    // MARK: - /base64

    private static func base64Rows(query: String) -> [PluginRow] {
        let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else {
            return [usageRow(
                id: "utils:base64:usage",
                title: "Base64 encode or decode",
                subtitle: "Type text after /base64. Valid Base64 input also shows a decoded row.",
                badge: "BASE64",
                icon: "textformat.abc"
            )]
        }
        let encoded = Data(input.utf8).base64EncodedString()
        let count = input.count
        var rows: [PluginRow] = [
            valueRow(
                id: "utils:base64:encode",
                value: encoded,
                subtitle: "Base64 encoding of \(count) \(count == 1 ? "character" : "characters")",
                icon: "textformat.abc",
                badge: "BASE64",
                trigger: "base64",
                kind: "encode",
                score: 1_000
            ),
        ]
        if let decoded = decodeBase64(input) {
            rows.append(valueRow(
                id: "utils:base64:decode",
                value: decoded,
                subtitle: "Decoded Base64 (UTF-8, \(decoded.count) \(decoded.count == 1 ? "character" : "characters"))",
                icon: "textformat.abc",
                badge: "BASE64",
                trigger: "base64",
                kind: "decode",
                score: 999
            ))
        } else if input.hasSuffix("="),
                  input.unicodeScalars.allSatisfy({ scalar in
                      let value = scalar.value
                      return (value >= 65 && value <= 90)
                          || (value >= 97 && value <= 122)
                          || (value >= 48 && value <= 57)
                          || value == 43 || value == 47 || value == 61
                  }) {
            rows.append(usageRow(
                id: "utils:base64:invalid",
                title: "Not valid Base64",
                subtitle: "Expected standard Base64 with correct padding and UTF-8 text; not guessing a decode.",
                badge: "BASE64",
                icon: "exclamationmark.triangle"
            ))
        } else if isBase64Alphabet(input) {
            if input.count % 4 == 0, let data = Data(base64Encoded: input), String(data: data, encoding: .utf8) == nil {
                rows.append(usageRow(
                    id: "utils:base64:binary",
                    title: "Decoded bytes are not UTF-8 text",
                    subtitle: "The input is valid Base64 but does not decode to text, so no decode row is shown.",
                    badge: "BASE64",
                    icon: "exclamationmark.triangle"
                ))
            }
        }
        return rows
    }

    /// Strict standard Base64 with padding and UTF-8 text; never guesses.
    private static func decodeBase64(_ input: String) -> String? {
        guard !input.isEmpty,
              input.count % 4 == 0,
              isBase64Alphabet(input),
              let data = Data(base64Encoded: input),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    private static func isBase64Alphabet(_ input: String) -> Bool {
        guard !input.isEmpty else { return false }
        var padding = 0
        for scalar in input.unicodeScalars {
            let value = scalar.value
            if value == 61 {
                padding += 1
                if padding > 2 { return false }
            } else if padding > 0 {
                return false
            } else if !((value >= 65 && value <= 90)
                        || (value >= 97 && value <= 122)
                        || (value >= 48 && value <= 57)
                        || value == 43 || value == 47) {
                return false
            }
        }
        return true
    }

    // MARK: - /jwt

    private static func jwtRows(query: String, now: Date) -> [PluginRow] {
        var token = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.lowercased().hasPrefix("bearer ") {
            token = String(token.dropFirst("Bearer ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !token.isEmpty else {
            return [usageRow(
                id: "utils:jwt:usage",
                title: "Decode a JWT",
                subtitle: "Paste a JSON Web Token after /jwt. Header and payload are decoded; the signature is never verified.",
                badge: "JWT",
                icon: "key.horizontal"
            )]
        }
        func malformed(_ reason: String) -> [PluginRow] {
            [usageRow(
                id: "utils:jwt:invalid",
                title: "Invalid JWT",
                subtitle: reason,
                badge: "JWT",
                icon: "exclamationmark.triangle"
            )]
        }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty else {
            return malformed("Expected three dot-separated Base64URL parts: header.payload.signature.")
        }
        guard let headerData = decodeBase64URL(parts[0]) else {
            return malformed("The header is not valid Base64URL.")
        }
        guard let payloadData = decodeBase64URL(parts[1]) else {
            return malformed("The payload is not valid Base64URL.")
        }
        guard let headerObject = try? JSONSerialization.jsonObject(with: headerData, options: [.fragmentsAllowed]),
              let headerDict = headerObject as? [String: Any],
              let headerJSON = prettyJSON(headerDict) else {
            return malformed("The header does not decode to a JSON object.")
        }
        guard let payloadObject = try? JSONSerialization.jsonObject(with: payloadData, options: [.fragmentsAllowed]),
              let payloadDict = payloadObject as? [String: Any],
              let payloadJSON = prettyJSON(payloadDict) else {
            return malformed("The payload does not decode to a JSON object.")
        }

        var rows: [PluginRow] = [
            valueRow(
                id: "utils:jwt:header",
                value: headerJSON,
                subtitle: "Decoded JWT header — signature not verified",
                icon: "key.horizontal",
                badge: "JWT",
                trigger: "jwt",
                kind: "header",
                score: 1_000,
                previewText: headerJSON
            ),
            valueRow(
                id: "utils:jwt:payload",
                value: payloadJSON,
                subtitle: "Decoded JWT payload — signature not verified",
                icon: "key.horizontal",
                badge: "JWT",
                trigger: "jwt",
                kind: "payload",
                score: 999,
                previewText: payloadJSON
            ),
        ]
        for (claim, label) in [("iat", "Issued at"), ("nbf", "Not before"), ("exp", "Expires")] {
            guard let seconds = numericClaim(payloadDict[claim]) else { continue }
            guard abs(seconds) <= 253_402_300_799 else { continue }
            let date = Date(timeIntervalSince1970: seconds)
            let iso = isoString(date)
            let relative = relativeTime(from: now, to: date)
            rows.append(valueRow(
                id: "utils:jwt:\(claim)",
                value: iso,
                subtitle: "\(claim) \(Int64(seconds.rounded(.down))) · \(relative) — signature not verified",
                icon: "clock",
                badge: "JWT",
                trigger: "jwt",
                kind: claim,
                score: 990
            ))
        }
        return rows
    }

    private static func decodeBase64URL(_ part: String) -> Data? {
        var value = part.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        guard value.unicodeScalars.allSatisfy({
            let v = $0.value
            return (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || (v >= 48 && v <= 57) || v == 43 || v == 47 || v == 61
        }) else { return nil }
        let remainder = value.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 {
            value += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: value)
    }

    private static func prettyJSON(_ object: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// JSON booleans are NSNumber too; only true numbers count as timestamps.
    private static func numericClaim(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    private static func relativeTime(from now: Date, to date: Date) -> String {
        let delta = date.timeIntervalSince(now)
        let magnitude = abs(delta)
        let text: String
        if magnitude < 1 {
            return "now"
        } else if magnitude < 60 {
            text = "\(Int(magnitude))s"
        } else if magnitude < 3_600 {
            text = "\(Int(magnitude / 60))m"
        } else if magnitude < 86_400 {
            text = "\(Int(magnitude / 3_600))h"
        } else {
            text = "\(Int(magnitude / 86_400))d"
        }
        return delta >= 0 ? "in \(text)" : "\(text) ago"
    }

    // MARK: - /url

    private static func urlRows(query: String) -> [PluginRow] {
        let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else {
            return [usageRow(
                id: "utils:url:usage",
                title: "Percent-encode or decode text",
                subtitle: "Type text after /url to percent-encode it; text containing %XX escapes also decodes.",
                badge: "URL",
                icon: "link"
            )]
        }
        let encoded = percentEncode(input)
        var rows: [PluginRow] = [
            valueRow(
                id: "utils:url:encode",
                value: encoded,
                subtitle: "Percent-encoded (RFC 3986 unreserved characters kept)",
                icon: "link",
                badge: "URL",
                trigger: "url",
                kind: "encode",
                score: 1_000
            ),
        ]
        if input.contains("%") {
            if let decoded = percentDecode(input) {
                rows.append(valueRow(
                    id: "utils:url:decode",
                    value: decoded,
                    subtitle: "Decoded percent-encoding (UTF-8)",
                    icon: "link",
                    badge: "URL",
                    trigger: "url",
                    kind: "decode",
                    score: 999
                ))
            } else {
                rows.append(usageRow(
                    id: "utils:url:invalid",
                    title: "Invalid percent-encoding",
                    subtitle: "Expected %XX escapes forming valid UTF-8; not guessing a decode.",
                    badge: "URL",
                    icon: "exclamationmark.triangle"
                ))
            }
        }
        return rows
    }

    private static func percentEncode(_ input: String) -> String {
        var out = ""
        for byte in input.utf8 {
            if (byte >= 65 && byte <= 90)
                || (byte >= 97 && byte <= 122)
                || (byte >= 48 && byte <= 57)
                || byte == 45 || byte == 46 || byte == 95 || byte == 126 {
                out.unicodeScalars.append(UnicodeScalar(byte))
            } else {
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    private static func percentDecode(_ input: String) -> String? {
        let bytes = Array(input.utf8)
        var out: [UInt8] = []
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 37 {
                guard index + 2 < bytes.count,
                      let high = hexValue(bytes[index + 1]),
                      let low = hexValue(bytes[index + 2]) else { return nil }
                out.append(high * 16 + low)
                index += 3
            } else {
                out.append(byte)
                index += 1
            }
        }
        return String(bytes: out, encoding: .utf8)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: return byte - 48
        case 65...70: return byte - 55
        case 97...102: return byte - 87
        default: return nil
        }
    }

    // MARK: - Row helpers

    private static func valueRow(
        id: String,
        value: String,
        subtitle: String,
        icon: String,
        badge: String,
        trigger: String,
        kind: String,
        score: Double = 1_000,
        previewText: String? = nil
    ) -> PluginRow {
        PluginRow(
            id: id,
            title: value,
            subtitle: subtitle,
            icon: .symbol(icon),
            badge: badge,
            score: score,
            preview: .text(previewText ?? value),
            payload: .object([
                "trigger": .string(trigger),
                "kind": .string(kind),
                "value": .string(value),
            ]),
            actions: [
                PluginAction(id: "copy", title: "Copy", kind: "copy_text", value: .string(value)),
                PluginAction(id: "paste", title: "Paste", kind: "paste_text", value: .string(value)),
            ]
        )
    }

    private static func usageRow(id: String, title: String, subtitle: String, badge: String, icon: String) -> PluginRow {
        PluginRow(
            id: id,
            title: title,
            subtitle: subtitle,
            icon: .symbol(icon),
            badge: badge,
            score: 10_000,
            preview: .text(subtitle)
        )
    }
}
