import Foundation

/// Pure developer conversions: number bases, CSS px/rem, colour formats and
/// WCAG contrast. No network, no UI.
enum CalculatorDev {
    private struct BaseTarget {
        let name: String
        let radix: Int
    }

    private static let baseTargets: [String: BaseTarget] = [
        "hex": BaseTarget(name: "hex", radix: 16),
        "hexadecimal": BaseTarget(name: "hex", radix: 16),
        "base 16": BaseTarget(name: "hex", radix: 16),
        "base16": BaseTarget(name: "hex", radix: 16),
        "bin": BaseTarget(name: "binary", radix: 2),
        "binary": BaseTarget(name: "binary", radix: 2),
        "base 2": BaseTarget(name: "binary", radix: 2),
        "base2": BaseTarget(name: "binary", radix: 2),
        "oct": BaseTarget(name: "octal", radix: 8),
        "octal": BaseTarget(name: "octal", radix: 8),
        "base 8": BaseTarget(name: "octal", radix: 8),
        "base8": BaseTarget(name: "octal", radix: 8),
        "dec": BaseTarget(name: "decimal", radix: 10),
        "decimal": BaseTarget(name: "decimal", radix: 10),
        "base 10": BaseTarget(name: "decimal", radix: 10),
        "base10": BaseTarget(name: "decimal", radix: 10),
    ]

    static func solve(_ text: String) -> Calculator.Answer? {
        if let answer = baseConversion(text) { return answer }
        if let answer = cssConversion(text) { return answer }
        if let answer = colorContrast(text) { return answer }
        if let answer = colorConversion(text) { return answer }
        return nil
    }

    // MARK: - Number bases

    private static func baseConversion(_ text: String) -> Calculator.Answer? {
        // Function form: hex(255), bin(10), oct(8)
        if let match = Calculator.regexMatches(#"^(hex|bin|oct)\((.+)\)$"#, in: text).first,
           let name = Calculator.capture(match, 1, in: text)?.lowercased(),
           let inner = Calculator.capture(match, 2, in: text),
           let value = integralValue(inner) {
            let radix = name == "hex" ? 16 : (name == "bin" ? 2 : 8)
            let target = radix == 16 ? "hex" : (radix == 2 ? "binary" : "octal")
            return baseAnswer(
                value: value,
                radix: radix,
                display: "\(name)(\(inner.trimmingCharacters(in: .whitespaces)))",
                source: Calculator.format(Double(value)),
                targetName: target
            )
        }

        for (lhs, rhs) in Calculator.conversionSplits(text) {
            let key = rhs.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard let target = baseTargets[key] else { continue }
            guard let value = integralValue(lhs) else { continue }
            return baseAnswer(
                value: value,
                radix: target.radix,
                display: text,
                source: Calculator.format(Double(value)),
                targetName: target.name
            )
        }
        return nil
    }

    private static func integralValue(_ raw: String) -> Int64? {
        guard let result = Calculator.evaluate(raw), result.value.isFinite else { return nil }
        let value = result.value
        // Exact integer range for Double; also keeps Int64 conversion safe.
        guard value.rounded() == value, abs(value) <= 9_007_199_254_740_991 else { return nil }
        return Int64(value)
    }

    private static func baseAnswer(value: Int64, radix: Int, display: String, source: String, targetName: String) -> Calculator.Answer {
        let sign = value < 0 ? "-" : ""
        let magnitude = value.magnitude
        let digits: String
        switch radix {
        case 16: digits = "0x" + String(magnitude, radix: 16, uppercase: true)
        case 2: digits = "0b" + String(magnitude, radix: 2, uppercase: false)
        case 8: digits = "0o" + String(magnitude, radix: 8, uppercase: false)
        default: digits = String(magnitude)
        }
        return Calculator.Answer(
            title: sign + digits,
            detail: "\(display) · \(source) → \(targetName)",
            value: Double(value)
        )
    }

    // MARK: - CSS px / rem (16px root)

    private static func cssConversion(_ text: String) -> Calculator.Answer? {
        let pattern = #"^(.+?)\s*(px|rem)\s*(?:->|→|\bto\b|\bin\b|\bas\b)\s*(px|rem)$"#
        guard let match = Calculator.regexMatches(pattern, in: text).first,
              let expr = Calculator.capture(match, 1, in: text),
              let from = Calculator.capture(match, 2, in: text)?.lowercased(),
              let to = Calculator.capture(match, 3, in: text)?.lowercased(),
              from != to,
              let result = Calculator.evaluate(expr), result.value.isFinite
        else { return nil }
        let converted = from == "px" ? result.value / 16 : result.value * 16
        guard converted.isFinite else { return nil }
        return Calculator.Answer(
            title: "\(Calculator.format(converted))\(to)",
            detail: "\(text) · 1rem = 16px",
            value: converted
        )
    }

    // MARK: - Colour

    private struct Color {
        let r: Int
        let g: Int
        let b: Int

        var hex: String { String(format: "#%02X%02X%02X", r, g, b) }
        var rgb: String { "rgb(\(r), \(g), \(b))" }

        func luminance() -> Double {
            func linear(_ channel: Int) -> Double {
                let c = Double(channel) / 255
                return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
    }

    private static let colorToken = #"(?:#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6})|rgba?\([^)]*\))"#

    private static func parseColor(_ raw: String) -> Color? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") {
            let digits = String(text.dropFirst())
            guard digits.count == 3 || digits.count == 6, digits.allSatisfy(\.isHexDigit) else { return nil }
            if digits.count == 3 {
                let expanded = digits.map { "\($0)\($0)" }.joined()
                return hexColor(expanded)
            }
            return hexColor(digits)
        }
        guard Calculator.matchesFully(#"rgba?\([^)]*\)"#, text) else { return nil }
        let numbers = Calculator.regexMatches(#"\d+(?:\.\d+)?"#, in: text).compactMap {
            Calculator.capture($0, 0, in: text).flatMap(Double.init)
        }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 && $0 <= 255 && $0.rounded() == $0 }) else { return nil }
        return Color(r: Int(numbers[0]), g: Int(numbers[1]), b: Int(numbers[2]))
    }

