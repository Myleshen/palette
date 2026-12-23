import Foundation

/// A parsed currency conversion request, e.g. `10 usd to eur`.
public struct CurrencyQuery: Equatable, Sendable {
    public var amount: Double
    public var from: String
    public var to: String

    public init(amount: Double, from: String, to: String) {
        self.amount = amount
        self.from = from
        self.to = to
    }
}

/// One exchange rate: units of `to` per 1 unit of `from`, with provenance.
public struct CurrencyQuote: Equatable, Sendable {
    public var from: String
    public var to: String
    public var rate: Double
    public var date: String
    public var source: String

    public init(from: String, to: String, rate: Double, date: String, source: String) {
        self.from = from
        self.to = to
        self.rate = rate
        self.date = date
        self.source = source
    }
}

/// A source of exchange rates. Live implementations do the networking; tests
/// inject a stub so currency answers never touch the network.
public protocol CurrencyRateSource: Sendable {
    func quote(from: String, to: String) async throws -> CurrencyQuote
}

/// Pure currency parsing and arithmetic. No network here.
public enum CalculatorCurrency {
    private static let codes: Set<String> = [
        "AED", "AFN", "ALL", "AMD", "ANG", "AOA", "ARS", "AUD", "AWG", "AZN",
        "BAM", "BBD", "BDT", "BGN", "BHD", "BIF", "BMD", "BND", "BOB", "BRL",
        "BSD", "BTN", "BWP", "BYN", "BZD", "CAD", "CDF", "CHF", "CLP", "CNY",
        "COP", "CRC", "CUP", "CVE", "CZK", "DJF", "DKK", "DOP", "DZD", "EGP",
        "ERN", "ETB", "EUR", "FJD", "FKP", "GBP", "GEL", "GHS", "GIP", "GMD",
        "GNF", "GTQ", "GYD", "HKD", "HNL", "HRK", "HTG", "HUF", "IDR", "ILS",
        "INR", "IQD", "IRR", "ISK", "JMD", "JOD", "JPY", "KES", "KGS", "KHR",
        "KMF", "KPW", "KRW", "KWD", "KYD", "KZT", "LAK", "LBP", "LKR", "LRD",
        "LSL", "LYD", "MAD", "MDL", "MGA", "MKD", "MMK", "MNT", "MOP", "MRU",
        "MUR", "MVR", "MWK", "MXN", "MYR", "MZN", "NAD", "NGN", "NIO", "NOK",
        "NPR", "NZD", "OMR", "PAB", "PEN", "PGK", "PHP", "PKR", "PLN", "PYG",
        "QAR", "RON", "RSD", "RUB", "RWF", "SAR", "SBD", "SCR", "SDG", "SEK",
        "SGD", "SHP", "SLE", "SOS", "SRD", "SSP", "STN", "SVC", "SYP", "SZL",
        "THB", "TJS", "TMT", "TND", "TOP", "TRY", "TTD", "TWD", "TZS", "UAH",
        "UGX", "USD", "UYU", "UZS", "VES", "VND", "VUV", "WST", "XAF", "XCD",
        "XOF", "XPF", "YER", "ZAR", "ZMW", "ZWL",
    ]

    private static let symbols: [String: String] = [
        "$": "USD", "€": "EUR", "£": "GBP", "¥": "JPY",
        "₹": "INR", "₩": "KRW", "₺": "TRY", "₽": "RUB",
    ]

    private static let words: [String: String] = [
        "dollar": "USD", "dollars": "USD", "buck": "USD", "bucks": "USD",
        "euro": "EUR", "euros": "EUR",
        "pound": "GBP", "pounds": "GBP", "sterling": "GBP",
        "yen": "JPY", "yuan": "CNY", "renminbi": "CNY", "rmb": "CNY",
        "rupee": "INR", "rupees": "INR", "won": "KRW",
        "ruble": "RUB", "rubles": "RUB", "rouble": "RUB", "roubles": "RUB",
        "franc": "CHF", "francs": "CHF", "lira": "TRY",
    ]

    private static let symbolCharacters: Set<Character> = Set(symbols.keys.map { Character($0) })

    /// Recognise `10 usd to eur`, `50 EUR -> JPY`, `$10 to eur`, `usd in eur`.
    public static func parse(_ input: String) -> CurrencyQuery? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        for (lhs, rhs) in Calculator.conversionSplits(text) {
            guard let to = resolve(rhs) else { continue }
            guard let (amount, from) = parseAmountAndCurrency(lhs), amount.isFinite else { continue }
            return CurrencyQuery(amount: amount, from: from, to: to)
        }
        return nil
    }

    /// Multiply by the quote. Returns nil rather than guessing if the quote is
    /// missing, non-positive or not for the requested pair.
    public static func answer(for query: CurrencyQuery, quote: CurrencyQuote) -> Calculator.Answer? {
        guard quote.from == query.from, quote.to == query.to,
              quote.rate.isFinite, quote.rate > 0
        else { return nil }
        let value = query.amount * quote.rate
        guard value.isFinite else { return nil }
        let amountText = Calculator.format(query.amount)
        let rateText = Calculator.format(quote.rate)
        var parts = [
            "\(amountText) \(query.from) → \(query.to)",
            "1 \(query.from) = \(rateText) \(query.to)",
        ]
        if !quote.source.isEmpty { parts.append(quote.source) }
        if !quote.date.isEmpty { parts.append(quote.date) }
        return Calculator.Answer(
            title: "\(Calculator.format(value)) \(query.to)",
            detail: parts.joined(separator: " · "),
            value: value
        )
    }

    static func resolve(_ raw: String) -> String? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        if let code = symbols[key] { return code }
        if let code = words[key] { return code }
        let upper = key.uppercased()
        return codes.contains(upper) ? upper : nil
    }

    private static func parseAmountAndCurrency(_ raw: String) -> (Double, String)? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        // `usd` on its own means 1 USD.
        if let code = resolve(text) { return (1, code) }
        // Leading sign before a symbol or code: `-$10`, `-10 usd`.
        if let first = text.first, first == "-" || first == "+", text.count > 1 {
            if let (value, code) = parseAmountAndCurrency(String(text.dropFirst())) {
                return (first == "-" ? -value : value, code)
            }
        }
        let parts = text.split(whereSeparator: \.isWhitespace)
        if parts.count >= 2 {
            let first = String(parts[0])
            let last = String(parts[parts.count - 1])
            if let code = resolve(last),
               let value = evaluateAmount(parts.dropLast().joined(separator: " ")) {
                return (value, code)
            }
            if let code = resolve(first),
               let value = evaluateAmount(parts.dropFirst().joined(separator: " ")) {
                return (value, code)
            }
        }
        if let first = text.first, symbolCharacters.contains(first), let code = symbols[String(first)],
           let value = evaluateAmount(String(text.dropFirst())) {
            return (value, code)
        }
        if let last = text.last, symbolCharacters.contains(last), let code = symbols[String(last)],
           let value = evaluateAmount(String(text.dropLast())) {
            return (value, code)
        }
        return nil
    }

    private static func evaluateAmount(_ text: String) -> Double? {
        guard let result = Calculator.evaluate(text), result.value.isFinite else { return nil }
        return result.value
    }
}
