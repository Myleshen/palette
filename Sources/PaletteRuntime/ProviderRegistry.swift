import Foundation
import PaletteCore

public struct RegistrySearchResult: Sendable {
    public var items: [PaletteItem]
    public var diagnostics: [Diagnostic]
    public var parsed: ParsedQuery
    /// Providers that missed the global deadline, in registration order.
    public var timedOutProviders: [String]

    public init(
        items: [PaletteItem],
        diagnostics: [Diagnostic],
        parsed: ParsedQuery,
        timedOutProviders: [String] = []
    ) {
        self.items = items
        self.diagnostics = diagnostics
        self.parsed = parsed
        self.timedOutProviders = timedOutProviders
    }
}

/// Runs one provider alongside a deadline and returns whichever finishes first,
/// so a single slow source cannot hold the whole list. Provider work runs on a
/// dedicated Dispatch queue and the timer on its own serial queue: both stay
/// independent of the cooperative pool (and the timer of the provider queue),
/// so synchronous provider work cannot starve the deadline or this wait.
enum ProviderDeadline {
    enum Outcome<Value: Sendable>: Sendable {
        case finished(Value)
        case timedOut
    }

    /// Resolves once, so a provider that finishes after the deadline cannot
    /// overwrite the result the search already returned.
    private final class Gate<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var outcome: Outcome<Value>?
        private var waiter: CheckedContinuation<Outcome<Value>, Never>?

        func wait() async -> Outcome<Value> {
            await withCheckedContinuation { continuation in
                lock.lock()
                if let outcome {
                    lock.unlock()
                    continuation.resume(returning: outcome)
                } else {
                    waiter = continuation
                    lock.unlock()
                }
            }
        }

        func finish(_ value: Outcome<Value>) {
            lock.lock()
            guard outcome == nil else {
                lock.unlock()
                return
            }
            outcome = value
            let waiter = self.waiter
            self.waiter = nil
            lock.unlock()
            waiter?.resume(returning: value)
        }
    }

    /// Serial queue solely for deadlines: provider work never runs here, so a
    /// blocked provider queue cannot delay a timeout.
    private static let deadlineQueue = DispatchQueue(label: "palette.provider-deadline")

    private static func seconds(from duration: Duration) -> TimeInterval {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    private static func scheduleTimeout(
        _ timeout: Duration,
        fire: @escaping @Sendable () -> Void
    ) -> DispatchWorkItem {
        let item = DispatchWorkItem(block: fire)
        deadlineQueue.asyncAfter(deadline: .now() + seconds(from: timeout), execute: item)
        return item
    }

    /// Runs provider work on a concurrent Dispatch queue (macOS 15+) so its
    /// synchronous sections cannot pin the cooperative pool. Older systems
    /// keep the previous detached-task behaviour; the timer is still separate.
    private static func runOperation<Value: Sendable>(
        _ operation: @escaping @Sendable () async -> Value
    ) async -> Value {
        if #available(macOS 15.0, *) {
            return await withTaskExecutorPreference(ProviderWorkExecutor.shared) {
                await operation()
            }
        }
        return await operation()
    }

    static func race<Value: Sendable>(
        timeout: Duration,
        operation: @escaping @Sendable () async -> Value
    ) async -> Outcome<Value> {
        let gate = Gate<Value>()
        let work = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return }
            let value = await runOperation(operation)
            gate.finish(.finished(value))
        }
        let timer = scheduleTimeout(timeout) {
            gate.finish(.timedOut)
        }
        let outcome = await gate.wait()
        work.cancel()
        timer.cancel()
        return outcome
    }
}

@available(macOS 15.0, *)
private final class ProviderWorkExecutor: TaskExecutor, @unchecked Sendable {
    static let shared = ProviderWorkExecutor()
    /// Concurrent so one slow provider never queues the others, but separate
    /// from the cooperative pool so blocking work cannot starve it.
    private let queue = DispatchQueue(
        label: "palette.provider-work",
        qos: .userInitiated,
        attributes: .concurrent
    )

