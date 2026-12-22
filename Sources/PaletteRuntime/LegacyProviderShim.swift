import Foundation
import PaletteCore
import PalettePlatform

/// Translation shim for legacy `provider.toml` command providers. It keeps the
/// old NDJSON wire protocol (init/query/results/done/activate/prompt/notify/copy)
/// but is owned and supervised by `PluginHost` alongside the JSON-RPC plugins.
public actor LegacyProviderShim: PaletteProvider {
    private struct ActiveQuery {
        var id: String
        var items: [PaletteItem]
        var continuation: CheckedContinuation<[PaletteItem], Error>
    }

    public nonisolated let descriptor: ProviderDescriptor
    private let manifest: ProviderManifest
    private let bridge: HostBridge
    private let paths: PalettePaths
    private var process: Process?
    private var input: FileHandle?
    private var active: ActiveQuery?
    private var timeoutTask: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var nextSequence = 1
    private var crashedAt: Date?
    private var restartDelay: TimeInterval = 0
    private var shuttingDown = false
    private let writeQueue = DispatchQueue(label: "dev.myleshen.palette.legacy-provider-write")
    private var lineContinuation: AsyncStream<String>.Continuation?
    private var lineTask: Task<Void, Never>?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?

    public init(manifest: ProviderManifest, bridge: HostBridge, paths: PalettePaths) {
        self.manifest = manifest
        self.bridge = bridge
        self.paths = paths
        self.descriptor = manifest.descriptor
        _ = Self.ignoreSIGPIPE
    }

    deinit {
        process?.terminationHandler = nil
        stdoutHandle?.readabilityHandler = nil
        stderrHandle?.readabilityHandler = nil
        try? stdoutHandle?.close()
        try? stderrHandle?.close()
        stdoutHandle = nil
        stderrHandle = nil
        try? input?.close()
        if let process, process.isRunning {
            process.terminate()
        }
    }

    private static let ignoreSIGPIPE: Void = {
        signal(SIGPIPE, SIG_IGN)
    }()

    public func isRunning() -> Bool {
        process?.isRunning == true
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        try Task.checkCancellation()
        if let active {
            cancelQuery(id: active.id)
        }
        try await ensureRunning()
        try Task.checkCancellation()

        let id = "q\(nextSequence)"
        nextSequence += 1
        let timeout = TimeInterval(manifest.timeoutMs) / 1_000

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                active = ActiveQuery(id: id, items: [], continuation: continuation)
                idleTask?.cancel()
                timeoutTask?.cancel()
                timeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    await self?.timeOut(id: id)
                }
                send([
                    "type": "query",
                    "id": id,
                    "text": request.text,
                    "terms": request.terms,
                    "limit": request.limit,
                    "trigger": manifest.trigger ?? "",
                ])
            }
        } onCancel: {
            Task { await self.cancel(id: id) }
        }
    }

    public func activate(_ item: PaletteItem, action: PaletteAction) async throws {
        try await ensureRunning()
        let id = "a\(nextSequence)"
        nextSequence += 1
        send([
            "type": "activate",
            "id": id,
            "item_id": item.id,
            "action_id": action.id,
        ])
    }

    public func shutdown() async {
        shuttingDown = true
        idleTask?.cancel()
        timeoutTask?.cancel()
        send(["type": "shutdown"])
        if let process, process.isRunning {
            try? await Task.sleep(nanoseconds: 100_000_000)
            process.terminate()
        }
        process?.terminationHandler = nil
        process = nil
        tearDownHandles()
        stopLineStream()
        if let active {
            self.active = nil
            timeoutTask?.cancel()
            active.continuation.resume(throwing: ProviderError.failed("Provider '\(manifest.id)' stopped"))
        }
    }

    private func stopLineStream() {
        lineContinuation?.finish()
        lineContinuation = nil
        lineTask?.cancel()
        lineTask = nil
    }

    private func tearDownHandles() {
        stdoutHandle?.readabilityHandler = nil
        stderrHandle?.readabilityHandler = nil
        try? stdoutHandle?.close()
        try? stderrHandle?.close()
        stdoutHandle = nil
        stderrHandle = nil
        if let handle = input {
            input = nil
            writeQueue.async {
                try? handle.close()
            }
        }
    }

    // MARK: - Process lifecycle

    private func ensureRunning() async throws {
        if let process, process.isRunning { return }
        stopLineStream()

        if let crashedAt, restartDelay > 0 {
            let elapsed = Date().timeIntervalSince(crashedAt)
            if elapsed < restartDelay {
                try? await Task.sleep(nanoseconds: UInt64(max(0, restartDelay - elapsed) * 1_000_000_000))
            }
        }

        guard !manifest.command.isEmpty else {
            throw ProviderError.failed("Provider '\(manifest.id)' has no command")
        }

        var arguments = manifest.command
        let command = arguments[0]
        if command.contains("/") {
            if !command.hasPrefix("/") {
                arguments[0] = manifest.directory.appendingPathComponent(command).path
            }
        } else if let resolved = ToolLocator.shared.path(for: command) {
            arguments[0] = resolved
        } else {
            throw ProviderError.toolMissing(command)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: arguments[0])
        process.arguments = Array(arguments.dropFirst())
        process.currentDirectoryURL = manifest.directory
        var environment = ProcessRunner.sanitizedEnvironment(ProcessInfo.processInfo.environment)
        environment.removeValue(forKey: "PALETTE_SOCKET")
        environment["PALETTE_PROVIDER_ID"] = manifest.id
        environment["PALETTE_CONFIG_DIR"] = paths.configDir.path
        process.environment = environment

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        tearDownHandles()
        let (lines, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .unbounded)
        lineContinuation = continuation
        lineTask = Task { [weak self] in
            for await line in lines {
                guard let self else { break }
                await self.receive(line)
            }
        }
        let providerID = manifest.id
        let reader = LegacyLineReader(
            onOverflow: { count in
                Log.shared.warn(
                    "Dropped \(count) provider line(s) over \(JSONRPCCodec.maxFrameBytes) bytes",
                    source: "provider:\(providerID)"
                )
            },
            onLine: { line in
                continuation.yield(line)
            }
        )
        let outHandle = stdoutPipe.fileHandleForReading
        let errHandle = stderrPipe.fileHandleForReading
        let inHandle = stdinPipe.fileHandleForWriting
        outHandle.readabilityHandler = { handle in
            reader.append(handle.availableData)
        }
        errHandle.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            for line in text.split(whereSeparator: \.isNewline) {
                Log.shared.warn(String(line), source: "provider:\(providerID)")
            }
        }
        stdoutHandle = outHandle
        stderrHandle = errHandle
        process.terminationHandler = { [weak self] process in
            guard let self else { return }
            let pid = process.processIdentifier
            let status = process.terminationStatus
            Task { await self.processExited(pid: pid, status: status) }
        }

        do {
            try process.run()
        } catch {
            try? inHandle.close()
            tearDownHandles()
            stopLineStream()
            throw ProviderError.failed("Could not start '\(arguments[0])': \(error.localizedDescription)")
        }

        self.process = process
        self.input = inHandle
        restartDelay = 0
        crashedAt = nil
        send(["type": "init", "api_version": 1, "config": [:] as [String: Any]])
        scheduleIdle()
    }

    private func processExited(pid: Int32, status: Int32) async {
        guard let current = process, current.processIdentifier == pid else { return }
        current.terminationHandler = nil
        process = nil
        tearDownHandles()
        stopLineStream()
        if let active {
            self.active = nil
            timeoutTask?.cancel()
            active.continuation.resume(
                throwing: ProviderError.failed("Provider '\(manifest.id)' exited with status \(status)")
            )
        }
        if !shuttingDown {
            crashedAt = Date()
            restartDelay = restartDelay == 0 ? 1 : min(30, restartDelay * 2)
            Log.shared.warn("Provider '\(manifest.id)' exited with status \(status)", source: "providers")
        }
    }

    private func scheduleIdle() {
        idleTask?.cancel()
        guard active == nil else { return }
        let seconds = manifest.idleTimeoutS
        idleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.idleShutdown()
        }
    }

    private func idleShutdown() {
        guard active == nil, let process, process.isRunning else { return }
        send(["type": "shutdown"])
        process.terminationHandler = nil
        process.terminate()
        self.process = nil
        tearDownHandles()
        stopLineStream()
    }

    // MARK: - Protocol

    private func receive(_ line: String) async {
        guard let data = line.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data),
              case .object(let object) = value,
              let type = object["type"]?.stringValue else {
            Log.shared.warn("Invalid provider output: \(line.prefix(200))", source: "provider:\(manifest.id)")
            return
        }

        switch type {
        case "results":
            guard let id = object["id"]?.stringValue, id == active?.id else { return }
            let items = PluginRowCodec.items(
                from: object["items"],
                providerID: manifest.id,
                providerName: manifest.name,
                defaultIcon: PluginRowCodec.defaultIcon(manifest.icon)
            )
            active?.items.append(contentsOf: items)

        case "done":
            guard let id = object["id"]?.stringValue, id == active?.id, let active else { return }
            self.active = nil
            timeoutTask?.cancel()
            restartDelay = 0
            active.continuation.resume(returning: active.items)
            scheduleIdle()

        case "error":
            guard let id = object["id"]?.stringValue, id == active?.id, let active else { return }
            self.active = nil
            timeoutTask?.cancel()
            let message = object["message"]?.stringValue ?? "Provider error"
            active.continuation.resume(throwing: ProviderError.failed(message))
            scheduleIdle()

        case "prompt":
            guard let id = object["id"]?.stringValue else { return }
            let kind = PromptKind(rawValue: object["kind"]?.stringValue ?? "text") ?? .text
            guard kind != .choice else { return }
            let title = object["title"]?.stringValue ?? "Input"
            let placeholder = object["placeholder"]?.stringValue
            let bridge = bridge
            Task { [weak self] in
                let value = await bridge.prompt(kind: kind, title: title, placeholder: placeholder)
                await self?.sendPromptResult(id: id, value: value)
            }

        case "notify":
            if let message = object["message"]?.stringValue {
                await bridge.notify(message)
            }

        case "copy":
            if let text = object["text"]?.stringValue {
                let concealed = object["concealed"]?.boolValue ?? false
                let clear = object["clear_after_ms"]?.intValue
                await bridge.copyToClipboard(text, concealed: concealed, clearAfterMs: clear)
            }

        default:
            break
        }
    }

    private func sendPromptResult(id: String, value: String?) {
        send(["type": "prompt_result", "id": id, "value": value ?? ""])
    }

    private func send(_ object: [String: Any]) {
        guard let handle = input, let data = try? JSONSerialization.data(withJSONObject: object),
              var line = String(data: data, encoding: .utf8) else { return }
        line += "\n"
        let payload = Data(line.utf8)
        let providerID = manifest.id
        writeQueue.async {
            let written = ProcessRunner.writeAll(payload, to: handle.fileDescriptor)
            if written < payload.count {
                Log.shared.warn(
                    "Provider '\(providerID)' closed stdin; dropped \(payload.count - written) bytes",
                    source: "provider:\(providerID)"
                )
            }
        }
    }

    private func cancelQuery(id: String) {
        guard let active, active.id == id else { return }
        self.active = nil
        timeoutTask?.cancel()
        active.continuation.resume(throwing: ProviderError.cancelled)
        send(["type": "cancel", "id": id])
        scheduleIdle()
    }

    private func cancel(id: String) {
        cancelQuery(id: id)
    }

    private func timeOut(id: String) {
        guard let active, active.id == id else { return }
        self.active = nil
        timeoutTask?.cancel()
        active.continuation.resume(throwing: ProviderError.timedOut)
        send(["type": "cancel", "id": id])
        if let process, process.isRunning { process.terminate() }
        process?.terminationHandler = nil
        process = nil
        tearDownHandles()
        stopLineStream()
        scheduleIdle()
    }
}

