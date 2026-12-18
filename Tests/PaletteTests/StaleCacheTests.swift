import XCTest
@testable import PaletteCore

final class StaleTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_000_000)) {
        current = start
    }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }
}

func waitUntilEventually(
    timeout: TimeInterval = 2,
    _ condition: @escaping @Sendable () async -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    XCTFail("condition was not met within \(timeout) s")
}

private actor BuildCounter {
    private var count = 0

    func next() -> Int {
        count += 1
        return count
    }

    var total: Int { count }
}

actor StaleTestGate {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var opened = false

    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuations.append($0) }
    }

    func open() {
        opened = true
        let waiting = continuations
        continuations = []
        for continuation in waiting { continuation.resume() }
    }
}

final class StaleCacheTests: XCTestCase {
    private struct Boom: Error {}

    func testColdBuildThenFreshHitWithinTTL() async throws {
        let clock = StaleTestClock()
        let cache = StaleCache<Int>(ttl: 10, now: { clock.now })
        let counter = BuildCounter()

        let first = try await cache.value(for: "k") {
            _ = await counter.next()
            return 1
        }
        XCTAssertEqual(first, 1)

        clock.advance(9.9)
        let second = try await cache.value(for: "k") {
            _ = await counter.next()
            return 2
        }
        XCTAssertEqual(second, 1)
        let total = await counter.total
        XCTAssertEqual(total, 1)
    }

