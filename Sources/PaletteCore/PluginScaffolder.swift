import Foundation

// MARK: - Public API

public enum PluginScaffoldTemplate: String, CaseIterable, Sendable {
    case python
    case swift
    case command
}

public enum PluginScaffolderError: Error, Equatable, LocalizedError, Sendable {
    case invalidID(id: String)
    case parentNotDirectory(String)
    case alreadyExists(id: String, path: String)
    case validationFailed(String)
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidID(let id):
            return "Invalid plugin id \"\(id)\": must match ^[a-z0-9][a-z0-9._-]*$ and must not contain path separators"
        case .parentNotDirectory(let path):
            return "Parent path is not a directory: \(path)"
        case .alreadyExists(let id, let path):
            return "Plugin '\(id)' already exists at \(path) (use --force to replace it)"
        case .validationFailed(let message):
            return "Generated plugin failed validation: \(message)"
        case .ioFailed(let message):
            return message
        }
    }
}

public enum PluginScaffolder {
    /// Creates `<parentDirectory>/<id>` from a template and validates the
    /// generated manifest before moving it into place. Never launches the
    /// plugin. Existing targets are refused unless `force` is true.
    public static func create(
        id: String,
        name: String?,
        template: PluginScaffoldTemplate,
        parentDirectory: URL,
        force: Bool = false
    ) throws -> URL {
        try validateID(id)
        let fm = FileManager.default
        let parent = parentDirectory.standardizedFileURL
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: parent.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw PluginScaffolderError.parentNotDirectory(parent.path)
            }
        } else {
            do {
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            } catch {
                throw PluginScaffolderError.ioFailed(
                    "Could not create parent directory \(parent.path): \(error.localizedDescription)"
                )
            }
        }

        let target = parent.appendingPathComponent(id, isDirectory: true)
        if fm.fileExists(atPath: target.path) && !force {
            throw PluginScaffolderError.alreadyExists(id: id, path: target.path)
        }

        let displayName = resolvedDisplayName(name, id: id)
        let stagingRoot = parent.appendingPathComponent(
            ".palette-scaffold-\(id)-\(UUID().uuidString)",
            isDirectory: true
        )
        let staged = stagingRoot.appendingPathComponent(id, isDirectory: true)
        do {
            try fm.createDirectory(at: staged, withIntermediateDirectories: true)
        } catch {
            throw PluginScaffolderError.ioFailed(
                "Could not create staging directory: \(error.localizedDescription)"
            )
        }
        defer { try? fm.removeItem(at: stagingRoot) }

        do {
            switch template {
            case .python:
                try writePythonTemplate(
                    id: id,
                    name: displayName,
                    directory: staged,
                    capability: "snippets",
                    templateName: "python",
                    icon: "hand.wave",
                    details: "The executable entry is `main.py` (Python 3, standard library only). It serves the `snippets` capability with the `hello` trigger and answers `search`, `invoke` and `reload` over the NDJSON JSON-RPC 2.0 protocol. Keep stdout for protocol frames only and log diagnostics to stderr."
                )
            case .command:
                try writePythonTemplate(
                    id: id,
                    name: displayName,
                    directory: staged,
                    capability: "command",
                    templateName: "command",
                    icon: "terminal",
                    details: "The executable entry is `main.py` (Python 3, standard library only). It declares the `command` capability: triggers live in `plugin.toml`, not in a kernel-owned generic trigger. Add one `[[triggers]]` entry per command word you want to serve (for example `uuid`, `hash`, `base64`) and branch on `hints.trigger` in `search`. It answers `search`, `invoke` and `reload` over the NDJSON JSON-RPC 2.0 protocol. Keep stdout for protocol frames only and log diagnostics to stderr."
                )
            case .swift:
                try writeSwiftTemplate(id: id, name: displayName, directory: staged)
            }

            let loadResult = PluginManifestLoader.load(fromDirectory: staged)
            let errors = loadResult.diagnostics.filter { $0.level == .error }
            guard loadResult.isValid, let manifest = loadResult.manifest, errors.isEmpty else {
                let detail = (errors.isEmpty ? loadResult.diagnostics : errors).map(\.rendered).joined(separator: "; ")
                throw PluginScaffolderError.validationFailed(detail.isEmpty ? "manifest is invalid" : detail)
            }
            guard manifest.id == id,
                  let entry = manifest.resolvedEntryURL,
                  fm.isExecutableFile(atPath: entry.path) else {
                throw PluginScaffolderError.validationFailed("generated manifest or entry is not usable")
            }

            if fm.fileExists(atPath: target.path) {
                let backup = parent.appendingPathComponent(
                    ".palette-scaffold-backup-\(id)-\(UUID().uuidString)",
                    isDirectory: true
                )
                do {
                    try fm.moveItem(at: target, to: backup)
                } catch {
                    throw PluginScaffolderError.ioFailed(
                        "Could not replace existing plugin at \(target.path): \(error.localizedDescription)"
                    )
                }
                do {
                    try fm.moveItem(at: staged, to: target)
                } catch {
                    try? fm.moveItem(at: backup, to: target)
                    throw PluginScaffolderError.ioFailed(
                        "Could not move plugin into place at \(target.path): \(error.localizedDescription)"
                    )
                }
                try? fm.removeItem(at: backup)
            } else {
                do {
                    try fm.moveItem(at: staged, to: target)
                } catch {
                    throw PluginScaffolderError.ioFailed(
                        "Could not move plugin into place at \(target.path): \(error.localizedDescription)"
                    )
                }
            }
            return target
        } catch let error as PluginScaffolderError {
            throw error
        } catch {
            throw PluginScaffolderError.ioFailed(
                "Could not create plugin '\(id)': \(error.localizedDescription)"
            )
        }
    }

    // MARK: - Validation

    private static func validateID(_ id: String) throws {
        guard !id.isEmpty, id != ".", id != ".." else {
            throw PluginScaffolderError.invalidID(id: id)
        }
        guard !id.contains("/"), !id.contains("\\"), !id.contains("\0") else {
            throw PluginScaffolderError.invalidID(id: id)
        }
        let scalars = Array(id.unicodeScalars)
        guard let first = scalars.first, isLowercaseOrDigit(first) else {
            throw PluginScaffolderError.invalidID(id: id)
        }
        for scalar in scalars.dropFirst() {
            guard isLowercaseOrDigit(scalar) || scalar.value == 0x2E || scalar.value == 0x5F || scalar.value == 0x2D else {
                throw PluginScaffolderError.invalidID(id: id)
            }
        }
    }

    private static func isLowercaseOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 0x61 && scalar.value <= 0x7A) || (scalar.value >= 0x30 && scalar.value <= 0x39)
    }

    private static func resolvedDisplayName(_ raw: String?, id: String) -> String {
        if let raw {
            let collapsed = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !collapsed.isEmpty { return collapsed }
        }
        let last = id.split(separator: ".").last.map(String.init) ?? id
        let words = last.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == "." }).map(String.init)
        let title = words
            .filter { !$0.isEmpty }
            .map { word -> String in
                guard let first = word.first else { return word }
                return String(first).uppercased() + String(word.dropFirst())
            }
            .joined(separator: " ")
        return title.isEmpty ? id : title
    }

    // MARK: - Templates

    private static func writePythonTemplate(
        id: String,
        name: String,
        directory: URL,
        capability: String,
        templateName: String,
        icon: String,
        details: String
    ) throws {
        let manifest = """
        id = "\(escapeTOML(id))"
        name = "\(escapeTOML(name))"
        version = "0.1.0"
        protocol = 1
        entry = ["./main.py"]
        capabilities = ["\(escapeTOML(capability))"]

        [[triggers]]
        trigger = "hello"
        capability = "\(escapeTOML(capability))"
        label = "\(escapeTOML(name))"
        icon = "\(escapeTOML(icon))"
        """
        try writeFile(manifest + "\n", to: directory.appendingPathComponent("plugin.toml"), executable: false)

        let script = #"""
        #!/usr/bin/env python3
        """Palette plugin scaffold. Speaks NDJSON JSON-RPC 2.0 over stdio."""

        import json
        import sys

        PLUGIN = {"id": \#(pythonString(id)), "name": \#(pythonString(name)), "version": "0.1.0"}
        TRIGGER = "hello"
        CAPABILITY = \#(pythonString(capability))


        def send(message):
            sys.stdout.write(json.dumps(message, separators=(",", ":")) + "\n")
            sys.stdout.flush()


        def row(query):
            return {
                "id": "hello:1",
                "title": "Hello from " + PLUGIN["name"],
                "subtitle": query,
                "icon": {"type": "symbol", "value": "hand.wave"},
                "badge": "HELLO",
                "group": PLUGIN["name"],
                "payload": {"query": query},
                "actions": [
                    {"id": "say", "title": "Say hello", "kind": "custom", "value": "say"},
                ],
            }


        def main():
            send({
                "jsonrpc": "2.0",
                "method": "initialize",
                "params": {
                    "protocol": 1,
                    "plugin": PLUGIN,
                    "capabilities": [CAPABILITY],
                    "triggers": [{"trigger": TRIGGER, "capability": CAPABILITY, "label": PLUGIN["name"]}],
                },
            })
            ready = False
            for line in sys.stdin:
                line = line.strip()
                if not line:
                    continue
                try:
                    message = json.loads(line)
                except ValueError:
                    send({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Parse error: invalid JSON"}})
                    continue
                if not isinstance(message, dict):
                    send({"jsonrpc": "2.0", "id": None, "error": {"code": -32600, "message": "Invalid Request"}})
                    continue
                method = message.get("method")
                if method is None:
                    continue
                has_id = "id" in message
                request_id = message.get("id")
                params = message.get("params") if isinstance(message.get("params"), dict) else {}
                if not ready:
                    if method != "initialize" or not has_id or request_id is None:
                        send({"jsonrpc": "2.0", "id": request_id if has_id else None,
                              "error": {"code": -32006, "message": "initialize must be the first request"}})
                        return 1
                    if params.get("protocol") != 1:
                        send({"jsonrpc": "2.0", "id": request_id,
                              "error": {"code": -32007, "message": "unsupported protocol version " + str(params.get("protocol"))}})
                        return 1
                    send({"jsonrpc": "2.0", "id": request_id, "result": {"protocol": 1, "ok": True}})
                    ready = True
                    continue
                if not has_id or request_id is None:
                    continue
                try:
                    if method == "search":
                        query = params.get("query") if isinstance(params.get("query"), str) else ""
                        send({"jsonrpc": "2.0", "id": request_id, "result": {"items": [row(query)], "partial": False}})
                    elif method == "invoke":
                        action = params.get("action") if isinstance(params.get("action"), dict) else {}
                        action_id = action.get("id") if isinstance(action.get("id"), str) else ""
                        text = "Hello from " + PLUGIN["name"]
                        if action_id:
                            text += " (" + action_id + ")"
                        send({"jsonrpc": "2.0", "id": request_id, "result": {"ok": True, "message": text}})
                    elif method == "reload":
                        send({"jsonrpc": "2.0", "id": request_id, "result": {"ok": True}})
                    elif method == "initialize":
                        send({"jsonrpc": "2.0", "id": request_id, "error": {"code": -32600, "message": "duplicate initialize"}})
                    else:
                        send({"jsonrpc": "2.0", "id": request_id,
                              "error": {"code": -32601, "message": "Method not found: " + str(method)}})
                except Exception as error:
                    sys.stderr.write(PLUGIN["id"] + ": " + str(error) + "\n")
                    sys.stderr.flush()
                    send({"jsonrpc": "2.0", "id": request_id,
                          "error": {"code": -32603, "message": str(error)}})
            return 0


        if __name__ == "__main__":
            sys.exit(main())

        """#
        try writeFile(script, to: directory.appendingPathComponent("main.py"), executable: true)
        try writeReadme(
            id: id,
            name: name,
            template: templateName,
            capability: capability,
            details: details,
            to: directory.appendingPathComponent("README.md")
        )
    }

    private static func writeSwiftTemplate(id: String, name: String, directory: URL) throws {
        let manifest = """
        id = "\(escapeTOML(id))"
        name = "\(escapeTOML(name))"
        version = "0.1.0"
        protocol = 1
        entry = ["./main"]
        capabilities = ["snippets"]

        [[triggers]]
        trigger = "hello"
        capability = "snippets"
        label = "\(escapeTOML(name))"
        icon = "hand.wave"
        """
        try writeFile(manifest + "\n", to: directory.appendingPathComponent("plugin.toml"), executable: false)

        let source = #"""
        #!/usr/bin/env swift
        import Foundation
        import Darwin

        let pluginID = \#(swiftString(id))
        let pluginName = \#(swiftString(name))
        let pluginVersion = "0.1.0"
        let trigger = "hello"
        let capability = "snippets"

        func send(_ object: [String: Any]) {
            guard JSONSerialization.isValidJSONObject(object),
                  let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data([0x0A]))
        }

        func failure(id: Any, code: Int, message: String) -> [String: Any] {
            return ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
        }

        func response(id: Any, result: [String: Any]) -> [String: Any] {
            return ["jsonrpc": "2.0", "id": id, "result": result]
        }

        func row(query: String) -> [String: Any] {
            let icon: [String: String] = ["type": "symbol", "value": "hand.wave"]
            let payload: [String: String] = ["query": query]
            let action: [String: String] = ["id": "say", "title": "Say hello", "kind": "custom", "value": "say"]
            return [
                "id": "hello:1",
                "title": "Hello from " + pluginName,
                "subtitle": query,
                "icon": icon,
                "badge": "HELLO",
                "group": pluginName,
                "payload": payload,
                "actions": [action],
            ]
        }

        func run() -> Int32 {
            let pluginObject: [String: String] = ["id": pluginID, "name": pluginName, "version": pluginVersion]
            let triggerObject: [String: String] = ["trigger": trigger, "capability": capability, "label": pluginName]
            send([
                "jsonrpc": "2.0",
                "method": "initialize",
                "params": [
                    "protocol": 1,
                    "plugin": pluginObject,
                    "capabilities": [capability],
                    "triggers": [triggerObject],
                ],
            ])
            var ready = false
            while let line = readLine(strippingNewline: true) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { continue }
                guard let data = trimmed.data(using: .utf8),
                      let parsed = try? JSONSerialization.jsonObject(with: data),
                      let message = parsed as? [String: Any] else {
                    send(failure(id: NSNull(), code: -32700, message: "Parse error: invalid JSON"))
                    continue
                }
                guard let method = message["method"] as? String else { continue }
                let hasID = message.keys.contains("id")
                let id: Any = message["id"] ?? NSNull()
                let params = message["params"] as? [String: Any] ?? [:]
                if !ready {
                    guard method == "initialize", hasID, !(id is NSNull) else {
                        send(failure(id: id, code: -32006, message: "initialize must be the first request"))
                        return 1
                    }
                    guard let protocolVersion = params["protocol"] as? Int, protocolVersion == 1 else {
                        send(failure(id: id, code: -32007, message: "unsupported protocol version"))
                        return 1
                    }
                    send(response(id: id, result: ["protocol": 1, "ok": true]))
                    ready = true
                    continue
                }
                guard hasID, !(id is NSNull) else { continue }
                if method == "search" {
                    let query = params["query"] as? String ?? ""
                    send(response(id: id, result: ["items": [row(query: query)], "partial": false]))
                } else if method == "invoke" {
                    let action = params["action"] as? [String: Any] ?? [:]
                    let actionID = action["id"] as? String ?? ""
                    var text = "Hello from " + pluginName
                    if !actionID.isEmpty { text += " (" + actionID + ")" }
                    send(response(id: id, result: ["ok": true, "message": text]))
                } else if method == "reload" {
                    send(response(id: id, result: ["ok": true]))
                } else if method == "initialize" {
                    send(failure(id: id, code: -32600, message: "duplicate initialize"))
                } else {
                    send(failure(id: id, code: -32601, message: "Method not found: " + method))
                }
            }
            return 0
        }

        exit(run())

        """#
        try writeFile(source, to: directory.appendingPathComponent("main.swift"), executable: false)

        let wrapper = """
        #!/bin/sh
        exec /usr/bin/env swift "$(dirname "$0")/main.swift"
        """
        try writeFile(wrapper + "\n", to: directory.appendingPathComponent("main"), executable: true)

        try writeReadme(
            id: id,
            name: name,
            template: "swift",
            capability: "snippets",
            details: "The executable entry is `main`, a small shell wrapper that runs the Foundation-only `main.swift` with the Swift interpreter (`swift main.swift`). No Palette SDK, package build or external dependency is needed; run `swift main.swift` directly while developing, or replace the wrapper with a compiled binary later. Keep stdout for protocol frames only and log diagnostics to stderr.",
            to: directory.appendingPathComponent("README.md")
        )
    }

    private static func writeReadme(
        id: String,
        name: String,
        template: String,
        capability: String,
        details: String,
        to url: URL
    ) throws {
        let text = """
        # \(name) (`\(id)`)

        Palette plugin scaffolded from the \(template) template. It speaks newline-delimited JSON-RPC 2.0 over stdio (protocol 1) and serves the `\(capability)` capability with the `hello` trigger.

        \(details)

        ## Next steps

        Validate the manifest locally (no running app required):

            palette plugins validate <path-to-this-directory>

        Exercise the handshake, search and an action locally:

            palette plugins test <path-to-this-directory> --query "hello" --action say

        Grant declared permissions during a local test with `--allow <permission>` (host service calls are denied by default). Install the plugin by copying this directory to `~/.config/palette/plugins/\(id)/` (the directory name must equal the plugin id) or from a git repository:

            palette plugins install git+<url-of-your-plugin-repo>

        Restart or refresh Palette, then type `/hello` in the launcher. First use asks for the plugin's declared permissions.
        """
        try writeFile(text + "\n", to: url, executable: false)
    }

    private static func writeFile(_ text: String, to url: URL, executable: Bool) throws {
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            if executable {
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            }
        } catch {
            throw PluginScaffolderError.ioFailed(
                "Could not write \(url.path): \(error.localizedDescription)"
            )
        }
    }

    // MARK: - Escaping

    private static func escapeTOML(_ value: String) -> String {
        var out = ""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x5C: out += "\\\\"
            case 0x22: out += "\\\""
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    out += "\\u" + hex4(scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }

    private static func pythonString(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x5C: out += "\\\\"
            case 0x22: out += "\\\""
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    let hex = String(scalar.value, radix: 16, uppercase: false)
                    out += "\\x" + String(repeating: "0", count: max(0, 2 - hex.count)) + hex
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    private static func swiftString(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x5C: out += "\\\\"
            case 0x22: out += "\\\""
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    out += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    private static func hex4(_ value: UInt32) -> String {
        let hex = String(value, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, 4 - hex.count)) + hex
    }
}
