import Foundation
import PaletteCore

public struct RegistryPartialUpdate: Sendable {
    public var providerID: String
    /// Accumulated rows for this provider so far.
    public var items: [PaletteItem]

    public init(providerID: String, items: [PaletteItem]) {
        self.providerID = providerID
        self.items = items
    }
}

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
        case cancelled
    }

    /// Resolves once, so a provider that finishes after the deadline cannot
    /// overwrite the result the search already returned.
    private final class Gate<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var outcome: Outcome<Value>?
        private var waiter: CheckedContinuation<Outcome<Value>, Never>?

        private func withLock<T>(_ body: () -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body()
        }

        func wait() async -> Outcome<Value> {
            await withCheckedContinuation { continuation in
                let immediate = withLock { () -> Outcome<Value>? in
                    if let outcome { return outcome }
                    waiter = continuation
                    return nil
                }
                if let immediate {
                    continuation.resume(returning: immediate)
                }
            }
        }

        func finish(_ value: Outcome<Value>) {
            let pending = withLock { () -> CheckedContinuation<Outcome<Value>, Never>? in
                guard outcome == nil else { return nil }
                outcome = value
                let pending = waiter
                waiter = nil
                return pending
            }
            pending?.resume(returning: value)
        }
    }

    private final class Cancellation: @unchecked Sendable {
        private let work: Task<Void, Never>
        private let timer: DispatchWorkItem

        init(work: Task<Void, Never>, timer: DispatchWorkItem) {
            self.work = work
            self.timer = timer
        }

        func cancel() {
            work.cancel()
            timer.cancel()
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
        if Task.isCancelled { return .cancelled }
        let gate = Gate<Value>()
        let work = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return }
            let value = await runOperation(operation)
            gate.finish(.finished(value))
        }
        let timer = scheduleTimeout(timeout) {
            gate.finish(.timedOut)
        }
        let cancellation = Cancellation(work: work, timer: timer)
        let outcome = await withTaskCancellationHandler {
            await gate.wait()
        } onCancel: {
            cancellation.cancel()
            gate.finish(.cancelled)
        }
        cancellation.cancel()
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
    private let genericBindings: [String: CapabilityResolution]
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
        boundDeadline: Duration = .seconds(10),
        prefer: [String: String] = [:],
        capabilitySelection: [String: String] = [:],
        disabledPlugins: [String] = [],
        pluginStatuses: [String: String] = [:]
    ) {
        var diagnostics = initialDiagnostics
        self.globalDeadline = globalDeadline
        self.boundDeadline = boundDeadline
        let disabledIDs = Set(disabled.map { $0.lowercased() })
        let disabledPluginIDs = Set(disabledPlugins.map { $0.lowercased() })
        var pluginProblems: [String: String] = [:]
        for id in disabledPluginIDs where !id.isEmpty {
            pluginProblems[id] = "disabled"
        }
        for (id, label) in pluginStatuses {
            let key = id.lowercased()
            let lowered = label.lowercased()
            if lowered == "disabled" {
                pluginProblems[key] = "disabled"
            } else if lowered.hasPrefix("invalid") || lowered.hasPrefix("incompatible") {
                pluginProblems[key] = label
            }
        }
        let inputPluginDescriptors = providers.map(\.descriptor).filter { !$0.capabilities.isEmpty }

        var byID: [String: any PaletteProvider] = [:]
        for provider in providers {
            let id = provider.descriptor.id
            let key = id.lowercased()
            if disabledIDs.contains(key), id != "apps" { continue }
            if !provider.descriptor.capabilities.isEmpty,
               disabledPluginIDs.contains(key) || pluginProblems[key] != nil {
                continue
            }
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

        let byProviderID = Dictionary(uniqueKeysWithValues: self.providers.map { ($0.descriptor.id, $0) })
        let nativeProviders = self.providers.filter { $0.descriptor.capabilities.isEmpty }
        let eligiblePluginDescriptors = inputPluginDescriptors.filter {
            let key = $0.id.lowercased()
            return !disabledPluginIDs.contains(key) && pluginProblems[key] == nil
        }
        let knownPluginIDs = Set(inputPluginDescriptors.map { $0.id.lowercased() }).union(pluginProblems.keys)

        var entriesByTrigger: [String: [TriggerEntry]] = [:]
        for provider in self.providers {
            for trigger in provider.descriptor.allTriggers {
                entriesByTrigger[trigger.lowercased(), default: []].append(TriggerEntry(
                    trigger: trigger,
                    providerID: provider.descriptor.id,
                    priority: provider.descriptor.priority
                ))
            }
        }
        let genericTriggerKeys = Set(CapabilityTriggers.generic.values.map { $0.lowercased() })
        var triggerByKey: [String: TriggerEntry] = [:]
        for key in entriesByTrigger.keys.sorted() {
            let entries = entriesByTrigger[key] ?? []
            let winner: TriggerEntry
            if entries.count == 1 {
                winner = entries[0]
            } else {
                let candidates = entries.map { entry in
                    let descriptor = byProviderID[entry.providerID]?.descriptor
                    return CapabilityCandidate(
                        id: entry.providerID,
                        priority: entry.priority,
                        capabilities: descriptor?.capabilities ?? []
                    )
                }
                let ranked = CapabilitySelector.ranked(candidates, trigger: key, prefer: prefer)
                let winnerID = ranked.first?.id ?? entries[0].providerID
                winner = entries.first(where: { $0.providerID == winnerID }) ?? entries[0]
            }
            triggerByKey[key] = winner
            if !genericTriggerKeys.contains(key) {
                for loser in entries where loser.providerID != winner.providerID {
                    diagnostics.append(Diagnostic(
                        .warning,
                        "Providers '\(loser.providerID)' and '\(winner.providerID)' both use trigger '\(loser.trigger)'; '\(winner.providerID)' wins.",
                        source: "providers"
                    ))
                }
            }
        }

        func nativeProviderID(for trigger: String) -> String? {
            let key = trigger.lowercased()
            let matching = nativeProviders.filter { provider in
                provider.descriptor.allTriggers.contains { $0.lowercased() == key }
                    || provider.descriptor.id.lowercased() == key
            }
            guard !matching.isEmpty else { return nil }
            let candidates = matching.map {
                CapabilityCandidate(id: $0.descriptor.id, priority: $0.descriptor.priority, capabilities: [])
            }
            return CapabilitySelector.ranked(candidates, trigger: key, prefer: prefer).first?.id
        }

        var genericBindings: [String: CapabilityResolution] = [:]
        let pluginCandidates = eligiblePluginDescriptors.map {
            CapabilityCandidate(id: $0.id, priority: $0.priority, capabilities: $0.capabilities)
        }
        for capability in CapabilityTriggers.order {
            guard let genericTrigger = CapabilityTriggers.trigger(for: capability) else { continue }
            let key = genericTrigger.lowercased()
            let explicitSelection = capabilitySelection.first {
                $0.key.lowercased() == capability.lowercased()
            }?.value
            let nativeID = nativeProviderID(for: genericTrigger)
            let resolution = CapabilitySelector.resolve(
                capability: capability,
                trigger: genericTrigger,
                candidates: pluginCandidates,
                explicitSelection: explicitSelection,
                prefer: prefer,
                knownPluginIDs: knownPluginIDs,
                pluginProblems: pluginProblems,
                nativeProviderID: nativeID
            )
            if let effective = resolution.effectiveProviderID, let provider = byID[effective] {
                triggerByKey[key] = TriggerEntry(
                    trigger: genericTrigger,
                    providerID: effective,
                    priority: provider.descriptor.priority
                )
                genericBindings[key] = resolution
                let claimants = (entriesByTrigger[key] ?? []).map(\.providerID)
                for loserID in claimants where loserID != effective {
                    diagnostics.append(Diagnostic(
                        .warning,
                        "Providers '\(loserID)' and '\(effective)' both use trigger '\(genericTrigger)'; '\(effective)' wins.",
                        source: "providers"
                    ))
                }
                if let nativeID, nativeID != effective, !claimants.contains(nativeID) {
                    diagnostics.append(Diagnostic(
                        .warning,
                        "Providers '\(nativeID)' and '\(effective)' both use trigger '\(genericTrigger)'; '\(effective)' wins.",
                        source: "providers"
                    ))
                }
                if let notice = resolution.notice {
                    diagnostics.append(Diagnostic(.warning, notice, source: "providers"))
                }
            } else if triggerByKey[key] != nil {
                // A plugin-specific trigger already owns this word; keep it
                // working instead of replacing it with a placeholder.
            } else {
                let placeholderID = "capability:\(capability)"
                triggerByKey[key] = TriggerEntry(trigger: genericTrigger, providerID: placeholderID, priority: 0)
                genericBindings[key] = resolution
            }
        }
        self.genericBindings = genericBindings

        var triggers = Array(triggerByKey.values)
        var seen: [String: String] = Dictionary(
            uniqueKeysWithValues: triggerByKey.map { ($0.key, $0.value.providerID) }
        )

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

    public func search(
        raw: String,
        selectedIDs: Set<String> = [],
        onPartial: (@Sendable (RegistryPartialUpdate) -> Void)? = nil
    ) async -> RegistrySearchResult {
        let parsed = parser.parse(raw)
        var diagnostics: [Diagnostic] = []

        switch parsed.scope {
        case .provider(let id):
            if let trigger = parsed.trigger?.lowercased(),
               let resolution = genericBindings[trigger] {
                return await searchCapability(
                    resolution,
                    text: parsed.text,
                    parsed: parsed,
                    selectedIDs: selectedIDs,
                    onPartial: onPartial
                )
            }
            return await searchProvider(id, text: parsed.text, parsed: parsed, selectedIDs: selectedIDs, onPartial: onPartial)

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
                        let latest = PartialRowsBox()
                        let outcome = await ProviderDeadline.race(timeout: deadline) {
                            let forward: @Sendable ([PaletteItem]) -> Void = { snapshot in
                                let limited = Array(snapshot.prefix(providerLimit))
                                latest.set(limited)
                                onPartial?(RegistryPartialUpdate(providerID: provider.descriptor.id, items: limited))
                            }
                            do {
                                let items: [PaletteItem]
                                if let streaming = provider as? any StreamingPaletteProvider {
                                    items = try await streaming.searchStream(
                                        SearchRequest(text: parsed.text, limit: providerLimit, isBound: false),
                                        onPartial: forward
                                    )
                                } else {
                                    items = try await provider.search(SearchRequest(text: parsed.text, limit: providerLimit, isBound: false))
                                }
                                return (Array(items.prefix(providerLimit)), Diagnostic?.none)
                            } catch is CancellationError {
                                return ([], Diagnostic?.none)
                            } catch ProviderError.cancelled {
                                return ([], Diagnostic?.none)
                            } catch ProviderError.partial(let items, let message) {
                                let diagnostic = Diagnostic(
                                    .warning,
                                    "\(provider.descriptor.name): \(message)",
                                    source: provider.descriptor.id
                                )
                                return (Array(items.prefix(providerLimit)), diagnostic)
                            } catch {
                                let kept = latest.get()
                                let diagnostic = Diagnostic(
                                    .warning,
                                    "\(provider.descriptor.name): \(error.localizedDescription)",
                                    source: provider.descriptor.id
                                )
                                return (kept, diagnostic)
                            }
                        }
                        switch outcome {
                        case .finished(let (items, diagnostic)):
                            return (index, items, diagnostic, false)
                        case .timedOut:
                            return (index, [], nil, true)
                        case .cancelled:
                            return (index, [], nil, false)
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
        selectedIDs: Set<String> = [],
        onPartial: (@Sendable (RegistryPartialUpdate) -> Void)? = nil
    ) async -> RegistrySearchResult {
        let parsed = ParsedQuery(raw: text, scope: .provider(id), text: text)
        return await searchProvider(id, text: text, parsed: parsed, selectedIDs: selectedIDs, onPartial: onPartial)
    }

    private struct BoundOutcome: Sendable {
        var items: [PaletteItem]
        var diagnostic: Diagnostic?
    }

    private func searchCapability(
        _ resolution: CapabilityResolution,
        text: String,
        parsed: ParsedQuery,
        selectedIDs: Set<String>,
        onPartial: (@Sendable (RegistryPartialUpdate) -> Void)?
    ) async -> RegistrySearchResult {
        let capability = resolution.capability
        let trigger = resolution.trigger
        guard let effectiveID = resolution.effectiveProviderID, byID[effectiveID] != nil else {
            let row = placeholderRow(resolution)
            let detail: String
            if let explicit = resolution.explicitSelection, let reason = resolution.unavailableReason {
                detail = "Selected plugin '\(explicit)' \(reason)."
            } else {
                detail = "No plugin declares '\(capability)'."
            }
            let message = "No \(capability) implementation for \(parser.prefix)\(trigger): \(detail) Install a plugin for '\(capability)' or choose one in Settings → Plugins."
            return RegistrySearchResult(
                items: [row],
                diagnostics: [Diagnostic(.warning, message, source: "providers")],
                parsed: parsed
            )
        }

        let noticeItem: PaletteItem?
        if let notice = resolution.notice {
            noticeItem = noticeRow(notice, resolution: resolution, providerID: effectiveID)
        } else {
            noticeItem = nil
        }
        let wrappedPartial: (@Sendable (RegistryPartialUpdate) -> Void)?
        if let noticeItem, let onPartial {
            wrappedPartial = { update in
                onPartial(RegistryPartialUpdate(
                    providerID: update.providerID,
                    items: [noticeItem] + update.items
                ))
            }
        } else {
            wrappedPartial = onPartial
        }
        var result = await searchProvider(
            effectiveID,
            text: text,
            parsed: parsed,
            selectedIDs: selectedIDs,
            onPartial: wrappedPartial,
            capability: resolution.effectivePluginID == nil ? nil : capability
        )
        if let noticeItem {
            result.items.insert(noticeItem, at: 0)
            if let notice = resolution.notice {
                result.diagnostics.insert(Diagnostic(.warning, notice, source: "providers"), at: 0)
            }
        }
        return result
    }

    private func placeholderRow(_ resolution: CapabilityResolution) -> PaletteItem {
        let capability = resolution.capability
        let trigger = resolution.trigger
        let title: String
        if let explicit = resolution.explicitSelection, let reason = resolution.unavailableReason {
            title = "No \(capability) implementation — \(explicit) \(reason)"
        } else {
            title = "No \(capability) implementation installed"
        }
        let detail = "Install a plugin for \(capability), or choose one in Settings → Plugins. \(parser.prefix)\(trigger) stays reserved for this capability."
        return PaletteItem(
            id: "missing:\(capability)",
            title: title,
            subtitle: detail,
            icon: .symbol("puzzlepiece.extension"),
            badge: capability.uppercased(),
            score: 10_000,
            trouble: ItemTrouble(title: title, detail: detail, settingsAnchor: "plugins-list"),
            providerID: "capability:\(capability)"
        )
    }

    private func noticeRow(
        _ notice: String,
        resolution: CapabilityResolution,
        providerID: String
    ) -> PaletteItem {
        let detail = "Open Settings → Plugins to choose a \(resolution.capability) implementation."
        return PaletteItem(
            id: "capability-notice:\(resolution.capability)",
            title: notice,
            subtitle: detail,
            icon: .symbol("exclamationmark.triangle"),
            badge: resolution.capability.uppercased(),
            score: 10_000,
            trouble: ItemTrouble(title: notice, detail: detail, settingsAnchor: "plugins-list"),
            providerID: providerID
        )
    }

    private func searchProvider(
        _ id: String,
        text: String,
        parsed: ParsedQuery,
        selectedIDs: Set<String> = [],
        onPartial: (@Sendable (RegistryPartialUpdate) -> Void)? = nil,
        capability: String? = nil
    ) async -> RegistrySearchResult {
        guard let provider = byID[id] else {
            return RegistrySearchResult(
                items: [],
                diagnostics: [Diagnostic(.error, "No provider is registered for that prefix.", source: "providers")],
                parsed: parsed
            )
        }
        let outcome = await ProviderDeadline.race(timeout: boundDeadline) { [self] in
            let latest = PartialRowsBox()
            let forward: @Sendable ([PaletteItem]) -> Void = { snapshot in
                let limited = Array(snapshot.prefix(5000))
                latest.set(limited)
                onPartial?(RegistryPartialUpdate(providerID: provider.descriptor.id, items: limited))
            }
            let request = SearchRequest(
                text: text,
                limit: 5000,
                isBound: true,
                selectedIDs: selectedIDs,
                trigger: parsed.trigger,
                capability: capability,
                prefix: parser.prefix
            )
            do {
                let items: [PaletteItem]
                if let streaming = provider as? any StreamingPaletteProvider {
                    items = try await streaming.searchStream(request, onPartial: forward)
                } else {
                    items = try await provider.search(request)
                }
                return BoundOutcome(items: Array(items.prefix(5000)), diagnostic: nil)
            } catch is CancellationError {
                return BoundOutcome(items: [], diagnostic: nil)
            } catch ProviderError.cancelled {
                return BoundOutcome(items: [], diagnostic: nil)
            } catch ProviderError.partial(let items, let message) {
                let diagnostic = Diagnostic(
                    .warning,
                    "\(provider.descriptor.name): \(message)",
                    source: provider.descriptor.id
                )
                return BoundOutcome(items: Array(items.prefix(5000)), diagnostic: diagnostic)
            } catch {
                let kept = latest.get()
                let diagnostic = Diagnostic(
                    .warning,
                    message(for: error, provider: provider.descriptor.name),
                    source: provider.descriptor.id
                )
                return BoundOutcome(items: Array(kept.prefix(5000)), diagnostic: diagnostic)
            }
        }
        switch outcome {
        case .finished(let result):
            return RegistrySearchResult(
                items: result.items,
                diagnostics: result.diagnostic.map { [$0] } ?? [],
                parsed: parsed
            )
        case .cancelled:
            return RegistrySearchResult(
                items: [],
                diagnostics: [],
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

    /// Tell the row's provider that an action succeeded, for providers that
    /// rank by their own usage history.
    public func didPerform(item: PaletteItem, action: PaletteAction) async {
        guard let observer = byID[item.providerID] as? any ActionObservingProvider else { return }
        await observer.didPerform(item: item, action: action)
    }

    public func shutdown() async {
        for provider in providers {
            if let shutdownable = provider as? any ShutdownableProvider {
                await shutdownable.shutdown()
            }
        }
    }

    /// Run each provider's launch-time warm-up once. Callers start this from a
    /// background task; a provider that has nothing to warm up is a no-op, and
    /// one that is missing its tool skips itself.
    public func prewarm() async {
        let alreadyStarted = withPrewarmLock {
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

    private func withPrewarmLock<T>(_ body: () -> T) -> T {
        prewarmLock.lock()
        defer { prewarmLock.unlock() }
        return body()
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


/// Thread-safe holder for the latest partial rows of one provider.
private final class PartialRowsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [PaletteItem] = []

    func set(_ items: [PaletteItem]) {
        lock.lock()
        rows = items
        lock.unlock()
    }

    func get() -> [PaletteItem] {
        lock.lock()
        defer { lock.unlock() }
        return rows
    }
}
