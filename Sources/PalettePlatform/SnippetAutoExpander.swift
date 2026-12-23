import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import PaletteCore

/// Global, listen-only event tap that watches typed text for snippet triggers
/// and replaces a completed trigger with its expanded text using synthetic
/// keyboard events. Nothing is consumed: the tap only observes, then posts
/// backspaces, Unicode text and left arrows to the frontmost app.
///
/// Requires Accessibility (to post events) and Input Monitoring / ListenEvent
/// (to observe keys). Failures are reported through `onStatus` instead of
/// disappearing.
public final class SnippetAutoExpander: @unchecked Sendable {
    /// Stamped on every event we post so our own tap ignores it.
    static let eventMagic: Int64 = 0x534E4950504554

    private static let leftArrowKeyCode: CGKeyCode = 123
    private static let interEventDelayMicroseconds: UInt32 = 2_000

    private let lock = NSLock()
    private let injectionQueue = DispatchQueue(
        label: "dev.myleshen.palette.snippet-inject",
        qos: .userInteractive
    )
    private var matcher = SnippetTriggerMatcher(snippets: [])
    private var generation = 0
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var runLoopSource: CFRunLoopSource?
    private var injecting = false
    private var observers: [NSObjectProtocol] = []
    private var didRequestListenAccess = false
    private var didRequestPostAccess = false

    /// Called on the main queue when expansion cannot start or run. Messages
    /// never contain snippet text.
    public var onStatus: (@Sendable (String) -> Void)?

