import Foundation

/// Delays launch database work until the first search has produced its rows.
/// The store is an actor doing synchronous SQLite, so maintenance queued at
/// launch would otherwise sit ahead of the first query's ranking reads.
@MainActor
final class LaunchMaintenanceGate {
    private let delay: Duration
    private let idleFallback: Duration
    private var firstSearchCompleted = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var fallbackTask: Task<Void, Never>?

    init(delay: Duration = .milliseconds(750), idleFallback: Duration = .seconds(5)) {
        self.delay = delay
        self.idleFallback = idleFallback
    }

    /// True while launch maintenance is suspended waiting for the first search.
    var isWaiting: Bool {
        !firstSearchCompleted && !waiters.isEmpty
    }

    /// Called once the first search has results (or after the idle fallback).
    func markFirstSearchCompleted() {
        guard !firstSearchCompleted else { return }
        firstSearchCompleted = true
        fallbackTask?.cancel()
        fallbackTask = nil
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }

    /// Suspends until the first search finishes or the idle fallback fires,
    /// then waits the settle delay so maintenance stays off the first frame.
    func waitForLaunchWindow() async {
        armFallbackIfNeeded()
        if !firstSearchCompleted {
            await withCheckedContinuation { continuation in
                if firstSearchCompleted {
                    continuation.resume()
                } else {
                    waiters.append(continuation)
                }
            }
        }
        try? await Task.sleep(for: delay)
    }

    private func armFallbackIfNeeded() {
        guard fallbackTask == nil, !firstSearchCompleted else { return }
        fallbackTask = Task { [weak self] in
            try? await Task.sleep(for: self?.idleFallback ?? .zero)
            guard !Task.isCancelled else { return }
            self?.markFirstSearchCompleted()
        }
    }
}
