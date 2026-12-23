import Foundation

/// The built-in calculator: arithmetic plus small, explicit solvers for units,
/// currency, dates/clocks, bases and developer conversions. Every solver is pure
/// and takes its clock/timezone as parameters so tests stay deterministic.
public enum Calculator {
    public struct Result: Equatable, Sendable {
        public var value: Double
        public var formatted: String
    }

    /// A finished answer ready for a provider row. `title` is the display and
    /// paste value; `detail` explains how it was derived.
    public struct Answer: Equatable, Sendable {
        public var title: String
        public var detail: String?
        public var value: Double?

        public init(title: String, detail: String? = nil, value: Double? = nil) {
            self.title = title
            self.detail = detail
            self.value = value
        }
    }

    /// What a query resolves to. Currency is the only answer that needs the
    /// network, so it is returned as an intent for the provider to resolve.
    public enum Solution: Equatable, Sendable {
        case answer(Answer)
        case currency(CurrencyQuery)
    }

    // MARK: - Public entry points

    /// Arithmetic only, kept for callers and tests that predate conversions.
    public static func evaluate(_ input: String) -> Result? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("=") {
            text.removeFirst()
        }
        text = normalizeOperators(text)
        guard !text.isEmpty else { return nil }
        guard let tokens = tokenize(text) else { return nil }
        var parser = Parser(tokens: tokens)
        guard let value = parser.parse()?.value, parser.isAtEnd else { return nil }
        guard value.isFinite else { return nil }
        return Result(value: value, formatted: format(value))
    }

    /// Resolve any supported query shape. `now` and `timeZone` anchor clock and
    /// date answers; currency is returned as `.currency` for async resolution.
    public static func solve(
        _ input: String,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> Solution? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("=") {
            text.removeFirst()
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty else { return nil }

        if let answer = CalculatorTime.solve(text, now: now, timeZone: timeZone) {
            return .answer(answer)
        }
        // A malformed date subtraction must not fall through to integer math.
        if CalculatorTime.claimsDateArithmetic(text) {
            return nil
        }
        if let query = CalculatorCurrency.parse(text) {
            return .currency(query)
        }
        if let answer = CalculatorDev.solve(text) {
            return .answer(answer)
        }
        if let answer = CalculatorUnits.solve(text) {
            return .answer(answer)
        }
        if let result = evaluate(text) {
            return .answer(Answer(title: result.formatted, detail: nil, value: result.value))
        }
        return nil
    }

    /// Whether a plain (unbound) query should be handed to the calculator.
    /// Dates, resolutions, ratios, phone numbers and version strings are
    /// rejected so the calculator never hijacks them; `=` forces a row.
    public static func looksLikeExpression(_ input: String) -> Bool {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if text.hasPrefix("=") { return true }
        if isNonMathQuery(text) { return false }
        return solve(text) != nil
    }

    public static func format(_ value: Double) -> String {
        if value == 0 { return "0" }
        if value.rounded() == value, abs(value) < 1e15 {
            return String(format: "%.0f", value)
        }
        return String(format: "%.10g", value)
    }

    // MARK: - Non-math guard (Look-style is_math)

    /// Queries that contain digits but are identifiers rather than math.
    static func isNonMathQuery(_ text: String) -> Bool {
        // Dates: 2026-05-20, 20/05/2026, 12.05.2026
        if matchesFully(#"^\d{4}[-/.]\d{1,2}[-/.]\d{1,2}$"#, text) { return true }
        if matchesFully(#"^\d{1,2}[-/.]\d{1,2}[-/.]\d{2,4}$"#, text) { return true }
        // Resolutions and aspect ratios: 1920x1080, 16:9, 4:3
        if matchesFully(#"^\d+(?:\.\d+)?\s*[x×]\s*\d+(?:\.\d+)?$"#, text) { return true }
        if matchesFully(#"^\d+(?:\.\d+)?\s*:\s*\d+(?:\.\d+)?$"#, text) { return true }
        // Versions: 1.2.3, v2.0, 10.15.7-beta
        if matchesFully(#"^v\d+(?:\.\d+)+$"#, text) { return true }
        if matchesFully(#"^\d+(?:\.\d+){2,}(?:[-+][0-9A-Za-z.-]+)?$"#, text) { return true }
        // Phone numbers: +1 555 123 4567, (555) 123-4567, 555-123-4567, 5551234567
        if isPhoneLike(text) { return true }
        return false
    }

    private static func isPhoneLike(_ text: String) -> Bool {
        let lowered = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lowered.isEmpty else { return false }
        // Spaced + or - means arithmetic, not a phone grouping.
        if lowered.range(of: #"\s[+-]\s"#, options: .regularExpression) != nil { return false }
        if matchesFully(#"^\(\d{1,4}\)\s*\d{3}[-.\s]?\d{4}$"#, lowered) { return true }

        let allowed = CharacterSet(charactersIn: "+-(). ")
        guard lowered.unicodeScalars.contains(where: { CharacterSet.decimalDigits.contains($0) }),
              lowered.unicodeScalars.allSatisfy({ allowed.contains($0) || CharacterSet.decimalDigits.contains($0) }),
              let first = lowered.first, first.isNumber || first == "+"
        else { return false }

        let digits = lowered.filter { $0.isASCII && $0.isNumber }
        guard (7...15).contains(digits.count) else { return false }
        let compact = lowered.filter { !$0.isWhitespace }

        // A leading + or area-code parentheses only appear in phone numbers.
        if first == "+" || compact.contains("(") { return true }
        guard let last = compact.last, last.isNumber || last == ")" else { return false }

        // Tight hyphen/dot grouping: 555-1234, 555-123-4567, 555.123.4567
        if compact.contains("-") || compact.contains(".") {
            let groups = compact.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "-" || $0 == "." })
            let wellFormed = groups.allSatisfy { (1...5).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } }
            if wellFormed, groups.count >= 2 {
                if groups.count >= 3 { return true }
                // Two hyphenated groups with 7 digits (555-1234) read as a local
                // number; `123.4567` stays a decimal and `2026-2025` stays math.
                if !compact.contains("."), digits.count == 7, groups[0].count == 3 { return true }
            }
        }
        // Bare long digit strings (10+ digits) are more likely phone numbers.
        return digits.count >= 10
    }

    // MARK: - Shared text helpers

    static func regexMatches(
        _ pattern: String,
        in text: String,
        caseInsensitive: Bool = true
    ) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) else {
            return []
        }
        return regex.matches(in: text, options: [], range: NSRange(text.startIndex..., in: text))
    }

    static func matchesFully(_ pattern: String, _ text: String, caseInsensitive: Bool = true) -> Bool {
        regexMatches("^(?:" + pattern + ")$", in: text, caseInsensitive: caseInsensitive).count == 1
    }

    static func capture(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let range = match.range(at: index)
        guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else { return nil }
        return String(text[swiftRange])
    }

    /// Every `lhs <separator> rhs` split of a conversion query, in order.
    /// Callers try each split because separators like `in` can also be units.
    static func conversionSplits(_ text: String) -> [(lhs: String, rhs: String)] {
        let pattern = #"(?:->|→|\binto\b|\bto\b|\bin\b|\bas\b)"#
        return regexMatches(pattern, in: text).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let lhs = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            let rhs = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            return lhs.isEmpty || rhs.isEmpty ? nil : (lhs, rhs)
        }
    }

    private static func normalizeOperators(_ text: String) -> String {
        text
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "π", with: "pi")
            .replacingOccurrences(of: "τ", with: "tau")
    }

    // MARK: - Tokenizer

    private enum Token: Equatable {
        case number(Double)
        case identifier(String)
        case plus, minus, times, divide, modulo, power
        case leftParen, rightParen, percent, bang, comma
    }

    private static func isASCIIDigit(_ character: Character) -> Bool {
        character.isASCII && character.isNumber
    }

    private static let vulgarFractions: [Character: Double] = [
        "½": 0.5, "⅓": 1.0 / 3.0, "⅔": 2.0 / 3.0, "¼": 0.25, "¾": 0.75,
        "⅕": 0.2, "⅖": 0.4, "⅗": 0.6, "⅘": 0.8, "⅙": 1.0 / 6.0,
        "⅚": 5.0 / 6.0, "⅐": 1.0 / 7.0, "⅛": 0.125, "⅜": 0.375,
        "⅝": 0.625, "⅞": 0.875, "⅑": 1.0 / 9.0, "⅒": 0.1,
    ]

    private static func tokenize(_ text: String) -> [Token]? {
        var tokens: [Token] = []
        let characters = Array(text)
        var index = 0

        while index < characters.count {
            let character = characters[index]
            if character.isWhitespace {
                index += 1
                continue
            }

            if let fraction = vulgarFractions[character] {
                tokens.append(.number(fraction))
                index += 1
                continue
            }

            // Base literals: 0xff, 0b1010, 0o17
            if character == "0", index + 1 < characters.count {
                let marker = String(characters[index + 1]).lowercased()
                let base: Int?
                switch marker {
                case "x": base = 16
                case "b": base = 2
                case "o": base = 8
                default: base = nil
                }
                if let base {
                    var cursor = index + 2
                    var value: UInt64 = 0
                    var digits = 0
                    while cursor < characters.count {
                        let c = characters[cursor]
                        let lower = String(c).lowercased()
                        guard let digit = digitValue(lower, base: base) else { break }
                        guard value <= (UInt64.max - digit) / UInt64(base) else { return nil }
                        value = value * UInt64(base) + digit
                        digits += 1
                        cursor += 1
                    }
                    guard digits > 0 else { return nil }
                    if cursor < characters.count, characters[cursor].isLetter || characters[cursor].isNumber {
                        return nil
                    }
                    tokens.append(.number(Double(value)))
                    index = cursor
                    continue
                }
            }

            if isASCIIDigit(character) || (character == "." && index + 1 < characters.count && isASCIIDigit(characters[index + 1])) {
                var literal = ""
                var sawDot = false
                while index < characters.count {
                    let c = characters[index]
                    if isASCIIDigit(c) {
                        literal.append(c)
                        index += 1
                    } else if c == "," {
                        // Valid 3-digit grouping in the integer part is part of the
                        // number; any other comma ends the literal so function
                        // arguments like `round(3.14, 2)` still tokenize.
                        if !sawDot, index + 3 < characters.count,
                           isASCIIDigit(characters[index + 1]),
                           isASCIIDigit(characters[index + 2]),
                           isASCIIDigit(characters[index + 3]),
                           !(index + 4 < characters.count && isASCIIDigit(characters[index + 4])) {
                            index += 1
                        } else {
                            break
                        }
                    } else if c == ".", !sawDot {
                        guard index + 1 < characters.count, isASCIIDigit(characters[index + 1]) else { break }
                        literal.append(".")
                        sawDot = true
                        index += 1
                    } else {
                        break
                    }
                }

                // Mixed number with a vulgar fraction: 1½ -> 1.5
                if !sawDot, index < characters.count, let fraction = vulgarFractions[characters[index]],
                   let whole = Double(literal) {
                    tokens.append(.number(whole + fraction))
                    index += 1
                    continue
                }

                if index < characters.count, characters[index] == "e" || characters[index] == "E" {
                    var exponent = String(characters[index])
                    var cursor = index + 1
                    if cursor < characters.count, characters[cursor] == "+" || characters[cursor] == "-" {
                        exponent.append(characters[cursor])
                        cursor += 1
                    }
                    var digits = 0
                    while cursor < characters.count, isASCIIDigit(characters[cursor]) {
                        exponent.append(characters[cursor])
                        cursor += 1
                        digits += 1
                    }
                    if digits > 0 {
                        literal += exponent
                        index = cursor
                    }
                }
                guard let value = Double(literal) else { return nil }
                tokens.append(.number(value))
                continue
            }

            if character.isLetter {
                var identifier = String(character)
                index += 1
                // Digits can follow letters so names like `log2` lex as one token.
                while index < characters.count, characters[index].isLetter || isASCIIDigit(characters[index]) {
                    identifier.append(characters[index])
                    index += 1
                }
                let lowered = identifier.lowercased()
                // `20% of 150` reads as multiplication.
                tokens.append(lowered == "of" ? .times : .identifier(lowered))
                continue
            }

            switch character {
            case "+": tokens.append(.plus)
            case "-": tokens.append(.minus)
            case "*": tokens.append(.times)
            case "/": tokens.append(.divide)
            case "%": tokens.append(.percent)
            case "^": tokens.append(.power)
            case "!": tokens.append(.bang)
            case ",": tokens.append(.comma)
            case "(": tokens.append(.leftParen)
            case ")": tokens.append(.rightParen)
            default: return nil
            }
            index += 1
        }

        return tokens
    }

    private static func digitValue(_ lower: String, base: Int) -> UInt64? {
        guard let scalar = lower.unicodeScalars.first, lower.unicodeScalars.count == 1 else { return nil }
        let value: Int
        switch scalar {
        case "0"..."9": value = Int(scalar.value - 48)
        case "a"..."f": value = Int(scalar.value - 97) + 10
        default: return nil
        }
        guard value < base else { return nil }
        return UInt64(value)
    }

    // MARK: - Parser

    private struct Parser {
        struct Operand {
            var value: Double
            var isPercent: Bool
        }

        let tokens: [Token]
        var index = 0

        init(tokens: [Token]) {
            self.tokens = tokens
        }

        var isAtEnd: Bool { index >= tokens.count }

        mutating func parse() -> Operand? {
            parseSum()
        }

        private func peek() -> Token? {
            index < tokens.count ? tokens[index] : nil
        }

        @discardableResult
        private mutating func advance() -> Token? {
            guard index < tokens.count else { return nil }
            defer { index += 1 }
            return tokens[index]
        }

        private mutating func match(_ token: Token) -> Bool {
            guard peek() == token else { return false }
            _ = advance()
            return true
        }

        private mutating func parseSum() -> Operand? {
            guard var left = parseTerm() else { return nil }
            while let token = peek() {
                if token == .plus || token == .minus {
                    _ = advance()
                    guard let right = parseTerm() else { return nil }
                    // `100 + 10%` is relative to the left side: 110, not 100.1.
                    let delta = right.isPercent ? left.value * right.value : right.value
                    let value = token == .plus ? left.value + delta : left.value - delta
                    left = Operand(value: value, isPercent: false)
                } else {
                    break
                }
            }
            return left
        }

        private func startsImplicitFactor(_ token: Token) -> Bool {
            switch token {
            case .number, .identifier, .leftParen: return true
            default: return false
            }
        }

        private mutating func parseTerm() -> Operand? {
            guard var current = parseUnary() else { return nil }
            while let token = peek() {
                if token == .times {
                    _ = advance()
                    guard let rhs = parseUnary() else { return nil }
                    current = Operand(value: current.value * rhs.value, isPercent: false)
                } else if token == .divide {
                    _ = advance()
                    guard let rhs = parseUnary(), rhs.value != 0 else { return nil }
                    current = Operand(value: current.value / rhs.value, isPercent: false)
                } else if token == .modulo {
                    _ = advance()
                    guard let rhs = parseUnary(), rhs.value != 0 else { return nil }
                    current = Operand(
                        value: current.value.truncatingRemainder(dividingBy: rhs.value),
                        isPercent: false
                    )
                } else if startsImplicitFactor(token) {
                    guard let rhs = parseUnary() else { return nil }
                    current = Operand(value: current.value * rhs.value, isPercent: false)
                } else {
                    break
                }
            }
            return current
        }

        private mutating func parseUnary() -> Operand? {
            if match(.plus) {
                return parseUnary()
            }
            if match(.minus) {
                guard let operand = parseUnary() else { return nil }
                return Operand(value: -operand.value, isPercent: operand.isPercent)
            }
            return parsePower()
        }

        private mutating func parsePower() -> Operand? {
            guard let base = parsePostfix() else { return nil }
            if match(.power) {
                guard let exponent = parseUnary() else { return nil }
                return Operand(value: pow(base.value, exponent.value), isPercent: false)
            }
            return base
        }

        private mutating func parsePostfix() -> Operand? {
            guard var current = parsePrimary() else { return nil }
            while let token = peek() {
                if token == .percent {
                    _ = advance()
                    current = Operand(value: current.value / 100, isPercent: true)
                } else if token == .bang {
                    _ = advance()
                    // Reject negative, fractional and >170! (which overflows Double).
                    guard !current.isPercent,
                          current.value >= 0,
                          current.value.rounded() == current.value,
                          current.value <= 170
                    else { return nil }
                    var result = 1.0
                    let count = Int(current.value)
                    if count >= 2 {
                        for factor in 2...count {
                            result *= Double(factor)
                        }
                    }
                    current = Operand(value: result, isPercent: false)
                } else {
                    break
                }
            }
            return current
        }

        private mutating func parsePrimary() -> Operand? {
            guard let token = advance() else { return nil }

            switch token {
            case .number(let value):
                return Operand(value: value, isPercent: false)
            case .leftParen:
                guard let value = parseSum()?.value, advance() == .rightParen else { return nil }
                return Operand(value: value, isPercent: false)
            case .identifier(let name):
                if name == "pi" { return Operand(value: Double.pi, isPercent: false) }
                if name == "tau" { return Operand(value: Double.pi * 2, isPercent: false) }
                if name == "e" { return Operand(value: M_E, isPercent: false) }
                guard peek() == .leftParen else { return nil }
                _ = advance()
                var arguments: [Double] = []
                if peek() != .rightParen {
                    repeat {
                        guard let argument = parseSum()?.value else { return nil }
                        arguments.append(argument)
                    } while match(.comma)
                }
                guard advance() == .rightParen else { return nil }
                guard let value = Parser.apply(name, arguments) else { return nil }
                return Operand(value: value, isPercent: false)
            default:
                return nil
            }
        }

        private static func apply(_ name: String, _ arguments: [Double]) -> Double? {
            func unary(_ transform: (Double) -> Double) -> Double? {
                arguments.count == 1 ? transform(arguments[0]) : nil
            }
            func binary(_ transform: (Double, Double) -> Double) -> Double? {
                arguments.count == 2 ? transform(arguments[0], arguments[1]) : nil
            }
            switch name {
            case "sqrt": return unary { sqrt($0) }
            case "cbrt": return unary { cbrt($0) }
            case "sin": return unary { sin($0) }
            case "cos": return unary { cos($0) }
            case "tan": return unary { tan($0) }
            case "asin": return unary { asin($0) }
            case "acos": return unary { acos($0) }
            case "atan": return unary { atan($0) }
            case "sinh": return unary { sinh($0) }
            case "cosh": return unary { cosh($0) }
            case "tanh": return unary { tanh($0) }
            case "log", "log10": return unary { log10($0) }
            case "ln": return unary { log($0) }
            case "log2": return unary { log2($0) }
            case "exp": return unary { exp($0) }
            case "abs": return unary { abs($0) }
            case "floor": return unary { floor($0) }
            case "ceil": return unary { ceil($0) }
            case "round":
                if arguments.count == 1 { return arguments[0].rounded() }
                guard arguments.count == 2, arguments[1].isFinite else { return nil }
                let places = arguments[1].rounded()
                guard abs(places) <= 15 else { return nil }
                let scale = pow(10.0, places)
                guard scale.isFinite, scale != 0 else { return nil }
                return (arguments[0] * scale).rounded() / scale
            case "min": return binary { min($0, $1) }
            case "max": return binary { max($0, $1) }
            case "pow": return binary { pow($0, $1) }
            default: return nil
            }
        }
    }
}
