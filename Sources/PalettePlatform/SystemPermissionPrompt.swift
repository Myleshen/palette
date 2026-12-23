import AppKit

/// Pure restore rules for the temporary window-level drop used while macOS
/// shows a TCC prompt. Kept free of AppKit state so it can be tested directly.
public enum PermissionPromptPolicy {
    /// Long enough for a user to read a prompt; short enough that a dismissed
    /// prompt that never reactivated Palette cannot leave the launcher low.
    public static let restoreDelay: TimeInterval = 20
    /// TCC dialogs are owned by another process at the normal level. Lowering
    /// floating Palette windows to `.normal` puts them underneath the prompt.
    public static let loweredLevel: NSWindow.Level = .normal

    public static func shouldRestore(
        elapsed: TimeInterval,
        restoreDelay: TimeInterval = PermissionPromptPolicy.restoreDelay,
        didResignActive: Bool,
        didBecomeActive: Bool
    ) -> Bool {
        if elapsed >= restoreDelay { return true }
        return didResignActive && didBecomeActive
    }
}

/// Lowers Palette's floating windows while a system permission prompt is
/// expected, then restores their original levels when Palette becomes active
/// again or the restore delay elapses. A launcher at `.floating` otherwise
/// sits on top of the TCC dialog and makes it hard to reach.
@MainActor
public final class SystemPermissionPromptGuard {
    public static let shared = SystemPermissionPromptGuard()

    public var restoreDelay: TimeInterval = PermissionPromptPolicy.restoreDelay
    public private(set) var isActive = false

    private struct Entry {
        weak var window: NSWindow?
        var level: NSWindow.Level
    }

    private var entries: [Entry] = []
    private var loweredAt: Date?
    private var didResignActive = false
    private var didBecomeActive = false
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private let center: NotificationCenter

    public init(center: NotificationCenter = .default) {
        self.center = center
    }

    deinit {
        timer?.invalidate()
        for observer in observers {
            center.removeObserver(observer)
        }
    }

    /// Call immediately before asking macOS for a TCC permission. Safe to call
    /// repeatedly while a prompt is already in flight.
    public func begin(now: Date = Date()) {
        if isActive {
            loweredAt = now
            didResignActive = false
            didBecomeActive = false
            lowerEligibleWindows()
            scheduleTimer()
            return
        }
        isActive = true
        loweredAt = now
        didResignActive = false
        didBecomeActive = false
        entries.removeAll()
        lowerEligibleWindows()

        installObservers()
        scheduleTimer()
    }

    private func lowerEligibleWindows() {
        for window in NSApplication.shared.windows
        where window.level.rawValue > PermissionPromptPolicy.loweredLevel.rawValue
            && !entries.contains(where: { $0.window === window }) {
            entries.append(Entry(window: window, level: window.level))
            window.level = PermissionPromptPolicy.loweredLevel
        }
    }

    /// Restores every lowered window still alive to its original level.
    public func end() {
        guard isActive else { return }
        isActive = false
        timer?.invalidate()
        timer = nil
        loweredAt = nil
        removeObservers()
        let captured = entries
        entries.removeAll()
        for entry in captured {
            guard let window = entry.window,
                  window.level == PermissionPromptPolicy.loweredLevel else { continue }
            window.level = entry.level
        }
    }

    /// Registers a window that may appear while a prompt is already in flight
    /// and applies its preferred or lowered level. A window created after
    /// `begin()` is restored too, instead of staying stuck at `.normal`.
    public func prepare(_ window: NSWindow, preferredLevel: NSWindow.Level) {
        guard isActive else {
            window.level = preferredLevel
            return
        }
        if !entries.contains(where: { $0.window === window }) {
            entries.append(Entry(window: window, level: preferredLevel))
        }
        window.level = PermissionPromptPolicy.loweredLevel
    }

    private func installObservers() {
        removeObservers()
        let resign = center.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleResignActive()
            }
        }
        let become = center.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleBecomeActive()
            }
        }
        observers = [resign, become]
    }

    private func removeObservers() {
        for observer in observers {
            center.removeObserver(observer)
        }
        observers.removeAll()
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: restoreDelay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.restoreIfExpired()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func handleResignActive() {
        guard isActive else { return }
        didResignActive = true
    }

    private func handleBecomeActive() {
        guard isActive else { return }
        didBecomeActive = true
        restoreIfExpired()
    }

    private func restoreIfExpired() {
        guard isActive, let loweredAt else { return }
        if PermissionPromptPolicy.shouldRestore(
            elapsed: Date().timeIntervalSince(loweredAt),
            restoreDelay: restoreDelay,
            didResignActive: didResignActive,
            didBecomeActive: didBecomeActive
        ) {
            end()
        }
    }
}
