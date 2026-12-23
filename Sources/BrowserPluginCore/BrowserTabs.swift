import AppKit
import Foundation

public struct BrowserTab: Equatable, Sendable {
    public var browser: BrowserSource
    public var title: String
    public var url: String
    public var window: String?

    public init(browser: BrowserSource, title: String, url: String, window: String? = nil) {
        self.browser = browser
        self.title = title
        self.url = url
        self.window = window
    }
}

public enum BrowserTabFailureKind: Equatable, Sendable {
    case permissionDenied
    case timeout
    case scriptFailed
    case unreadable
}

public struct BrowserTabFailure: Equatable, Sendable {
    public var browser: BrowserSource
    public var kind: BrowserTabFailureKind
    public var message: String

    public init(browser: BrowserSource, kind: BrowserTabFailureKind, message: String) {
        self.browser = browser
        self.kind = kind
        self.message = message
    }
}

public struct BrowserTabReadResult: Equatable, Sendable {
    public var runningBrowsers: [BrowserSource]
    public var tabs: [BrowserTab]
    public var failures: [BrowserTabFailure]

    public init(
        runningBrowsers: [BrowserSource] = [],
        tabs: [BrowserTab] = [],
        failures: [BrowserTabFailure] = []
    ) {
        self.runningBrowsers = runningBrowsers
        self.tabs = tabs
        self.failures = failures
    }
}

public protocol BrowserTabReading: Sendable {
    func readOpenTabs() async -> BrowserTabReadResult
}

public enum AppleScriptOutcome: Equatable, Sendable {
    case success(String)
    case failure(code: Int?, message: String)
    case timeout
}

public protocol AppleScriptRunning: Sendable {
    func run(source: String, timeout: TimeInterval) async -> AppleScriptOutcome
}

private final class AppleScriptResumeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<AppleScriptOutcome, Never>?

    init(_ continuation: CheckedContinuation<AppleScriptOutcome, Never>) {
        self.continuation = continuation
    }

    func finish(_ outcome: AppleScriptOutcome) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: outcome)
    }
}

/// Executes AppleScript with NSAppleScript. The script runs off the
/// cooperative pool because a first-use Automation prompt blocks until the
/// user answers; a timeout returns a visible failure row while the prompt is
/// pending, and the late script result is dropped.
public struct NSAppleScriptRunner: AppleScriptRunning {
    public init() {}

    public func run(source: String, timeout: TimeInterval) async -> AppleScriptOutcome {
        await withCheckedContinuation { (continuation: CheckedContinuation<AppleScriptOutcome, Never>) in
            let box = AppleScriptResumeBox(continuation)
            DispatchQueue.global(qos: .userInitiated).async {
                var errorInfo: NSDictionary?
                let script = NSAppleScript(source: source)
                let result = script?.executeAndReturnError(&errorInfo)
                if let errorInfo {
                    let code = (errorInfo["NSAppleScriptErrorNumber"] as? NSNumber)?.intValue
                    let message = (errorInfo["NSAppleScriptErrorBriefMessage"] as? String)
                        ?? (errorInfo["NSAppleScriptErrorMessage"] as? String)
                        ?? "AppleScript failed"
                    box.finish(.failure(code: code, message: message))
                } else {
                    box.finish(.success(result?.stringValue ?? ""))
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0.1, timeout)) {
                box.finish(.timeout)
            }
        }
    }
}

/// Reads open tabs from running browsers only. Nothing is read until `tabs` is
/// searched; browsers that are not running are skipped before any AppleScript
/// is sent, so they are never launched or activated. Only Automation
/// permission is requested by macOS on first use.
public struct AppleScriptTabReader: BrowserTabReading {
    public var runner: any AppleScriptRunning
    public var timeoutPerBrowser: TimeInterval
    public var runningBrowsers: @Sendable () -> [BrowserSource]

    public init(
        runner: any AppleScriptRunning = NSAppleScriptRunner(),
        timeoutPerBrowser: TimeInterval = 3.0,
        runningBrowsers: @escaping @Sendable () -> [BrowserSource] = {
            AppleScriptTabReader.currentlyRunningBrowsers()
        }
    ) {
        self.runner = runner
        self.timeoutPerBrowser = timeoutPerBrowser
        self.runningBrowsers = runningBrowsers
    }

    public static func currentlyRunningBrowsers() -> [BrowserSource] {
        let apps = NSWorkspace.shared.runningApplications
        return BrowserSource.appleScriptSources.filter { browser in
            apps.contains { app in
                app.bundleIdentifier == browser.bundleIdentifier
                    || app.localizedName == browser.displayName
            }
        }
    }

    public static func script(for browser: BrowserSource) -> String {
        let app = browser.displayName
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let titleProperty = browser == .safari ? "name" : "title"
        return """
        if application "\(app)" is not running then return ""
        set fieldSep to ASCII character 31
        set rowSep to ASCII character 30
        set out to ""
        tell application "\(app)"
            repeat with w in windows
                repeat with t in tabs of w
                    try
                        set out to out & (\(titleProperty) of t as text) & fieldSep & (URL of t as text) & rowSep
                    end try
                end repeat
            end repeat
        end tell
        return out
        """
    }

    public static func parse(output: String, browser: BrowserSource) -> [BrowserTab] {
        output.components(separatedBy: "\u{1E}").compactMap { record in
            guard !record.isEmpty else { return nil }
            let parts = record.components(separatedBy: "\u{1F}")
            guard parts.count >= 2 else { return nil }
            let rawTitle = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let url = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty else { return nil }
            let title = rawTitle == "missing value" ? "" : rawTitle
            return BrowserTab(browser: browser, title: title, url: url)
        }
    }

    public static func isPermissionDenied(code: Int?, message: String) -> Bool {
        if code == -1743 || code == -128 { return true }
        let lowered = message.lowercased()
        return lowered.contains("not authorized")
            || lowered.contains("not permitted")
            || lowered.contains("not allowed")
            || lowered.contains("automation")
    }

    public func readOpenTabs() async -> BrowserTabReadResult {
        let browsers = runningBrowsers()
            .filter { BrowserSource.appleScriptSources.contains($0) }
            .sorted { $0.order < $1.order }
        guard !browsers.isEmpty else { return BrowserTabReadResult() }

        var outcomes: [BrowserSource: AppleScriptOutcome] = [:]
        let runner = self.runner
        let timeout = timeoutPerBrowser
        await withTaskGroup(of: (BrowserSource, AppleScriptOutcome).self) { group in
            for browser in browsers {
                let source = Self.script(for: browser)
                group.addTask {
                    let outcome = await runner.run(source: source, timeout: timeout)
                    return (browser, outcome)
                }
            }
            for await (browser, outcome) in group {
                outcomes[browser] = outcome
            }
        }

        var tabs: [BrowserTab] = []
        var failures: [BrowserTabFailure] = []
        for browser in browsers {
            switch outcomes[browser] ?? .timeout {
            case .success(let output):
                tabs.append(contentsOf: Self.parse(output: output, browser: browser))
            case .timeout:
                failures.append(BrowserTabFailure(
                    browser: browser,
                    kind: .timeout,
                    message: "AppleScript timed out waiting for \(browser.displayName)"
                ))
            case .failure(let code, let message):
                let kind: BrowserTabFailureKind = Self.isPermissionDenied(code: code, message: message)
                    ? .permissionDenied
                    : .scriptFailed
                failures.append(BrowserTabFailure(
                    browser: browser,
                    kind: kind,
                    message: message
                ))
            }
        }
        return BrowserTabReadResult(runningBrowsers: browsers, tabs: tabs, failures: failures)
    }
}