    public init() {}

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return tap != nil
    }

    public var isInjecting: Bool {
        lock.lock()
        defer { lock.unlock() }
        return injecting
    }

    /// Applies the current setting and snippet list. Disabling stops the tap.
    public func configure(enabled: Bool, snippets: [SnippetRecord], delimiters: String) {
        reload(snippets: snippets, delimiters: delimiters)
        if enabled {
            start()
        } else {
            stop()
        }
    }

    /// Swaps the trigger table without restarting the tap.
    public func reload(snippets: [SnippetRecord], delimiters: String) {
        lock.lock()
        matcher = SnippetTriggerMatcher(snippets: snippets, delimiters: delimiters)
        matcher.reset()
        lock.unlock()
    }

    public func start() {
        lock.lock()
        if tap != nil {
            lock.unlock()
            return
        }
        let mask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue)
        let created = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(mask),
            callback: snippetAutoExpanderTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        )
        guard let created else {
            let shouldRequest = !didRequestListenAccess
            didRequestListenAccess = true
            lock.unlock()
            if shouldRequest { _ = CGRequestListenEventAccess() }
            report(
                "Snippet auto-expansion couldn't start. Allow Palette in System Settings › Privacy & Security › Accessibility and Input Monitoring."
            )
            return
        }
        generation &+= 1
        let runGeneration = generation
        tap = created
        matcher.reset()
        lock.unlock()

        installFocusObserver()
        let thread = Thread { [weak self] in
            self?.runTap(created, generation: runGeneration)
        }
        thread.name = "dev.myleshen.palette.snippet-tap"
        thread.qualityOfService = .userInteractive
        thread.start()

        if !AXIsProcessTrusted() && !CGPreflightPostEventAccess() {
            requestPostAccessIfNeeded()
            report(
                "Snippet auto-expansion needs Accessibility permission to type expansions. Allow Palette in System Settings › Privacy & Security › Accessibility."
            )
        }
    }

    public func stop() {
        lock.lock()
        generation &+= 1
        let runningTap = tap
        let loop = runLoop
        tap = nil
        runLoop = nil
        runLoopSource = nil
        matcher.reset()
        let tokens = observers
        observers.removeAll()
        lock.unlock()

        if let runningTap {
            CGEvent.tapEnable(tap: runningTap, enable: false)
        }
        if let loop {
            // The run loop may not have entered CFRunLoopRun yet when stop()
            // lands right after start(); a queued block runs on entry, so the
            // stop cannot be lost.
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
                CFRunLoopStop(CFRunLoopGetCurrent())
            }
            CFRunLoopStop(loop)
            CFRunLoopWakeUp(loop)
        }
        for token in tokens {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
    }

    deinit {
        stop()
    }

    // MARK: - Tap run loop

    private func runTap(_ tap: CFMachPort, generation: Int) {
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { return }
        let current = CFRunLoopGetCurrent()
        CFRunLoopAddSource(current, source, .commonModes)

        lock.lock()
        let alive = generation == self.generation
        if alive {
            runLoop = current
            runLoopSource = source
        }
        lock.unlock()
        guard alive else {
            CFRunLoopRemoveSource(current, source, .commonModes)
            return
        }

        CGEvent.tapEnable(tap: tap, enable: true)
        CFRunLoopRun()
        CGEvent.tapEnable(tap: tap, enable: false)
        CFRunLoopRemoveSource(current, source, .commonModes)

        lock.lock()
        if generation == self.generation {
            runLoop = nil
            runLoopSource = nil
        }
        lock.unlock()
    }

    private func installFocusObserver() {
        lock.lock()
        let needed = observers.isEmpty
        lock.unlock()
        guard needed else { return }
        let token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Focus moved: the old caret position and undo context are gone.
            self?.resetBuffer()
        }
        lock.lock()
        observers.append(token)
        lock.unlock()
    }

    // MARK: - Event handling

    fileprivate func handleTap(type: CGEventType, event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // The system disabled the tap (usually a slow callback). Re-enable
            // it and drop the buffer because keys may have been missed.
            lock.lock()
            let runningTap = tap
            matcher.reset()
            lock.unlock()
            if let runningTap {
                CGEvent.tapEnable(tap: runningTap, enable: true)
            }
            Log.shared.warn("Snippet event tap was disabled by the system; re-enabled", source: "snippets")
            return
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            resetBuffer()
            return
        case .keyDown:
            break
        default:
            return
        }

        let synthetic = event.getIntegerValueField(.eventSourceUserData) == Self.eventMagic
        if synthetic { return }
        let secure = IsSecureEventInputEnabled()
        let paletteFrontmost = Self.paletteIsFrontmost
        lock.lock()
        let busy = injecting
        lock.unlock()
        guard SnippetAutoExpansionPolicy.shouldTrack(
            isSecureInput: secure,
            paletteIsFrontmost: paletteFrontmost,
            isSyntheticSelfEvent: synthetic,
            isInjecting: busy
        ) else {
            // Password fields, Palette's own window and focus loss never keep
            // a stale half-typed trigger around.
            if secure || paletteFrontmost { resetBuffer() }
            return
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        let shortcut = flags.contains(.maskCommand)
            || flags.contains(.maskControl)
            || flags.contains(.maskAlternate)
        let input = SnippetAutoExpansionPolicy.keyInput(
            keyCode: keyCode,
            hasShortcutModifier: shortcut,
            characters: Self.characters(of: event)
        )
        lock.lock()
        let match = matcher.handle(input)
        lock.unlock()
        if let match {
            expand(match)
        }
    }

    private static var paletteIsFrontmost: Bool {
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        return front.processIdentifier == ProcessInfo.processInfo.processIdentifier
    }

    private func resetBuffer() {
        lock.lock()
        matcher.reset()
        lock.unlock()
    }

    private static func characters(of event: CGEvent) -> String {
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 20)
        event.keyboardGetUnicodeString(
            maxStringLength: buffer.count,
            actualStringLength: &length,
            unicodeString: &buffer
        )
        if length > buffer.count {
            buffer = [UniChar](repeating: 0, count: length)
            event.keyboardGetUnicodeString(
                maxStringLength: length,
                actualStringLength: &length,
                unicodeString: &buffer
            )
        }
        guard length > 0 else { return "" }
        return String(utf16CodeUnits: buffer, count: min(length, buffer.count))
    }

    // MARK: - Injection

    private func expand(_ match: SnippetTriggerMatch) {
        guard AXIsProcessTrusted() || CGPreflightPostEventAccess() else {
            requestPostAccessIfNeeded()
            report(
                "Snippet auto-expansion needs Accessibility permission to type expansions. Allow Palette in System Settings › Privacy & Security › Accessibility."
            )
            return
        }
        injectionQueue.async { [weak self] in
            self?.inject(match)
        }
    }

    private func inject(_ match: SnippetTriggerMatch) {
        // The target may have changed to a secure field or Palette while the
        // match was being dispatched; never type into either.
        guard SnippetAutoExpansionPolicy.shouldInject(
            isSecureInput: IsSecureEventInputEnabled(),
            paletteIsFrontmost: Self.paletteIsFrontmost
        ) else { return }
        let clipboard = NSPasteboard.general.string(forType: .string) ?? ""
        let plan = SnippetInjection.plan(for: match, clipboard: clipboard)
        guard !plan.text.isEmpty || plan.backspaces > 0 else { return }

        lock.lock()
        injecting = true
        lock.unlock()
        post(plan)
        // Let our posted events drain through the tap before tracking again.
        usleep(50_000)
        lock.lock()
        injecting = false
        lock.unlock()
    }

    private func post(_ plan: SnippetInjection.Plan) {
        guard let source = CGEventSource(stateID: .privateState) else { return }
        for _ in 0..<plan.backspaces {
            postKey(CGKeyCode(SnippetAutoExpansionPolicy.deleteKeyCode), source: source)
            usleep(Self.interEventDelayMicroseconds)
        }
        for chunk in SnippetInjection.chunks(of: plan.text) {
            postUnicode(chunk, source: source)
            usleep(Self.interEventDelayMicroseconds)
        }
        for _ in 0..<plan.leftArrows {
            postKey(Self.leftArrowKeyCode, source: source)
            usleep(Self.interEventDelayMicroseconds)
        }
    }

    private func postKey(_ keyCode: CGKeyCode, source: CGEventSource) {
        for isDown in [true, false] {
            guard let event = CGEvent(
                keyboardEventSource: source,
                virtualKey: keyCode,
                keyDown: isDown
            ) else { continue }
            event.flags = []
            event.setIntegerValueField(.eventSourceUserData, value: Self.eventMagic)
            event.post(tap: .cghidEventTap)
        }
    }

    private func postUnicode(_ text: String, source: CGEventSource) {
        let utf16 = Array(text.utf16)
        guard !utf16.isEmpty else { return }
        // Only the key-down carries the text; a text-bearing key-up can be
        // inserted a second time by some apps.
        if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true) {
            down.flags = []
            down.setIntegerValueField(.eventSourceUserData, value: Self.eventMagic)
            utf16.withUnsafeBufferPointer { buffer in
                down.keyboardSetUnicodeString(
                    stringLength: utf16.count,
                    unicodeString: buffer.baseAddress
                )
            }
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
            up.flags = []
            up.setIntegerValueField(.eventSourceUserData, value: Self.eventMagic)
            up.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Reporting

    private func requestPostAccessIfNeeded() {
        lock.lock()
        let shouldRequest = !didRequestPostAccess
        didRequestPostAccess = true
        lock.unlock()
        if shouldRequest { _ = CGRequestPostEventAccess() }
    }

    private func report(_ message: String) {
        Log.shared.warn(message, source: "snippets")
        let handler = onStatus
        DispatchQueue.main.async { handler?(message) }
    }
}

private func snippetAutoExpanderTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let refcon {
        // The tap runs on its own thread, which has no run-loop autorelease
        // pool; NSWorkspace lookups inside would otherwise leak per key event.
        autoreleasepool {
            let expander = Unmanaged<SnippetAutoExpander>.fromOpaque(refcon).takeUnretainedValue()
            expander.handleTap(type: type, event: event)
        }
    }
    return Unmanaged.passUnretained(event)
}
