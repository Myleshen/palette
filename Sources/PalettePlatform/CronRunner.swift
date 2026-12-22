import Foundation
import PaletteCore

public enum CronOutputCap {
    /// Maximum stored output bytes per run, including the truncation marker.
    public static let maxBytes = 256 * 1024
    public static let truncationMarker = "[output truncated; showing last 256 KB]\n"
}

/// Thread-safe rolling tail of a child's combined stdout + stderr. Keeps at
/// most `limit` bytes in memory while both pipes are drained concurrently.
final class CronTailBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var tail = Data()
    private var totalBytes = 0
    private var finished = false

    init(limit: Int = CronOutputCap.maxBytes) {
        self.limit = max(1, limit)
    }

    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        totalBytes += data.count
        tail.append(data)
        if tail.count > limit {
            tail.removeSubrange(tail.startIndex..<(tail.endIndex - limit))
        }
    }

    func finish() -> (output: String, truncated: Bool) {
        lock.lock()
        defer { lock.unlock() }
        finished = true
        let marker = Data(CronOutputCap.truncationMarker.utf8)
        if totalBytes <= limit {
            return (String(decoding: tail, as: UTF8.self), false)
        }
        let payloadLimit = max(0, limit - marker.count)
        if tail.count > payloadLimit {
            tail.removeSubrange(tail.startIndex..<(tail.endIndex - payloadLimit))
        }
        // Do not leave a partial UTF-8 scalar at the front of the tail.
        var start = tail.startIndex
        while start < tail.endIndex, (tail[start] & 0xC0) == 0x80 {
            start = tail.index(after: start)
        }
        var result = marker
        result.append(tail[start...])
        return (String(decoding: result, as: UTF8.self), true)
    }
}

/// Runs scripts with `<shell> -lc <command>` using `Process`, capturing both
/// stdout and stderr on success and failure.
public struct ShellCronExecutor: CronExecuting {
    public let environment: [String: String]
    public let outputByteLimit: Int
    public let clock: @Sendable () -> Date

    public init(
        environment: [String: String]? = nil,
        outputByteLimit: Int = CronOutputCap.maxBytes,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.environment = environment ?? ProcessInfo.processInfo.environment
        self.outputByteLimit = max(1, outputByteLimit)
        self.clock = clock
    }

    public func execute(_ script: CronScript, trigger: CronRunTrigger, home: String) async -> CronRun {
        let started = clock()
        func spawnFailure(_ message: String) -> CronRun {
            CronRun(
                scriptID: script.id,
                scriptName: script.displayName,
                startedAt: started,
                finishedAt: clock(),
                spawnError: message,
                status: .spawnError,
                output: "",
                truncated: false,
                trigger: trigger
            )
        }

        guard script.shell.hasPrefix("/") else {
            return spawnFailure("Shell must be an absolute path: \(script.shell)")
        }
        guard FileManager.default.isExecutableFile(atPath: script.shell) else {
            return spawnFailure("Shell is not executable: \(script.shell)")
        }
        let rawCwd = script.cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        let cwd = rawCwd.isEmpty ? home : PathExpansion.expand(rawCwd, home: home)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: cwd, isDirectory: &isDirectory), isDirectory.boolValue else {
            return spawnFailure("Working directory does not exist: \(cwd)")
        }

        let buffer = CronTailBuffer(limit: outputByteLimit)
        let trimmedCommand = script.command.trimmingCharacters(in: .whitespacesAndNewlines)
        let expandedCommand = PathExpansion.expand(trimmedCommand, home: home)
        var commandIsDirectory: ObjCBool = false
        let shellCommand: String
        if !trimmedCommand.isEmpty,
           FileManager.default.fileExists(atPath: expandedCommand, isDirectory: &commandIsDirectory),
           !commandIsDirectory.boolValue,
           FileManager.default.isExecutableFile(atPath: expandedCommand) {
            shellCommand = Self.singleQuoted(expandedCommand)
        } else {
            shellCommand = script.command
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: script.shell)
        process.arguments = ["-lc", shellCommand]
        process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let group = DispatchGroup()
        let readers: [FileHandle] = [outPipe.fileHandleForReading, errPipe.fileHandleForReading]
        for reader in readers {
            group.enter()
            reader.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    group.leave()
                } else {
                    buffer.append(data)
                }
            }
        }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    try process.run()
                } catch {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(returning: spawnFailure(error.localizedDescription))
                    return
                }
                // The parent's copies of the write ends must close so readers
                // see EOF once the child (and its descendants) finish.
                try? outPipe.fileHandleForWriting.close()
                try? errPipe.fileHandleForWriting.close()

                process.waitUntilExit()
                if group.wait(timeout: .now() + 3) == .timedOut {
                    // A detached descendant kept a pipe open. Stop waiting and
                    // keep whatever output arrived instead of hanging forever.
                    for reader in readers { reader.readabilityHandler = nil }
                    try? outPipe.fileHandleForReading.close()
                    try? errPipe.fileHandleForReading.close()
                }
                let captured = buffer.finish()
                let finished = clock()

                if process.terminationReason == .uncaughtSignal {
                    let run = CronRun(
                        scriptID: script.id,
                        scriptName: script.displayName,
                        startedAt: started,
                        finishedAt: finished,
                        exitCode: nil,
                        signal: Int(process.terminationStatus),
                        spawnError: nil,
                        status: .failed,
                        output: captured.output,
                        truncated: captured.truncated,
                        trigger: trigger
                    )
                    continuation.resume(returning: run)
                } else {
                    let code = Int(process.terminationStatus)
                    let run = CronRun(
                        scriptID: script.id,
                        scriptName: script.displayName,
                        startedAt: started,
                        finishedAt: finished,
                        exitCode: code,
                        signal: nil,
                        spawnError: nil,
                        status: code == 0 ? .success : .failed,
                        output: captured.output,
                        truncated: captured.truncated,
                        trigger: trigger
                    )
                    continuation.resume(returning: run)
                }
            }
        }
    }

    /// Wraps a path in POSIX single quotes so spaces and shell metacharacters
    /// stay part of the path.
    static func singleQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
