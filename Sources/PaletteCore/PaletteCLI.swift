import Foundation
import Dispatch

public struct PaletteCLIUsageError: Error, Equatable, LocalizedError, Sendable {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

public enum PaletteCLICommand: Equatable, Sendable {
    case help
    case pluginsValidate(path: String?)
    case pluginsList
    case pluginsEnable(id: String)
    case pluginsDisable(id: String)
    case pluginsInstall(spec: String, ref: String?, force: Bool)
    case search(query: String, json: Bool, limit: Int?, trigger: String?)
    case action(item: String, action: String?)
    case watch(query: String)
    case mcp
}

public enum PaletteCLIPathResolution: Equatable, Sendable {
    case pluginDirectories([URL])
    case failure(PluginDiagnostic)
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value?

    func set(_ newValue: Value) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> Value? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class WatchControl: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: PaletteSocketWatchHandle?
    private var cancelRequested = false

    func setHandle(_ newHandle: PaletteSocketWatchHandle) {
        lock.lock()
        handle = newHandle
        let shouldCancel = cancelRequested
        lock.unlock()
        if shouldCancel {
            newHandle.cancel()
        }
    }

    func requestCancel() {
        lock.lock()
        cancelRequested = true
        let current = handle
        lock.unlock()
        current?.cancel()
    }
}

public enum PaletteCLI {
    public static let version = "3.0.0"

    public static let usage = """
    Usage:
      palette search "<query>" [--json] [--limit N] [--trigger T]
      palette action "<item-id-or-json>" [--action ID]
      palette watch "<query>"
      palette plugins list
      palette plugins validate [path]
      palette plugins enable <id>
      palette plugins disable <id>
      palette plugins install git+<url> [--ref <branch|tag>] [--force]
      palette mcp

    Commands:
      search     Search through the running Palette app (--trigger binds a provider trigger)
      action     Run an action on an item id or a JSON row object
      watch      Stream search updates as JSON lines until the final update or Ctrl-C
      plugins    List, enable, disable, validate or install plugins from git
      mcp        Run the MCP server on stdio against the running Palette app
    """

    // MARK: Parsing

    public static func parse(arguments: [String]) throws -> PaletteCLICommand {
        guard let first = arguments.first else {
            throw PaletteCLIUsageError("Missing command")
        }
        if first == "--help" || first == "-h" || first == "help" {
            return .help
        }
        let rest = Array(arguments.dropFirst())
        switch first {
        case "search": return try parseSearch(rest)
        case "action": return try parseAction(rest)
        case "watch": return try parseWatch(rest)
        case "plugins": return try parsePlugins(rest)
        case "mcp": return try parseMCP(rest)
        default: throw PaletteCLIUsageError("Unknown command: \(first)")
        }
    }

    private static func parseSearch(_ arguments: [String]) throws -> PaletteCLICommand {
        var json = false
        var limit: Int?
        var trigger: String?
        var positionals: [String] = []
        var literal = false
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if literal {
                positionals.append(argument)
                index += 1
                continue
            }
            if argument == "--" {
                literal = true
                index += 1
                continue
            }
            if argument == "--help" || argument == "-h" {
                return .help
            }
            if argument == "--json" {
                json = true
                index += 1
                continue
            }
            if argument == "--limit" || argument.hasPrefix("--limit=") {
                let value: String
                if argument == "--limit" {
                    index += 1
                    guard index < arguments.count else {
                        throw PaletteCLIUsageError("Missing value for --limit")
                    }
                    value = arguments[index]
                } else {
                    value = String(argument.dropFirst("--limit=".count))
                }
                guard !value.isEmpty else {
                    throw PaletteCLIUsageError("Missing value for --limit")
                }
                guard let number = Int(value), number >= 1 else {
                    throw PaletteCLIUsageError("Invalid limit: \(value) (expected a positive integer)")
                }
                limit = number
                index += 1
                continue
            }
            if argument == "--trigger" || argument.hasPrefix("--trigger=") {
                let value: String
                if argument == "--trigger" {
                    index += 1
                    guard index < arguments.count else {
                        throw PaletteCLIUsageError("Missing value for --trigger")
                    }
                    value = arguments[index]
                } else {
                    value = String(argument.dropFirst("--trigger=".count))
                }
                trigger = try normalizeTrigger(value)
                index += 1
                continue
            }
            if argument.hasPrefix("-") && argument != "-" {
                throw PaletteCLIUsageError("Unknown option: \(argument)")
            }
            positionals.append(argument)
            index += 1
        }
        guard let query = positionals.first else {
            throw PaletteCLIUsageError("Missing search query")
        }
        guard positionals.count == 1 else {
            throw PaletteCLIUsageError("Too many arguments")
        }
        return .search(query: query, json: json, limit: limit, trigger: trigger)
    }

