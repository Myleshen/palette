import Foundation

/// A snapshot kept for a short window and refreshed in the background once it
/// expires. The first request awaits the build; later requests answer at once
/// from the snapshot, and a stale snapshot triggers one coalesced refresh.
public actor StaleCache<Value: Sendable> {
    public typealias Build = @Sendable () async throws -> Value

    private struct Entry {
        var value: Value
        var at: Date
    }

    private var entries: [String: Entry] = [:]
    private var tasks: [String: Task<Value, Error>] = [:]
    private var generations: [String: Int] = [:]
    private var failures: [String: Date] = [:]

    private let ttl: TimeInterval
    private let backoff: TimeInterval
    private let maxEntries: Int?
    private let now: @Sendable () -> Date

    public init(
        ttl: TimeInterval,
        backoff: TimeInterval = 30,
        maxEntries: Int? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.ttl = ttl
        self.backoff = backoff
        self.maxEntries = maxEntries
        self.now = now
    }

    /// A fresh value, or a stale one while one background refresh runs. With no
    /// snapshot yet the build is awaited and its error is thrown.
    public func value(for key: String = "default", build: @escaping Build) async throws -> Value {
        let current = now()
        if let entry = entries[key] {
            if current.timeIntervalSince(entry.at) < ttl { return entry.value }
            if tasks[key] == nil, canRetry(key, at: current) {
                _ = start(key: key, build: build)
            }
            return entry.value
        }
        return try await start(key: key, build: build).value
    }

    /// Drop one snapshot and any refresh in flight so the next request builds.
    public func invalidate(_ key: String = "default") {
        entries[key] = nil
        failures[key] = nil
        generations[key, default: 0] += 1
        tasks.removeValue(forKey: key)?.cancel()
    }

    /// Drop every snapshot, e.g. after a provider-wide mutation.
    public func invalidateAll() {
        let keys = Set(entries.keys).union(tasks.keys).union(failures.keys)
        for key in keys { invalidate(key) }
    }

    private func canRetry(_ key: String, at current: Date) -> Bool {
        guard let failedAt = failures[key] else { return true }
        return current.timeIntervalSince(failedAt) >= backoff
    }

    @discardableResult
    private func start(key: String, build: @escaping Build) -> Task<Value, Error> {
        if let task = tasks[key] { return task }
        let generation = generations[key, default: 0]
        let task = Task<Value, Error> { [weak self] in
            do {
                let value = try await build()
                await self?.store(value, key: key, generation: generation)
                return value
            } catch {
                await self?.fail(key: key, generation: generation)
                throw error
            }
        }
        tasks[key] = task
        return task
    }

    private func store(_ value: Value, key: String, generation: Int) {
        guard generations[key, default: 0] == generation else { return }
        tasks[key] = nil
        failures[key] = nil
        if entries[key] == nil, let maxEntries, entries.count >= maxEntries,
           let oldest = entries.min(by: { $0.value.at < $1.value.at })?.key {
            entries[oldest] = nil
        }
        entries[key] = Entry(value: value, at: now())
    }

    private func fail(key: String, generation: Int) {
        guard generations[key, default: 0] == generation else { return }
        tasks[key] = nil
        failures[key] = now()
    }
}
