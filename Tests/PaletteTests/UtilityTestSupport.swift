import Foundation
import PaletteCore

/// Shared host bridge fake for the utility provider tests.
actor UtilityBridge: HostBridge {
    private var confirmAnswer: String?
    private var promptRecords: [(kind: PromptKind, title: String)] = []
    private var messageRecords: [String] = []
    private var copiedRecords: [String] = []

    init(confirmAnswer: String? = nil) {
        self.confirmAnswer = confirmAnswer
    }

    func setConfirmAnswer(_ value: String?) {
        confirmAnswer = value
    }

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? {
        promptRecords.append((kind, title))
        return kind == .confirm ? confirmAnswer : nil
    }

    func notify(_ message: String) async {
        messageRecords.append(message)
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {
        copiedRecords.append(text)
    }

    func prompts() -> [(kind: PromptKind, title: String)] { promptRecords }
    func promptTitles() -> [String] { promptRecords.map(\.title) }
    func notifications() -> [String] { messageRecords }
    func copied() -> [String] { copiedRecords }
}

/// Records argv passed to an injected command runner and returns scripted output.
actor UtilityCommandRecorder {
    private var calls: [[String]] = []
    private var handler: (@Sendable ([String]) async throws -> ProcessResult)?

    init(handler: (@Sendable ([String]) async throws -> ProcessResult)? = nil) {
        self.handler = handler
    }

    func setHandler(_ handler: @escaping @Sendable ([String]) async throws -> ProcessResult) {
        self.handler = handler
    }

    func recorded() -> [[String]] { calls }

    func run(_ arguments: [String]) async throws -> ProcessResult {
        calls.append(arguments)
        if let handler { return try await handler(arguments) }
        return ProcessResult(status: 0, stdout: Data(), stderr: Data())
    }
}

final class UtilityClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ date: Date) { current = date }

    var now: Date { lock.withLock { current } }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

func utilityResult(_ status: Int32 = 0, stdout: String = "", stderr: String = "") -> ProcessResult {
    ProcessResult(status: status, stdout: Data(stdout.utf8), stderr: Data(stderr.utf8))
}

func utilityDate(_ iso: String) -> Date {
    ISO8601DateFormatter().date(from: iso)!
}