    private static func normalizeTrigger(_ raw: String) throws -> String {
        var trigger = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trigger.hasPrefix("/") {
            trigger = String(trigger.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trigger.isEmpty else {
            throw PaletteCLIUsageError("Invalid trigger: must not be empty")
        }
        return trigger
    }

    private static func parseAction(_ arguments: [String]) throws -> PaletteCLICommand {
        var action: String?
        var positionals: [String] = []
        var literal = false
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if literal {
                positionals.append(argument)
                index += 1
                continue
            }
            if argument == "--" {
                literal = true
                index += 1
                continue
            }
            if argument == "--help" || argument == "-h" {
                return .help
            }
            if argument == "--action" || argument.hasPrefix("--action=") {
                let value: String
                if argument == "--action" {
                    index += 1
                    guard index < arguments.count else {
                        throw PaletteCLIUsageError("Missing value for --action")
                    }
                    value = arguments[index]
                } else {
                    value = String(argument.dropFirst("--action=".count))
                }
                guard !value.isEmpty else {
                    throw PaletteCLIUsageError("Missing value for --action")
                }
                action = value
                index += 1
                continue
            }
            if argument.hasPrefix("-") && argument != "-" {
                throw PaletteCLIUsageError("Unknown option: \(argument)")
            }
            positionals.append(argument)
            index += 1
        }
        guard let item = positionals.first, !item.isEmpty else {
            throw PaletteCLIUsageError("Missing action item")
        }
        guard positionals.count == 1 else {
            throw PaletteCLIUsageError("Too many arguments")
        }
        return .action(item: item, action: action)
    }

    private static func parseWatch(_ arguments: [String]) throws -> PaletteCLICommand {
        var positionals: [String] = []
        for argument in arguments {
            if argument == "--help" || argument == "-h" {
                return .help
            }
            if argument.hasPrefix("-") && argument != "-" {
                throw PaletteCLIUsageError("Unknown option: \(argument)")
            }
            positionals.append(argument)
        }
        guard let query = positionals.first else {
            throw PaletteCLIUsageError("Missing watch query")
        }
        guard positionals.count == 1 else {
            throw PaletteCLIUsageError("Too many arguments")
        }
        return .watch(query: query)
    }

    private static func parsePlugins(_ arguments: [String]) throws -> PaletteCLICommand {
        guard let subcommand = arguments.first else {
            throw PaletteCLIUsageError("Missing plugins subcommand")
        }
        if subcommand == "--help" || subcommand == "-h" {
            return .help
        }
        let rest = Array(arguments.dropFirst())
        if rest.contains(where: { $0 == "--help" || $0 == "-h" }) {
            return .help
        }
        switch subcommand {
        case "validate":
            if rest.count > 1 {
                throw PaletteCLIUsageError("Too many arguments")
            }
            if let extra = rest.first, extra.hasPrefix("-") {
                throw PaletteCLIUsageError("Unknown option: \(extra)")
            }
            return .pluginsValidate(path: rest.first)

        case "list":
            guard rest.isEmpty else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            return .pluginsList

        case "enable", "disable":
            let pluginID: String
            if rest.isEmpty {
                throw PaletteCLIUsageError("Missing plugin id")
            }
            guard rest.count == 1 else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            let value = rest[0]
            if value.hasPrefix("-") {
                throw PaletteCLIUsageError("Unknown option: \(value)")
            }
            guard !value.isEmpty else {
                throw PaletteCLIUsageError("Missing plugin id")
            }
            pluginID = value
            return subcommand == "enable" ? .pluginsEnable(id: pluginID) : .pluginsDisable(id: pluginID)

        case "install":
            var ref: String?
            var force = false
            var positionals: [String] = []
            var literal = false
            var index = 0
            while index < rest.count {
                let argument = rest[index]
                if literal {
                    positionals.append(argument)
                    index += 1
                    continue
                }
                if argument == "--" {
                    literal = true
                    index += 1
                    continue
                }
                if argument == "--force" {
                    force = true
                    index += 1
                    continue
                }
                if argument == "--ref" || argument.hasPrefix("--ref=") {
                    let value: String
                    if argument == "--ref" {
                        index += 1
                        guard index < rest.count else {
                            throw PaletteCLIUsageError("Missing value for --ref")
                        }
                        value = rest[index]
                    } else {
                        value = String(argument.dropFirst("--ref=".count))
                    }
                    do {
                        ref = try PalettePluginInstaller.validateRef(value)
                    } catch {
                        throw PaletteCLIUsageError(error.localizedDescription)
                    }
                    index += 1
                    continue
                }
                if argument.hasPrefix("-") && argument != "-" {
                    throw PaletteCLIUsageError("Unknown option: \(argument)")
                }
                positionals.append(argument)
                index += 1
            }
            guard let spec = positionals.first, !spec.isEmpty else {
                throw PaletteCLIUsageError("Missing install spec (expected git+<url>)")
            }
            guard positionals.count == 1 else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            do {
                _ = try PalettePluginInstaller.gitURL(from: spec)
            } catch {
                throw PaletteCLIUsageError(error.localizedDescription)
            }
            return .pluginsInstall(spec: spec, ref: ref, force: force)

        default:
            throw PaletteCLIUsageError("Unknown command: plugins \(subcommand)")
        }
    }

    private static func parseMCP(_ arguments: [String]) throws -> PaletteCLICommand {
        for argument in arguments {
            if argument == "--help" || argument == "-h" {
                return .help
            }
        }
        guard arguments.isEmpty else {
            throw PaletteCLIUsageError("Too many arguments")
        }
        return .mcp
    }

    // MARK: Plugin paths (local validation)

    public static func resolvePluginDirectories(
        _ path: String?,
        defaultDirectory: URL = PalettePaths.resolve().pluginsDir
    ) -> PaletteCLIPathResolution {
        let fm = FileManager.default
        let url: URL
        if let path, !path.isEmpty {
            url = URL(fileURLWithPath: path)
        } else {
            url = defaultDirectory
        }
        let source = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return .failure(PluginDiagnostic(level: .error, source: source, field: "path", message: "path does not exist: \(url.path)"))
        }
        if !isDirectory.boolValue {
            if url.lastPathComponent == PluginManifestLoader.manifestFileName {
                return .pluginDirectories([url.deletingLastPathComponent()])
            }
            return .failure(PluginDiagnostic(level: .error, source: source, field: "path", message: "expected \(PluginManifestLoader.manifestFileName) or a plugin directory: \(url.path)"))
        }

        let manifestURL = url.appendingPathComponent(PluginManifestLoader.manifestFileName)
        var manifestIsDirectory: ObjCBool = false
        if fm.fileExists(atPath: manifestURL.path, isDirectory: &manifestIsDirectory) {
            if manifestIsDirectory.boolValue {
                return .failure(PluginDiagnostic(level: .error, source: source, field: PluginManifestLoader.manifestFileName, message: "\(PluginManifestLoader.manifestFileName) is not a file: \(manifestURL.path)"))
            }
            return .pluginDirectories([url])
        }

        let entries: [URL]
        do {
            entries = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        } catch {
            return .failure(PluginDiagnostic(level: .error, source: source, field: "path", message: "could not read directory \(url.path): \(error.localizedDescription)"))
        }

        var pluginDirectories: [URL] = []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var entryIsDirectory: ObjCBool = false
            guard fm.fileExists(atPath: entry.path, isDirectory: &entryIsDirectory), entryIsDirectory.boolValue else { continue }
            let candidate = entry.appendingPathComponent(PluginManifestLoader.manifestFileName)
            var candidateIsDirectory: ObjCBool = false
            if fm.fileExists(atPath: candidate.path, isDirectory: &candidateIsDirectory), !candidateIsDirectory.boolValue {
                pluginDirectories.append(entry)
            }
        }
        guard !pluginDirectories.isEmpty else {
            return .failure(PluginDiagnostic(level: .error, source: source, field: "path", message: "no plugin directories found in \(url.path)"))
        }
        return .pluginDirectories(pluginDirectories)
    }

    // MARK: Running

    public static func run(
        arguments: [String],
        socketPath: URL? = nil,
        paths: PalettePaths? = nil,
        handleSignals: Bool = false,
        stdout: @escaping (String) -> Void,
        stderr: @escaping (String) -> Void
    ) -> Int32 {
        let resolvedPaths = paths ?? PalettePaths.resolve()
        let command: PaletteCLICommand
        do {
            command = try parse(arguments: arguments)
        } catch let error as PaletteCLIUsageError {
            stderr(error.message)
            stderr(usage)
            return 2
        } catch {
            stderr(error.localizedDescription)
            stderr(usage)
            return 2
        }

        switch command {
        case .help:
            stdout(usage)
            return 0
        case .pluginsValidate(let path):
            return runPluginsValidate(
                path: path,
                defaultDirectory: resolvedPaths.pluginsDir,
                stdout: stdout,
                stderr: stderr
            )
        case .pluginsInstall(let spec, let ref, let force):
            switch runAsync({ try await PalettePluginInstaller.install(spec: spec, ref: ref, force: force, paths: resolvedPaths) }) {
            case .failure(let error):
                stderr(error.localizedDescription)
                return 1
            case .success(let installed):
                stdout("Installed \(installed.id) \(installed.version) at \(installed.directory.path)")
                return 0
            }
        default:
            break
        }

        let actionItem: JSONValue?
        if case .action(let item, _) = command {
            switch parseActionItem(item) {
            case .success(let value):
                actionItem = value
            case .failure(let error):
                stderr(error.message)
                return 2
            }
        } else {
            actionItem = nil
        }

        let resolvedPath = socketPath ?? resolvedPaths.socketFile
        let client = PaletteSocketClient(path: resolvedPath)
        do {
            try client.connect()
        } catch let error as PaletteSocketClientError where error == .notRunning {
            stderr(PaletteSocketProtocol.notRunningMessage)
            return 2
        } catch {
            stderr(error.localizedDescription)
            return 1
        }
        defer { client.close() }

        switch runAsync({ try await client.handshake() }) {
        case .failure(let error):
            if let clientError = error as? PaletteSocketClientError, clientError == .notRunning {
                stderr(PaletteSocketProtocol.notRunningMessage)
                return 2
            }
            stderr(errorLine(error))
            return 1
        case .success:
            break
        }

        switch command {
        case .help, .pluginsValidate, .pluginsInstall:
            return 0

        case .search(let query, let json, let limit, let trigger):
            var params: [String: JSONValue] = ["query": .string(query)]
            if let limit {
                params["limit"] = .int(limit)
            }
            if let trigger {
                params["bound"] = .string(trigger)
            }
            switch runAsync({ try await client.request(method: PaletteSocketProtocol.searchMethod, params: .object(params)) }) {
            case .failure(let error):
                stderr(errorLine(error))
                return 1
            case .success(let value):
                if json {
                    stdout(value.compactJSONString)
                } else {
                    let items = value["items"]?.arrayValue ?? []
                    for item in items {
                        stdout(formatRow(item))
                    }
                }
                return 0
            }

        case .action(_, let action):
            let item = actionItem ?? .null
            var params: [String: JSONValue] = ["item": item]
            if let action {
                params["action"] = .string(action)
            }
            switch runAsync({ try await client.request(method: PaletteSocketProtocol.actionMethod, params: .object(params)) }) {
            case .failure(let error):
                stderr(errorLine(error))
                return 1
            case .success(let value):
                let ok = value["ok"]?.boolValue ?? false
                let message = value["message"]?.stringValue
                if ok {
                    stdout(message ?? "ok")
                    return 0
                }
                stderr(message ?? "Action failed")
                return 1
            }

        case .watch(let query):
            return runWatch(client: client, query: query, handleSignals: handleSignals, stdout: stdout, stderr: stderr)

        case .pluginsList:
            switch runAsync({ try await client.request(method: PaletteSocketProtocol.pluginsListMethod) }) {
            case .failure(let error):
                stderr(errorLine(error))
                return 1
            case .success(let value):
                let plugins = value["plugins"]?.arrayValue ?? []
                for plugin in plugins {
                    stdout(pluginHeadline(plugin))
                    if let diagnostics = plugin["diagnostics"]?.arrayValue {
                        for diagnostic in diagnostics {
                            stdout("  \(formatDiagnostic(diagnostic))")
                        }
                    }
                }
                let diagnostics = value["diagnostics"]?.arrayValue ?? []
                for diagnostic in diagnostics {
                    stdout(formatDiagnostic(diagnostic))
                }
                return 0
            }

        case .pluginsEnable(let id), .pluginsDisable(let id):
            let isEnable: Bool
            if case .pluginsEnable = command {
                isEnable = true
            } else {
                isEnable = false
            }
            let method = isEnable ? PaletteSocketProtocol.pluginsEnableMethod : PaletteSocketProtocol.pluginsDisableMethod
            let params = JSONValue.object(["id": .string(id)])
            switch runAsync({ try await client.request(method: method, params: params) }) {
            case .failure(let error):
                stderr(errorLine(error))
                return 1
            case .success(let value):
                let ok = value["ok"]?.boolValue ?? false
                let message = value["message"]?.stringValue
                if !ok {
                    stderr(message ?? "Failed to \(isEnable ? "enable" : "disable") plugin \(id)")
                    return 1
                }
                stdout(message ?? "\(isEnable ? "Enabled" : "Disabled") \(id)")
                if let diagnostics = value["diagnostics"]?.arrayValue {
                    for diagnostic in diagnostics {
                        stdout(formatDiagnostic(diagnostic))
                    }
                }
                return 0
            }

        case .mcp:
            let handler = MCPHandler(
                invoker: { method, params in
                    do {
                        return try await client.request(method: method, params: params)
                    } catch let error as PaletteSocketClientError {
                        throw JSONRPCError(code: .internalError, message: error.localizedDescription)
                    }
                },
                serverVersion: version
            )
            let server = MCPServer(handler: handler, log: { message in
                stderr(message)
            })
            server.run()
            return 0
        }
    }

    // MARK: Watch

    private static func runWatch(
        client: PaletteSocketClient,
        query: String,
        handleSignals: Bool,
        stdout: @escaping (String) -> Void,
        stderr: @escaping (String) -> Void
    ) -> Int32 {
        let semaphore = DispatchSemaphore(value: 0)
        let result = LockedBox<Int32>()
        let control = WatchControl()

        _ = Task {
            var code: Int32 = 0
            do {
                let handle = try await client.watch(query: query) { update in
                    stdout(update.jsonValue.compactJSONString)
                }
                control.setHandle(handle)
                try await handle.wait()
            } catch {
                stderr(errorLine(error))
                code = 1
            }
            result.set(code)
            semaphore.signal()
        }

        var signalSource: DispatchSourceSignal?
        if handleSignals {
            signal(SIGINT, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
            source.setEventHandler {
                control.requestCancel()
            }
            source.resume()
            signalSource = source
        }

        semaphore.wait()
        signalSource?.cancel()
        return result.get() ?? 1
    }

    // MARK: Async bridge

    private static func runAsync<Value>(_ operation: @escaping @Sendable () async throws -> Value) -> Result<Value, Error> {
        let semaphore = DispatchSemaphore(value: 0)
        let box = LockedBox<Result<Value, Error>>()
        Task {
            do {
                box.set(.success(try await operation()))
            } catch {
                box.set(.failure(error))
            }
            semaphore.signal()
        }
        semaphore.wait()
        return box.get() ?? .failure(JSONRPCError(code: .internalError, message: "Operation did not complete"))
    }

    // MARK: Formatting

    private static func errorLine(_ error: Error) -> String {
        if let rpc = error as? JSONRPCError {
            return "error \(rpc.code): \(rpc.message)"
        }
        return error.localizedDescription
    }

    private static func parseActionItem(_ item: String) -> Result<JSONValue, PaletteCLIUsageError> {
        let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") {
            do {
                let value = try JSONDecoder().decode(JSONValue.self, from: Data(trimmed.utf8))
                guard value.objectValue != nil else {
                    return .failure(PaletteCLIUsageError("Invalid item JSON: expected an object"))
                }
                return .success(value)
            } catch {
                return .failure(PaletteCLIUsageError("Invalid item JSON: \(error.localizedDescription)"))
            }
        }
        return .success(.string(item))
    }

    private static func formatRow(_ row: JSONValue) -> String {
        if let string = row.stringValue {
            return string
        }
        let title = row["title"]?.stringValue ?? row["id"]?.stringValue ?? row.compactJSONString
        var line = title
        if let subtitle = row["subtitle"]?.stringValue, !subtitle.isEmpty {
            line += " - \(subtitle)"
        }
        if let badge = row["badge"]?.stringValue, !badge.isEmpty {
            line += " [\(badge)]"
        }
        return line
    }

    private static func pluginHeadline(_ plugin: JSONValue) -> String {
        if let string = plugin.stringValue {
            return string
        }
        var parts: [String] = []
        parts.append(plugin["id"]?.stringValue ?? plugin["name"]?.stringValue ?? "?")
        if let name = plugin["name"]?.stringValue, !name.isEmpty, name != plugin["id"]?.stringValue {
            parts.append(name)
        }
        if let version = plugin["version"]?.stringValue, !version.isEmpty {
            parts.append(version)
        }
        if let status = plugin["status"]?.stringValue, !status.isEmpty {
            parts.append(status)
        } else if let enabled = plugin["enabled"]?.boolValue {
            parts.append(enabled ? "enabled" : "disabled")
        }
        if let triggers = plugin["triggers"]?.arrayValue {
            let values = triggers.compactMap(\.stringValue)
            if !values.isEmpty {
                parts.append("triggers: \(values.joined(separator: ","))")
            }
        }
        return parts.joined(separator: "  ")
    }

    private static func formatDiagnostic(_ value: JSONValue) -> String {
        if let string = value.stringValue {
            return string
        }
        let source = value["source"]?.stringValue ?? "palette"
        let level = value["level"]?.stringValue ?? "info"
        var parts: [String] = [level]
        if let field = value["field"]?.stringValue, !field.isEmpty {
            parts.append(field)
        }
        if let message = value["message"]?.stringValue {
            parts.append(message)
        }
        return "\(source): \(parts.joined(separator: ": "))"
    }

    private static func runPluginsValidate(
        path: String?,
        defaultDirectory: URL,
        stdout: (String) -> Void,
        stderr: (String) -> Void
    ) -> Int32 {
        switch resolvePluginDirectories(path, defaultDirectory: defaultDirectory) {
        case .failure(let diagnostic):
            stderr("\(diagnostic.source): \(diagnostic.rendered)")
            return 1
        case .pluginDirectories(let directories):
            var hasErrors = false
            for directory in directories {
                let result = PluginManifestLoader.load(fromDirectory: directory)
                for diagnostic in result.diagnostics {
                    stdout("\(diagnostic.source): \(diagnostic.rendered)")
                    if diagnostic.level == .error {
                        hasErrors = true
                    }
                }
            }
            return hasErrors ? 1 : 0
        }
    }
}