    func enqueue(_ job: consuming ExecutorJob) {
        let unowned = UnownedJob(job)
        queue.async { unowned.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}

public final class ProviderRegistry: @unchecked Sendable {
    public let providers: [any PaletteProvider]
    public let parser: QueryParser
    public let diagnostics: [Diagnostic]

    private let byID: [String: any PaletteProvider]
    private let globalProviders: [any PaletteProvider]
    private let globalDeadline: Duration
    private let boundDeadline: Duration
    private let prewarmLock = NSLock()
    private var didPrewarm = false

    public init(
        providers: [any PaletteProvider],
        prefix: String,
        aliases: [String: [String]] = [:],
        order: [String] = [],
        disabled: [String] = [],
        global: [String] = [],
        diagnostics initialDiagnostics: [Diagnostic] = [],
        globalDeadline: Duration = .milliseconds(300),
        // A trigger is an explicit request that may shell out; ten seconds
        // still bounds a stuck provider without cutting off a real network call.
        boundDeadline: Duration = .seconds(10)
    ) {
        var diagnostics = initialDiagnostics
        self.globalDeadline = globalDeadline
        self.boundDeadline = boundDeadline
        let disabledIDs = Set(disabled.map { $0.lowercased() })
        var byID: [String: any PaletteProvider] = [:]
        for provider in providers {
            let id = provider.descriptor.id
            if disabledIDs.contains(id.lowercased()), id != "apps" { continue }
            if byID[id] != nil {
                diagnostics.append(Diagnostic(.warning, "Duplicate provider id '\(id)'; the later provider was ignored.", source: "providers"))
                continue
            }
            byID[id] = provider
        }

        let orderIndex = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        self.providers = byID.values.sorted {
            let lhs = orderIndex[$0.descriptor.id] ?? Int.max
            let rhs = orderIndex[$1.descriptor.id] ?? Int.max
            if lhs != rhs { return lhs < rhs }
            if $0.descriptor.priority != $1.descriptor.priority {
                return $0.descriptor.priority > $1.descriptor.priority
            }
            return $0.descriptor.id < $1.descriptor.id
        }
        self.byID = byID

        var triggers = self.providers.compactMap { provider -> TriggerEntry? in
            guard let trigger = provider.descriptor.trigger else { return nil }
            return TriggerEntry(trigger: trigger, providerID: provider.descriptor.id, priority: provider.descriptor.priority)
        }
        var seen: [String: String] = [:]
        for entry in triggers.sorted(by: { $0.providerID < $1.providerID }) {
            let key = entry.trigger.lowercased()
            if let existing = seen[key] {
                diagnostics.append(Diagnostic(.warning, "Providers '\(existing)' and '\(entry.providerID)' both use trigger '\(entry.trigger)'; '\(existing)' wins.", source: "providers"))
            } else {
                seen[key] = entry.providerID
            }
        }

        for providerID in aliases.keys.sorted() {
            guard let provider = byID[providerID] else {
                diagnostics.append(Diagnostic(.warning, "Aliases are configured for unknown provider '\(providerID)'.", source: "providers"))
                continue
            }
            for alias in aliases[providerID] ?? [] {
                let word = alias.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !word.isEmpty,
                      word.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else {
                    diagnostics.append(Diagnostic(.warning, "Alias '\(alias)' for '\(providerID)' is not a valid trigger word.", source: "providers"))
                    continue
                }
                let key = word.lowercased()
                if let existing = seen[key] {
                    diagnostics.append(Diagnostic(.warning, "Alias '\(word)' for '\(providerID)' collides with '\(existing)'.", source: "providers"))
                    continue
                }
                seen[key] = providerID
                triggers.append(TriggerEntry(trigger: word, providerID: providerID, priority: provider.descriptor.priority))
            }
        }

        self.parser = QueryParser(prefix: prefix, triggers: triggers)
        let knownIDs = Set(providers.map { $0.descriptor.id.lowercased() })
        let allow = Set(global.map { $0.lowercased() })
        for id in allow.sorted() where !knownIDs.contains(id) {
            diagnostics.append(Diagnostic(.warning, "Global search is configured for unknown provider '\(id)'.", source: "providers"))
        }
        // An allowlist, not extras: only listed providers join a plain query.
        self.globalProviders = self.providers.filter {
            $0.descriptor.id == "apps" || allow.contains($0.descriptor.id.lowercased())
        }
        self.diagnostics = diagnostics
    }

    /// Providers the registry actually searches for a plain query.
    public var globalProviderIDs: Set<String> {
        Set(globalProviders.map { $0.descriptor.id })
    }

    public func search(raw: String, selectedIDs: Set<String> = []) async -> RegistrySearchResult {
        let parsed = parser.parse(raw)
        var diagnostics: [Diagnostic] = []

        switch parsed.scope {
        case .provider(let id):
            return await searchProvider(id, text: parsed.text, parsed: parsed, selectedIDs: selectedIDs)

        case .global:
            let providers = globalProviders
            guard !providers.isEmpty else {
                return RegistrySearchResult(items: [], diagnostics: diagnostics, parsed: parsed)
            }
            let providerLimit = parsed.text.isEmpty ? 500 : 8
            let deadline = globalDeadline

            let collected = await withTaskGroup(of: (Int, [PaletteItem], Diagnostic?, Bool).self) { group in
                for (index, provider) in providers.enumerated() {
                    group.addTask {
                        let outcome = await ProviderDeadline.race(timeout: deadline) {
                            do {
                                let items = try await provider.search(SearchRequest(text: parsed.text, limit: providerLimit, isBound: false))
                                return (Array(items.prefix(providerLimit)), Diagnostic?.none)
                            } catch is CancellationError {
                                return ([], Diagnostic?.none)
                            } catch ProviderError.cancelled {
                                return ([], Diagnostic?.none)
                            } catch {
                                let diagnostic = Diagnostic(
                                    .warning,
                                    "\(provider.descriptor.name): \(error.localizedDescription)",
                                    source: provider.descriptor.id
                                )
                                return ([], Diagnostic?.some(diagnostic))
                            }
                        }
                        switch outcome {
                        case .finished(let (items, diagnostic)):
                            return (index, items, diagnostic, false)
                        case .timedOut:
                            return (index, [], nil, true)
                        }
                    }
                }
                var results: [(Int, [PaletteItem], Diagnostic?, Bool)] = []
                for await result in group { results.append(result) }
                return results
            }

            var items: [PaletteItem] = []
            var timedOutProviders: [String] = []
            for (index, providerItems, diagnostic, timedOut) in collected.sorted(by: { $0.0 < $1.0 }) {
                items.append(contentsOf: providerItems)
                if let diagnostic { diagnostics.append(diagnostic) }
                if timedOut { timedOutProviders.append(providers[index].descriptor.id) }
            }
            return RegistrySearchResult(
                items: items,
                diagnostics: diagnostics,
                parsed: parsed,
                timedOutProviders: timedOutProviders
            )
        }
    }

    /// Search one provider without a trigger, for rail entries such as Apps.
    public func search(
        providerID id: String,
        text: String,
        selectedIDs: Set<String> = []
    ) async -> RegistrySearchResult {
        let parsed = ParsedQuery(raw: text, scope: .provider(id), text: text)
        return await searchProvider(id, text: text, parsed: parsed, selectedIDs: selectedIDs)
    }

    private struct BoundOutcome: Sendable {
        var items: [PaletteItem]
        var diagnostic: Diagnostic?
    }

    private func searchProvider(
        _ id: String,
        text: String,
        parsed: ParsedQuery,
        selectedIDs: Set<String> = []
    ) async -> RegistrySearchResult {
        guard let provider = byID[id] else {
            return RegistrySearchResult(
                items: [],
                diagnostics: [Diagnostic(.error, "No provider is registered for that prefix.", source: "providers")],
                parsed: parsed
            )
        }
        let outcome = await ProviderDeadline.race(timeout: boundDeadline) { [self] in
            do {
                let items = try await provider.search(
                    SearchRequest(text: text, limit: 5000, isBound: true, selectedIDs: selectedIDs)
                )
                return BoundOutcome(items: Array(items.prefix(5000)), diagnostic: nil)
            } catch is CancellationError {
                return BoundOutcome(items: [], diagnostic: nil)
            } catch ProviderError.cancelled {
                return BoundOutcome(items: [], diagnostic: nil)
            } catch {
                let diagnostic = Diagnostic(
                    .warning,
                    message(for: error, provider: provider.descriptor.name),
                    source: provider.descriptor.id
                )
                return BoundOutcome(items: [], diagnostic: diagnostic)
            }
        }
        switch outcome {
        case .finished(let result):
            return RegistrySearchResult(
                items: result.items,
                diagnostics: result.diagnostic.map { [$0] } ?? [],
                parsed: parsed
            )
        case .timedOut:
            return RegistrySearchResult(
                items: [],
                diagnostics: [Diagnostic(
                    .warning,
                    "\(provider.descriptor.name) did not answer within \(boundDeadline) and was skipped",
                    source: provider.descriptor.id
                )],
                parsed: parsed
            )
        }
    }

    public func activate(item: PaletteItem, action: PaletteAction) async throws {
        guard let provider = byID[item.providerID] else {
            throw ProviderError.failed("Provider '\(item.providerID)' is no longer available")
        }
        try await provider.activate(item, action: action)
    }

    public func shutdown() async {
        for provider in providers {
            if let external = provider as? ExternalProvider {
                await external.shutdown()
            }
        }
    }

    /// Run each provider's launch-time warm-up once. Callers start this from a
    /// background task; a provider that has nothing to warm up is a no-op, and
    /// one that is missing its tool skips itself.
    public func prewarm() async {
        let alreadyStarted = prewarmLock.withLock {
            let already = didPrewarm
            didPrewarm = true
            return already
        }
        guard !alreadyStarted else { return }
        await withTaskGroup(of: Void.self) { group in
            for provider in providers {
                group.addTask { await provider.prewarm() }
            }
        }
    }

    private func message(for error: Error, provider: String) -> String {
        if let providerError = error as? ProviderError {
            switch providerError {
            case .toolMissing(let tool):
                return "\(provider): \(tool) is not installed"
            default:
                return "\(provider): \(providerError.localizedDescription)"
            }
        }
        return "\(provider): \(error.localizedDescription)"
    }
}
