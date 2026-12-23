import Foundation
import PaletteCore

public enum CurrencyRateError: LocalizedError, Equatable {
    case unavailable

    public var errorDescription: String? { "Exchange rate unavailable" }
}

/// Live exchange rates: ECB reference rates via Frankfurter first, keyless
/// open.er-api.com as fallback, 4s timeout per request, in-memory cache.
/// Rates are never fabricated: if both sources fail, callers get an error.
public final class LiveCurrencyRateSource: CurrencyRateSource, @unchecked Sendable {
    public static let shared = LiveCurrencyRateSource()

    private static let timeout: TimeInterval = 4
    private static let maximumBodyBytes = 1_000_000

    private actor Cache {
        private var entries: [String: (quote: CurrencyQuote, stored: Date)] = [:]

        func get(_ key: String, now: Date, ttl: TimeInterval) -> CurrencyQuote? {
            guard let entry = entries[key], now.timeIntervalSince(entry.stored) < ttl else { return nil }
            return entry.quote
        }

        func set(_ key: String, quote: CurrencyQuote, now: Date) {
            entries[key] = (quote, now)
        }
    }

    private let session: URLSession
    private let ttl: TimeInterval
    private let cache = Cache()

    public convenience init() {
        self.init(session: nil, ttl: 3_600)
    }

    init(session: URLSession?, ttl: TimeInterval) {
        self.ttl = ttl
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = Self.timeout
            configuration.timeoutIntervalForResource = Self.timeout
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.waitsForConnectivity = false
            self.session = URLSession(configuration: configuration)
        }
    }

    public func quote(from: String, to: String) async throws -> CurrencyQuote {
        let from = from.uppercased()
        let to = to.uppercased()
        if from == to {
            return CurrencyQuote(from: from, to: to, rate: 1, date: "", source: "same currency")
        }
        let key = "\(from)>\(to)"
        if let cached = await cache.get(key, now: Date(), ttl: ttl) {
            return cached
        }
        if let quote = await fetchFrankfurter(from: from, to: to) {
            await cache.set(key, quote: quote, now: Date())
            return quote
        }
        if let quote = await fetchErApi(from: from, to: to) {
            await cache.set(key, quote: quote, now: Date())
            return quote
        }
        throw CurrencyRateError.unavailable
    }

    // MARK: - Sources

    private func fetchFrankfurter(from: String, to: String) async -> CurrencyQuote? {
        guard let url = Self.frankfurterURL(from: from, to: to), let data = await fetch(url) else { return nil }
        return Self.parseFrankfurter(data, from: from, to: to, fallbackDate: Self.utcDateString(Date()))
    }

    private func fetchErApi(from: String, to: String) async -> CurrencyQuote? {
        guard let url = Self.erApiURL(from: from), let data = await fetch(url) else { return nil }
        return Self.parseErApi(data, from: from, to: to, fallbackDate: Self.utcDateString(Date()))
    }

    private func fetch(_ url: URL) async -> Data? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= Self.maximumBodyBytes else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    // MARK: - Pure helpers (testable offline)

    static func frankfurterURL(from: String, to: String) -> URL? {
        // The .app host 301s here; call the canonical .dev v1 endpoint directly.
        var components = URLComponents(string: "https://api.frankfurter.dev/v1/latest")
        components?.queryItems = [
            URLQueryItem(name: "from", value: from),
            URLQueryItem(name: "to", value: to),
        ]
        return components?.url
    }

    static func erApiURL(from: String) -> URL? {
        URL(string: "https://open.er-api.com/v6/latest/\(from)")
    }

    static func parseFrankfurter(_ data: Data, from: String, to: String, fallbackDate: String = "") -> CurrencyQuote? {
        guard let json = try? JSONSerialization.jsonObject(with: data),
              let object = json as? [String: Any],
              let base = object["base"] as? String, base.uppercased() == from.uppercased(),
              let rates = object["rates"] as? [String: Any],
              let raw = rates[to.uppercased()] as? NSNumber
        else { return nil }
        let rate = raw.doubleValue
        guard rate.isFinite, rate > 0 else { return nil }
        let date = (object["date"] as? String) ?? fallbackDate
        return CurrencyQuote(
            from: from.uppercased(),
            to: to.uppercased(),
            rate: rate,
            date: date,
            source: "ECB via frankfurter.dev"
        )
    }

    static func parseErApi(_ data: Data, from: String, to: String, fallbackDate: String = "") -> CurrencyQuote? {
        guard let json = try? JSONSerialization.jsonObject(with: data),
              let object = json as? [String: Any]
        else { return nil }
        if let result = object["result"] as? String, result.lowercased() != "success" { return nil }
        guard let base = object["base_code"] as? String, base.uppercased() == from.uppercased(),
              let rates = object["rates"] as? [String: Any],
              let raw = rates[to.uppercased()] as? NSNumber
        else { return nil }
        let rate = raw.doubleValue
        guard rate.isFinite, rate > 0 else { return nil }
        var date = fallbackDate
        if let unix = object["time_last_update_unix"] as? NSNumber {
            date = utcDateString(Date(timeIntervalSince1970: unix.doubleValue))
        }
        return CurrencyQuote(
            from: from.uppercased(),
            to: to.uppercased(),
            rate: rate,
            date: date,
            source: "open.er-api.com"
        )
    }

    private static func utcDateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