    func testConcurrentColdRequestsShareOneBuild() async throws {
        let clock = StaleTestClock()
        let cache = StaleCache<Int>(ttl: 10, now: { clock.now })
        let counter = BuildCounter()

        let values = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    try await cache.value(for: "k") {
                        _ = await counter.next()
                        try await Task.sleep(nanoseconds: 150_000_000)
                        return 42
                    }
                }
            }
            var values: [Int] = []
            for try await value in group { values.append(value) }
            return values
        }

        XCTAssertEqual(values, Array(repeating: 42, count: 8))
        let total = await counter.total
        XCTAssertEqual(total, 1)
    }

    func testStaleRequestServesImmediatelyAndCoalescesRefresh() async throws {
        let clock = StaleTestClock()
        let cache = StaleCache<String>(ttl: 5, now: { clock.now })
        let counter = BuildCounter()

        let first = try await cache.value(for: "k") {
            _ = await counter.next()
            return "one"
        }
        XCTAssertEqual(first, "one")

        clock.advance(6)
        let started = Date()
        let staleValues = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    try await cache.value(for: "k") {
                        _ = await counter.next()
                        try await Task.sleep(nanoseconds: 400_000_000)
                        return "two"
                    }
                }
            }
            var values: [String] = []
            for try await value in group { values.append(value) }
            return values
        }
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(staleValues, Array(repeating: "one", count: 6))
        XCTAssertLessThan(elapsed, 0.2)

        await waitUntilEventually {
            let current = try? await cache.value(for: "k") { "never" }
            return current == "two"
        }
        let total = await counter.total
        XCTAssertEqual(total, 2)
    }

    func testFailedRefreshKeepsStaleAndBacksOffBeforeRetry() async throws {
        let clock = StaleTestClock()
        let cache = StaleCache<String>(ttl: 5, backoff: 30, now: { clock.now })
        let counter = BuildCounter()

        let first = try await cache.value(for: "k") {
            _ = await counter.next()
            return "one"
        }
        XCTAssertEqual(first, "one")

        clock.advance(6)
        let stale = try await cache.value(for: "k") {
            _ = await counter.next()
            throw Boom()
        }
        XCTAssertEqual(stale, "one")

        await waitUntilEventually { await counter.total == 2 }
        // Let the background failure record its timestamp on the fake clock.
        try await Task.sleep(nanoseconds: 100_000_000)

        clock.advance(10)
        let backedOff = try await cache.value(for: "k") {
            _ = await counter.next()
            return "never"
        }
        XCTAssertEqual(backedOff, "one")
        let total = await counter.total
        XCTAssertEqual(total, 2)

        clock.advance(21)
        let retried = try await cache.value(for: "k") {
            _ = await counter.next()
            return "two"
        }
        XCTAssertEqual(retried, "one")

        await waitUntilEventually {
            let current = try? await cache.value(for: "k") { "never" }
            return current == "two"
        }
        let retriedTotal = await counter.total
        XCTAssertEqual(retriedTotal, 3)
    }

    func testInvalidateDropsSnapshotAndNextRequestRebuilds() async throws {
        let clock = StaleTestClock()
        let cache = StaleCache<Int>(ttl: 10, now: { clock.now })
        let counter = BuildCounter()

        let first = try await cache.value(for: "k") {
            _ = await counter.next()
            return 1
        }
        XCTAssertEqual(first, 1)

        await cache.invalidate("k")
        let second = try await cache.value(for: "k") {
            _ = await counter.next()
            return 2
        }
        XCTAssertEqual(second, 2)
        let total = await counter.total
        XCTAssertEqual(total, 2)
    }

    func testInvalidatePreventsInFlightRefreshFromOverwriting() async throws {
        let clock = StaleTestClock()
        let cache = StaleCache<String>(ttl: 5, now: { clock.now })
        let counter = BuildCounter()
        let gate = StaleTestGate()

        _ = try await cache.value(for: "k") {
            _ = await counter.next()
            return "one"
        }
        clock.advance(6)
        let stale = try await cache.value(for: "k") {
            _ = await counter.next()
            await gate.wait()
            return "old-refresh"
        }
        XCTAssertEqual(stale, "one")
        await waitUntilEventually { await counter.total == 2 }

        await cache.invalidate("k")
        let fresh = try await cache.value(for: "k") {
            _ = await counter.next()
            return "new"
        }
        XCTAssertEqual(fresh, "new")

        await gate.open()
        try await Task.sleep(nanoseconds: 50_000_000)
        let again = try await cache.value(for: "k") {
            _ = await counter.next()
            return "other"
        }
        XCTAssertEqual(again, "new")
        let total = await counter.total
        XCTAssertEqual(total, 3)
    }

    func testInvalidateAllDropsEveryKey() async throws {
        let clock = StaleTestClock()
        let cache = StaleCache<Int>(ttl: 10, now: { clock.now })
        let counter = BuildCounter()

        _ = try await cache.value(for: "a") { _ = await counter.next(); return 1 }
        _ = try await cache.value(for: "b") { _ = await counter.next(); return 2 }
        let total = await counter.total
        XCTAssertEqual(total, 2)

        await cache.invalidateAll()
        let a = try await cache.value(for: "a") { _ = await counter.next(); return 3 }
        let b = try await cache.value(for: "b") { _ = await counter.next(); return 4 }
        XCTAssertEqual(a, 3)
        XCTAssertEqual(b, 4)
        let refreshedTotal = await counter.total
        XCTAssertEqual(refreshedTotal, 4)
    }

    func testStaleHitLatencyIsMuchLowerThanBuild() async throws {
        let clock = StaleTestClock()
        let cache = StaleCache<String>(ttl: 5, now: { clock.now })
        let gate = StaleTestGate()

        let coldStart = Date()
        let built = try await cache.value(for: "k") {
            try await Task.sleep(nanoseconds: 250_000_000)
            return "built"
        }
        let coldElapsed = Date().timeIntervalSince(coldStart)
        XCTAssertEqual(built, "built")

        clock.advance(6)
        let staleStart = Date()
        let stale = try await cache.value(for: "k") {
            await gate.wait()
            return "refreshed"
        }
        let staleElapsed = Date().timeIntervalSince(staleStart)
        XCTAssertEqual(stale, "built")
        XCTAssertGreaterThanOrEqual(coldElapsed, 0.2)
        XCTAssertLessThan(staleElapsed, 0.1)
        print("StaleCache: cold build \(Int(coldElapsed * 1000)) ms, stale hit \(Int(staleElapsed * 1000)) ms")

        await gate.open()
        await waitUntilEventually {
            let current = try? await cache.value(for: "k") { "never" }
            return current == "refreshed"
        }
    }
}