    private static func hexColor(_ digits: String) -> Color? {
        guard let value = UInt32(digits, radix: 16) else { return nil }
        return Color(
            r: Int((value >> 16) & 0xFF),
            g: Int((value >> 8) & 0xFF),
            b: Int(value & 0xFF)
        )
    }

    private static func colorContrast(_ text: String) -> Calculator.Answer? {
        let pattern = "^(" + colorToken + #")\s+(?:on|vs\.?|against|over)\s+("# + colorToken + ")$"
        guard let match = Calculator.regexMatches(pattern, in: text).first,
              let first = Calculator.capture(match, 1, in: text),
              let second = Calculator.capture(match, 2, in: text),
              let foreground = parseColor(first),
              let background = parseColor(second)
        else { return nil }
        let l1 = foreground.luminance()
        let l2 = background.luminance()
        let ratio = (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        guard ratio.isFinite else { return nil }
        let rounded = (ratio * 100).rounded() / 100
        let ratioText = Calculator.format(rounded) + ":1"
        let verdict: String
        if ratio >= 7 {
            verdict = "AAA"
        } else if ratio >= 4.5 {
            verdict = "AA"
        } else if ratio >= 3 {
            verdict = "AA Large"
        } else {
            verdict = "Fail"
        }
        let normal = ratio >= 4.5 ? "pass" : "fail"
        let large = ratio >= 3 ? "pass" : "fail"
        return Calculator.Answer(
            title: "\(ratioText) \(verdict)",
            detail: "\(foreground.hex) on \(background.hex) · AA normal (4.5:1) \(normal) · AA large (3:1) \(large)",
            value: ratio
        )
    }

    private static func colorConversion(_ text: String) -> Calculator.Answer? {
        let pattern = "^(" + colorToken + #")\s*(?:->|→|\bto\b|\bin\b|\bas\b)\s*(hex|hexadecimal|rgb)$"#
        guard let match = Calculator.regexMatches(pattern, in: text).first,
              let source = Calculator.capture(match, 1, in: text),
              let target = Calculator.capture(match, 2, in: text)?.lowercased(),
              let color = parseColor(source)
        else { return nil }
        let title = target == "rgb" ? color.rgb : color.hex
        return Calculator.Answer(
            title: title,
            detail: "\(color.hex) = \(color.rgb)",
            value: nil
        )
    }
}
