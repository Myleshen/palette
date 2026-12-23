import Foundation
import Dispatch
import TOMLKit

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
    case pluginsDoctor
    case pluginsLink(path: String, force: Bool)
    case skillsList
    case skillsPath
    case skillsInstall(names: [String], directory: String?, force: Bool)
    case search(query: String, json: Bool, limit: Int?, trigger: String?)
    case action(item: String, action: String?)
    case watch(query: String)
    case mcp
    case agentList(json: Bool)
    case agentAllow(capabilities: [AgentCapability])
    case agentDeny(capabilities: [AgentCapability])
    case agentRevoke(capabilities: [AgentCapability])
    case agentAudit(limit: Int?, json: Bool)
    case pluginsNew(id: String, name: String?, template: PluginScaffoldTemplate, parentDirectory: String?, force: Bool)
    case pluginsTest(path: String, query: String, actionID: String?, trigger: String?, allow: [String], timeout: Double)
    case snippetsList(json: Bool)
    case snippetsGet(id: String, json: Bool)
    case snippetsSave(id: String?, title: String, text: String?, textFile: String?, keywords: [String], language: String?, json: Bool)
    case snippetsDelete(id: String, json: Bool)
    case bookmarksList(json: Bool)
    case bookmarksAdd(name: String, url: String, browser: String?, keywords: [String], json: Bool)
    case bookmarksRemove(url: String, json: Bool)
    case webappsList(json: Bool)
    case webappsAdd(url: String, name: String?, shortcut: String?, json: Bool)
    case webappsRemove(id: String, json: Bool)
    case cronList(json: Bool)
    case cronRun(id: String, json: Bool)
    case cronEnable(id: String, json: Bool)
    case cronDisable(id: String, json: Bool)
    case cronRemove(id: String, json: Bool)
}

/// One bundled agent skill found under `Resources/Skills/<directory>/SKILL.md`.
public struct PaletteCLISkill: Equatable, Sendable {
    public var name: String
    public var description: String
    public var directory: URL

    public init(name: String, description: String, directory: URL) {
        self.name = name
        self.description = description
        self.directory = directory
    }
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

/// Carries a caller-supplied callback into a `Task` without requiring the
/// public CLI entry point to change its closure signature.
private final class SendableCallback<Value>: @unchecked Sendable {
    let call: Value