private final class LegacyLineReader: @unchecked Sendable {
    private static let maxLineBytes = JSONRPCCodec.maxFrameBytes
    private let lock = NSLock()
    private var buffer = Data()
    private var discardingLine = false
    private let onLine: @Sendable (String) -> Void
    private let onOverflow: @Sendable (Int) -> Void

    init(
        onOverflow: @escaping @Sendable (Int) -> Void,
        onLine: @escaping @Sendable (String) -> Void
    ) {
        self.onOverflow = onOverflow
        self.onLine = onLine
    }

    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        var lines: [String] = []
        var overflowCount = 0
        lock.lock()
        var cursor = data.startIndex
        while cursor < data.endIndex {
            if discardingLine {
                guard let newline = data[cursor...].firstIndex(of: 0x0A) else { break }
                discardingLine = false
                cursor = data.index(after: newline)
                continue
            }
            guard let newline = data[cursor...].firstIndex(of: 0x0A) else {
                let tail = data[cursor...]
                if buffer.count + tail.count > Self.maxLineBytes {
                    buffer.removeAll(keepingCapacity: true)
                    discardingLine = true
                    overflowCount += 1
                } else {
                    buffer.append(tail)
                }
                break
            }
            let piece = data[cursor..<newline]
            if buffer.count + piece.count > Self.maxLineBytes {
                buffer.removeAll(keepingCapacity: true)
                overflowCount += 1
            } else {
                buffer.append(piece)
                var lineData = buffer
                buffer.removeAll(keepingCapacity: true)
                if lineData.last == 0x0D { lineData.removeLast() }
                if !lineData.isEmpty {
                    lines.append(String(decoding: lineData, as: UTF8.self))
                }
            }
            cursor = data.index(after: newline)
        }
        lock.unlock()
        if overflowCount > 0 { onOverflow(overflowCount) }
        for line in lines { onLine(line) }
    }
}
