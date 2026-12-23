import Foundation
import PaletteCore

public final class CalculatorProvider: PaletteProvider, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: "calc",
        name: "Calculator",
        trigger: "calc",
        isGlobal: true,
        priority: 90,
        icon: "symbol:function"
    )

    private let rateSource: any CurrencyRateSource
    private let now: @Sendable () -> Date
    private let timeZone: TimeZone

    public init(
        rateSource: any CurrencyRateSource = LiveCurrencyRateSource.shared,
        now: @escaping @Sendable () -> Date = { Date() },
        timeZone: TimeZone = .current
    ) {
        self.rateSource = rateSource
        self.now = now
        self.timeZone = timeZone
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let input = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return [] }
        // Plain queries must pass the is_math guard; `/calc` and `=` force it.
        if !request.isBound, !Calculator.looksLikeExpression(input) { return [] }
        guard let solution = Calculator.solve(input, now: now(), timeZone: timeZone) else { return [] }

        switch solution {
        case .answer(let answer):
            return [resultRow(answer, input: input)]
        case .currency(let query):
            return await currencyRows(query, input: input, isBound: request.isBound)
        }
    }

    private func currencyRows(_ query: CurrencyQuery, input: String, isBound: Bool) async -> [PaletteItem] {
        let quote: CurrencyQuote
        if query.from == query.to {
            quote = CurrencyQuote(from: query.from, to: query.to, rate: 1, date: "", source: "same currency")
        } else {
            do {
                quote = try await rateSource.quote(from: query.from, to: query.to)
            } catch {
                if Task.isCancelled || error is CancellationError { return [] }
                return isBound ? [unavailableRow(query)] : []
            }
        }
        guard let answer = CalculatorCurrency.answer(for: query, quote: quote) else {
            return isBound ? [unavailableRow(query)] : []
        }
        return [resultRow(answer, input: input)]
    }

    private func resultRow(_ answer: Calculator.Answer, input: String) -> PaletteItem {
        let text = answer.title
        return PaletteItem(
            id: "result",
            title: text,
            subtitle: answer.detail ?? "\(input) — paste result",
            icon: .symbol("equal.square"),
            score: 2_000,
            actions: [
                PaletteAction(id: "paste", title: "Paste Result", kind: .pasteText, value: .text(text)),
                PaletteAction(id: "copy", title: "Copy Result", kind: .copyText, value: .text(text)),
            ],
            providerID: descriptor.id,
            providerName: descriptor.name
        )
    }

    private func unavailableRow(_ query: CurrencyQuery) -> PaletteItem {
        PaletteItem(
            id: "rate-unavailable",
            title: "Exchange rate unavailable",
            subtitle: "Could not fetch \(query.from) → \(query.to) rates. Check your connection and try again.",
            icon: .symbol("exclamationmark.triangle"),
            score: 2_000,
            actions: [],
            providerID: descriptor.id,
            providerName: descriptor.name
        )
    }
}
