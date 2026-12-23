import XCTest
import PaletteCore
@testable import PaletteProviders

private struct StubRateError: Error {}

private actor StubRateSource: CurrencyRateSource {
    private let outcome: Result<CurrencyQuote, Error>
    private var calls: [(from: String, to: String)] = []

    init(quote: CurrencyQuote) {
        outcome = .success(quote)
    }

    init(error: Error) {
        outcome = .failure(error)
    }

    func quote(from: String, to: String) async throws -> CurrencyQuote {
        calls.append((from: from, to: to))
        return try outcome.get()
    }

    func callCount() -> Int { calls.count }
}

final class CalculatorTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let newYork = TimeZone(identifier: "America/New_York")!

    // 2026-12-23 00:30 UTC (Wednesday)
    private var fixedNow: Date { date("2026-12-23 00:30") }
    // 2026-07-15 16:00 UTC (summer, DST active in US/Europe)
    private var summerNow: Date { date("2026-07-15 16:00") }

    private func date(_ text: String, timeZone: TimeZone? = nil) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone ?? utc
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: text)!
    }

    private func answer(
        _ text: String,
        now: Date? = nil,
        timeZone: TimeZone? = nil
    ) -> Calculator.Answer? {
        guard let solution = Calculator.solve(text, now: now ?? fixedNow, timeZone: timeZone ?? utc) else {
            return nil
        }
        guard case .answer(let value) = solution else { return nil }
        return value
    }

    private func currencyQuery(_ text: String) -> CurrencyQuery? {
        guard case .currency(let query)? = Calculator.solve(text, now: fixedNow, timeZone: utc) else {
            return nil
        }
        return query
    }

    private func makeProvider(
        rateSource: any CurrencyRateSource = StubRateSource(error: StubRateError()),
        timeZone: TimeZone? = nil
    ) -> CalculatorProvider {
        let instant = fixedNow
        let zone = timeZone ?? utc
        return CalculatorProvider(rateSource: rateSource, now: { instant }, timeZone: zone)
    }

    // MARK: - Arithmetic (old behaviour preserved)

    func testArithmeticPrecedenceAndFunctions() {
        XCTAssertEqual(Calculator.evaluate("2 + 3 * 4")?.value, 14)
        XCTAssertEqual(Calculator.evaluate("(2 + 3) * 4")?.value, 20)
        XCTAssertEqual(Calculator.evaluate("2^3^2")?.value, 512)
        XCTAssertEqual(Calculator.evaluate("sqrt(81) + 1")?.value, 10)
        XCTAssertEqual(Calculator.evaluate("50%")?.value, 0.5)
        XCTAssertEqual(Calculator.evaluate("=10/4")?.value, 2.5)
        XCTAssertNil(Calculator.evaluate("×"))
        XCTAssertEqual(Calculator.evaluate("6 × 7")?.value, 42)
        XCTAssertEqual(Calculator.evaluate("10 ÷ 4")?.value, 2.5)
        XCTAssertEqual(Calculator.evaluate("2 − 5")?.value, -3)
        XCTAssertNil(Calculator.evaluate("hello"))
        XCTAssertNil(Calculator.evaluate("1/0"))
        XCTAssertNil(Calculator.evaluate("sqrt(-1)"))
        XCTAssertEqual(Calculator.format(0), "0")
        XCTAssertEqual(Calculator.format(42), "42")
    }

    func testImplicitMultiplication() {
        XCTAssertEqual(Calculator.evaluate("2(3+4)")?.value, 14)
        XCTAssertEqual(Calculator.evaluate("3(4)")?.value, 12)
        XCTAssertEqual(Calculator.evaluate("(2)(3)")?.value, 6)
        XCTAssertEqual(Calculator.evaluate("2pi")?.value ?? 0, Double.pi * 2, accuracy: 1e-12)
        XCTAssertEqual(Calculator.evaluate("2sqrt(9)")?.value ?? 0, 6, accuracy: 1e-12)
        XCTAssertEqual(Calculator.evaluate("2pi^2")?.value ?? 0, 2 * Double.pi * Double.pi, accuracy: 1e-12)
        XCTAssertEqual(Calculator.evaluate("2e")?.value ?? 0, 2 * M_E, accuracy: 1e-12)
        XCTAssertNil(Calculator.evaluate("2x"))
        XCTAssertNil(Calculator.evaluate("1920x1080"))
    }

    func testFactorialAndCap() throws {
        XCTAssertEqual(Calculator.evaluate("5!")?.value, 120)
        XCTAssertEqual(Calculator.evaluate("0!")?.value, 1)
        XCTAssertEqual(Calculator.evaluate("10!")?.value, 3_628_800)
        XCTAssertEqual(Calculator.evaluate("5! + 1")?.value, 121)
        XCTAssertEqual(Calculator.evaluate("(2+3)!")?.value, 120)
        let largest = try XCTUnwrap(Calculator.evaluate("170!"))
        XCTAssertTrue(largest.value.isFinite)
        XCTAssertNil(Calculator.evaluate("171!"))
        XCTAssertNil(Calculator.evaluate("(-1)!"))
        XCTAssertNil(Calculator.evaluate("2.5!"))
        XCTAssertNil(Calculator.evaluate("50%!"))
    }

    func testFractionsAndGrouping() {
        XCTAssertEqual(Calculator.evaluate("1/2")?.value, 0.5)
        XCTAssertEqual(Calculator.evaluate("½")?.value, 0.5)
        XCTAssertEqual(Calculator.evaluate("¼")?.value, 0.25)
        XCTAssertEqual(Calculator.evaluate("¾")?.value, 0.75)
        XCTAssertEqual(Calculator.evaluate("1½")?.value, 1.5)
        XCTAssertEqual(Calculator.evaluate("⅓")?.value ?? 0, 1.0 / 3.0, accuracy: 1e-12)
        XCTAssertEqual(Calculator.evaluate("½ + ¼")?.value, 0.75)
        XCTAssertEqual(Calculator.evaluate("1,000,000")?.value, 1_000_000)
        XCTAssertEqual(Calculator.evaluate("1,000 + 1")?.value, 1_001)
        XCTAssertEqual(Calculator.evaluate("1,000.5")?.value, 1_000.5)
        XCTAssertEqual(Calculator.evaluate("1.5e3")?.value, 1_500)
        XCTAssertNil(Calculator.evaluate("1,00"))
        XCTAssertNil(Calculator.evaluate("1,0000"))
    }

    func testPercentSemantics() {
        XCTAssertEqual(Calculator.evaluate("50%")?.value, 0.5)
        XCTAssertEqual(Calculator.evaluate("200*10%")?.value, 20)
        XCTAssertEqual(Calculator.evaluate("20% of 150")?.value, 30)
        XCTAssertEqual(Calculator.evaluate("100 + 10%")?.value, 110)
        XCTAssertEqual(Calculator.evaluate("100 - 10%")?.value, 90)
        XCTAssertEqual(Calculator.evaluate("100 + 10% + 10%")?.value, 121)
        XCTAssertEqual(Calculator.evaluate("100 + 10")?.value, 110)
        XCTAssertEqual(Calculator.evaluate("100 - 10")?.value, 90)
        XCTAssertEqual(Calculator.evaluate("20% of 150 + 10%")?.value ?? 0, 33, accuracy: 1e-12)
        XCTAssertEqual(Calculator.evaluate("(100 + 10%)")?.value, 110)
    }

    func testMoreFunctionsAndBaseLiterals() {
        XCTAssertEqual(Calculator.evaluate("log2(8)")?.value ?? 0, 3, accuracy: 1e-12)
        XCTAssertEqual(Calculator.evaluate("log10(1000)")?.value ?? 0, 3, accuracy: 1e-12)
        XCTAssertEqual(Calculator.evaluate("123.4567")?.value, 123.4567)
        XCTAssertEqual(Calculator.evaluate("exp(0)")?.value, 1)
        XCTAssertEqual(Calculator.evaluate("round(3.14159, 2)")?.value, 3.14)
        XCTAssertEqual(Calculator.evaluate("round(2.5)")?.value, 3)
        XCTAssertEqual(Calculator.evaluate("sinh(0)")?.value, 0)
        XCTAssertEqual(Calculator.evaluate("cbrt(27)")?.value ?? 0, 3, accuracy: 1e-12)
        XCTAssertEqual(Calculator.evaluate("min(3, 7)")?.value, 3)
        XCTAssertEqual(Calculator.evaluate("max(3, 7)")?.value, 7)
        XCTAssertEqual(Calculator.evaluate("0xff")?.value, 255)
        XCTAssertEqual(Calculator.evaluate("0b1010")?.value, 10)
        XCTAssertEqual(Calculator.evaluate("0o17")?.value, 15)
        XCTAssertEqual(Calculator.evaluate("0xff + 1")?.value, 256)
        XCTAssertNil(Calculator.evaluate("0x"))
        XCTAssertNil(Calculator.evaluate("0b102"))
    }

    // MARK: - is_math guard

    func testGuardRejectsDatesRatiosResolutionsPhonesAndVersions() {
        let rejected = [
            "20-05-2026", "2026-05-20", "20/05/2026", "12.05.2026", "2026/05/20",
            "1920x1080", "1920×1080", "16:9", "4:3", "10:30",
            "+1 555 123 4567", "(555) 123-4567", "555-123-4567", "5551234567",
            "1.2.3", "v2.0.1", "10.15.7", "1.2.3-beta",
            "hello", "$5", "",
        ]
        for query in rejected {
            XCTAssertFalse(Calculator.looksLikeExpression(query), "should reject \(query)")
        }
        let accepted = [
            "12+3", "2^10", "sqrt(9)", "50%", "2(3+4)", "2pi", "5!", "1,000,000",
            "½", "1.5", "123.4567", "2026 - 2025", "=2026-05-20", "10 km to miles",
            "10 usd to eur", "time in tokyo", "days until 2026-12-25",
            "2026-12-25 - 2026-01-01", "today + 30 days", "10am est to pst",
            "255 to hex", "#000 on #fff",
        ]
        for query in accepted {
            XCTAssertTrue(Calculator.looksLikeExpression(query), "should accept \(query)")
        }
    }

    func testExplicitPrefixForcesDatesIntoArithmetic() {
        let forced = Calculator.solve("=2026-05-20", now: fixedNow, timeZone: utc)
        XCTAssertEqual(forced, .answer(Calculator.Answer(title: "2001", detail: nil, value: 2001)))
        // `solve` itself is the raw resolver; the plain-query guard lives in
        // `looksLikeExpression` and in the provider.
        XCTAssertFalse(Calculator.looksLikeExpression("2026-05-20"))
    }

    func testProviderGuardBlocksNonMathPlainQueries() async throws {
        let provider = makeProvider()
        for query in ["20-05-2026", "2026-05-20", "16:9", "1920x1080", "555-123-4567", "1.2.3"] {
            let plain = try await provider.search(SearchRequest(text: query, isBound: false))
            XCTAssertTrue(plain.isEmpty, "plain query should not show a row: \(query)")
        }
        let forced = try await provider.search(SearchRequest(text: "2026-05-20", isBound: true))
        XCTAssertEqual(forced.first?.title, "2001")
        let equals = try await provider.search(SearchRequest(text: "=2026-05-20", isBound: false))
        XCTAssertEqual(equals.first?.title, "2001")
    }

    // MARK: - Units

    func testLengthMassSpeedVolumeAnglePressure() throws {
        let miles = try XCTUnwrap(answer("10 km to miles"))
        XCTAssertEqual(miles.value ?? 0, 10 / 1.609344, accuracy: 1e-9)
        XCTAssertEqual(miles.title, "6.213711922 mi")
        XCTAssertTrue(miles.detail?.contains("Length") ?? false)

        let feet = try XCTUnwrap(answer("5 ft in cm"))
        XCTAssertEqual(feet.value ?? 0, 152.4, accuracy: 1e-9)
        XCTAssertEqual(feet.title, "152.4 cm")

        let pounds = try XCTUnwrap(answer("1 kg to lb"))
        XCTAssertEqual(pounds.value ?? 0, 2.2046226218, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(answer("1000 g to kg")).value, 1)
        XCTAssertEqual(try XCTUnwrap(answer("16 oz to lb")).value ?? 0, 1, accuracy: 1e-12)

        let speed = try XCTUnwrap(answer("60 mph to km/h"))
        XCTAssertEqual(speed.value ?? 0, 96.56064, accuracy: 1e-9)
        XCTAssertEqual(speed.title, "96.56064 km/h")
        XCTAssertEqual(try XCTUnwrap(answer("10 m/s to km/h")).value ?? 0, 36, accuracy: 1e-9)

        XCTAssertEqual(try XCTUnwrap(answer("1 l to ml")).value, 1_000)
        XCTAssertEqual(try XCTUnwrap(answer("1 gal to l")).value ?? 0, 3.785411784, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(answer("180 deg to rad")).value ?? 0, Double.pi, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(answer("90 ° to grad")).value ?? 0, 100, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(answer("1 bar to kpa")).value, 100)
        XCTAssertEqual(try XCTUnwrap(answer("1 atm to psi")).value ?? 0, 14.6959487755, accuracy: 1e-8)

        XCTAssertEqual(try XCTUnwrap(answer("2 gb to mb")).value, 2_000)
        XCTAssertEqual(try XCTUnwrap(answer("2 gb to mb")).title, "2000 MB")
        XCTAssertEqual(try XCTUnwrap(answer("1 gib to mib")).value, 1_024)
        XCTAssertEqual(try XCTUnwrap(answer("1 kb to b")).value, 1_000)
        XCTAssertTrue(try XCTUnwrap(answer("2 gb to mb")).detail?.contains("1000") ?? false)

        XCTAssertEqual(try XCTUnwrap(answer("(2+3) km to m")).value, 5_000)
        XCTAssertEqual(try XCTUnwrap(answer("10km to miles")).value ?? 0, 10 / 1.609344, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(answer("10 km to km")).value, 10)

        XCTAssertNil(answer("10 km to kg"))
        XCTAssertNil(answer("10 foos to bars"))
        XCTAssertNil(answer("10 km to miles to feet"))
    }

    func testTemperatureConversions() throws {
        XCTAssertEqual(try XCTUnwrap(answer("100 f to c")).value ?? 0, 37.7777777778, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(answer("100 f to c")).title, "37.77777778°C")
        XCTAssertEqual(try XCTUnwrap(answer("0 c to f")).value, 32)
        XCTAssertEqual(try XCTUnwrap(answer("0 c to f")).title, "32°F")
        XCTAssertEqual(try XCTUnwrap(answer("32 f to c")).value ?? 0, 0, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(answer("-40 c to f")).value ?? 0, -40, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(answer("0 c to k")).value ?? 0, 273.15, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(answer("212 °f to °c")).value ?? 0, 100, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(answer("300 k to c")).value ?? 0, 26.85, accuracy: 1e-9)
    }

    // MARK: - Currency

    func testCurrencyParsing() {
        XCTAssertEqual(currencyQuery("10 usd to eur"), CurrencyQuery(amount: 10, from: "USD", to: "EUR"))
        XCTAssertEqual(currencyQuery("50 EUR -> JPY"), CurrencyQuery(amount: 50, from: "EUR", to: "JPY"))
        XCTAssertEqual(currencyQuery("$10 to eur"), CurrencyQuery(amount: 10, from: "USD", to: "EUR"))
        XCTAssertEqual(currencyQuery("10$ in eur"), CurrencyQuery(amount: 10, from: "USD", to: "EUR"))
        XCTAssertEqual(currencyQuery("10 euros to dollars"), CurrencyQuery(amount: 10, from: "EUR", to: "USD"))
        XCTAssertEqual(currencyQuery("usd to eur"), CurrencyQuery(amount: 1, from: "USD", to: "EUR"))
        XCTAssertEqual(currencyQuery("-5 usd to eur"), CurrencyQuery(amount: -5, from: "USD", to: "EUR"))
        XCTAssertEqual(currencyQuery("10 USD to usd"), CurrencyQuery(amount: 10, from: "USD", to: "USD"))
        XCTAssertNil(currencyQuery("10 usd to xyz"))
        XCTAssertNil(currencyQuery("10 usd to kg"))
        XCTAssertNil(currencyQuery("10 to eur"))
        XCTAssertNil(currencyQuery("usd"))
        XCTAssertNil(currencyQuery("$5"))
        XCTAssertNil(currencyQuery("10 km to miles"))
    }

    func testCurrencyAnswerUsesQuoteRate() throws {
        let query = CurrencyQuery(amount: 10, from: "USD", to: "EUR")
        let quote = CurrencyQuote(from: "USD", to: "EUR", rate: 0.92, date: "2026-12-22", source: "ECB via frankfurter.dev")
        let answer = try XCTUnwrap(CalculatorCurrency.answer(for: query, quote: quote))
        XCTAssertEqual(answer.title, "9.2 EUR")
        XCTAssertEqual(answer.value ?? 0, 9.2, accuracy: 1e-12)
        let detail = try XCTUnwrap(answer.detail)
        XCTAssertTrue(detail.contains("10 USD → EUR"))
        XCTAssertTrue(detail.contains("1 USD = 0.92 EUR"))
        XCTAssertTrue(detail.contains("ECB via frankfurter.dev"))
        XCTAssertTrue(detail.contains("2026-12-22"))

        let wrongPair = CurrencyQuote(from: "EUR", to: "USD", rate: 0.92, date: "2026-12-22", source: "test")
        XCTAssertNil(CalculatorCurrency.answer(for: query, quote: wrongPair))
        let badRate = CurrencyQuote(from: "USD", to: "EUR", rate: 0, date: "2026-12-22", source: "test")
        XCTAssertNil(CalculatorCurrency.answer(for: query, quote: badRate))
    }

    func testProviderCurrencyUsesInjectedRates() async throws {
        let quote = CurrencyQuote(from: "USD", to: "EUR", rate: 0.92, date: "2026-12-22", source: "ECB via frankfurter.dev")
        let source = StubRateSource(quote: quote)
        let provider = makeProvider(rateSource: source)

        let items = try await provider.search(SearchRequest(text: "10 usd to eur", isBound: true))
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.title, "9.2 EUR")
        XCTAssertEqual(item.providerID, "calc")
        XCTAssertTrue(item.subtitle?.contains("2026-12-22") ?? false)
        XCTAssertTrue(item.subtitle?.contains("ECB via frankfurter.dev") ?? false)
        XCTAssertEqual(item.actions.map(\.kind), [.pasteText, .copyText])
        XCTAssertEqual(item.actions.first?.value.text, "9.2 EUR")
        let calls = await source.callCount()
        XCTAssertEqual(calls, 1)

        // Same-currency conversion needs no network.
        let failing = makeProvider()
        let same = try await failing.search(SearchRequest(text: "10 usd to usd", isBound: true))
        XCTAssertEqual(same.first?.title, "10 USD")
    }

    func testProviderCurrencyFailureNeverGuesses() async throws {
        let failing = StubRateSource(error: StubRateError())
        let provider = makeProvider(rateSource: failing)

        let bound = try await provider.search(SearchRequest(text: "10 usd to eur", isBound: true))
        let row = try XCTUnwrap(bound.first)
        XCTAssertEqual(row.title, "Exchange rate unavailable")
        XCTAssertTrue(row.actions.isEmpty)

        let plain = try await provider.search(SearchRequest(text: "10 usd to eur", isBound: false))
        XCTAssertTrue(plain.isEmpty)
    }

    func testLiveRateParsersOffline() throws {
        let frankfurter = Data(#"{"amount":1.0,"base":"USD","date":"2026-12-22","rates":{"EUR":0.92}}"#.utf8)
        let fQuote = try XCTUnwrap(LiveCurrencyRateSource.parseFrankfurter(frankfurter, from: "USD", to: "EUR"))
        XCTAssertEqual(fQuote.rate, 0.92)
        XCTAssertEqual(fQuote.date, "2026-12-22")
        XCTAssertEqual(fQuote.source, "ECB via frankfurter.dev")
        XCTAssertNil(LiveCurrencyRateSource.parseFrankfurter(frankfurter, from: "EUR", to: "USD"))
        XCTAssertNil(LiveCurrencyRateSource.parseFrankfurter(frankfurter, from: "USD", to: "JPY"))
        XCTAssertNil(LiveCurrencyRateSource.parseFrankfurter(Data("not json".utf8), from: "USD", to: "EUR"))
        let badRate = Data(#"{"base":"USD","date":"2026-12-22","rates":{"EUR":0}}"#.utf8)
        XCTAssertNil(LiveCurrencyRateSource.parseFrankfurter(badRate, from: "USD", to: "EUR"))

        let erApi = Data(#"{"result":"success","base_code":"USD","time_last_update_unix":0,"rates":{"JPY":150.25}}"#.utf8)
        let erQuote = try XCTUnwrap(LiveCurrencyRateSource.parseErApi(erApi, from: "USD", to: "JPY"))
        XCTAssertEqual(erQuote.rate, 150.25)
        XCTAssertEqual(erQuote.date, "1970-01-01")
        XCTAssertEqual(erQuote.source, "open.er-api.com")
        let failed = Data(#"{"result":"error","base_code":"USD","rates":{}}"#.utf8)
        XCTAssertNil(LiveCurrencyRateSource.parseErApi(failed, from: "USD", to: "JPY"))

        let frankfurterURL = try XCTUnwrap(LiveCurrencyRateSource.frankfurterURL(from: "USD", to: "EUR"))
        XCTAssertEqual(frankfurterURL.host, "api.frankfurter.dev")
        XCTAssertEqual(frankfurterURL.path, "/v1/latest")
        XCTAssertTrue(frankfurterURL.absoluteString.contains("from=USD"))
        XCTAssertTrue(frankfurterURL.absoluteString.contains("to=EUR"))
        XCTAssertEqual(LiveCurrencyRateSource.erApiURL(from: "USD")?.absoluteString, "https://open.er-api.com/v6/latest/USD")
    }

    // MARK: - Time, timezones, dates

    func testTimeInPlace() throws {
        let tokyo = try XCTUnwrap(answer("time in tokyo"))
        XCTAssertEqual(tokyo.title, "09:30 · Tokyo")
        XCTAssertTrue(tokyo.detail?.contains("Asia/Tokyo (GMT+9)") ?? false)
        XCTAssertTrue(tokyo.detail?.contains("Wed, 23 Dec 2026") ?? false)

        let ny = try XCTUnwrap(answer("time in America/New_York"))
        XCTAssertEqual(ny.title, "19:30 · America/New_York")
        XCTAssertTrue(ny.detail?.contains("America/New_York (GMT-5)") ?? false)
        XCTAssertTrue(ny.detail?.contains("Tue, 22 Dec 2026") ?? false)

        let nyCity = try XCTUnwrap(answer("time in new york"))
        XCTAssertEqual(nyCity.title, "19:30 · New York")

        let kolkata = try XCTUnwrap(answer("time in kolkata"))
        XCTAssertEqual(kolkata.title, "06:00 · Kolkata")
        XCTAssertTrue(kolkata.detail?.contains("Asia/Kolkata (GMT+5:30)") ?? false)

        XCTAssertNil(answer("time in atlantis"))
        XCTAssertNil(answer("time in tokyo extra words"))
    }

    func testTimezoneConversion() throws {
        let winter = try XCTUnwrap(answer("10am est to pst"))
        XCTAssertEqual(winter.title, "07:00 PST")
        let winterDetail = try XCTUnwrap(winter.detail)
        XCTAssertTrue(winterDetail.contains("10:00 America/New_York → America/Los_Angeles"))
        // 00:30 UTC on the 23rd is still the 22nd in New York.
        XCTAssertTrue(winterDetail.contains("Tue, 22 Dec 2026"))

        let summer = try XCTUnwrap(answer("10am est to pst", now: summerNow))
        XCTAssertEqual(summer.title, "07:00 PDT")

        let londonToTokyo = try XCTUnwrap(answer("3pm london to tokyo"))
        XCTAssertTrue(londonToTokyo.title.hasPrefix("00:00 "))
        let detail = try XCTUnwrap(londonToTokyo.detail)
        XCTAssertTrue(detail.contains("15:00 Europe/London → Asia/Tokyo"))
        XCTAssertTrue(detail.contains("Thu, 24 Dec 2026"))

        let utcToNy = try XCTUnwrap(answer("14:00 utc to new york"))
        XCTAssertEqual(utcToNy.title, "09:00 EST")

        let halfHour = try XCTUnwrap(answer("10:30 am utc to Asia/Kolkata"))
        XCTAssertEqual(halfHour.title, "16:00 GMT+5:30")

        XCTAssertEqual(try XCTUnwrap(answer("12am utc to utc")).title.hasPrefix("00:00 "), true)
        XCTAssertEqual(try XCTUnwrap(answer("12pm utc to utc")).title.hasPrefix("12:00 "), true)
        XCTAssertNil(answer("25:00 utc to pst"))
        XCTAssertNil(answer("10:99 utc to tokyo"))
        XCTAssertNil(answer("10am mars to pst"))
        XCTAssertNil(answer("10am est to atlantis"))
    }

    func testDaysUntilAndSince() throws {
        let until = try XCTUnwrap(answer("days until 2026-12-25"))
        XCTAssertEqual(until.title, "2 days")
        XCTAssertEqual(until.value, 2)
        XCTAssertTrue(until.detail?.contains("Fri, 25 Dec 2026") ?? false)
        XCTAssertTrue(until.detail?.contains("Wed, 23 Dec 2026") ?? false)

        XCTAssertEqual(try XCTUnwrap(answer("days until 2026-12-23")).title, "0 days")
        XCTAssertEqual(try XCTUnwrap(answer("days until 2026-12-20")).title, "3 days ago")
        XCTAssertEqual(try XCTUnwrap(answer("days since 2026-12-20")).title, "3 days")
        XCTAssertEqual(try XCTUnwrap(answer("days until tomorrow")).title, "1 day")
        XCTAssertEqual(try XCTUnwrap(answer("days until 2026-12-24")).title, "1 day")
        XCTAssertNil(answer("days until 2026-02-30"))
        XCTAssertNil(answer("days until someday"))
    }

    func testDateShiftAndDifference() throws {
        let plus = try XCTUnwrap(answer("today + 30 days"))
        XCTAssertEqual(plus.title, "2027-01-22")
        XCTAssertTrue(plus.detail?.contains("Friday, 22 January 2027") ?? false)

        // Same instant is still Dec 22 in Los Angeles, so +30 days lands on Jan 21.
        XCTAssertEqual(try XCTUnwrap(answer("today + 30 days")).title, "2027-01-22")
        let la = TimeZone(identifier: "America/Los_Angeles")!
        XCTAssertEqual(try XCTUnwrap(answer("today + 30 days", timeZone: newYork)).title, "2027-01-21")
        XCTAssertEqual(try XCTUnwrap(answer("today + 30 days", timeZone: la)).title, "2027-01-21")

        XCTAssertEqual(try XCTUnwrap(answer("today - 1 day")).title, "2026-12-22")
        XCTAssertEqual(try XCTUnwrap(answer("tomorrow + 1 day")).title, "2026-12-25")
        XCTAssertEqual(try XCTUnwrap(answer("2026-12-25 + 1 week")).title, "2027-01-01")
        XCTAssertEqual(try XCTUnwrap(answer("2026-01-31 + 1 month")).title, "2026-02-28")
        XCTAssertEqual(try XCTUnwrap(answer("2026-12-25 - 2 weeks")).title, "2026-12-11")
        XCTAssertNil(answer("today + 3 fortnights"))
        XCTAssertNil(answer("2026-02-30 + 1 day"))

        let diff = try XCTUnwrap(answer("2026-12-25 - 2026-01-01"))
        XCTAssertEqual(diff.title, "358 days")
        XCTAssertEqual(diff.value, 358)
        XCTAssertEqual(diff.detail, "2026-01-01 → 2026-12-25")
        XCTAssertEqual(try XCTUnwrap(answer("2026-01-01 - 2026-12-25")).title, "-358 days")
        XCTAssertEqual(try XCTUnwrap(answer("2026-01-01 - 2026-01-02")).title, "-1 day")
        XCTAssertNil(answer("2026-02-30 - 2026-01-01"))
    }

    // MARK: - Bases, CSS, colour

    func testBaseConversions() throws {
        XCTAssertEqual(try XCTUnwrap(answer("255 to hex")).title, "0xFF")
        XCTAssertEqual(try XCTUnwrap(answer("255 in binary")).title, "0b11111111")
        XCTAssertEqual(try XCTUnwrap(answer("255 to octal")).title, "0o377")
        XCTAssertEqual(try XCTUnwrap(answer("255 to base 16")).title, "0xFF")
        XCTAssertEqual(try XCTUnwrap(answer("0xff to decimal")).title, "255")
        XCTAssertEqual(try XCTUnwrap(answer("0b1010 to hex")).title, "0xA")
        XCTAssertEqual(try XCTUnwrap(answer("0o17 in decimal")).title, "15")
        XCTAssertEqual(try XCTUnwrap(answer("hex(255)")).title, "0xFF")
        XCTAssertEqual(try XCTUnwrap(answer("bin(10)")).title, "0b1010")
        XCTAssertEqual(try XCTUnwrap(answer("oct(8)")).title, "0o10")
        XCTAssertEqual(try XCTUnwrap(answer("-255 to hex")).title, "-0xFF")
        XCTAssertEqual(try XCTUnwrap(answer("hex(255)")).value, 255)
        XCTAssertNil(answer("1.5 to hex"))
        XCTAssertNil(answer("255 to base 37"))
    }

    func testCSSRemConversions() throws {
        XCTAssertEqual(try XCTUnwrap(answer("16px to rem")).title, "1rem")
        XCTAssertEqual(try XCTUnwrap(answer("1.5rem to px")).title, "24px")
        XCTAssertEqual(try XCTUnwrap(answer("24 px in rem")).title, "1.5rem")
        XCTAssertEqual(try XCTUnwrap(answer("32px to rem")).value, 2)
        XCTAssertEqual(try XCTUnwrap(answer("(8+8)px to rem")).title, "1rem")
        XCTAssertTrue(try XCTUnwrap(answer("16px to rem")).detail?.contains("16px") ?? false)
        XCTAssertNil(answer("16px to px"))
        XCTAssertNil(answer("16em to rem"))
        XCTAssertNil(answer("16px to vw"))
    }

    func testColorContrast() throws {
        let blackWhite = try XCTUnwrap(answer("#000 on #fff"))
        XCTAssertEqual(blackWhite.title, "21:1 AAA")
        XCTAssertEqual(blackWhite.value ?? 0, 21, accuracy: 0.001)
        XCTAssertTrue(blackWhite.detail?.contains("AA normal (4.5:1) pass") ?? false)
        XCTAssertTrue(blackWhite.detail?.contains("AA large (3:1) pass") ?? false)

        let gray = try XCTUnwrap(answer("#777 on #fff"))
        XCTAssertEqual(gray.title, "4.48:1 AA Large")
        XCTAssertTrue(gray.detail?.contains("AA normal (4.5:1) fail") ?? false)
        XCTAssertTrue(gray.detail?.contains("AA large (3:1) pass") ?? false)

        XCTAssertEqual(try XCTUnwrap(answer("#fff on #fff")).title, "1:1 Fail")
        XCTAssertEqual(try XCTUnwrap(answer("#000 vs #fff")).title, "21:1 AAA")
        XCTAssertEqual(try XCTUnwrap(answer("rgb(0, 0, 0) on #ffffff")).title, "21:1 AAA")
        XCTAssertEqual(try XCTUnwrap(answer("#767676 against #fff")).value ?? 0, 4.54, accuracy: 0.01)
        XCTAssertNil(answer("#000 on #ggg"))
        XCTAssertNil(answer("rgb(300, 0, 0) on #fff"))
    }

    func testColorFormatConversions() throws {
        XCTAssertEqual(try XCTUnwrap(answer("#5b7cfa to rgb")).title, "rgb(91, 124, 250)")
        XCTAssertEqual(try XCTUnwrap(answer("rgb(91, 124, 250) to hex")).title, "#5B7CFA")
        XCTAssertEqual(try XCTUnwrap(answer("#fff to rgb")).title, "rgb(255, 255, 255)")
        XCTAssertEqual(try XCTUnwrap(answer("#000 to hex")).title, "#000000")
        XCTAssertNil(answer("#5b7cfa to hsl"))
    }

    // MARK: - Provider rows

    func testProviderArithmeticRowPreserved() async throws {
        let provider = makeProvider()
        let items = try await provider.search(SearchRequest(text: "2+2", isBound: true))
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(item.title, "4")
        XCTAssertEqual(item.subtitle, "2+2 — paste result")
        XCTAssertEqual(item.actions.map(\.id), ["paste", "copy"])
        XCTAssertEqual(item.actions.first?.kind, .pasteText)
        XCTAssertEqual(item.actions.first?.value.text, "4")
        XCTAssertEqual(item.actions.last?.kind, .copyText)
        XCTAssertEqual(item.providerID, "calc")
    }

    func testProviderConversionAndTimeRows() async throws {
        let provider = makeProvider()

        let unitRows = try await provider.search(SearchRequest(text: "10 km to miles", isBound: false))
        let unit = try XCTUnwrap(unitRows.first)
        XCTAssertEqual(unit.title, "6.213711922 mi")
        XCTAssertTrue(unit.subtitle?.contains("Length") ?? false)
        XCTAssertEqual(unit.actions.first?.value.text, unit.title)

        let timeRows = try await provider.search(SearchRequest(text: "time in tokyo", isBound: false))
        let time = try XCTUnwrap(timeRows.first)
        XCTAssertEqual(time.title, "09:30 · Tokyo")
        XCTAssertTrue(time.subtitle?.contains("Asia/Tokyo") ?? false)

        let dayRows = try await provider.search(SearchRequest(text: "days until 2026-12-25", isBound: false))
        let days = try XCTUnwrap(dayRows.first)
        XCTAssertEqual(days.title, "2 days")

        let offline = makeProvider()
        let plain = try await offline.search(SearchRequest(text: "10 usd to eur", isBound: false))
        XCTAssertTrue(plain.isEmpty, "a failed rate lookup must not invent a result")
    }
}