    init(_ call: Value) {
        self.call = call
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
    public static let version = "3.3.0-beta.1"

    public static let usage = """
    Palette \(version)
    Usage:
      palette search "<query>" [--json] [--limit N] [--trigger T]
      palette action "<item-id-or-json>" [--action ID]
      palette watch "<query>"
      palette snippets list [--json]
      palette snippets get <id> [--json]
      palette snippets save [--id ID] --title TITLE (--text TEXT | --text-file PATH) [--keywords CSV] [--language LANG] [--json]
      palette snippets delete <id> [--json]
      palette bookmarks list [--json]
      palette bookmarks add <name> <url> [--browser B] [--keywords CSV] [--json]
      palette bookmarks remove <url> [--json]
      palette webapps list [--json]
      palette webapps add <url> [--name NAME] [--shortcut SHORTCUT] [--json]
      palette webapps remove <id> [--json]
      palette cron list [--json]
      palette cron run <id> [--json]
      palette cron enable <id> [--json]
      palette cron disable <id> [--json]
      palette cron remove <id> [--json]
      palette agent list [--json]
      palette agent allow <capability>...
      palette agent deny <capability>...
      palette agent revoke <capability>...
      palette agent audit [--limit N] [--json]
      palette plugins list
      palette plugins validate [path]
      palette plugins new <id> [--name NAME] [--template python|swift|command] [--dir PARENT_DIR] [--force]
      palette plugins test <path> [--query TEXT] [--trigger TRIGGER] [--action ID] [--allow PERM]... [--timeout SECONDS]
      palette plugins enable <id>
      palette plugins disable <id>
      palette plugins install git+<url> [--ref <branch|tag|commit>] [--force]
      palette plugins doctor
      palette plugins link <path> [--force]
      palette skills list
      palette skills path
      palette skills install <name>... [--dir <target-dir>] [--force]
      palette mcp

    Commands:
      search     Search through the running Palette app (--trigger binds a provider trigger)
      action     Run an action on an item id or a JSON row object
      watch      Stream search updates as JSON lines until the final update or Ctrl-C
      snippets   List, read, save or delete snippets in the running app
      bookmarks  List, add or remove bookmarks in the running app
      webapps    List, add or remove web apps in the running app
      cron       List, run, enable, disable or remove scheduled scripts in the running app
      agent      Inspect agent capabilities and audit, or locally allow/deny/revoke capabilities (no app needed)
      plugins    List, enable, disable, validate, install, scaffold, link, doctor or test plugins from git
      skills     List, locate or install bundled Palette skills (no running app needed)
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
        case "skills": return try parseSkills(rest)
        case "mcp": return try parseMCP(rest)
        case "agent": return try parseAgent(rest)
        case "snippets": return try parseSnippets(rest)
        case "bookmarks": return try parseBookmarks(rest)
        case "webapps": return try parseWebapps(rest)
        case "cron": return try parseCron(rest)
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
                if argument == "--ref" || argument.hasPrefix("--ref=")
                    || argument == "--rev" || argument.hasPrefix("--rev=") {
                    let option = argument.hasPrefix("--rev") ? "--rev" : "--ref"
                    let value: String
                    if argument == option {
                        index += 1
                        guard index < rest.count else {
                            throw PaletteCLIUsageError("Missing value for \(option)")
                        }
                        value = rest[index]
                    } else {
                        value = String(argument.dropFirst(option.count + 1))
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

        case "new":
            let parsed = try scanArguments(
                rest,
                valueOptions: ["--name", "--template", "--dir"],
                flagOptions: ["--force"]
            )
            guard let id = parsed.positionals.first, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PaletteCLIUsageError("Missing plugin id")
            }
            guard parsed.positionals.count == 1 else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            var name: String?
            if let raw = parsed.value("--name") {
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { throw PaletteCLIUsageError("Missing value for --name") }
                name = value
            }
            var template = PluginScaffoldTemplate.python
            if let raw = parsed.value("--template") {
                guard let parsedTemplate = PluginScaffoldTemplate(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    throw PaletteCLIUsageError("Invalid template: \(raw) (expected python, swift or command)")
                }
                template = parsedTemplate
            }
            var parent: String?
            if let raw = parsed.value("--dir") {
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { throw PaletteCLIUsageError("Missing value for --dir") }
                parent = value
            }
            return .pluginsNew(
                id: id,
                name: name,
                template: template,
                parentDirectory: parent,
                force: parsed.has("--force")
            )

        case "doctor":
            let parsed = try scanArguments(rest, valueOptions: [])
            guard parsed.positionals.isEmpty else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            return .pluginsDoctor

        case "link":
            let parsed = try scanArguments(rest, valueOptions: [], flagOptions: ["--force"])
            guard let path = parsed.positionals.first, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PaletteCLIUsageError("Missing plugin path")
            }
            guard parsed.positionals.count == 1 else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            return .pluginsLink(path: path, force: parsed.has("--force"))

        case "test":
            let parsed = try scanArguments(
                rest,
                valueOptions: ["--query", "--action", "--allow", "--timeout", "--trigger"]
            )
            guard let path = parsed.positionals.first, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PaletteCLIUsageError("Missing plugin path")
            }
            guard parsed.positionals.count == 1 else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            let query = parsed.value("--query") ?? "test"
            var actionID: String?
            if let raw = parsed.value("--action") {
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { throw PaletteCLIUsageError("Missing value for --action") }
                actionID = value
            }
            var trigger: String?
            if let raw = parsed.value("--trigger") {
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { throw PaletteCLIUsageError("Missing value for --trigger") }
                trigger = try normalizeTrigger(value)
            }
            var allow: [String] = []
            for raw in parsed.allValues("--allow") {
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { throw PaletteCLIUsageError("Missing value for --allow") }
                allow.append(value)
            }
            var timeout = 5.0
            if let raw = parsed.value("--timeout") {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let parsedTimeout = Double(trimmed), parsedTimeout > 0, parsedTimeout.isFinite else {
                    throw PaletteCLIUsageError("Invalid timeout: \(raw) (expected a positive number of seconds)")
                }
                timeout = parsedTimeout
            }
            return .pluginsTest(
                path: path,
                query: query,
                actionID: actionID,
                trigger: trigger,
                allow: allow,
                timeout: timeout
            )

        default:
            throw PaletteCLIUsageError("Unknown command: plugins \(subcommand)")
        }
    }

    // MARK: Agent, snippets, bookmarks, web apps and cron parsing

    private struct ParsedCLIArguments {
        var positionals: [String] = []
        var values: [String: [String]] = [:]
        var flags: Set<String> = []

        func value(_ option: String) -> String? { values[option]?.last }
        func allValues(_ option: String) -> [String] { values[option] ?? [] }
        func has(_ option: String) -> Bool { flags.contains(option) }
    }

    private static func scanArguments(
        _ arguments: [String],
        valueOptions: Set<String>,
        flagOptions: Set<String> = []
    ) throws -> ParsedCLIArguments {
        var parsed = ParsedCLIArguments()
        var literal = false
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if literal {
                parsed.positionals.append(argument)
                index += 1
                continue
            }
            if argument == "--" {
                literal = true
                index += 1
                continue
            }
            if argument.hasPrefix("--") {
                let withoutPrefix = String(argument.dropFirst(2))
                let name: String
                let inlineValue: String?
                if let equals = withoutPrefix.firstIndex(of: "=") {
                    name = "--" + String(withoutPrefix[..<equals])
                    inlineValue = String(withoutPrefix[withoutPrefix.index(after: equals)...])
                } else {
                    name = argument
                    inlineValue = nil
                }
                if flagOptions.contains(name) {
                    guard inlineValue == nil else {
                        throw PaletteCLIUsageError("Unknown option: \(argument)")
                    }
                    parsed.flags.insert(name)
                    index += 1
                    continue
                }
                if valueOptions.contains(name) {
                    let value: String
                    if let inlineValue {
                        value = inlineValue
                    } else {
                        index += 1
                        guard index < arguments.count else {
                            throw PaletteCLIUsageError("Missing value for \(name)")
                        }
                        value = arguments[index]
                    }
                    parsed.values[name, default: []].append(value)
                    index += 1
                    continue
                }
                throw PaletteCLIUsageError("Unknown option: \(argument)")
            }
            if argument.hasPrefix("-") && argument != "-" {
                throw PaletteCLIUsageError("Unknown option: \(argument)")
            }
            parsed.positionals.append(argument)
            index += 1
        }
        return parsed
    }

    private static func parseKeywordsCSV(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        return raw.split(separator: ",", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func parseAgent(_ arguments: [String]) throws -> PaletteCLICommand {
        guard let subcommand = arguments.first else {
            throw PaletteCLIUsageError("Missing agent subcommand")
        }
        if subcommand == "--help" || subcommand == "-h" {
            return .help
        }
        let rest = Array(arguments.dropFirst())
        if rest.contains(where: { $0 == "--help" || $0 == "-h" }) {
            return .help
        }
        switch subcommand {
        case "list":
            let parsed = try scanArguments(rest, valueOptions: [], flagOptions: ["--json"])
            guard parsed.positionals.isEmpty else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            return .agentList(json: parsed.has("--json"))

        case "audit":
            let parsed = try scanArguments(rest, valueOptions: ["--limit"], flagOptions: ["--json"])
            guard parsed.positionals.isEmpty else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            var limit: Int?
            if let raw = parsed.value("--limit") {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    throw PaletteCLIUsageError("Missing value for --limit")
                }
                guard let number = Int(trimmed), number >= 1 else {
                    throw PaletteCLIUsageError("Invalid limit: \(raw) (expected a positive integer)")
                }
                limit = number
            }
            return .agentAudit(limit: limit, json: parsed.has("--json"))

        case "allow", "deny", "revoke":
            let parsed = try scanArguments(rest, valueOptions: [])
            guard !parsed.positionals.isEmpty else {
                throw PaletteCLIUsageError("Missing capability")
            }
            let capabilities = try parsed.positionals.map { raw -> AgentCapability in
                guard let capability = AgentCapability(rawValue: raw) else {
                    throw PaletteCLIUsageError("Unknown capability: \(raw)")
                }
                return capability
            }
            switch subcommand {
            case "allow": return .agentAllow(capabilities: capabilities)
            case "deny": return .agentDeny(capabilities: capabilities)
            default: return .agentRevoke(capabilities: capabilities)
            }

        default:
            throw PaletteCLIUsageError("Unknown command: agent \(subcommand)")
        }
    }

    private static func parseSnippets(_ arguments: [String]) throws -> PaletteCLICommand {
        guard let subcommand = arguments.first else {
            throw PaletteCLIUsageError("Missing snippets subcommand")
        }
        if subcommand == "--help" || subcommand == "-h" {
            return .help
        }
        let rest = Array(arguments.dropFirst())
        if rest.contains(where: { $0 == "--help" || $0 == "-h" }) {
            return .help
        }
        switch subcommand {
        case "list":
            let parsed = try scanArguments(rest, valueOptions: [], flagOptions: ["--json"])
            guard parsed.positionals.isEmpty else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            return .snippetsList(json: parsed.has("--json"))

        case "get":
            let parsed = try scanArguments(rest, valueOptions: [], flagOptions: ["--json"])
            guard let id = parsed.positionals.first, !id.isEmpty else {
                throw PaletteCLIUsageError("Missing snippet id")
            }
            guard parsed.positionals.count == 1 else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            return .snippetsGet(id: id, json: parsed.has("--json"))

        case "delete":
            let parsed = try scanArguments(rest, valueOptions: [], flagOptions: ["--json"])
            guard let id = parsed.positionals.first, !id.isEmpty else {
                throw PaletteCLIUsageError("Missing snippet id")
            }
            guard parsed.positionals.count == 1 else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            return .snippetsDelete(id: id, json: parsed.has("--json"))

        case "save":
            let parsed = try scanArguments(
                rest,
                valueOptions: ["--id", "--title", "--text", "--text-file", "--keywords", "--language"],
                flagOptions: ["--json"]
            )
            guard parsed.positionals.isEmpty else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            guard let rawTitle = parsed.value("--title") else {
                throw PaletteCLIUsageError("Missing value for --title")
            }
            let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else {
                throw PaletteCLIUsageError("Missing value for --title")
            }
            let hasText = parsed.values["--text"] != nil
            let hasTextFile = parsed.values["--text-file"] != nil
            guard hasText != hasTextFile else {
                throw PaletteCLIUsageError("snippets save requires exactly one of --text or --text-file")
            }
            var text: String?
            var textFile: String?
            if hasText {
                text = parsed.value("--text") ?? ""
            } else if let raw = parsed.value("--text-file") {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    throw PaletteCLIUsageError("Missing value for --text-file")
                }
                textFile = trimmed
            }
            var id: String?
            if let raw = parsed.value("--id") {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw PaletteCLIUsageError("Missing value for --id") }
                id = trimmed
            }
            var language: String?
            if let raw = parsed.value("--language") {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw PaletteCLIUsageError("Missing value for --language") }
                language = trimmed
            }
            return .snippetsSave(
                id: id,
                title: title,
                text: text,
                textFile: textFile,
                keywords: parseKeywordsCSV(parsed.value("--keywords")),
                language: language,
                json: parsed.has("--json")
            )

        default:
            throw PaletteCLIUsageError("Unknown command: snippets \(subcommand)")
        }
    }

    private static func parseBookmarks(_ arguments: [String]) throws -> PaletteCLICommand {
        guard let subcommand = arguments.first else {
            throw PaletteCLIUsageError("Missing bookmarks subcommand")
        }
        if subcommand == "--help" || subcommand == "-h" {
            return .help
        }
        let rest = Array(arguments.dropFirst())
        if rest.contains(where: { $0 == "--help" || $0 == "-h" }) {
            return .help
        }
        switch subcommand {
        case "list":
            let parsed = try scanArguments(rest, valueOptions: [], flagOptions: ["--json"])
            guard parsed.positionals.isEmpty else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            return .bookmarksList(json: parsed.has("--json"))

        case "add":
            let parsed = try scanArguments(
                rest,
                valueOptions: ["--browser", "--keywords"],
                flagOptions: ["--json"]
            )
            guard parsed.positionals.count >= 2 else {
                throw PaletteCLIUsageError("Missing bookmark name or URL")
            }
            guard parsed.positionals.count == 2 else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            let name = parsed.positionals[0]
            let url = parsed.positionals[1]
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PaletteCLIUsageError("Missing bookmark name")
            }
            guard !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PaletteCLIUsageError("Missing bookmark URL")
            }
            var browser: String?
            if let raw = parsed.value("--browser") {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw PaletteCLIUsageError("Missing value for --browser") }
                browser = trimmed
            }
            return .bookmarksAdd(
                name: name,
                url: url,
                browser: browser,
                keywords: parseKeywordsCSV(parsed.value("--keywords")),
                json: parsed.has("--json")
            )

        case "remove":
            let parsed = try scanArguments(rest, valueOptions: [], flagOptions: ["--json"])
            guard let url = parsed.positionals.first, !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PaletteCLIUsageError("Missing bookmark URL")
            }
            guard parsed.positionals.count == 1 else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            return .bookmarksRemove(url: url, json: parsed.has("--json"))

        default:
            throw PaletteCLIUsageError("Unknown command: bookmarks \(subcommand)")
        }
    }

    private static func parseWebapps(_ arguments: [String]) throws -> PaletteCLICommand {
        guard let subcommand = arguments.first else {
            throw PaletteCLIUsageError("Missing webapps subcommand")
        }
        if subcommand == "--help" || subcommand == "-h" {
            return .help
        }
        let rest = Array(arguments.dropFirst())
        if rest.contains(where: { $0 == "--help" || $0 == "-h" }) {
            return .help
        }
        switch subcommand {
        case "list":
            let parsed = try scanArguments(rest, valueOptions: [], flagOptions: ["--json"])
            guard parsed.positionals.isEmpty else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            return .webappsList(json: parsed.has("--json"))

        case "add":
            let parsed = try scanArguments(
                rest,
                valueOptions: ["--name", "--shortcut"],
                flagOptions: ["--json"]
            )
            guard let url = parsed.positionals.first, !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PaletteCLIUsageError("Missing web app URL")
            }
            guard parsed.positionals.count == 1 else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            var name: String?
            if let raw = parsed.value("--name") {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw PaletteCLIUsageError("Missing value for --name") }
                name = trimmed
            }
            var shortcut: String?
            if let raw = parsed.value("--shortcut") {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw PaletteCLIUsageError("Missing value for --shortcut") }
                shortcut = trimmed
            }
            return .webappsAdd(url: url, name: name, shortcut: shortcut, json: parsed.has("--json"))

        case "remove":
            let parsed = try scanArguments(rest, valueOptions: [], flagOptions: ["--json"])
            guard let id = parsed.positionals.first, !id.isEmpty else {
                throw PaletteCLIUsageError("Missing web app id")
            }
            guard parsed.positionals.count == 1 else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            return .webappsRemove(id: id, json: parsed.has("--json"))

        default:
            throw PaletteCLIUsageError("Unknown command: webapps \(subcommand)")
        }
    }

    private static func parseCron(_ arguments: [String]) throws -> PaletteCLICommand {
        guard let subcommand = arguments.first else {
            throw PaletteCLIUsageError("Missing cron subcommand")
        }
        if subcommand == "--help" || subcommand == "-h" {
            return .help
        }
        let rest = Array(arguments.dropFirst())
        if rest.contains(where: { $0 == "--help" || $0 == "-h" }) {
            return .help
        }
        switch subcommand {
        case "list":
            let parsed = try scanArguments(rest, valueOptions: [], flagOptions: ["--json"])
            guard parsed.positionals.isEmpty else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            return .cronList(json: parsed.has("--json"))

        case "run", "enable", "disable", "remove":
            let parsed = try scanArguments(rest, valueOptions: [], flagOptions: ["--json"])
            guard let id = parsed.positionals.first, !id.isEmpty else {
                throw PaletteCLIUsageError("Missing cron id")
            }
            guard parsed.positionals.count == 1 else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            let json = parsed.has("--json")
            switch subcommand {
            case "run": return .cronRun(id: id, json: json)
            case "enable": return .cronEnable(id: id, json: json)
            case "disable": return .cronDisable(id: id, json: json)
            default: return .cronRemove(id: id, json: json)
            }

        default:
            throw PaletteCLIUsageError("Unknown command: cron \(subcommand)")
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

    private static func parseSkills(_ arguments: [String]) throws -> PaletteCLICommand {
        guard let subcommand = arguments.first else {
            throw PaletteCLIUsageError("Missing skills subcommand")
        }
        if subcommand == "--help" || subcommand == "-h" {
            return .help
        }
        let rest = Array(arguments.dropFirst())
        if rest.contains(where: { $0 == "--help" || $0 == "-h" }) {
            return .help
        }
        switch subcommand {
        case "list":
            guard rest.isEmpty else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            return .skillsList
        case "path":
            guard rest.isEmpty else {
                throw PaletteCLIUsageError("Too many arguments")
            }
            return .skillsPath
        case "install":
            var names: [String] = []
            var directory: String?
            var force = false
            var literal = false
            var index = 0
            while index < rest.count {
                let argument = rest[index]
                if literal {
                    names.append(try validateSkillName(argument))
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
                if argument == "--dir" || argument.hasPrefix("--dir=") {
                    let value: String
                    if argument == "--dir" {
                        index += 1
                        guard index < rest.count else {
                            throw PaletteCLIUsageError("Missing value for --dir")
                        }
                        value = rest[index]
                    } else {
                        value = String(argument.dropFirst("--dir=".count))
                    }
                    guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw PaletteCLIUsageError("Missing value for --dir")
                    }
                    directory = value
                    index += 1
                    continue
                }
                if argument.hasPrefix("-") && argument != "-" {
                    throw PaletteCLIUsageError("Unknown option: \(argument)")
                }
                names.append(try validateSkillName(argument))
                index += 1
            }
            guard !names.isEmpty else {
                throw PaletteCLIUsageError("Missing skill name")
            }
            return .skillsInstall(names: names, directory: directory, force: force)
        default:
            throw PaletteCLIUsageError("Unknown command: skills \(subcommand)")
        }
    }

    /// A skill name is one safe path component (`palette`, `palette-plugin`).
    private static func validateSkillName(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
            let v = scalar.value
            return (v >= 48 && v <= 57)
                || (v >= 65 && v <= 90)
                || (v >= 97 && v <= 122)
                || scalar == "-" || scalar == "_" || scalar == "."
        }
        guard !value.isEmpty,
              value == raw,
              let first = value.unicodeScalars.first,
              ((first.value >= 48 && first.value <= 57)
                || (first.value >= 65 && first.value <= 90)
                || (first.value >= 97 && first.value <= 122)),
              value.unicodeScalars.allSatisfy(isAllowed) else {
            throw PaletteCLIUsageError("Invalid skill name: \(raw)")
        }
        return value
    }

    // MARK: Bundled skills (local, no app required)

    /// Finds the bundled `Resources/Skills` directory for the app helper,
    /// bundle, current working directory, or repository resources.
    public static func resolveSkillsDirectory(
        executablePath: String? = CommandLine.arguments.first,
        bundleResourceURL: URL? = Bundle.main.resourceURL,
        currentDirectory: URL = URL(
            fileURLWithPath: FileManager.default.currentDirectoryPath,
            isDirectory: true
        ),
        paths: PalettePaths? = nil
    ) -> URL? {
        let manager = FileManager.default
        var candidates: [URL] = []
        if let executablePath, !executablePath.isEmpty {
            let executable: URL
            if executablePath.hasPrefix("/") {
                executable = URL(fileURLWithPath: executablePath)
            } else {
                executable = URL(fileURLWithPath: executablePath, relativeTo: currentDirectory)
            }
            let helperDirectory = executable.standardizedFileURL
                .resolvingSymlinksInPath()
                .deletingLastPathComponent()
            candidates.append(helperDirectory.appendingPathComponent("../Resources/Skills", isDirectory: true))
        }
        if let bundleResourceURL {
            candidates.append(bundleResourceURL.appendingPathComponent("Skills", isDirectory: true))
        }
        candidates.append(currentDirectory.appendingPathComponent("Resources/Skills", isDirectory: true))
        let resolvedPaths = paths ?? PalettePaths.resolve()
        if let resources = resolvedPaths.bundledResources() {
            candidates.append(resources.appendingPathComponent("Skills", isDirectory: true))
        }
        for candidate in candidates {
            let standardized = candidate.standardizedFileURL
            var isDirectory: ObjCBool = false
            if manager.fileExists(atPath: standardized.path, isDirectory: &isDirectory),
               isDirectory.boolValue {
                return standardized
            }
        }
        return nil
    }

    /// Bundled skills are directories with a `SKILL.md`; name and description
    /// come from its YAML front matter when present.
    public static func bundledSkills(in directory: URL) -> [PaletteCLISkill] {
        let manager = FileManager.default
        let entries = (try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var skills: [PaletteCLISkill] = []
        for entry in entries {
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: entry.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { continue }
            let manifest = entry.appendingPathComponent("SKILL.md")
            guard manager.fileExists(atPath: manifest.path) else { continue }
            let text = (try? String(contentsOf: manifest, encoding: .utf8)) ?? ""
            let metadata = parseSkillFrontMatter(text)
            let directoryName = entry.lastPathComponent
            let parsedName = metadata.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = parsedName.isEmpty ? directoryName : parsedName
            let description = collapseSkillWhitespace(metadata.description ?? "")
            skills.append(PaletteCLISkill(
                name: name,
                description: description,
                directory: entry.standardizedFileURL
            ))
        }
        return skills.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.name < $1.name : order == .orderedAscending
        }
    }

    static func parseSkillFrontMatter(_ text: String) -> (name: String?, description: String?) {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        guard let first = lines.first?
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .trimmingCharacters(in: .whitespaces),
              first == "---" else { return (nil, nil) }
        var name: String?
        var description: String?
        var index = 1
        while index < lines.count {
            let rawLine = lines[index]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." { break }
            if rawLine.hasPrefix(" ") || rawLine.hasPrefix("\t") {
                index += 1
                continue
            }
            guard let colon = trimmed.firstIndex(of: ":") else {
                index += 1
                continue
            }
            let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
            guard key == "name" || key == "description" else {
                index += 1
                continue
            }
            var value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            let startsBlock = value.isEmpty || value.hasPrefix("|") || value.hasPrefix(">")
            index += 1
            if startsBlock {
                var collected: [String] = []
                while index < lines.count {
                    let next = lines[index]
                    guard next.hasPrefix(" ") || next.hasPrefix("\t") else { break }
                    let piece = next.trimmingCharacters(in: .whitespaces)
                    if !piece.isEmpty { collected.append(piece) }
                    index += 1
                }
                value = collected.joined(separator: " ")
            } else {
                value = unquoteSkillScalar(value)
            }
            if key == "name" {
                if name == nil || name?.isEmpty == true { name = value }
            } else if description == nil {
                description = value
            }
        }
        return (name, description)
    }

    private static func unquoteSkillScalar(_ raw: String) -> String {
        guard raw.count >= 2 else { return raw }
        if (raw.hasPrefix("\"") && raw.hasSuffix("\"")) || (raw.hasPrefix("'") && raw.hasSuffix("'")) {
            return String(raw.dropFirst().dropLast())
        }
        return raw
    }

    private static func collapseSkillWhitespace(_ raw: String) -> String {
        raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func existingSkillsDirectory(_ override: URL?) -> URL? {
        guard let candidate = override ?? resolveSkillsDirectory() else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return candidate.standardizedFileURL
    }

    private static func remoteSkillsError(_ stderr: (String) -> Void) -> Int32 {
        stderr("Could not find bundled Skills directory (expected Resources/Skills).")
        return 1
    }

    private static func runSkillsList(
        skillsDirectory: URL?,
        stdout: (String) -> Void,
        stderr: (String) -> Void
    ) -> Int32 {
        guard let root = existingSkillsDirectory(skillsDirectory) else {
            return remoteSkillsError(stderr)
        }
        for skill in bundledSkills(in: root) {
            stdout(skill.description.isEmpty ? skill.name : "\(skill.name) - \(skill.description)")
        }
        return 0
    }

    private static func runSkillsPath(
        skillsDirectory: URL?,
        stdout: (String) -> Void,
        stderr: (String) -> Void
    ) -> Int32 {
        guard let root = existingSkillsDirectory(skillsDirectory) else {
            return remoteSkillsError(stderr)
        }
        stdout(root.path)
        return 0
    }

    private static func runSkillsInstall(
        names: [String],
        targetDirectory: String?,
        force: Bool,
        skillsDirectory: URL?,
        stdout: (String) -> Void,
        stderr: (String) -> Void
    ) -> Int32 {
        guard let bundleRoot = existingSkillsDirectory(skillsDirectory) else {
            return remoteSkillsError(stderr)
        }
        let skills = bundledSkills(in: bundleRoot)
        var available: [String: PaletteCLISkill] = [:]
        for skill in skills {
            available[skill.directory.lastPathComponent] = skill
            available[skill.name] = skill
        }
        var uniqueNames: [String] = []
        var seen = Set<String>()
        for name in names {
            guard available[name] != nil else {
                let list = available.keys.sorted().joined(separator: ", ")
                stderr("Unknown skill '\(name)' (bundled skills: \(list))")
                return 1
            }
            if seen.insert(name).inserted { uniqueNames.append(name) }
        }

        let manager = FileManager.default
        let rawTarget: String
        if let targetDirectory, !targetDirectory.isEmpty {
            rawTarget = targetDirectory
        } else if let environment = ProcessInfo.processInfo.environment["PALETTE_AGENT_SKILLS_DIR"],
                  !environment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rawTarget = environment
        } else {
            rawTarget = "~/.agents/skills"
        }
        let expanded = PathExpansion.expand(rawTarget)
        let absolutePath: String
        if expanded.hasPrefix("/") {
            absolutePath = expanded
        } else {
            absolutePath = FileManager.default.currentDirectoryPath + "/" + expanded
        }
        let targetRoot = URL(fileURLWithPath: absolutePath, isDirectory: true).standardizedFileURL
        let destinations = uniqueNames.map {
            (name: $0, source: available[$0]!.directory, destination: targetRoot.appendingPathComponent($0, isDirectory: true))
        }
        for item in destinations where !force && manager.fileExists(atPath: item.destination.path) {
            stderr("Skill '\(item.name)' is already installed at \(item.destination.path); use --force to replace it.")
            return 1
        }
        do {
            try manager.createDirectory(at: targetRoot, withIntermediateDirectories: true)
        } catch {
            stderr("Could not create skills directory \(targetRoot.path): \(error.localizedDescription)")
            return 1
        }
        for item in destinations {
            let staging = targetRoot.appendingPathComponent(
                ".palette-skill-\(item.name)-\(UUID().uuidString)",
                isDirectory: true
            )
            do {
                try manager.copyItem(at: item.source, to: staging)
                if manager.fileExists(atPath: item.destination.path) {
                    try manager.removeItem(at: item.destination)
                }
                do {
                    try manager.moveItem(at: staging, to: item.destination)
                } catch {
                    try? manager.removeItem(at: staging)
                    throw error
                }
                stdout("Installed skill \(item.name) at \(item.destination.path)")
            } catch {
                try? manager.removeItem(at: staging)
                stderr("Could not install skill '\(item.name)': \(error.localizedDescription)")
                return 1
            }
        }
        return 0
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
        stderr: @escaping (String) -> Void,
        skillsDirectory: URL? = nil
    ) -> Int32 {
        let resolvedPaths = paths ?? PalettePaths.resolve()
        let command: PaletteCLICommand
        do {
            command = try parse(arguments: arguments)
        } catch let error as PaletteCLIUsageError {
            stderr(error.message)
            stderr(usage)
            return error.message.hasPrefix("Unknown capability:") ? 1 : 2
        } catch {
            stderr(error.localizedDescription)
            stderr(usage)
            return 2
        }

        switch command {
        case .help:
            stdout(usage)
            return 0
        case .agentList(let json):
            return runAgentList(paths: resolvedPaths, json: json, stdout: stdout, stderr: stderr)
        case .agentAllow(let capabilities):
            return runAgentPolicyMutation(
                capabilities: capabilities,
                method: "agent.allow",
                actionName: "Allowed",
                paths: resolvedPaths,
                stdout: stdout,
                stderr: stderr
            )
        case .agentDeny(let capabilities):
            return runAgentPolicyMutation(
                capabilities: capabilities,
                method: "agent.deny",
                actionName: "Denied",
                paths: resolvedPaths,
                stdout: stdout,
                stderr: stderr
            )
        case .agentRevoke(let capabilities):
            return runAgentPolicyMutation(
                capabilities: capabilities,
                method: "agent.revoke",
                actionName: "Revoked",
                paths: resolvedPaths,
                stdout: stdout,
                stderr: stderr
            )
        case .agentAudit(let limit, let json):
            return runAgentAudit(paths: resolvedPaths, limit: limit, json: json, stdout: stdout, stderr: stderr)
        case .pluginsNew(let id, let name, let template, let parentDirectory, let force):
            return runPluginsNew(
                id: id,
                name: name,
                template: template,
                parentDirectory: parentDirectory,
                force: force,
                paths: resolvedPaths,
                stdout: stdout,
                stderr: stderr
            )
        case .pluginsTest(let path, let query, let actionID, let trigger, let allow, let timeout):
            return runPluginsTest(
                path: path,
                query: query,
                actionID: actionID,
                trigger: trigger,
                allow: allow,
                timeout: timeout,
                stdout: stdout,
                stderr: stderr
            )
        case .pluginsDoctor:
            return runPluginsDoctor(
                paths: resolvedPaths,
                stdout: stdout,
                stderr: stderr
            )
        case .pluginsLink(let path, let force):
            let expanded = PathExpansion.expand(path)
            let absolute: String
            if expanded.hasPrefix("/") {
                absolute = expanded
            } else {
                absolute = FileManager.default.currentDirectoryPath + "/" + expanded
            }
            do {
                let linked = try PalettePluginInstaller.link(
                    pluginDirectory: URL(fileURLWithPath: absolute, isDirectory: true),
                    force: force,
                    paths: resolvedPaths
                )
                stdout("Linked \(linked.id) at \(linked.linkURL.path) -> \(linked.sourceURL.path)")
                return 0
            } catch {
                stderr(error.localizedDescription)
                return 1
            }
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
                if let commit = installed.commit, !commit.isEmpty {
                    let short = String(commit.prefix(12))
                    stdout("Installed \(installed.id) \(installed.version) at \(installed.directory.path) (commit \(short))")
                } else {
                    stdout("Installed \(installed.id) \(installed.version) at \(installed.directory.path)")
                }
                return 0
            }
        case .skillsList:
            return runSkillsList(skillsDirectory: skillsDirectory, stdout: stdout, stderr: stderr)
        case .skillsPath:
            return runSkillsPath(skillsDirectory: skillsDirectory, stdout: stdout, stderr: stderr)
        case .skillsInstall(let names, let directory, let force):
            return runSkillsInstall(
                names: names,
                targetDirectory: directory,
                force: force,
                skillsDirectory: skillsDirectory,
                stdout: stdout,
                stderr: stderr
            )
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

        var snippetTextFromFile: String?
        if case .snippetsSave(_, _, let text, let textFile, _, _, _) = command,
           text == nil,
           let textFile {
            switch readSnippetTextFile(textFile) {
            case .success(let value):
                snippetTextFromFile = value
            case .failure(let error):
                stderr(error.message)
                return 1
            }
        }

        if case .mcp = command {
            let path = socketPath ?? resolvedPaths.socketFile
            let client = PaletteSocketClient(path: path)
            do {
                try client.connect()
            } catch let error as PaletteSocketClientError where error == .notRunning {
                stderr(PaletteSocketProtocol.notRunningMessage)
                return 2
            } catch {
                stderr(error.localizedDescription)
                return 1
            }
            return runMCP(client: client, version: version, stderr: stderr)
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
        case .help, .pluginsValidate, .pluginsInstall,
             .pluginsDoctor, .pluginsLink,
             .skillsList, .skillsPath, .skillsInstall,
             .agentList, .agentAllow, .agentDeny, .agentRevoke, .agentAudit,
             .pluginsNew, .pluginsTest:
            return 0

        case .search(let query, let json, let limit, let trigger):
            var params: [String: JSONValue] = ["query": .string(query)]
            if let limit {
                params["limit"] = .int(limit)
            }
            if let trigger {
                params["bound"] = .string(trigger)
            }
            let payload = params
            switch runAsync({ try await client.request(method: PaletteSocketProtocol.searchMethod, params: .object(payload)) }) {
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
            let payload = params
            switch runAsync({ try await client.request(method: PaletteSocketProtocol.actionMethod, params: .object(payload)) }) {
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

        case .snippetsList(let json):
            switch runAsync({ try await client.request(PaletteSocketProtocol.snippetsListMethod, params: .object([:])) }) {
            case .failure(let error):
                stderr(errorLine(error))
                return 1
            case .success(let value):
                if json {
                    stdout(value.compactJSONString)
                } else {
                    for snippet in listItems(value, key: "snippets") {
                        stdout(formatSnippetLine(snippet))
                    }
                }
                return 0
            }

        case .snippetsGet(let id, let json):
            let params = JSONValue.object(["id": .string(id)])
            switch runAsync({ try await client.request(PaletteSocketProtocol.snippetsGetMethod, params: params) }) {
            case .failure(let error):
                stderr(errorLine(error))
                return 1
            case .success(let value):
                if json {
                    stdout(value.compactJSONString)
                } else {
                    for line in formatSnippetDetail(value) {
                        stdout(line)
                    }
                }
                return 0
            }

        case .snippetsSave(let id, let title, let text, _, let keywords, let language, let json):
            var params: [String: JSONValue] = [
                "title": .string(title),
                "text": .string(snippetTextFromFile ?? text ?? ""),
                "keywords": .array(keywords.map { .string($0) }),
            ]
            if let id {
                params["id"] = .string(id)
            }
            if let language {
                params["language"] = .string(language)
            }
            let payload = JSONValue.object(params)
            switch runAsync({ try await client.request(PaletteSocketProtocol.snippetsSaveMethod, params: payload) }) {
            case .failure(let error):
                stderr(errorLine(error))
                return 1
            case .success(let value):
                if json {
                    stdout(value.compactJSONString)
                } else if let savedID = resultID(value) {
                    stdout("Saved snippet \(savedID)")
                } else {
                    stdout("Saved snippet \(title)")
                }
                return 0
            }

        case .snippetsDelete(let id, let json):
            let params = JSONValue.object(["id": .string(id)])
            switch runAsync({ try await client.request(PaletteSocketProtocol.snippetsDeleteMethod, params: params) }) {
            case .failure(let error):
                stderr(errorLine(error))
                return 1
            case .success(let value):
                if json {
                    stdout(value.compactJSONString)
                } else {
                    stdout("Deleted snippet \(id)")
                }
                return 0
            }

        case .bookmarksList(let json):
            switch runAsync({ try await client.request(PaletteSocketProtocol.bookmarksListMethod, params: .object([:])) }) {
            case .failure(let error):
                stderr(errorLine(error))
                return 1
            case .success(let value):
                if json {
                    stdout(value.compactJSONString)
                } else {
                    for bookmark in listItems(value, key: "bookmarks") {
                        stdout(formatBookmarkLine(bookmark))
                    }
                }
                return 0
            }

        case .bookmarksAdd(let name, let url, let browser, let keywords, let json):
            var params: [String: JSONValue] = [
                "name": .string(name),
                "url": .string(url),
            ]
            if let browser {
                params["browser"] = .string(browser)
            }
            if !keywords.isEmpty {
                params["keywords"] = .array(keywords.map { .string($0) })
            }
            let payload = JSONValue.object(params)
            switch runAsync({ try await client.request(PaletteSocketProtocol.bookmarksAddMethod, params: payload) }) {
            case .failure(let error):
                stderr(errorLine(error))
                return 1
            case .success(let value):
                if json {
                    stdout(value.compactJSONString)
                } else {
                    stdout("Saved bookmark \(name) — \(url)")
                }
                return 0
            }

        case .bookmarksRemove(let url, let json):
            let params = JSONValue.object(["url": .string(url)])
            switch runAsync({ try await client.request(PaletteSocketProtocol.bookmarksRemoveMethod, params: params) }) {
            case .failure(let error):
                stderr(errorLine(error))
                return 1
            case .success(let value):
                if json {
                    stdout(value.compactJSONString)
                } else {
                    stdout("Removed bookmark \(url)")
                }
                return 0
            }

        case .webappsList(let json):
            switch runAsync({ try await client.request(PaletteSocketProtocol.webappsListMethod, params: .object([:])) }) {
            case .failure(let error):
                stderr(errorLine(error))
                return 1
            case .success(let value):
                if json {
                    stdout(value.compactJSONString)
                } else {
                    for app in listItems(value, key: "webapps") {
                        stdout(formatWebAppLine(app))
                    }
                }
                return 0
            }

        case .webappsAdd(let url, let name, let shortcut, let json):
            var params: [String: JSONValue] = ["url": .string(url)]
            if let name {
                params["name"] = .string(name)
            }
            if let shortcut {
                params["shortcut"] = .string(shortcut)
            }
            let payload = JSONValue.object(params)
            switch runAsync({ try await client.request(PaletteSocketProtocol.webappsAddMethod, params: payload) }) {
            case .failure(let error):
                stderr(errorLine(error))
                return 1
            case .success(let value):
                if json {
                    stdout(value.compactJSONString)
                } else if let id = resultID(value) {
                    stdout("Saved web app \(id)")
                } else {
                    stdout("Saved web app \(name ?? url)")
                }
                return 0
            }

        case .webappsRemove(let id, let json):
            let params = JSONValue.object(["id": .string(id)])
            switch runAsync({ try await client.request(PaletteSocketProtocol.webappsRemoveMethod, params: params) }) {
            case .failure(let error):
                stderr(errorLine(error))
                return 1
            case .success(let value):
                if json {
                    stdout(value.compactJSONString)
                } else {
                    stdout("Removed web app \(id)")
                }
                return 0
            }

        case .cronList(let json):
            switch runAsync({ try await client.request(PaletteSocketProtocol.cronListMethod, params: .object([:])) }) {
            case .failure(let error):
                stderr(errorLine(error))
                return 1
            case .success(let value):
                if json {
                    stdout(value.compactJSONString)
                } else {
                    for script in listItems(value, key: "scripts") {
                        stdout(formatCronLine(script))
                    }
                }
                return 0
            }

        case .cronRun(let id, let json):
            let params = JSONValue.object(["id": .string(id)])
            switch runAsync({ try await client.request(PaletteSocketProtocol.cronRunMethod, params: params) }) {
            case .failure(let error):
                stderr(errorLine(error))
                return 1
            case .success(let value):
                if json {
                    stdout(value.compactJSONString)
                    return 0
                }
                if let status = value["status"]?.stringValue {
                    switch status {
                    case "alreadyRunning":
                        stdout("Cron \(id) is already running")
                    case "ran":
                        stdout("Ran cron \(id)")
                        if let run = value["run"] {
                            if let runStatus = run["status"]?.stringValue, !runStatus.isEmpty {
                                if let exitCode = run["exitCode"]?.intValue {
                                    stdout("status: \(runStatus) (exit \(exitCode))")
                                } else {
                                    stdout("status: \(runStatus)")
                                }
                            }
                            if let output = run["output"]?.stringValue, !output.isEmpty {
                                stdout(output)
                            }
                        }
                    default:
                        stdout("Cron \(id): \(status)")
                    }
                    return 0
                }
                if let ok = value["ok"]?.boolValue, !ok {
                    stderr(value["message"]?.stringValue ?? value["error"]?.stringValue ?? "Cron run failed")
                    return 1
                }
                if let output = value["output"]?.stringValue, !output.isEmpty {
                    stdout("Ran cron \(id)")
                    stdout(output)
                } else if let message = value["message"]?.stringValue, !message.isEmpty {
                    stdout("Ran cron \(id): \(message)")
                } else {
                    stdout("Ran cron \(id)")
                }
                return 0
            }

        case .cronEnable(let id, let json):
            return runCronMutation(
                client: client,
                method: PaletteSocketProtocol.cronEnableMethod,
                id: id,
                json: json,
                failureVerb: "enable",
                confirmation: "Enabled cron \(id)",
                stdout: stdout,
                stderr: stderr
            )

        case .cronDisable(let id, let json):
            return runCronMutation(
                client: client,
                method: PaletteSocketProtocol.cronDisableMethod,
                id: id,
                json: json,
                failureVerb: "disable",
                confirmation: "Disabled cron \(id)",
                stdout: stdout,
                stderr: stderr
            )

        case .cronRemove(let id, let json):
            return runCronMutation(
                client: client,
                method: PaletteSocketProtocol.cronRemoveMethod,
                id: id,
                json: json,
                failureVerb: "remove",
                confirmation: "Removed cron \(id)",
                stdout: stdout,
                stderr: stderr
            )

        case .mcp:
            // Handled before the shared socket setup so the socket handshake can
            // use the MCP client's initialize clientInfo.
            return 0
        }
    }

    // MARK: MCP

    private static func runMCP(
        client: PaletteSocketClient,
        version: String,
        stderr: @escaping (String) -> Void
    ) -> Int32 {
        let identity = MCPClientIdentity(
            default: PaletteClientInfo(name: "mcp", version: version)
        )
        let connection = MCPConnection(client: client)
        let handler = MCPHandler(
            invoker: { method, params in
                do {
                    return try await connection.request(
                        method: method,
                        params: params,
                        client: identity.current
                    )
                } catch let error as PaletteSocketClientError {
                    throw JSONRPCError(code: .internalError, message: error.localizedDescription)
                }
            },
            serverVersion: version,
            onClientInfo: { info in identity.update(info) }
        )
        let server = MCPServer(handler: handler, log: { message in
            stderr(message)
        })
        server.run()
        _ = runAsync { await connection.close() }
        return 0
    }

    // MARK: Agent policy (local, no app required)

    private static func runAgentList(
        paths: PalettePaths,
        json: Bool,
        stdout: (String) -> Void,
        stderr: (String) -> Void
    ) -> Int32 {
        let store = AgentPolicyStore(directory: paths.stateDir)
        let statuses = store.status()
        if json {
            let capabilities: [JSONValue] = statuses.map { status in
                .object([
                    "capability": .string(status.capability.rawValue),
                    "readOnly": .bool(status.readOnly),
                    "status": .string(status.status),
                ])
            }
            stdout(JSONValue.object(["capabilities": .array(capabilities)]).compactJSONString)
        } else {
            for status in statuses {
                let risk = status.readOnly ? "read" : "write"
                stdout("\(status.capability.rawValue)  \(risk)  \(status.status)")
            }
        }
        return 0
    }

    private static func runAgentPolicyMutation(
        capabilities: [AgentCapability],
        method: String,
        actionName: String,
        paths: PalettePaths,
        stdout: (String) -> Void,
        stderr: (String) -> Void
    ) -> Int32 {
        let store = AgentPolicyStore(directory: paths.stateDir)
        for capability in capabilities {
            do {
                switch method {
                case "agent.allow":
                    try store.allow(capability)
                case "agent.deny":
                    try store.deny(capability)
                default:
                    try store.revoke(capability)
                }
                store.appendAudit(
                    clientName: "palette-cli",
                    clientVersion: version,
                    method: method,
                    capability: capability,
                    decision: "policy",
                    outcome: "ok",
                    target: nil,
                    error: nil
                )
                stdout("\(actionName) \(capability.rawValue)")
            } catch {
                stderr(error.localizedDescription)
                return 1
            }
        }
        return 0
    }

    private static func auditEntryJSON(_ entry: AgentAuditEntry) -> JSONValue {
        .object([
            "timestamp": .string(entry.timestamp),
            "clientName": .string(entry.clientName),
            "clientVersion": .string(entry.clientVersion),
            "method": .string(entry.method),
            "capability": entry.capability.map { .string($0) } ?? .null,
            "decision": .string(entry.decision),
            "outcome": .string(entry.outcome),
            "target": entry.target.map { .string($0) } ?? .null,
            "error": entry.error.map { .string($0) } ?? .null,
        ])
    }

    private static func runAgentAudit(
        paths: PalettePaths,
        limit: Int?,
        json: Bool,
        stdout: (String) -> Void,
        stderr: (String) -> Void
    ) -> Int32 {
        let store = AgentPolicyStore(directory: paths.stateDir)
        let entries = store.auditEntries(limit: limit ?? 50)
        if json {
            stdout(JSONValue.object(["entries": .array(entries.map(auditEntryJSON))]).compactJSONString)
        } else {
            for entry in entries {
                let fields: [String] = [
                    entry.timestamp,
                    entry.method,
                    entry.capability ?? "-",
                    entry.decision,
                    entry.outcome,
                    "\(entry.clientName)/\(entry.clientVersion)",
                    entry.target ?? "-",
                    entry.error ?? "-",
                ]
                stdout(fields.joined(separator: "  "))
            }
        }
        return 0
    }

    // MARK: Plugin authoring (local, no app required)

    private static func runPluginsNew(
        id: String,
        name: String?,
        template: PluginScaffoldTemplate,
        parentDirectory: String?,
        force: Bool,
        paths: PalettePaths,
        stdout: (String) -> Void,
        stderr: (String) -> Void
    ) -> Int32 {
        let parent: URL
        if let parentDirectory {
            let expanded = PathExpansion.expand(parentDirectory)
            let absolute: String
            if expanded.hasPrefix("/") {
                absolute = expanded
            } else {
                absolute = FileManager.default.currentDirectoryPath + "/" + expanded
            }
            parent = URL(fileURLWithPath: absolute, isDirectory: true)
        } else {
            parent = paths.pluginsDir
        }
        do {
            let created = try PluginScaffolder.create(
                id: id,
                name: name,
                template: template,
                parentDirectory: parent,
                force: force
            )
            stdout("Created \(template.rawValue) plugin \(id) at \(created.path)")
            stdout("Next steps:")
            stdout("  palette plugins validate \(created.path)")
            stdout("  palette plugins test \(created.path)")
            stdout("  palette plugins install git+<repository-url>   (or copy it to \(paths.pluginsDir.path))")
            return 0
        } catch {
            stderr(error.localizedDescription)
            return 1
        }
    }

    private static func runPluginsTest(
        path: String,
        query: String,
        actionID: String?,
        trigger: String?,
        allow: [String],
        timeout: Double,
        stdout: (String) -> Void,
        stderr: (String) -> Void
    ) -> Int32 {
        let pluginDirectory: URL
        switch resolvePluginDirectories(path) {
        case .failure(let diagnostic):
            stderr("\(diagnostic.source): \(diagnostic.rendered)")
            return 1
        case .pluginDirectories(let directories):
            guard directories.count == 1, let directory = directories.first else {
                stderr("Expected exactly one plugin directory at \(path), found \(directories.count)")
                return 1
            }
            pluginDirectory = directory
        }
        do {
            let report = try PluginTester.run(PluginTestOptions(
                pluginDirectory: pluginDirectory,
                query: query,
                actionID: actionID,
                allow: Set(allow),
                timeout: timeout,
                trigger: trigger
            ))
            stdout("Plugin test: initialized=\(report.initialized ? "yes" : "no"), rows=\(report.rowCount), actions=\(report.actionCount)")
            if !report.output.isEmpty {
                stdout(report.output)
            }
            return 0
        } catch {
            stderr(error.localizedDescription)
            return 1
        }
    }

    // MARK: Socket helpers

    private static func readSnippetTextFile(_ rawPath: String) -> Result<String, PaletteCLIUsageError> {
        let fm = FileManager.default
        let expanded = PathExpansion.expand(rawPath)
        let absolute: String
        if expanded.hasPrefix("/") {
            absolute = expanded
        } else {
            absolute = fm.currentDirectoryPath + "/" + expanded
        }
        let url = URL(fileURLWithPath: absolute)
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return .failure(PaletteCLIUsageError("Could not read text file \(rawPath): file does not exist"))
        }
        guard !isDirectory.boolValue else {
            return .failure(PaletteCLIUsageError("Could not read text file \(rawPath): path is a directory"))
        }
        do {
            let attributes = try fm.attributesOfItem(atPath: url.path)
            if let size = attributes[.size] as? NSNumber, size.intValue > 1_048_576 {
                return .failure(PaletteCLIUsageError("Could not read text file \(rawPath): file is larger than 1 MiB"))
            }
            let data = try Data(contentsOf: url)
            guard data.count <= 1_048_576 else {
                return .failure(PaletteCLIUsageError("Could not read text file \(rawPath): file is larger than 1 MiB"))
            }
            guard let text = String(data: data, encoding: .utf8) else {
                return .failure(PaletteCLIUsageError("Could not read text file \(rawPath): file is not valid UTF-8"))
            }
            return .success(text)
        } catch {
            return .failure(PaletteCLIUsageError("Could not read text file \(rawPath): \(error.localizedDescription)"))
        }
    }

    private static func runCronMutation(
        client: PaletteSocketClient,
        method: String,
        id: String,
        json: Bool,
        failureVerb: String,
        confirmation: String,
        stdout: (String) -> Void,
        stderr: (String) -> Void
    ) -> Int32 {
        let params = JSONValue.object(["id": .string(id)])
        switch runAsync({ try await client.request(method, params: params) }) {
        case .failure(let error):
            stderr(errorLine(error))
            return 1
        case .success(let value):
            if json {
                stdout(value.compactJSONString)
                return 0
            }
            if let ok = value["ok"]?.boolValue, !ok {
                stderr(value["message"]?.stringValue ?? "Failed to \(failureVerb) cron \(id)")
                return 1
            }
            stdout(value["message"]?.stringValue ?? confirmation)
            return 0
        }
    }

    private static func listItems(_ value: JSONValue, key: String) -> [JSONValue] {
        if let array = value.arrayValue {
            return array
        }
        if let items = value[key]?.arrayValue {
            return items
        }
        if let items = value["items"]?.arrayValue {
            return items
        }
        return []
    }

    private static func resultID(_ value: JSONValue) -> String? {
        if let id = value["id"]?.stringValue, !id.isEmpty { return id }
        if let snippet = value["snippet"] {
            if let id = snippet["id"]?.stringValue, !id.isEmpty { return id }
        }
        if let bookmark = value["bookmark"] {
            if let id = bookmark["id"]?.stringValue, !id.isEmpty { return id }
        }
        if let webapp = value["webapp"] {
            if let id = webapp["id"]?.stringValue, !id.isEmpty { return id }
        }
        return nil
    }

    private static func formatSnippetLine(_ snippet: JSONValue) -> String {
        let id = snippet["id"]?.stringValue ?? ""
        let title = snippet["title"]?.stringValue ?? ""
        if id.isEmpty { return title }
        if title.isEmpty { return id }
        return "\(id) — \(title)"
    }

    private static func formatSnippetDetail(_ value: JSONValue) -> [String] {
        let row: JSONValue
        if let nested = value["snippet"], nested.objectValue != nil {
            row = nested
        } else {
            row = value
        }
        if let text = row.stringValue {
            return [text]
        }
        var lines: [String] = []
        lines.append("Title: \(row["title"]?.stringValue ?? "")")
        let keywords = (row["keywords"]?.arrayValue ?? []).compactMap(\.stringValue)
        if !keywords.isEmpty {
            lines.append("Keywords: \(keywords.joined(separator: ", "))")
        }
        if let language = row["language"]?.stringValue, !language.isEmpty {
            lines.append("Language: \(language)")
        }
        if let text = row["text"]?.stringValue {
            lines.append(text)
        }
        return lines
    }

    private static func formatBookmarkLine(_ bookmark: JSONValue) -> String {
        let name = bookmark["name"]?.stringValue ?? ""
        let url = bookmark["url"]?.stringValue ?? ""
        if name.isEmpty { return url }
        if url.isEmpty { return name }
        return "\(name) — \(url)"
    }

    private static func formatWebAppLine(_ app: JSONValue) -> String {
        let id = app["id"]?.stringValue ?? ""
        let name = app["name"]?.stringValue ?? ""
        let url = app["url"]?.stringValue ?? ""
        return "\(id) — \(name) — \(url)"
    }

    private static func formatCronLine(_ script: JSONValue) -> String {
        let id = script["id"]?.stringValue ?? ""
        let name = script["name"]?.stringValue ?? ""
        let schedule = script["schedule"]?.stringValue ?? ""
        let status: String
        if let enabled = script["enabled"]?.boolValue {
            status = enabled ? "enabled" : "disabled"
        } else {
            status = script["status"]?.stringValue ?? ""
        }
        var parts: [String] = []
        if !id.isEmpty { parts.append(id) }
        if !name.isEmpty && name != id { parts.append(name) }
        if !schedule.isEmpty { parts.append(schedule) }
        if !status.isEmpty { parts.append(status) }
        return parts.joined(separator: " — ")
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
        let output = SendableCallback(stdout)
        let errors = SendableCallback(stderr)

        _ = Task {
            var code: Int32 = 0
            do {
                let handle = try await client.watch(query: query) { update in
                    output.call(update.jsonValue.compactJSONString)
                }
                control.setHandle(handle)
                try await handle.wait()
            } catch {
                errors.call(errorLine(error))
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

    private static func runPluginsDoctor(
        paths: PalettePaths,
        stdout: (String) -> Void,
        stderr: (String) -> Void
    ) -> Int32 {
        let fm = FileManager.default
        var errorCount = 0
        var warningCount = 0
        func ok(_ message: String) { stdout("ok: \(message)") }
        func warn(_ message: String) {
            warningCount += 1
            stdout("warning: \(message)")
        }
        func fail(_ message: String) {
            errorCount += 1
            stdout("error: \(message)")
        }

        var isDirectory: ObjCBool = false
        var configSelection: [String: String] = [:]

        // Config directory and config.toml diagnostics.
        if fm.fileExists(atPath: paths.configDir.path, isDirectory: &isDirectory), isDirectory.boolValue {
            ok("config directory: \(paths.configDir.path)")
            if fm.fileExists(atPath: paths.configFile.path) {
                if let text = try? String(contentsOf: paths.configFile, encoding: .utf8) {
                    var configDiagnostics: [Diagnostic] = []
                    do {
                        let table = try TOMLTable(string: text)
                        let config = try ConfigLoader.parse(table, diagnostics: &configDiagnostics)
                        configSelection = config.capabilitySelection
                    } catch {
                        fail("config.toml could not be parsed: \(error.localizedDescription)")
                    }
                    for diagnostic in configDiagnostics {
                        switch diagnostic.level {
                        case .error: fail("config.toml: \(diagnostic.message)")
                        case .warning: warn("config.toml: \(diagnostic.message)")
                        case .info: stdout("info: config.toml: \(diagnostic.message)")
                        }
                    }
                } else {
                    fail("config.toml could not be read: \(paths.configFile.path)")
                }
            } else {
                ok("config.toml not created yet (defaults apply)")
            }
        } else {
            ok("config directory not created yet: \(paths.configDir.path)")
        }

        // User plugins: manifests, links, trigger collisions, stale staging.
        var installedIDs = Set<String>()
        var validIDs = Set<String>()
        var triggerOwners: [String: [String]] = [:]
        let pluginsDir = paths.pluginsDir
        if fm.fileExists(atPath: pluginsDir.path, isDirectory: &isDirectory), isDirectory.boolValue {
            let entries = ((try? fm.contentsOfDirectory(at: pluginsDir, includingPropertiesForKeys: nil, options: [])) ?? [])
                .sorted { $0.path < $1.path }
            var pluginCount = 0
            for entry in entries {
                let name = entry.lastPathComponent
                if name.hasPrefix(".palette-install-")
                    || name.hasPrefix(".palette-backup-")
                    || name.hasPrefix(".palette-scaffold-")
                    || name.hasPrefix(".palette-link-") {
                    warn("stale staging entry in plugins directory: \(entry.path) (safe to remove)")
                    continue
                }
                if name.hasPrefix(".") { continue }
                if isSymbolicLink(at: entry.path) {
                    var targetIsDirectory: ObjCBool = false
                    if !fm.fileExists(atPath: entry.path, isDirectory: &targetIsDirectory) || !targetIsDirectory.boolValue {
                        fail("plugin link '\(name)' points to a missing directory: \(entry.path)")
                        continue
                    }
                } else {
                    var entryIsDirectory: ObjCBool = false
                    guard fm.fileExists(atPath: entry.path, isDirectory: &entryIsDirectory),
                          entryIsDirectory.boolValue else { continue }
                }
                let manifestURL = entry.appendingPathComponent(PluginManifestLoader.manifestFileName)
                guard fm.fileExists(atPath: manifestURL.path) else {
                    warn("directory has no plugin.toml: \(entry.path)")
                    installedIDs.insert(name)
                    continue
                }
                let result = PluginManifestLoader.load(fromDirectory: entry)
                for diagnostic in result.diagnostics {
                    let line = "plugin '\(name)': \(diagnostic.rendered)"
                    switch diagnostic.level {
                    case .error: fail(line)
                    case .warning: warn(line)
                    }
                }
                installedIDs.insert(name)
                if let manifest = result.manifest, result.isValid {
                    pluginCount += 1
                    if validIDs.contains(manifest.id) {
                        fail("duplicate plugin id '\(manifest.id)' at \(entry.path)")
                    }
                    validIDs.insert(manifest.id)
                    for trigger in manifest.triggers {
                        triggerOwners[trigger.trigger, default: []].append(manifest.id)
                    }
                }
            }
            ok("plugins directory: \(pluginsDir.path) (\(pluginCount) valid \(pluginCount == 1 ? "plugin" : "plugins"))")
            for (trigger, owners) in triggerOwners where Set(owners).count > 1 {
                warn("trigger '/\(trigger)' is claimed by \(Set(owners).sorted().joined(separator: ", ")); precedence: prefer > priority > smaller id")
            }
        } else {
            ok("plugins directory not created yet: \(pluginsDir.path)")
        }

        for (capability, id) in configSelection.sorted(by: { $0.key < $1.key }) where !installedIDs.contains(id) {
            warn("[capabilities] \(capability) selects '\(id)', which is not installed in \(pluginsDir.path)")
        }

        // State: database/key permissions, socket type, install metadata.
        if fm.fileExists(atPath: paths.stateDir.path, isDirectory: &isDirectory), isDirectory.boolValue {
            for file in [paths.pluginsDatabaseFile, paths.stateDir.appendingPathComponent("plugins.db.key")] {
                guard fm.fileExists(atPath: file.path) else { continue }
                if let mode = fileMode(file.path) {
                    if mode & 0o077 != 0 {
                        fail("\(file.lastPathComponent) permissions are \(String(mode, radix: 8)) (expected 600)")
                    } else {
                        ok("\(file.lastPathComponent) permissions are 600")
                    }
                }
            }
            let socket = paths.socketFile
            var socketInfo = stat()
            if lstat(socket.path, &socketInfo) == 0 {
                if (Int(socketInfo.st_mode) & 0o170000) != 0o140000 {
                    fail("socket path exists but is not a socket: \(socket.path)")
                } else {
                    ok("socket path is a socket: \(socket.path)")
                }
            }
            let recordsFile = PalettePluginInstaller.installRecordsFile(paths: paths)
            if fm.fileExists(atPath: recordsFile.path) {
                if let mode = fileMode(recordsFile.path), mode & 0o077 != 0 {
                    warn("\(PalettePluginInstaller.installRecordsFileName) permissions are \(String(mode, radix: 8)) (expected 600)")
                }
                do {
                    let records = try PalettePluginInstaller.installRecords(paths: paths)
                    for id in records.keys.sorted() {
                        guard let record = records[id] else { continue }
                        if let commit = record.commit, !commit.isEmpty {
                            stdout("ok: installed \(id) \(record.version) from commit \(commit.prefix(12))")
                        } else {
                            stdout("ok: installed \(id) \(record.version)")
                        }
                    }
                } catch {
                    fail("\(PalettePluginInstaller.installRecordsFileName) is not readable: \(error.localizedDescription)")
                }
            }
        } else {
            ok("state directory not created yet: \(paths.stateDir.path)")
        }

        if errorCount == 0 {
            let suffix = warningCount > 0 ? " (\(warningCount) \(warningCount == 1 ? "warning" : "warnings"))" : ""
            stdout("doctor: no problems found\(suffix)")
            return 0
        }
        stdout("doctor: \(errorCount) \(errorCount == 1 ? "error" : "errors"), \(warningCount) \(warningCount == 1 ? "warning" : "warnings")")
        return 1
    }

    private static func fileMode(_ path: String) -> Int? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Int(info.st_mode) & 0o777
    }

    private static func isSymbolicLink(at path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return (Int(info.st_mode) & 0o170000) == 0o120000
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

// MARK: - Lazy MCP socket connection

final class MCPClientIdentity: @unchecked Sendable {
    private let lock = NSLock()
    private var value: PaletteClientInfo

    init(default value: PaletteClientInfo) {
        self.value = value
    }

    var current: PaletteClientInfo {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func update(_ info: PaletteClientInfo) {
        lock.lock()
        value = info
        lock.unlock()
    }
}

actor MCPConnection {
    private let client: PaletteSocketClient
    private var handshake: Task<Void, Error>?
    private var handshaked = false

    init(client: PaletteSocketClient) {
        self.client = client
    }

    func request(
        method: String,
        params: JSONValue,
        client identity: PaletteClientInfo
    ) async throws -> JSONValue {
        try await ensureHandshake(identity: identity)
        return try await client.request(method: method, params: params)
    }

    func close() {
        handshake?.cancel()
        handshake = nil
        client.close()
    }

    private func ensureHandshake(identity: PaletteClientInfo) async throws {
        if handshaked { return }
        let client = self.client
        let task: Task<Void, Error>
        if let handshake {
            task = handshake
        } else {
            let created = Task<Void, Error> {
                _ = try await client.handshake(client: identity)
            }
            handshake = created
            task = created
        }
        try await task.value
        handshaked = true
        handshake = nil
    }
}
