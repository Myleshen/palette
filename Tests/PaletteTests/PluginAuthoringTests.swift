import Foundation
import XCTest
import PaletteCore

final class PluginAuthoringTests: XCTestCase {
    private let fm = FileManager.default

    // MARK: - Helpers

    private func makeRoot() throws -> URL {
        let root = fm.temporaryDirectory
            .appendingPathComponent("palette-plugin-authoring-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { [fm] in try? fm.removeItem(at: root) }
        return root
    }

    private func python3Available() -> Bool {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for directory in path.split(separator: ":") {
            if fm.isExecutableFile(atPath: String(directory) + "/python3") { return true }
        }
        return fm.isExecutableFile(atPath: "/usr/bin/python3")
    }

    private func requirePython3() throws {
        if !python3Available() {
            throw XCTSkip("python3 is not available on this machine")
        }
    }

    @discardableResult
    private func scaffoldPython(
        in root: URL,
        id: String = "example.hello",
        name: String? = "Hello Example"
    ) throws -> URL {
        try PluginScaffolder.create(
            id: id,
            name: name,
            template: .python,
            parentDirectory: root.appendingPathComponent("plugins", isDirectory: true)
        )
    }

    private func writePlugin(
        directory: URL,
        id: String,
        entryFile: String = "main.py",
        script: String,
        permissions: [String] = [],
        env: [String: String] = [:]
    ) throws {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let entryURL = directory.appendingPathComponent(entryFile)
        try script.write(to: entryURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entryURL.path)
        var toml = """
        id = "\(id)"
        name = "\(id)"
        version = "1.0.0"
        protocol = 1
        entry = ["./\(entryFile)"]
        capabilities = ["snippets"]
        triggers = [{ trigger = "hello", capability = "snippets" }]
        """
        if !permissions.isEmpty {
            toml += "\npermissions = [\(permissions.map { "\"\($0)\"" }.joined(separator: ", "))]"
        }
        if !env.isEmpty {
            toml += "\n[env]\n"
            for key in env.keys.sorted() {
                toml += "\(key) = \"\(env[key]!)\"\n"
            }
        }
        try (toml + "\n").write(
            to: directory.appendingPathComponent("plugin.toml"),
            atomically: true,
            encoding: .utf8
        )
    }

    // MARK: - Scaffolder

    func testPythonTemplateScaffoldsValidPlugin() throws {
        let root = try makeRoot()
        let parent = root.appendingPathComponent("nested/plugins", isDirectory: true)
        let directory = try PluginScaffolder.create(
            id: "example.hello",
            name: "Hello Example",
            template: .python,
            parentDirectory: parent
        )
        XCTAssertEqual(directory, parent.appendingPathComponent("example.hello", isDirectory: true))
        let loaded = PluginManifestLoader.load(fromDirectory: directory)
        XCTAssertTrue(loaded.isValid, "\(loaded.diagnostics.map(\.rendered))")
        XCTAssertFalse(loaded.diagnostics.contains { $0.level == .error })
        let manifest = try XCTUnwrap(loaded.manifest)
        XCTAssertEqual(manifest.id, "example.hello")
        XCTAssertEqual(manifest.name, "Hello Example")
        XCTAssertEqual(manifest.version, "0.1.0")
        XCTAssertEqual(manifest.protocolVersion, 1)
        XCTAssertEqual(manifest.capabilities, ["snippets"])
        XCTAssertEqual(manifest.triggers.map(\.trigger), ["hello"])
        XCTAssertEqual(manifest.entry, ["./main.py"])
        XCTAssertTrue(manifest.permissions.isEmpty)

        let entry = try XCTUnwrap(manifest.resolvedEntryURL)
        XCTAssertEqual(entry.lastPathComponent, "main.py")
        XCTAssertTrue(fm.isExecutableFile(atPath: entry.path))
        let main = try String(contentsOf: entry, encoding: .utf8)
        XCTAssertTrue(main.hasPrefix("#!/usr/bin/env python3"))
        XCTAssertTrue(main.contains("initialize"))

        let readme = try String(contentsOf: directory.appendingPathComponent("README.md"), encoding: .utf8)
        XCTAssertTrue(readme.contains("palette plugins validate"), readme)
        XCTAssertTrue(readme.contains("palette plugins test"), readme)
        XCTAssertTrue(readme.contains("palette plugins install"), readme)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: parent.path).sorted(), ["example.hello"])
    }

    func testCommandTemplateScaffoldsAndPassesLocalTestHarness() throws {
        try requirePython3()
        let root = try makeRoot()
        let parent = root.appendingPathComponent("plugins", isDirectory: true)
        let directory = try PluginScaffolder.create(
            id: "example.cmd",
            name: "Command Example",
            template: .command,
            parentDirectory: parent
        )
        let loaded = PluginManifestLoader.load(fromDirectory: directory)
        XCTAssertTrue(loaded.isValid, "\(loaded.diagnostics.map(\.rendered))")
        let manifest = try XCTUnwrap(loaded.manifest)
        XCTAssertEqual(manifest.capabilities, ["command"])
        XCTAssertEqual(manifest.triggers.map(\.trigger), ["hello"])
        XCTAssertEqual(manifest.triggers.first?.capability, "command")
        let script = try String(contentsOf: directory.appendingPathComponent("main.py"), encoding: .utf8)
        XCTAssertTrue(script.contains(#"CAPABILITY = "command""#), script)
        let readme = try String(contentsOf: directory.appendingPathComponent("README.md"), encoding: .utf8)
        XCTAssertTrue(readme.contains("`command` capability"), readme)

        let report = try PluginTester.run(PluginTestOptions(
            pluginDirectory: directory,
            query: "test",
            actionID: "say",
            timeout: 8
        ))
        XCTAssertTrue(report.initialized)
        XCTAssertEqual(report.rowCount, 1)
        XCTAssertTrue(report.output.contains("Invoke \"say\": ok"), report.output)
    }

    func testSwiftTemplateScaffoldsValidPlugin() throws {
        let root = try makeRoot()
        let parent = root.appendingPathComponent("plugins", isDirectory: true)
        let name = "Swift \"Demo\" \\ Plugin"
        let directory = try PluginScaffolder.create(
            id: "example.swiftplugin",
            name: name,
            template: .swift,
            parentDirectory: parent
        )
        XCTAssertEqual(directory, parent.appendingPathComponent("example.swiftplugin", isDirectory: true))
        let loaded = PluginManifestLoader.load(fromDirectory: directory)
        XCTAssertTrue(loaded.isValid, "\(loaded.diagnostics.map(\.rendered))")
        let manifest = try XCTUnwrap(loaded.manifest)
        XCTAssertEqual(manifest.id, "example.swiftplugin")
        XCTAssertEqual(manifest.name, name)
        XCTAssertEqual(manifest.capabilities, ["snippets"])
        XCTAssertEqual(manifest.triggers.map(\.trigger), ["hello"])
        XCTAssertEqual(manifest.entry, ["./main"])

        let entry = try XCTUnwrap(manifest.resolvedEntryURL)
        XCTAssertEqual(entry.lastPathComponent, "main")
        XCTAssertTrue(fm.isExecutableFile(atPath: entry.path))
        let wrapper = try String(contentsOf: entry, encoding: .utf8)
        XCTAssertTrue(wrapper.contains("swift"), wrapper)
        let sourceURL = directory.appendingPathComponent("main.swift")
        XCTAssertTrue(fm.fileExists(atPath: sourceURL.path))
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        XCTAssertTrue(source.contains("import Foundation"), source)
        XCTAssertTrue(source.contains("initialize"), source)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: parent.path).sorted(), ["example.swiftplugin"])

        let readme = try String(contentsOf: directory.appendingPathComponent("README.md"), encoding: .utf8)
        XCTAssertTrue(readme.contains("palette plugins validate"), readme)
        XCTAssertTrue(readme.contains("palette plugins test"), readme)
        XCTAssertTrue(readme.contains("palette plugins install"), readme)
    }

    func testScaffolderRefusesExistingTargetUnlessForced() throws {
        let root = try makeRoot()
        let parent = root.appendingPathComponent("plugins", isDirectory: true)
        let directory = try scaffoldPython(in: root)
        let marker = directory.appendingPathComponent("marker.txt")
        try "keep".write(to: marker, atomically: true, encoding: .utf8)

        XCTAssertThrowsError(try PluginScaffolder.create(
            id: "example.hello",
            name: "Hello Example",
            template: .python,
            parentDirectory: parent
        )) { error in
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("already exists"), message)
            XCTAssertTrue(message.contains("--force"), message)
        }
        XCTAssertTrue(fm.fileExists(atPath: marker.path))
        XCTAssertTrue(PluginManifestLoader.load(fromDirectory: directory).isValid)

        let replaced = try PluginScaffolder.create(
            id: "example.hello",
            name: "Replaced",
            template: .python,
            parentDirectory: parent,
            force: true
        )
        XCTAssertEqual(replaced, directory)
        XCTAssertFalse(fm.fileExists(atPath: marker.path))
        let loaded = PluginManifestLoader.load(fromDirectory: replaced)
        XCTAssertTrue(loaded.isValid)
        XCTAssertEqual(loaded.manifest?.name, "Replaced")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: parent.path).sorted(), ["example.hello"])
    }

    func testScaffolderRejectsInvalidIdentifiers() throws {
        let root = try makeRoot()
        let parent = root.appendingPathComponent("plugins", isDirectory: true)
        let invalidIDs = ["", ".", "..", "Upper", "-lead", "_lead", "has space", "a/b", "a\\b", "../evil", "foo:bar", "é"]
        for id in invalidIDs {
            XCTAssertThrowsError(
                try PluginScaffolder.create(id: id, name: nil, template: .python, parentDirectory: parent),
                "expected id '\(id)' to be rejected"
            ) { error in
                let message = error.localizedDescription
                XCTAssertTrue(message.contains("Invalid plugin id"), "\(id): \(message)")
            }
        }
        let leftovers = (try? fm.contentsOfDirectory(atPath: parent.path)) ?? []
        XCTAssertTrue(leftovers.isEmpty, "\(leftovers)")
    }

    // MARK: - Local test harness

    func testScaffoldedPythonTemplatePassesLocalTestHarness() throws {
        try requirePython3()
        let root = try makeRoot()
        let directory = try scaffoldPython(in: root)

        let report = try PluginTester.run(PluginTestOptions(pluginDirectory: directory, query: "test", timeout: 8))
        XCTAssertTrue(report.initialized)
        XCTAssertEqual(report.rowCount, 1)
        XCTAssertEqual(report.actionCount, 1)
        XCTAssertTrue(report.output.contains("example.hello"), report.output)
        XCTAssertTrue(report.output.contains("0.1.0"), report.output)
        XCTAssertTrue(report.output.contains("Permissions declared: none"), report.output)
        XCTAssertTrue(report.output.contains("Permissions granted: none"), report.output)
        XCTAssertTrue(report.output.contains("hello:1"), report.output)
        XCTAssertTrue(report.output.contains("Hello from Hello Example"), report.output)
        XCTAssertTrue(report.output.contains("Invoke: not requested"), report.output)

        let invokeReport = try PluginTester.run(PluginTestOptions(
            pluginDirectory: directory,
            query: "hi",
            actionID: "say",
            timeout: 8
        ))
        XCTAssertTrue(invokeReport.initialized)
        XCTAssertEqual(invokeReport.rowCount, 1)
        XCTAssertEqual(invokeReport.actionCount, 1)
        XCTAssertTrue(invokeReport.output.contains("Invoke \"say\": ok"), invokeReport.output)
        XCTAssertTrue(invokeReport.output.contains("(say)"), invokeReport.output)
    }

    func testTesterRejectsUndeclaredAllowedPermission() throws {
        let root = try makeRoot()
        let directory = try scaffoldPython(in: root)
        XCTAssertThrowsError(try PluginTester.run(PluginTestOptions(
            pluginDirectory: directory,
            allow: ["notify"],
            timeout: 2
        ))) { error in
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("notify"), message)
            XCTAssertTrue(message.contains("does not declare"), message)
        }
    }

    func testTesterReportsManifestDiagnosticsAndMissingDirectory() throws {
        let root = try makeRoot()
        let broken = root.appendingPathComponent("broken", isDirectory: true)
        try fm.createDirectory(at: broken, withIntermediateDirectories: true)
        try "id = \"broken\"\nname = \"Broken\"\n".write(
            to: broken.appendingPathComponent("plugin.toml"),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertThrowsError(try PluginTester.run(PluginTestOptions(pluginDirectory: broken, timeout: 2))) { error in
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("missing required field"), message)
            XCTAssertTrue(message.contains("version") || message.contains("protocol"), message)
        }
        XCTAssertThrowsError(try PluginTester.run(PluginTestOptions(
            pluginDirectory: root.appendingPathComponent("missing", isDirectory: true),
            timeout: 2
        ))) { error in
            XCTAssertTrue(error.localizedDescription.contains("Plugin directory not found"), error.localizedDescription)
        }
    }

    func testTesterDeniesHostCallsByDefaultAndStubsAllowedOnes() throws {
        try requirePython3()
        let root = try makeRoot()
        let directory = root.appendingPathComponent("hostcall", isDirectory: true)
        let script = #"""
        #!/usr/bin/env python3
        import json
        import os
        import sys

        def send(obj):
            sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\n")
            sys.stdout.flush()

        def read():
            line = sys.stdin.readline()
            if not line:
                return None
            line = line.strip()
            if not line:
                return {}
            return json.loads(line)

        send({"jsonrpc": "2.0", "method": "initialize", "params": {
            "protocol": 1,
            "plugin": {"id": os.environ.get("PALETTE_PLUGIN_ID", "hostcall"), "name": "Hostcall", "version": "1.0.0"},
            "capabilities": ["snippets"],
            "triggers": [{"trigger": "hello", "capability": "snippets"}],
        }})
        message = read()
        while message is not None and not (message.get("method") == "initialize" and "id" in message):
            message = read()
        if message is None:
            sys.exit(1)
        send({"jsonrpc": "2.0", "id": message["id"], "result": {"protocol": 1, "ok": True}})

        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            message = json.loads(line)
            method = message.get("method")
            request_id = message.get("id")
            if method == "search" and request_id is not None:
                send({"jsonrpc": "2.0", "id": "p1", "method": "notify", "params": {"level": "info", "message": "hello"}})
                title = "no response"
                while True:
                    reply = read()
                    if reply is None:
                        title = "closed"
                        break
                    if reply == {}:
                        continue
                    if "method" in reply:
                        if "id" in reply:
                            send({"jsonrpc": "2.0", "id": reply["id"], "result": {"ok": True}})
                        continue
                    if reply.get("id") == "p1":
                        if "error" in reply:
                            title = "denied " + str(reply["error"].get("code")) + ": " + str(reply["error"].get("message"))
                        else:
                            title = "ok " + json.dumps(reply.get("result"), sort_keys=True, separators=(",", ":"))
                        break
                send({"jsonrpc": "2.0", "id": request_id, "result": {
                    "items": [{"id": "host:1", "title": title}],
                    "partial": False,
                }})
            elif request_id is not None and method is not None:
                send({"jsonrpc": "2.0", "id": request_id, "result": {"ok": True}})
        """#
        try writePlugin(directory: directory, id: "hostcall", script: script, permissions: ["notify"])

        let denied = try PluginTester.run(PluginTestOptions(pluginDirectory: directory, query: "hi", timeout: 8))
        XCTAssertTrue(denied.initialized)
        XCTAssertEqual(denied.rowCount, 1)
        XCTAssertTrue(denied.output.contains("Permissions declared: notify"), denied.output)
        XCTAssertTrue(denied.output.contains("Permissions granted: none"), denied.output)
        XCTAssertTrue(denied.output.contains("denied -32001: Permission not granted in test session"), denied.output)

        let allowed = try PluginTester.run(PluginTestOptions(
            pluginDirectory: directory,
            query: "hi",
            allow: ["notify"],
            timeout: 8
        ))
        XCTAssertTrue(allowed.output.contains("Permissions granted: notify"), allowed.output)
        XCTAssertTrue(allowed.output.contains("ok {}"), allowed.output)
    }

    func testTesterCancelsNativePickersSafely() throws {
        try requirePython3()
        let root = try makeRoot()
        let directory = root.appendingPathComponent("pickerhost", isDirectory: true)
        let script = #"""
        #!/usr/bin/env python3
        import json, os, sys

        def send(obj):
            sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\n")
            sys.stdout.flush()

        def read():
            line = sys.stdin.readline()
            if not line:
                return None
            line = line.strip()
            return {} if not line else json.loads(line)

        send({"jsonrpc": "2.0", "method": "initialize", "params": {
            "protocol": 1,
            "plugin": {"id": "pickerhost", "name": "Picker Host", "version": "1.0.0"},
            "capabilities": ["snippets"],
            "triggers": [{"trigger": "hello", "capability": "snippets"}],
        }})
        message = read()
        while message is not None and not (message.get("method") == "initialize" and "id" in message):
            message = read()
        if message is None:
            sys.exit(1)
        send({"jsonrpc": "2.0", "id": message["id"], "result": {"protocol": 1, "ok": True}})

        def host_call(request_id, method, params):
            send({"jsonrpc": "2.0", "id": request_id, "method": method, "params": params})
            while True:
                reply = read()
                if reply is None:
                    return None
                if reply == {}:
                    continue
                if "method" in reply:
                    if "id" in reply:
                        send({"jsonrpc": "2.0", "id": reply["id"], "result": {"ok": True}})
                    continue
                if reply.get("id") == request_id:
                    if "error" in reply:
                        return {"error": reply["error"].get("code")}
                    return reply.get("result", {})

        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            message = json.loads(line)
            method = message.get("method")
            request_id = message.get("id")
            if method == "search" and request_id is not None:
                picked = host_call("p1", "pickFiles", {
                    "title": "Choose PDFs", "multiple": True, "extensions": ["pdf"],
                }) or {}
                folder = host_call("p2", "pickDirectory", {"title": "Choose Folder"}) or {}
                files_ok = picked.get("cancelled") is True and picked.get("paths") == []
                dir_ok = folder.get("cancelled") is True and folder.get("path") is None
                title = "files_cancelled=%s dir_cancelled=%s" % (str(files_ok).lower(), str(dir_ok).lower())
                send({"jsonrpc": "2.0", "id": request_id, "result": {
                    "items": [{"id": "picker:1", "title": title}],
                    "partial": False,
                }})
            elif request_id is not None and method is not None:
                send({"jsonrpc": "2.0", "id": request_id, "result": {"ok": True}})
        """#
        try writePlugin(directory: directory, id: "pickerhost", script: script)

        let report = try PluginTester.run(PluginTestOptions(pluginDirectory: directory, query: "hi", timeout: 8))
        XCTAssertTrue(report.initialized, report.output)
        XCTAssertTrue(report.output.contains("files_cancelled=true dir_cancelled=true"), report.output)
    }

    func testTesterReportsNonJSONStdoutLineNumber() throws {
        try requirePython3()
        let root = try makeRoot()
        let directory = root.appendingPathComponent("badjson", isDirectory: true)
        let script = #"""
        #!/usr/bin/env python3
        import json
        import sys

        def send(obj):
            sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\n")
            sys.stdout.flush()

        send({"jsonrpc": "2.0", "method": "initialize", "params": {
            "protocol": 1,
            "plugin": {"id": "badjson", "name": "Bad JSON", "version": "1.0.0"},
            "capabilities": ["snippets"],
            "triggers": [{"trigger": "hello", "capability": "snippets"}],
        }})
        print("", flush=True)
        message = json.loads(sys.stdin.readline())
        send({"jsonrpc": "2.0", "id": message["id"], "result": {"protocol": 1, "ok": True}})
        sys.stdin.readline()
        sys.stdout.write("this is not json\n")
        sys.stdout.flush()
        sys.stdin.readline()
        """#
        try writePlugin(directory: directory, id: "badjson", script: script)

        XCTAssertThrowsError(try PluginTester.run(PluginTestOptions(pluginDirectory: directory, timeout: 5))) { error in
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("line 4"), message)
            XCTAssertTrue(message.contains("Parse error") || message.contains("invalid JSON"), message)
        }
    }

    func testTesterReportsSearchJSONRPCError() throws {
        try requirePython3()
        let root = try makeRoot()
        let directory = root.appendingPathComponent("searcherr", isDirectory: true)
        let script = #"""
        #!/usr/bin/env python3
        import json
        import sys

        def send(obj):
            sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\n")
            sys.stdout.flush()

        send({"jsonrpc": "2.0", "method": "initialize", "params": {
            "protocol": 1,
            "plugin": {"id": "searcherr", "name": "Search Error", "version": "1.0.0"},
            "capabilities": ["snippets"],
            "triggers": [{"trigger": "hello", "capability": "snippets"}],
        }})
        message = json.loads(sys.stdin.readline())
        send({"jsonrpc": "2.0", "id": message["id"], "result": {"protocol": 1, "ok": True}})
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            message = json.loads(line)
            if message.get("method") == "search" and "id" in message:
                send({"jsonrpc": "2.0", "id": message["id"], "error": {"code": -32603, "message": "boom search"}})
        """#
        try writePlugin(directory: directory, id: "searcherr", script: script)

        XCTAssertThrowsError(try PluginTester.run(PluginTestOptions(pluginDirectory: directory, timeout: 5))) { error in
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("search failed"), message)
            XCTAssertTrue(message.contains("-32603"), message)
            XCTAssertTrue(message.contains("boom search"), message)
        }
    }

    func testTesterTimesOutSlowPluginAndCleansUp() throws {
        let root = try makeRoot()
        let directory = root.appendingPathComponent("sleepy", isDirectory: true)
        let script = #"""
        #!/bin/sh
        printf '%s\n' "$$" > pid.txt
        printf '%s\n' '{"jsonrpc":"2.0","method":"initialize","params":{"protocol":1,"plugin":{"id":"sleepy","name":"Sleepy","version":"1.0.0"},"capabilities":["snippets"],"triggers":[{"trigger":"hello","capability":"snippets"}]}}'
        IFS= read -r init
        printf '%s\n' '{"jsonrpc":"2.0","id":"h1","result":{"protocol":1,"ok":true}}'
        IFS= read -r search
        sleep 10
        """#
        try writePlugin(directory: directory, id: "sleepy", script: script)

        let started = Date()
        var failure: Error?
        do {
            _ = try PluginTester.run(PluginTestOptions(pluginDirectory: directory, query: "slow", timeout: 0.4))
        } catch {
            failure = error
        }
        let elapsed = Date().timeIntervalSince(started)
        let error = try XCTUnwrap(failure, "expected timeout")
        XCTAssertTrue(error.localizedDescription.contains("timed out"), error.localizedDescription)
        XCTAssertLessThan(elapsed, 3.0)
        let pidText = try String(contentsOf: directory.appendingPathComponent("pid.txt"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try XCTUnwrap(pid_t(pidText))
        XCTAssertEqual(kill(pid, 0), -1, "plugin process \(pid) should have been killed")
        XCTAssertEqual(errno, ESRCH)
    }

    func testTesterReportsPluginExitWithStderr() throws {
        let root = try makeRoot()
        let directory = root.appendingPathComponent("exitplug", isDirectory: true)
        try writePlugin(
            directory: directory,
            id: "exitplug",
            entryFile: "run",
            script: "#!/bin/sh\necho boom >&2\nexit 7\n"
        )

        XCTAssertThrowsError(try PluginTester.run(PluginTestOptions(pluginDirectory: directory, timeout: 2))) { error in
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("exited"), message)
            XCTAssertTrue(message.contains("7"), message)
            XCTAssertTrue(message.contains("boom"), message)
        }
    }

    func testTesterIsolatesEnvironmentAndCleansTemporaryConfigDirectory() throws {
        try requirePython3()
        let root = try makeRoot()
        let directory = root.appendingPathComponent("envplug", isDirectory: true)
        let script = #"""
        #!/usr/bin/env python3
        import json
        import os
        import sys

        def send(obj):
            sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\n")
            sys.stdout.flush()

        send({"jsonrpc": "2.0", "method": "initialize", "params": {
            "protocol": 1,
            "plugin": {"id": "envplug", "name": "Env Plug", "version": "1.0.0"},
            "capabilities": ["snippets"],
            "triggers": [{"trigger": "hello", "capability": "snippets"}],
        }})
        message = json.loads(sys.stdin.readline())
        send({"jsonrpc": "2.0", "id": message["id"], "result": {"protocol": 1, "ok": True}})
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            message = json.loads(line)
            request_id = message.get("id")
            if message.get("method") == "search" and request_id is not None:
                config = os.environ.get("PALETTE_CONFIG_DIR", "")
                with open("config-path.txt", "w") as handle:
                    handle.write(config)
                title = "id={} config={} socket={} token={}".format(
                    os.environ.get("PALETTE_PLUGIN_ID"),
                    "present" if config and os.path.isdir(config) else "missing",
                    "present" if "PALETTE_SOCKET" in os.environ else "absent",
                    "present" if "API_TOKEN" in os.environ else "absent",
                )
                send({"jsonrpc": "2.0", "id": request_id, "result": {
                    "items": [{"id": "env:1", "title": title}],
                    "partial": False,
                }})
        """#
        try writePlugin(
            directory: directory,
            id: "envplug",
            script: script,
            permissions: ["secret.api_token"],
            env: ["API_TOKEN": "secret.api_token"]
        )

        let report = try PluginTester.run(PluginTestOptions(
            pluginDirectory: directory,
            query: "env",
            allow: ["secret.api_token"],
            timeout: 8
        ))
        XCTAssertTrue(report.initialized)
        XCTAssertTrue(report.output.contains("Permissions granted: secret.api_token"), report.output)
        XCTAssertTrue(
            report.output.contains("id=envplug config=present socket=absent token=absent"),
            report.output
        )
        let configPath = try String(
            contentsOf: directory.appendingPathComponent("config-path.txt"),
            encoding: .utf8
        )
        XCTAssertFalse(configPath.isEmpty)
        XCTAssertTrue(configPath.contains(".palette-plugin-test-"), configPath)
        XCTAssertFalse(fm.fileExists(atPath: configPath), "temporary PALETTE_CONFIG_DIR must be cleaned up")
    }
}
