import AppKit
import TOMLKit
import XCTest
import PaletteCore
import PalettePlatform
import PaletteProviders
import PaletteRuntime
@testable import PaletteApp

// MARK: - Test doubles

private struct ConfirmCall: Equatable, Sendable {
    var title: String
    var message: String?
    var confirmTitle: String?
    var destructive: Bool
}

private final class PluginTestBridge: HostBridge, @unchecked Sendable {
    private let lock = NSLock()
    private var notificationsStorage: [String] = []
    private var progressStorage: [String] = []
    private var copiesStorage: [String] = []
    private var confirmStorage: [ConfirmCall] = []
    private var clipboardReadsStorage: [(ClipboardKind, Bool)] = []
    private var textWritesStorage: [(String, Bool, Int?)] = []
    private var imageWritesStorage: [(String, Bool, Int?)] = []
    private var terminalsStorage: [(command: [String], cwd: String?, title: String?)] = []
    private var appliedThemesStorage: [String] = []
    private var pickFilesStorage: [(title: String, multiple: Bool, extensions: [String])] = []
    private var pickDirectoryStorage: [String] = []
    var promptReturn: String? = "typed"
    var confirmReturn = true
    var pickFilesReturn: [String]? = ["/tmp/a.pdf", "/tmp/b.pdf"]
    var pickDirectoryReturn: String? = "/tmp/folder"
    var clipboardResult: ClipboardReadResult? = ClipboardReadResult(text: "clip-text", concealed: true)
    var currentThemeValue: String? = "catppuccin-mocha"
    var themesValue: [String] = ["a", "b"]

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? {
        lock.withLock { promptReturn }
    }

    func prompt(
        kind: PromptKind,
        title: String,
        placeholder: String?,
        validation: PromptValidation
    ) async -> String? {
        await prompt(kind: kind, title: title, placeholder: placeholder)
    }

    func notify(_ message: String) async {
        lock.withLock { notificationsStorage.append(message) }
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {
        lock.withLock { copiesStorage.append(text) }
    }

    func beginProgress(_ message: String) async {
        lock.withLock { progressStorage.append(message) }
    }

    func confirm(title: String, message: String?, confirmTitle: String?, destructive: Bool) async -> Bool {
        lock.withLock {
            confirmStorage.append(ConfirmCall(
                title: title, message: message, confirmTitle: confirmTitle, destructive: destructive
            ))
            return confirmReturn
        }
    }

    func readClipboard(kind: ClipboardKind, concealedOk: Bool) async -> ClipboardReadResult? {
        lock.withLock {
            clipboardReadsStorage.append((kind, concealedOk))
            return clipboardResult
        }
    }

    func writeClipboardText(_ text: String, concealed: Bool, clearAfterMs: Int?) async {
        lock.withLock { textWritesStorage.append((text, concealed, clearAfterMs)) }
    }

    func writeClipboardImage(_ base64: String, concealed: Bool, clearAfterMs: Int?) async -> Bool {
        lock.withLock {
            imageWritesStorage.append((base64, concealed, clearAfterMs))
            return true
        }
    }

    func openTerminal(command: [String], cwd: String?, title: String?) async -> Bool {
        lock.withLock {
            terminalsStorage.append((command, cwd, title))
            return true
        }
    }

    func currentTheme() async -> String? {
        lock.withLock { currentThemeValue }
    }

    func listThemes() async -> [String] {
        lock.withLock { themesValue }
    }

    func applyTheme(_ id: String) async -> Bool {
        lock.withLock { appliedThemesStorage.append(id) }
        return true
    }

    func pickFiles(title: String, multiple: Bool, extensions: [String]) async -> [String]? {
        lock.withLock {
            pickFilesStorage.append((title, multiple, extensions))
            return pickFilesReturn
        }
    }

    func pickDirectory(title: String) async -> String? {
        lock.withLock {
            pickDirectoryStorage.append(title)
            return pickDirectoryReturn
        }
    }

    var notifications: [String] { lock.withLock { notificationsStorage } }
    var progress: [String] { lock.withLock { progressStorage } }
    var copies: [String] { lock.withLock { copiesStorage } }
    var confirms: [ConfirmCall] { lock.withLock { confirmStorage } }
    var clipboardReads: [(ClipboardKind, Bool)] { lock.withLock { clipboardReadsStorage } }
    var textWrites: [(String, Bool, Int?)] { lock.withLock { textWritesStorage } }
    var imageWrites: [(String, Bool, Int?)] { lock.withLock { imageWritesStorage } }
    var terminals: [(command: [String], cwd: String?, title: String?)] { lock.withLock { terminalsStorage } }
    var appliedThemes: [String] { lock.withLock { appliedThemesStorage } }
    var pickFilesCalls: [(title: String, multiple: Bool, extensions: [String])] { lock.withLock { pickFilesStorage } }
    var pickDirectoryCalls: [String] { lock.withLock { pickDirectoryStorage } }
}

private actor ConsentLog {
    private(set) var requests: [PluginConsentRequest] = []
    private var decision: PermissionDecision

    init(decision: PermissionDecision = .allow) {
        self.decision = decision
    }

    func setDecision(_ value: PermissionDecision) {
        decision = value
    }

    func ask(_ request: PluginConsentRequest) -> PermissionDecision {
        requests.append(request)
        return decision
    }
}

private final class PartialCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshots: [[PaletteItem]] = []
    private var times: [Date] = []

    func record(_ items: [PaletteItem]) {
        lock.withLock {
            snapshots.append(items)
            times.append(Date())
        }
    }

    var all: [[PaletteItem]] { lock.withLock { snapshots } }
    var timestamps: [Date] { lock.withLock { times } }
}

private final class SimpleProvider: PaletteProvider, @unchecked Sendable {
    let descriptor: ProviderDescriptor
    init(id: String, trigger: String? = nil, extra: [String] = [], priority: Int = 0, capabilities: [String] = []) {
        descriptor = ProviderDescriptor(
            id: id,
            name: id,
            trigger: trigger,
            priority: priority,
            extraTriggers: extra,
            capabilities: capabilities
        )
    }

    func search(_ request: SearchRequest) async throws -> [PaletteItem] { [] }
}

// MARK: - Plugin fixtures

private let fixtureScript = #"""
#!/usr/bin/env python3
import json, os, sys, time

mode = sys.argv[1] if len(sys.argv) > 1 else "basic"
reload_marker = os.path.join(os.getcwd(), "reload.count")

if mode == "silent":
    time.sleep(30)
    sys.exit(0)

def send(obj):
    sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\n")
    sys.stdout.flush()

def read_msg():
    line = sys.stdin.readline()
    if not line:
        return None
    try:
        return json.loads(line)
    except Exception:
        return {}

pre_code = None
if mode == "silentinit":
    while True:
        line = sys.stdin.readline()
        if not line:
            sys.exit(0)

if mode == "preinit":
    send({"jsonrpc": "2.0", "id": "pre1", "method": "health", "params": {"state": "ready"}})
    while True:
        msg = read_msg()
        if msg is None:
            sys.exit(0)
        if msg.get("id") == "pre1" and "method" not in msg:
            pre_code = (msg.get("error") or {}).get("code")
            break

protocol = 2 if mode == "incompatible" else 1
init_capabilities = ["command"] if mode == "command" else ["passwords"]
init_triggers = (
    [{"trigger": "uuid", "capability": "command", "label": "Command"}]
    if mode == "command"
    else [{"trigger": "fix", "capability": "passwords", "label": "Fixture"}]
)
send({"jsonrpc": "2.0", "method": "initialize", "params": {
    "protocol": protocol,
    "plugin": {"id": os.environ.get("PALETTE_PLUGIN_ID", "fixture"), "name": "Fixture", "version": "1.0.0"},
    "capabilities": init_capabilities,
    "triggers": init_triggers
}})

if mode == "incompatible":
    while True:
        line = sys.stdin.readline()
        if not line:
            break
    sys.exit(0)

host_init = None
while True:
    msg = read_msg()
    if msg is None:
        sys.exit(0)
    if msg.get("method") == "initialize" and "id" in msg:
        host_init = msg
        send({"jsonrpc": "2.0", "id": msg["id"], "result": {"protocol": 1, "ok": True}})
        break
    if msg.get("method") == "reload" and "id" in msg:
        send({"jsonrpc": "2.0", "id": msg["id"], "result": {"ok": True}})

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        msg = json.loads(line)
    except Exception:
        continue
    method = msg.get("method")
    mid = msg.get("id")
    params = msg.get("params") or {}

    if method == "reload" and mid is not None:
        try:
            with open(reload_marker, "a") as handle:
                handle.write("reload\n")
        except Exception:
            pass
        send({"jsonrpc": "2.0", "id": mid, "result": {"ok": True}})
        continue
    if method == "cancel":
        continue
    if method == "invoke" and mid is not None:
        action = params.get("action") or {}
        item = params.get("item") or {}
        send({"jsonrpc": "2.0", "method": "action", "params": {
            "id": mid, "state": "running", "message": "working"
        }})
        detail = json.dumps({
            "action": action.get("id"),
            "value": action.get("value"),
            "payload": item.get("payload")
        }, separators=(",", ":"))
        send({"jsonrpc": "2.0", "id": mid, "result": {"ok": True, "message": detail}})
        continue
    if method != "search" or mid is None:
        continue

    query = params.get("query", "")
    reqid = params.get("id")

    if mode == "stream":
        if query == "error":
            send({"jsonrpc": "2.0", "id": mid, "result": {"items": [], "partial": True}})
            send({"jsonrpc": "2.0", "method": "search", "params": {
                "id": reqid, "items": [{"id": "partial-1", "title": "Partial One"}], "partial": True
            }})
            send({"jsonrpc": "2.0", "method": "search", "params": {
                "id": reqid, "items": [], "partial": False,
                "error": {"code": -32603, "message": "boom after rows"}
            }})
        elif query == "perm":
            send({"jsonrpc": "2.0", "id": mid, "result": {"items": [], "partial": True}})
            send({"jsonrpc": "2.0", "method": "search", "params": {
                "id": reqid, "items": [], "partial": False,
                "error": {"code": -32001, "message": "clipboard permission denied"}
            }})
        else:
            send({"jsonrpc": "2.0", "id": mid, "result": {"items": [], "partial": True}})
            time.sleep(0.05)
            send({"jsonrpc": "2.0", "method": "search", "params": {
                "id": reqid, "items": [{"id": "s1", "title": "First " + query}], "partial": True
            }})
            time.sleep(0.05)
            send({"jsonrpc": "2.0", "method": "search", "params": {
                "id": reqid, "items": [{"id": "s2", "title": "Second " + query}], "partial": True
            }})
            send({"jsonrpc": "2.0", "method": "search", "params": {
                "id": reqid, "items": [], "partial": False
            }})
    elif mode == "race":
        if query == "dup":
            payload = {"jsonrpc": "2.0", "id": mid, "result": {"items": [{
                "id": "dup-1", "title": "Dup"
            }], "partial": False}}
            send(payload)
            send(payload)
            send({"jsonrpc": "2.0", "method": "search", "params": {
                "id": reqid, "items": [{"id": "late-dup", "title": "Late"}], "partial": False
            }})
        elif query == "stale":
            time.sleep(0.35)
            send({"jsonrpc": "2.0", "id": mid, "result": {"items": [{
                "id": "stale-1", "title": "Stale"
            }], "partial": False}})
        elif query == "malformed":
            sys.stdout.write("not json at all\n")
            sys.stdout.write('{"jsonrpc":"2.0","id":1,"method":""}\n')
            sys.stdout.write('{"jsonrpc":"2.0","id":2,"result":{"items":[]}}\n')
            sys.stdout.write('{"jsonrpc":"2.0","method":"search","params":{"id":"bogus","items":[{"id":"bogus","title":"Bogus"}],"partial":false}}\n')
            sys.stdout.flush()
            send({"jsonrpc": "2.0", "id": mid, "result": {"items": [{
                "id": "clean-1", "title": "Clean"
            }], "partial": False}})
        elif query == "wrongid":
            send({"jsonrpc": "2.0", "id": "h999", "result": {"items": [{
                "id": "wrong", "title": "Wrong"
            }], "partial": False}})
            send({"jsonrpc": "2.0", "id": mid, "result": {"items": [{
                "id": "right", "title": "Right"
            }], "partial": False}})
        elif query == "slow":
            started = os.path.join(os.getcwd(), "started.flag")
            with open(started + ".tmp", "w") as handle:
                handle.write("1")
            os.replace(started + ".tmp", started)
            while True:
                waiting = read_msg()
                if waiting is None:
                    sys.exit(0)
                if waiting.get("method") == "cancel":
                    cancelled = os.path.join(os.getcwd(), "cancelled.flag")
                    with open(cancelled + ".tmp", "w") as handle:
                        handle.write(json.dumps(waiting, separators=(",", ":")))
                    os.replace(cancelled + ".tmp", cancelled)
                    break
                if waiting.get("id") is not None and waiting.get("method") is not None:
                    send({"jsonrpc": "2.0", "id": waiting["id"], "result": {"ok": True}})
            send({"jsonrpc": "2.0", "method": "search", "params": {
                "id": reqid, "items": [{"id": "late", "title": "Late"}], "partial": False
            }})
            send({"jsonrpc": "2.0", "id": mid, "result": {
                "items": [{"id": "late-final", "title": "Late Final"}], "partial": False
            }})
        elif query in ("fresh2", "again"):
            send({"jsonrpc": "2.0", "id": mid, "result": {"items": [{
                "id": "fresh", "title": "Fresh " + query
            }], "partial": False}})
        else:
            send({"jsonrpc": "2.0", "id": mid, "result": {"items": [{
                "id": "item-1", "title": "Echo: " + query, "subtitle": "pid " + str(os.getpid())
            }], "partial": False}})
    elif mode == "slow":
        time.sleep(1.5)
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "items": [{"id": "late", "title": "Late"}], "partial": False
        }})
    elif mode == "crash":
        sys.stderr.write("crashing on query\n")
        sys.stderr.flush()
        os._exit(3)
    elif mode in ("crashonce", "crashonce4"):
        marker = os.path.join(os.getcwd(), "crashed.once")
        if not os.path.exists(marker):
            with open(marker, "w") as handle:
                handle.write("1")
            sys.stderr.write("crashing once\n")
            sys.stderr.flush()
            os._exit(3 if mode == "crashonce" else 4)
        if mode == "crashonce":
            send({"jsonrpc": "2.0", "id": mid, "result": {"items": [{
                "id": "item-1", "title": "Echo: " + query, "subtitle": "pid " + str(os.getpid())
            }], "partial": False}})
        else:
            send({"jsonrpc": "2.0", "id": mid, "result": {"items": [{
                "id": "recovered", "title": "Recovered " + query, "subtitle": "pid " + str(os.getpid())
            }], "partial": False}})
    elif mode == "stale":
        # Unknown ids, then the real final, then duplicate/late frames for the
        # finished search. The host must drop all of them without crashing.
        send({"jsonrpc": "2.0", "id": "h999", "result": {
            "items": [{"id": "ghost", "title": "Ghost"}], "partial": False
        }})
        send({"jsonrpc": "2.0", "method": "search", "params": {
            "id": "h998", "items": [{"id": "ghost2", "title": "Ghost2"}], "partial": False
        }})
        send({"jsonrpc": "2.0", "method": "search", "params": {
            "id": reqid, "items": [{"id": "real-1", "title": "Real " + query}], "partial": False
        }})
        send({"jsonrpc": "2.0", "method": "search", "params": {
            "id": reqid, "items": [{"id": "late", "title": "Late"}], "partial": False
        }})
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "items": [{"id": "dup", "title": "Dup"}], "partial": False
        }})
    elif mode == "command":
        init_params = (host_init or {}).get("params") or {}
        caps = ",".join(init_params.get("capabilities") or [])
        triggers = ",".join(t.get("trigger", "") for t in (init_params.get("triggers") or []))
        hints = params.get("hints") or {}
        hint = str(hints.get("capability", "")) + "|" + str(hints.get("trigger", ""))
        send({"jsonrpc": "2.0", "id": mid, "result": {"items": [{
            "id": "cmd:1",
            "title": "Command " + query,
            "subtitle": "caps=" + caps + " triggers=" + triggers + " hint=" + hint
        }], "partial": False}})
    elif mode == "frame":
        if query == "big":
            big = "x" * (1048576 + 100)
            for _ in range(3):
                sys.stdout.write(json.dumps({
                    "jsonrpc": "2.0", "method": "log", "params": {"level": "info", "message": big}
                }, separators=(",", ":")) + "\n")
            sys.stdout.flush()
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "items": [{"id": "ok", "title": "ok"}], "partial": False
        }})
    elif mode == "hostcall":
        call = json.loads(query)
        call_id = "p1"
        send({"jsonrpc": "2.0", "id": call_id, "method": call["method"], "params": call.get("params", {})})
        resp = None
        while True:
            m = read_msg()
            if m is None:
                break
            if m.get("id") == call_id and "method" not in m:
                resp = m
                break
            if "method" in m and "id" in m:
                send({"jsonrpc": "2.0", "id": m["id"], "result": {"ok": True}})
        if resp is None:
            send({"jsonrpc": "2.0", "id": mid, "result": {"items": [], "partial": False}})
        elif "error" in resp:
            err = resp["error"]
            send({"jsonrpc": "2.0", "id": mid, "result": {
                "items": [{"id": "err", "title": "err " + str(err.get("code")), "subtitle": err.get("message", "")}],
                "partial": False
            }})
        else:
            res = resp.get("result")
            send({"jsonrpc": "2.0", "id": mid, "result": {
                "items": [{"id": "ok", "title": "ok", "subtitle": json.dumps(res, separators=(",", ":"), sort_keys=True)}],
                "partial": False
            }})
    elif mode == "basic":
        if query == "row":
            send({"jsonrpc": "2.0", "id": mid, "result": {"items": [{
                "id": "item-1",
                "title": "Row Title",
                "subtitle": "Row Sub",
                "icon": {"type": "symbol", "value": "star"},
                "badge": "NEW",
                "group": "Group",
                "accent": "#89b4fa",
                "score": 0.8,
                "copyable": ["password", "totp"],
                "payload": {"secret": "payload-1"},
                "actions": [
                    {"id": "copy-password", "title": "Copy password", "kind": "copy_text", "value": "secret", "concealed": True, "clear_after_ms": 30000},
                    {"id": "theme", "title": "Use Theme", "kind": "theme.apply", "value": "catppuccin-mocha"},
                    {"id": "custom", "title": "Custom", "kind": "custom", "value": {"a": "b"}}
                ]
            }], "partial": False}})
        elif query == "fail":
            send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32603, "message": "boom"}})
        elif query == "env":
            send({"jsonrpc": "2.0", "id": mid, "result": {"items": [{
                "id": "env", "title": "env", "subtitle": os.environ.get("OP_TOKEN", "")
            }], "partial": False}})
        else:
            send({"jsonrpc": "2.0", "id": mid, "result": {"items": [{
                "id": "item-1",
                "title": "Echo: " + query,
                "subtitle": "pid " + str(os.getpid()),
                "icon": {"type": "symbol", "value": "hand.wave"}
            }], "partial": False}})
    else:
        if mode == "preinit":
            subtitle = str(pre_code)
        else:
            subtitle = "pid " + str(os.getpid())
        send({"jsonrpc": "2.0", "id": mid, "result": {"items": [{
            "id": "item-1", "title": "Echo: " + query, "subtitle": subtitle
        }], "partial": False}})
"""#

// MARK: - PluginHost tests

final class PluginHostTests: XCTestCase {
    private func makeRoot() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-plugin-host-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func makePaths(_ root: URL) throws -> PalettePaths {
        let paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        try paths.createDirectories()
        return paths
    }

    private func makeStore(_ root: URL) throws -> PluginStore {
        let state = root.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        return try PluginStore(path: state.appendingPathComponent("plugins.db").path)
    }

    private func writePlugin(
        directory: URL,
        id: String,
        name: String? = nil,
        version: String = "1.0.0",
        mode: String = "basic",
        priority: Int = 0,
        capabilities: [String] = ["passwords"],
        triggers: [(String, String)] = [("fix", "passwords")],
        permissions: [String] = [],
        env: [String: String] = [:],
        extraTOML: String = "",
        script: String = fixtureScript
    ) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let main = directory.appendingPathComponent("main.py")
        try script.write(to: main, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: main.path)
        let triggerLines = triggers.map { word, capability in
            "{trigger = \"\(word)\", capability = \"\(capability)\"}"
        }.joined(separator: ", ")
        var toml = """
        id = "\(id)"
        name = "\(name ?? id)"
        version = "\(version)"
        protocol = 1
        entry = ["./main.py", "\(mode)"]
        capabilities = [\(capabilities.map { "\"\($0)\"" }.joined(separator: ", "))]
        triggers = [\(triggerLines)]
        permissions = [\(permissions.map { "\"\($0)\"" }.joined(separator: ", "))]
        priority = \(priority)
        """
        if !env.isEmpty {
            toml += "\n[env]\n"
            for key in env.keys.sorted() {
                toml += "\(key) = \"\(env[key]!)\"\n"
            }
        }
        if !extraTOML.isEmpty {
            toml += "\n" + extraTOML
        }
        try toml.write(to: directory.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)
    }

    private func makeHost(
        paths: PalettePaths,
        store: PluginStore,
        bridge: HostBridge,
        consent: PluginConsentHandler? = nil,
        configuration: PluginConfiguration = PluginConfiguration(),
        options: PluginHostOptions? = nil,
        bundledDirectory: URL? = nil,
        legacy: [ProviderManifest] = []
    ) -> PluginHost {
        PluginHost(
            bundledDirectory: bundledDirectory,
            userDirectory: paths.pluginsDir,
            paths: paths,
            configuration: configuration,
            store: store,
            bridge: bridge,
            consent: consent,
            options: options ?? PluginHostOptions(
                requestTimeout: .seconds(2),
                handshakeTimeout: .seconds(2),
                idleTimeout: .seconds(60),
                initialRestartDelay: 0.05,
                maxRestartDelay: 0.2
            ),
            hostVersion: "3.0.0-test",
            legacyManifests: legacy
        )
    }

    private func provider(_ host: PluginHost, id: String) throws -> PluginProvider {
        let provider = host.providers.compactMap { $0 as? PluginProvider }.first { $0.descriptor.id == id }
        return try XCTUnwrap(provider, "missing provider \(id); have \(host.providers.map { $0.descriptor.id })")
    }

    // MARK: - Status labels and notifications

    func testStatusLabelsDistinguishOnDemandDisabledAndWarnings() {
        XCTAssertEqual(PluginStatus.notStarted.label, "on demand")
        XCTAssertEqual(PluginStatus.ready.label, "ready")
        XCTAssertEqual(PluginStatus.disabled.label, "disabled")
        XCTAssertEqual(PluginStatus.degraded("slow").label, "degraded: slow")
        XCTAssertEqual(PluginStatus.invalid("bad").label, "invalid: bad")
        XCTAssertEqual(PluginStatus.incompatible("v2").label, "incompatible: v2")
        XCTAssertEqual(PluginStatus.failed("boom").label, "error: boom")
        XCTAssertTrue(PluginStatus.notStarted.isUsable)
        XCTAssertTrue(PluginStatus.ready.isUsable)
        XCTAssertFalse(PluginStatus.disabled.isUsable)
    }

    @MainActor
    func testStatusChangePostsCoalescedNotificationWhenPluginStarts() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("notify"), id: "notify")
        let host = makeHost(paths: paths, store: store, bridge: PluginTestBridge())
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "notify")

        let changed = expectation(forNotification: PluginHost.statusChangedNotification, object: nil)
        XCTAssertEqual(host.status(for: "notify"), .notStarted)
        _ = try await plugin.search(SearchRequest(text: "hi", limit: 5, isBound: true))
        XCTAssertEqual(host.status(for: "notify"), .ready)
        await fulfillment(of: [changed], timeout: 2)
    }

    // MARK: - Handshake

    func testHandshakeAndBasicSearch() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("plug"), id: "plug")
        let bridge = PluginTestBridge()
        let host = makeHost(paths: paths, store: store, bridge: bridge)
        addTeardownBlock { await host.shutdownAll() }

        let plugin = try provider(host, id: "plug")
        XCTAssertEqual(host.status(for: "plug"), .notStarted)
        let runningBefore = await host.isProcessRunning(id: "plug")
        XCTAssertFalse(runningBefore)

        let items = try await plugin.search(SearchRequest(text: "hello", limit: 10, isBound: true))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.title, "Echo: hello")
        XCTAssertEqual(items.first?.providerID, "plug")
        XCTAssertTrue(items.first?.subtitle?.hasPrefix("pid ") == true)
        XCTAssertEqual(host.status(for: "plug"), .ready)
        let running = await host.isProcessRunning(id: "plug")
        XCTAssertTrue(running)

        await host.shutdownAll()
        let stopped = await host.isProcessRunning(id: "plug")
        XCTAssertFalse(stopped)
    }

    func testPreInitializeHostRequestGetsNotReady() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("pre"), id: "pre", mode: "preinit")
        let host = makeHost(paths: paths, store: store, bridge: PluginTestBridge())
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "pre")
        let items = try await plugin.search(SearchRequest(text: "x", limit: 5, isBound: true))
        XCTAssertEqual(items.first?.subtitle, "-32006")
    }

    func testSilentPluginTimesOutDuringInitializeHandshake() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("silent"), id: "silent", mode: "silentinit")
        let host = makeHost(
            paths: paths,
            store: store,
            bridge: PluginTestBridge(),
            options: PluginHostOptions(
                requestTimeout: .seconds(1),
                handshakeTimeout: .milliseconds(200),
                idleTimeout: .seconds(30)
            )
        )
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "silent")
        let started = Date()
        do {
            _ = try await plugin.search(SearchRequest(text: "x", limit: 5, isBound: true))
            XCTFail("expected handshake timeout")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .timedOut)
        }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.15)
        if case .failed = host.status(for: "silent") {
            // Expected: the failed start is surfaced.
        } else {
            XCTFail("expected failed status, got \(host.status(for: "silent"))")
        }
        XCTAssertTrue(host.diagnostics.contains { $0.message.contains("failed to start") })
        let running = await host.isProcessRunning(id: "silent")
        XCTAssertFalse(running, "a timed-out handshake must stop its process")
    }

    func testIncompatibleProtocolIsReportedAndNotSearched() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("old"), id: "old", mode: "incompatible")
        let host = makeHost(paths: paths, store: store, bridge: PluginTestBridge())
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "old")
        do {
            _ = try await plugin.search(SearchRequest(text: "x", limit: 5, isBound: true))
            XCTFail("expected incompatible plugin to refuse")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("incompatible"), error.localizedDescription)
        }
        if case .incompatible(let reason) = host.status(for: "old") {
            XCTAssertTrue(reason.contains("protocol 2"), reason)
        } else {
            XCTFail("expected incompatible status, got \(host.status(for: "old"))")
        }
        XCTAssertTrue(host.diagnostics.contains { $0.message.contains("incompatible") })
        XCTAssertTrue(host.providers.isEmpty, "incompatible plugins must not be searched")
        let info = try XCTUnwrap(host.pluginInfos().first { $0.id == "old" })
        XCTAssertTrue(info.status.label.contains("incompatible"))
    }

    func testInvalidManifestDiagnosticSurfaces() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        let dir = paths.pluginsDir.appendingPathComponent("broken")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try """
        id = "broken"
        name = "Broken"
        version = "1.0.0"
        protocol = 2
        entry = ["./missing"]
        capabilities = ["passwords"]
        """.write(to: dir.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)
        let host = makeHost(paths: paths, store: store, bridge: PluginTestBridge())
        addTeardownBlock { await host.shutdownAll() }
        let info = try XCTUnwrap(host.pluginInfos().first { $0.id == "broken" })
        if case .invalid(let reason) = info.status {
            XCTAssertFalse(reason.isEmpty)
        } else {
            XCTFail("expected invalid status, got \(info.status)")
        }
        XCTAssertFalse(info.diagnostics.isEmpty)
        XCTAssertTrue(host.providers.isEmpty)
        XCTAssertTrue(host.diagnostics.contains { $0.level == .error && $0.message.contains("broken") })
    }

    // MARK: - Discovery

    func testUserOverrideDisabledPinAndVersionRanges() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        let bundledDir = root.appendingPathComponent("bundled", isDirectory: true)
        try writePlugin(directory: bundledDir.appendingPathComponent("foo"), id: "foo", name: "Bundled Foo", version: "1.0.0")
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("foo"), id: "foo", name: "User Foo", version: "2.0.0")
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("bar"), id: "bar", version: "1.5.0")

        let host = makeHost(
            paths: paths,
            store: store,
            bridge: PluginTestBridge(),
            bundledDirectory: bundledDir
        )
        addTeardownBlock { await host.shutdownAll() }
        let infos = Dictionary(uniqueKeysWithValues: host.pluginInfos().map { ($0.id, $0) })
        XCTAssertEqual(infos["foo"]?.name, "User Foo")
        XCTAssertEqual(infos["foo"]?.version, "2.0.0")
        XCTAssertEqual(infos["foo"]?.isBundled, false)
        XCTAssertTrue(host.diagnostics.contains { $0.message.contains("overrides the bundled") })

        let disabledHost = makeHost(
            paths: paths,
            store: store,
            bridge: PluginTestBridge(),
            configuration: PluginConfiguration(disabled: ["foo"]),
            bundledDirectory: bundledDir
        )
        addTeardownBlock { await disabledHost.shutdownAll() }
        XCTAssertEqual(disabledHost.status(for: "foo"), .disabled)
        XCTAssertFalse(disabledHost.providers.contains { $0.descriptor.id == "foo" })
        XCTAssertTrue(disabledHost.providers.contains { $0.descriptor.id == "bar" })

        let pinnedHost = makeHost(
            paths: paths,
            store: store,
            bridge: PluginTestBridge(),
            configuration: PluginConfiguration(pin: ["foo": ">=3.0,<4"]),
            bundledDirectory: bundledDir
        )
        addTeardownBlock { await pinnedHost.shutdownAll() }
        if case .invalid(let reason) = pinnedHost.status(for: "foo") {
            XCTAssertTrue(reason.contains("outside pinned range"), reason)
        } else {
            XCTFail("expected pinned-out status, got \(pinnedHost.status(for: "foo"))")
        }
        XCTAssertFalse(pinnedHost.providers.contains { $0.descriptor.id == "foo" })
        XCTAssertTrue(pinnedHost.diagnostics.contains { $0.message.contains("outside pinned range") })

        XCTAssertTrue(PluginVersionRange.satisfies(version: "1.2.5", range: ">=1.2,<2"))
        XCTAssertTrue(PluginVersionRange.satisfies(version: "2.0.0", range: ">=1.2,<2") == false)
        XCTAssertNil(PluginVersionRange("not a range"))
    }

    func testMultipleTriggersAndPreferOrdering() throws {
        let high = SimpleProvider(id: "b.plugin", trigger: "pw", extra: ["alt"], priority: 5, capabilities: ["passwords"])
        let higher = SimpleProvider(id: "a.plugin", trigger: "pw", priority: 10, capabilities: ["passwords"])
        let defaultRegistry = ProviderRegistry(providers: [high, higher], prefix: "/")
        XCTAssertEqual(defaultRegistry.parser.parse("/pw hello").providerID, "a.plugin")
        XCTAssertEqual(defaultRegistry.parser.parse("/alt hello").providerID, "b.plugin")

        let preferredRegistry = ProviderRegistry(
            providers: [high, higher],
            prefix: "/",
            prefer: ["pw": "b.plugin"]
        )
        XCTAssertEqual(preferredRegistry.parser.parse("/pw hello").providerID, "b.plugin")
        let capabilityPreference = ProviderRegistry(
            providers: [high, higher],
            prefix: "/",
            prefer: ["passwords": "b.plugin"]
        )
        XCTAssertEqual(capabilityPreference.parser.parse("/pw hello").providerID, "b.plugin")
    }

    func testPluginDescriptorIncludesAllManifestTriggers() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(
            directory: paths.pluginsDir.appendingPathComponent("multi"),
            id: "multi",
            capabilities: ["passwords", "codehost"],
            triggers: [("pw", "passwords"), ("gh", "codehost")],
            extraTOML: "[settings]\ntype = \"object\""
        )
        let host = makeHost(paths: paths, store: store, bridge: PluginTestBridge())
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "multi")
        XCTAssertEqual(plugin.descriptor.allTriggers, ["pw", "gh"])
        let registry = ProviderRegistry(providers: host.providers, prefix: "/")
        XCTAssertEqual(registry.parser.parse("/pw x").providerID, "multi")
        XCTAssertEqual(registry.parser.parse("/gh x").providerID, "multi")
    }

    // MARK: - Permissions and secrets

    func testPermissionConsentAllowPersistsPerVersionAndDbIsPrivate() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(
            directory: paths.pluginsDir.appendingPathComponent("consent"),
            id: "consent",
            name: "Consent Plugin",
            mode: "hostcall",
            permissions: ["notify", "clipboard"]
        )
        let log = ConsentLog(decision: .allow)
        let bridge = PluginTestBridge()
        let host = makeHost(paths: paths, store: store, bridge: bridge, consent: { await log.ask($0) })
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "consent")

        let initialRequests = await log.requests
        XCTAssertTrue(initialRequests.isEmpty, "consent must wait until the plugin is about to spawn")

        let row = try await hostcall(plugin, method: "notify", params: ["level": "info", "message": "hi"])
        XCTAssertEqual(row.title, "ok")
        XCTAssertEqual(row.subtitle, "{}")
        XCTAssertEqual(bridge.notifications, ["hi"])

        let requests = await log.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.pluginID, "consent")
        XCTAssertEqual(requests.first?.pluginName, "Consent Plugin")
        XCTAssertEqual(requests.first?.version, "1.0.0")
        XCTAssertEqual(Set(requests.first?.permissions ?? []), ["notify", "clipboard"])
        XCTAssertTrue((requests.first?.permissions ?? []).allSatisfy { !PluginPermissionDescriptions.plainEnglish($0).isEmpty })

        let records = try await store.allPermissionRecords()
        XCTAssertEqual(records.count, 2)
        XCTAssertTrue(records.allSatisfy { $0.decision == .allow })

        for suffix in ["", "-wal", "-shm"] {
            let path = paths.pluginsDatabaseFile.path + suffix
            guard FileManager.default.fileExists(atPath: path) else { continue }
            let attrs = try FileManager.default.attributesOfItem(atPath: path)
            let permissions = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            XCTAssertEqual(permissions & 0o777, 0o600, "\(path) must be 0600")
        }

        // Same id/version on a fresh host reuses the stored answer.
        let secondLog = ConsentLog(decision: .deny)
        let secondHost = makeHost(paths: paths, store: store, bridge: PluginTestBridge(), consent: { await secondLog.ask($0) })
        addTeardownBlock { await secondHost.shutdownAll() }
        let secondPlugin = try provider(secondHost, id: "consent")
        let secondRow = try await hostcall(secondPlugin, method: "notify", params: ["message": "again"])
        XCTAssertEqual(secondRow.title, "ok")
        let secondRequests = await secondLog.requests
        XCTAssertTrue(secondRequests.isEmpty)

        // A new version asks again.
        let dir = paths.pluginsDir.appendingPathComponent("consent")
        try writePlugin(
            directory: dir,
            id: "consent",
            name: "Consent Plugin",
            version: "1.1.0",
            mode: "hostcall",
            permissions: ["notify", "clipboard"]
        )
        let thirdLog = ConsentLog(decision: .deny)
        let thirdHost = makeHost(paths: paths, store: store, bridge: PluginTestBridge(), consent: { await thirdLog.ask($0) })
        addTeardownBlock { await thirdHost.shutdownAll() }
        let thirdPlugin = try provider(thirdHost, id: "consent")
        let denied = try await hostcall(thirdPlugin, method: "notify", params: ["message": "no"])
        XCTAssertEqual(denied.title, "err -32001")
        let thirdRequests = await thirdLog.requests
        XCTAssertEqual(thirdRequests.count, 1)
        XCTAssertEqual(thirdRequests.first?.version, "1.1.0")
    }

    func testAllowOnceIsSessionOnly() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(
            directory: paths.pluginsDir.appendingPathComponent("once"),
            id: "once",
            mode: "hostcall",
            permissions: ["notify"]
        )
        let log = ConsentLog(decision: .allowOnce)
        let host = makeHost(paths: paths, store: store, bridge: PluginTestBridge(), consent: { await log.ask($0) })
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "once")
        let row = try await hostcall(plugin, method: "notify", params: ["message": "hi"])
        XCTAssertEqual(row.title, "ok")
        let records = try await store.allPermissionRecords()
        XCTAssertTrue(records.isEmpty, "allow once must not be persisted")
        let sessionCount = await store.sessionGrantCount()
        XCTAssertEqual(sessionCount, 1)

        let secondLog = ConsentLog(decision: .deny)
        let secondStore = try PluginStore(path: paths.pluginsDatabaseFile.path)
        let secondHost = makeHost(paths: paths, store: secondStore, bridge: PluginTestBridge(), consent: { await secondLog.ask($0) })
        addTeardownBlock { await secondHost.shutdownAll() }
        let secondPlugin = try provider(secondHost, id: "once")
        let denied = try await hostcall(secondPlugin, method: "notify", params: ["message": "no"])
        XCTAssertEqual(denied.title, "err -32001")
        let secondRequests = await secondLog.requests
        XCTAssertEqual(secondRequests.count, 1)
    }

    func testDeniedAndUndeclaredHostMethodsReturnPermissionDenied() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(
            directory: paths.pluginsDir.appendingPathComponent("nodecl"),
            id: "nodecl",
            mode: "hostcall",
            permissions: []
        )
        try writePlugin(
            directory: paths.pluginsDir.appendingPathComponent("denied"),
            id: "denied",
            mode: "hostcall",
            permissions: ["notify", "clipboard", "terminal", "secret.op_token"]
        )
        let allowLog = ConsentLog(decision: .allow)
        let denyLog = ConsentLog(decision: .deny)
        let allowHost = makeHost(paths: paths, store: store, bridge: PluginTestBridge(), consent: { await allowLog.ask($0) })
        let denyHost = makeHost(paths: paths, store: store, bridge: PluginTestBridge(), consent: { await denyLog.ask($0) })
        addTeardownBlock {
            await allowHost.shutdownAll()
            await denyHost.shutdownAll()
        }

        let undeclared = try provider(allowHost, id: "nodecl")
        for (method, params) in [
            ("notify", ["message": "hi"]),
            ("readClipboard", ["kind": "text"]),
            ("writeClipboard", ["text": "hi"]),
            ("openTerminal", ["command": ["echo", "hi"]]),
            ("secret", ["op": "get", "key": "op_token"]),
        ] {
            let row = try await hostcall(undeclared, method: method, params: params)
            XCTAssertEqual(row.title, "err -32001", "\(method) should be permission denied")
        }

        let denied = try provider(denyHost, id: "denied")
        let deniedRow = try await hostcall(denied, method: "notify", params: ["message": "hi"])
        XCTAssertEqual(deniedRow.title, "err -32001")
        let deniedSecret = try await hostcall(denied, method: "secret", params: ["op": "get", "key": "op_token"])
        XCTAssertEqual(deniedSecret.title, "err -32001")
    }

    func testHostMethodErrorsInvalidParamsUnknownAndCapability() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(
            directory: paths.pluginsDir.appendingPathComponent("errors"),
            id: "errors",
            mode: "hostcall",
            permissions: ["notify"]
        )
        let host = makeHost(
            paths: paths,
            store: store,
            bridge: PluginTestBridge(),
            consent: { await ConsentLog(decision: .allow).ask($0) }
        )
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "errors")

        let missingMessage = try await hostcall(plugin, method: "notify", params: ["level": "info"])
        XCTAssertEqual(missingMessage.title, "err -32602")

        let capability = try await hostcall(plugin, method: "passwords.list", params: [:])
        XCTAssertEqual(capability.title, "err -32002")

        let unknown = try await hostcall(plugin, method: "no.such.method", params: [:])
        XCTAssertEqual(unknown.title, "err -32601")

        let badHealth = try await hostcall(plugin, method: "health", params: ["state": "nope"])
        XCTAssertEqual(badHealth.title, "err -32602")

        let badTheme = try await hostcall(plugin, method: "theme", params: ["op": "nope"])
        XCTAssertEqual(badTheme.title, "err -32602")

        let badPrompt = try await hostcall(plugin, method: "prompt", params: ["kind": "text"])
        XCTAssertEqual(badPrompt.title, "err -32602")

        let missingKey = try await hostcall(plugin, method: "secret", params: ["op": "get"])
        XCTAssertEqual(missingKey.title, "err -32602")
        let undeclaredSecret = try await hostcall(plugin, method: "secret", params: ["op": "get", "key": "op_token"])
        XCTAssertEqual(undeclaredSecret.title, "err -32001", "undeclared secret permission is denied")
    }

    func testSecretGetSetDeleteAndEnvMapping() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(
            directory: paths.pluginsDir.appendingPathComponent("secrets"),
            id: "secrets",
            mode: "hostcall",
            permissions: ["secret.op_token"],
            env: ["OP_TOKEN": "secret.op_token"]
        )
        let log = ConsentLog(decision: .allow)
        let host = makeHost(paths: paths, store: store, bridge: PluginTestBridge(), consent: { await log.ask($0) })
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "secrets")

        let setRow = try await hostcall(plugin, method: "secret", params: ["op": "set", "key": "op_token", "value": "s3cret"])
        XCTAssertEqual(setRow.title, "ok")
        let getRow = try await hostcall(plugin, method: "secret", params: ["op": "get", "key": "op_token"])
        XCTAssertEqual(getRow.subtitle, "{\"value\":\"s3cret\"}")
        let deleteRow = try await hostcall(plugin, method: "secret", params: ["op": "delete", "key": "op_token"])
        XCTAssertEqual(deleteRow.title, "ok")
        let afterDelete = try await hostcall(plugin, method: "secret", params: ["op": "get", "key": "op_token"])
        XCTAssertEqual(afterDelete.subtitle, "{}", "missing secret must not be an empty string")
        let stored = try await store.allSecrets(pluginID: "secrets")
        XCTAssertTrue(stored.isEmpty)

        // env mapping reaches the process only for a granted secret.
        let envPluginURL = paths.pluginsDir.appendingPathComponent("envplug")
        try writePlugin(
            directory: envPluginURL,
            id: "envplug",
            mode: "basic",
            permissions: ["secret.op_token"],
            env: ["OP_TOKEN": "secret.op_token"]
        )
        try await store.setSecret("from-store", pluginID: "envplug", key: "op_token")
        let envHost = makeHost(paths: paths, store: store, bridge: PluginTestBridge(), consent: { await ConsentLog(decision: .allow).ask($0) })
        addTeardownBlock { await envHost.shutdownAll() }
        let envProvider = try provider(envHost, id: "envplug")
        let envItems = try await envProvider.search(SearchRequest(text: "env", limit: 5, isBound: true))
        XCTAssertEqual(envItems.first?.subtitle, "from-store")
    }

    // MARK: - Streaming

    func testStreamingPartialRowsArriveBeforeFinal() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("stream"), id: "stream", mode: "stream")
        let host = makeHost(paths: paths, store: store, bridge: PluginTestBridge())
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "stream")
        let collector = PartialCollector()
        let final = try await plugin.searchStream(
            SearchRequest(text: "q", limit: 10, isBound: true, trigger: "fix")
        ) { snapshot in
            collector.record(snapshot)
        }
        let snapshots = collector.all
        XCTAssertGreaterThanOrEqual(snapshots.count, 2)
        XCTAssertEqual(snapshots.first?.map(\.id), ["s1"])
        XCTAssertEqual(snapshots.last?.map(\.id), ["s1", "s2"])
        XCTAssertEqual(final.map(\.id), ["s1", "s2"])
        let facts = collector.timestamps
        XCTAssertLessThan(facts.first ?? Date(), Date())
    }

    func testStreamingErrorAfterPartialKeepsRowsAndDiagnostic() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("stream"), id: "stream", mode: "stream")
        let host = makeHost(paths: paths, store: store, bridge: PluginTestBridge())
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "stream")
        let registry = ProviderRegistry(providers: [plugin], prefix: "/", boundDeadline: .seconds(3))

        let result = await registry.search(raw: "/fix error")
        XCTAssertEqual(result.items.map(\.id), ["partial-1"])
        XCTAssertTrue(result.diagnostics.contains { $0.message.contains("boom after rows") })
        XCTAssertEqual(result.diagnostics.first?.level, .warning)

        let permissionResult = await registry.search(raw: "/fix perm")
        XCTAssertTrue(permissionResult.items.contains { $0.title == "Permission required" })
        XCTAssertTrue(permissionResult.items.contains { $0.title == "Permission required" && $0.badge == "PERMISSION" })
        XCTAssertTrue(permissionResult.diagnostics.contains { $0.message.contains("clipboard permission denied") })
        XCTAssertTrue(host.diagnostics.contains { $0.message.contains("clipboard permission denied") })

        // Direct search: -32001 surfaces as a visible permission row and partial error.
        do {
            _ = try await plugin.search(SearchRequest(text: "perm", limit: 5, isBound: true))
            XCTFail("expected permission error")
        } catch let error as ProviderError {
            guard case .partial(let rows, let message) = error else {
                return XCTFail("expected partial permission error, got \(error)")
            }
            XCTAssertTrue(message.contains("clipboard permission denied"), message)
            XCTAssertTrue(rows.contains { $0.title == "Permission required" && $0.badge == "PERMISSION" })
        } catch {
            XCTFail("expected partial permission error, got \(error)")
        }
    }

    func testDuplicateOutOfOrderAndStaleSearchResponsesAreDropped() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("race"), id: "race", mode: "race")
        let host = makeHost(paths: paths, store: store, bridge: PluginTestBridge())
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "race")

        // A duplicated final response and a late notification for the same id are ignored.
        let dup = try await plugin.search(SearchRequest(text: "dup", limit: 5, isBound: true))
        XCTAssertEqual(dup.map(\.id), ["dup-1"])
        try await Task.sleep(nanoseconds: 60_000_000)

        // A response carrying an unknown id cannot satisfy the active search.
        let wrongID = try await plugin.search(SearchRequest(text: "wrongid", limit: 5, isBound: true))
        XCTAssertEqual(wrongID.map(\.id), ["right"])

        // Cancelling a slow search removes its id; the late answer must not leak
        // into the next search.
        let staleTask = Task {
            try await plugin.search(SearchRequest(text: "stale", limit: 5, isBound: true))
        }
        try await Task.sleep(nanoseconds: 80_000_000)
        staleTask.cancel()
        do {
            _ = try await staleTask.value
            XCTFail("expected cancelled search")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .cancelled)
        }
        let fresh = try await plugin.search(SearchRequest(text: "fresh", limit: 5, isBound: true))
        XCTAssertEqual(fresh.map(\.title), ["Echo: fresh"])
        XCTAssertFalse(fresh.contains { $0.id == "stale-1" })
        XCTAssertEqual(host.status(for: "race"), .ready)
    }

    func testMalformedLinesAndUnknownFramesDoNotBreakSearch() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("race"), id: "race", mode: "race")
        let host = makeHost(paths: paths, store: store, bridge: PluginTestBridge())
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "race")

        let clean = try await plugin.search(SearchRequest(text: "malformed", limit: 5, isBound: true))
        XCTAssertEqual(clean.map(\.title), ["Clean"])
        let after = try await plugin.search(SearchRequest(text: "after", limit: 5, isBound: true))
        XCTAssertEqual(after.map(\.title), ["Echo: after"])
        XCTAssertEqual(host.status(for: "race"), .ready)
    }

    func testTimeoutAndCancellation() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("slow"), id: "slow", mode: "slow")
        let host = makeHost(
            paths: paths,
            store: store,
            bridge: PluginTestBridge(),
            options: PluginHostOptions(
                requestTimeout: .milliseconds(250),
                handshakeTimeout: .seconds(1),
                idleTimeout: .seconds(30)
            )
        )
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "slow")

        let started = Date()
        do {
            _ = try await plugin.search(SearchRequest(text: "slow", limit: 5, isBound: true))
            XCTFail("expected timeout")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .timedOut)
        }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.2)

        let task = Task {
            try await plugin.search(SearchRequest(text: "cancel", limit: 5, isBound: true))
        }
        try await Task.sleep(nanoseconds: 80_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch let error as ProviderError {
            XCTAssertTrue(error == .cancelled || error == .timedOut, "\(error)")
        }
    }

    // MARK: - Lifecycle

    func testLazySpawnIdleExitAndRespawn() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("idle"), id: "idle")
        let host = makeHost(
            paths: paths,
            store: store,
            bridge: PluginTestBridge(),
            options: PluginHostOptions(
                requestTimeout: .seconds(2),
                handshakeTimeout: .seconds(2),
                idleTimeout: .milliseconds(250),
                initialRestartDelay: 0.05,
                maxRestartDelay: 0.2
            )
        )
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "idle")
        XCTAssertEqual(host.status(for: "idle"), .notStarted)
        let before = await host.isProcessRunning(id: "idle")
        XCTAssertFalse(before)

        let first = try await plugin.search(SearchRequest(text: "one", limit: 5, isBound: true))
        let firstPID = try XCTUnwrap(first.first?.subtitle)
        let running = await host.isProcessRunning(id: "idle")
        XCTAssertTrue(running)
        XCTAssertEqual(host.status(for: "idle"), .ready)

        try await Task.sleep(nanoseconds: 450_000_000)
        let afterIdle = await host.isProcessRunning(id: "idle")
        XCTAssertFalse(afterIdle, "idle plugin should exit")
        XCTAssertEqual(host.status(for: "idle"), .notStarted)

        let second = try await plugin.search(SearchRequest(text: "two", limit: 5, isBound: true))
        let secondPID = try XCTUnwrap(second.first?.subtitle)
        XCTAssertNotEqual(firstPID, secondPID, "a fresh process should answer after idle exit")
    }

    func testCrashBackoffGrows() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("crash"), id: "crash", mode: "crash")
        let host = makeHost(
            paths: paths,
            store: store,
            bridge: PluginTestBridge(),
            options: PluginHostOptions(
                requestTimeout: .seconds(1),
                handshakeTimeout: .seconds(1),
                idleTimeout: .seconds(30),
                initialRestartDelay: 0.12,
                maxRestartDelay: 0.5
            )
        )
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "crash")

        for attempt in 0..<3 {
            let started = Date()
            do {
                _ = try await plugin.search(SearchRequest(text: "crash", limit: 5, isBound: true))
                XCTFail("expected crash on attempt \(attempt)")
            } catch {
                // expected
            }
            if attempt > 0 {
                XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.08)
            }
        }
        let messages = host.diagnostics.map(\.message).joined(separator: "\n")
        XCTAssertTrue(messages.contains("0.12s"), messages)
        XCTAssertTrue(messages.contains("0.24s"), messages)
        XCTAssertTrue(messages.contains("0.48s"), messages)
    }

    func testCrashOnceRecoversAfterBackoff() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("once"), id: "once", mode: "crashonce")
        let host = makeHost(
            paths: paths,
            store: store,
            bridge: PluginTestBridge(),
            options: PluginHostOptions(
                requestTimeout: .seconds(2),
                handshakeTimeout: .seconds(2),
                idleTimeout: .seconds(30),
                initialRestartDelay: 0.05,
                maxRestartDelay: 0.2
            )
        )
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "once")

        do {
            _ = try await plugin.search(SearchRequest(text: "first", limit: 5, isBound: true))
            XCTFail("expected the first query to crash the plugin")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("exited"), error.localizedDescription)
        }
        if case .failed(let message) = host.status(for: "once") {
            XCTAssertTrue(message.contains("exited with status 3"), message)
        } else {
            XCTFail("expected failed status after crash, got \(host.status(for: "once"))")
        }
        XCTAssertTrue(host.diagnostics.contains { $0.message.contains("exited with status 3") })

        try await Task.sleep(nanoseconds: 120_000_000)
        let recovered = try await plugin.search(SearchRequest(text: "second", limit: 5, isBound: true))
        XCTAssertEqual(recovered.map(\.title), ["Echo: second"])
        XCTAssertEqual(host.status(for: "once"), .ready)
    }

    func testThreeFailedQueriesAndFrameRejectionsDegradePlugin() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("failer"), id: "failer")
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("frames"), id: "frames", mode: "frame")
        let host = makeHost(paths: paths, store: store, bridge: PluginTestBridge())
        addTeardownBlock { await host.shutdownAll() }
        let failer = try provider(host, id: "failer")
        for _ in 0..<3 {
            do {
                _ = try await failer.search(SearchRequest(text: "fail", limit: 5, isBound: true))
                XCTFail("expected failure")
            } catch {
                // expected
            }
        }
        if case .degraded(let reason) = host.status(for: "failer") {
            XCTAssertTrue(reason.contains("boom"), reason)
        } else {
            XCTFail("expected degraded, got \(host.status(for: "failer"))")
        }
        XCTAssertTrue(host.diagnostics.contains { $0.message.contains("degraded") })

        let frames = try provider(host, id: "frames")
        let rows = try await frames.search(SearchRequest(text: "big", limit: 5, isBound: true))
        XCTAssertEqual(rows.first?.id, "ok", "host must survive bad frames")
        if case .degraded(let reason) = host.status(for: "frames") {
            XCTAssertTrue(reason.contains("frames"), reason)
        } else {
            XCTFail("expected degraded after frame rejections, got \(host.status(for: "frames"))")
        }
    }

    func testReloadKeepsUnchangedProcessAndRestartsOnlyChangedPlugin() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        let dirA = paths.pluginsDir.appendingPathComponent("alpha")
        let dirB = paths.pluginsDir.appendingPathComponent("beta")
        try writePlugin(directory: dirA, id: "alpha", name: "Alpha", version: "1.0.0", priority: 1)
        try writePlugin(directory: dirB, id: "beta", name: "Beta", version: "1.0.0", priority: 2)
        let host = makeHost(paths: paths, store: store, bridge: PluginTestBridge())
        addTeardownBlock { await host.shutdownAll() }

        let alphaFirst = try await provider(host, id: "alpha").search(SearchRequest(text: "a", limit: 5, isBound: true))
        let betaFirst = try await provider(host, id: "beta").search(SearchRequest(text: "b", limit: 5, isBound: true))
        let alphaPID = try XCTUnwrap(alphaFirst.first?.subtitle)
        let betaPID = try XCTUnwrap(betaFirst.first?.subtitle)

        let unchanged = await host.refreshManifests()
        XCTAssertFalse(unchanged.providersChanged)
        let alphaSame = try await provider(host, id: "alpha").search(SearchRequest(text: "a2", limit: 5, isBound: true))
        XCTAssertEqual(alphaSame.first?.subtitle, alphaPID)

        // Manifest edit with the same entry/version sends reload, no restart.
        try writePlugin(directory: dirA, id: "alpha", name: "Alpha", version: "1.0.0", priority: 7)
        let edited = await host.refreshManifests()
        XCTAssertTrue(edited.providersChanged, "descriptor priority changed, registry should rebuild")
        let reloadCount = try String(contentsOf: dirA.appendingPathComponent("reload.count"), encoding: .utf8)
        XCTAssertEqual(reloadCount.split(separator: "\n").count, 1)
        let alphaReloaded = try await provider(host, id: "alpha").search(SearchRequest(text: "a3", limit: 5, isBound: true))
        XCTAssertEqual(alphaReloaded.first?.subtitle, alphaPID, "same entry/version keeps the process")

        // Version change restarts only alpha; beta stays running.
        try writePlugin(directory: dirA, id: "alpha", name: "Alpha", version: "1.1.0", priority: 7)
        let bumped = await host.refreshManifests()
        XCTAssertTrue(bumped.providersChanged)
        let alphaRestarted = try await provider(host, id: "alpha").search(SearchRequest(text: "a4", limit: 5, isBound: true))
        XCTAssertNotEqual(alphaRestarted.first?.subtitle, alphaPID, "version change restarts the process")
        let betaStill = try await provider(host, id: "beta").search(SearchRequest(text: "b2", limit: 5, isBound: true))
        XCTAssertEqual(betaStill.first?.subtitle, betaPID, "unchanged plugin keeps its process")
    }

    func testLinkedPluginDirectoryIsDiscoveredAndSearched() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        let source = root.appendingPathComponent("dev/linked.plugin", isDirectory: true)
        try writePlugin(directory: source, id: "linked.plugin")
        let linked = try PalettePluginInstaller.link(pluginDirectory: source, paths: paths)
        XCTAssertEqual(linked.id, "linked.plugin")
        XCTAssertEqual(linked.linkURL.standardizedFileURL.path, paths.pluginsDir.appendingPathComponent("linked.plugin").standardizedFileURL.path)
        let destination = try FileManager.default.destinationOfSymbolicLink(atPath: linked.linkURL.path)
        XCTAssertEqual(destination, source.resolvingSymlinksInPath().path)

        let host = makeHost(paths: paths, store: store, bridge: PluginTestBridge())
        addTeardownBlock { await host.shutdownAll() }
        let info = try XCTUnwrap(host.pluginInfos().first { $0.id == "linked.plugin" })
        XCTAssertEqual(info.status, .notStarted)
        let plugin = try provider(host, id: "linked.plugin")
        let rows = try await plugin.search(SearchRequest(text: "hello", limit: 5, isBound: true))
        XCTAssertEqual(rows.first?.title, "Echo: hello")
    }

    // MARK: - Command capability and lifecycle races

    func testCommandCapabilityIsGrantedAndTriggerPassedInHandshake() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(
            directory: paths.pluginsDir.appendingPathComponent("cmd"),
            id: "cmd",
            mode: "command",
            capabilities: ["command"],
            triggers: [("uuid", "command")]
        )
        let host = makeHost(paths: paths, store: store, bridge: PluginTestBridge())
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "cmd")
        let registry = ProviderRegistry(providers: host.providers, prefix: "/", boundDeadline: .seconds(3))
        XCTAssertEqual(registry.parser.parse("/uuid").providerID, "cmd")
        let result = await registry.search(raw: "/uuid")
        let row = try XCTUnwrap(result.items.first)
        XCTAssertEqual(row.title, "Command ")
        XCTAssertEqual(row.subtitle, "caps=command triggers=uuid hint=command|uuid")
        XCTAssertEqual(result.diagnostics, [])
    }

    func testHandshakeTimeoutFailsPluginVisibly() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("silent"), id: "silent", mode: "silent")
        let host = makeHost(
            paths: paths,
            store: store,
            bridge: PluginTestBridge(),
            options: PluginHostOptions(
                requestTimeout: .seconds(1),
                handshakeTimeout: .milliseconds(250),
                idleTimeout: .seconds(30)
            )
        )
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "silent")
        let started = Date()
        do {
            _ = try await plugin.search(SearchRequest(text: "x", limit: 5, isBound: true))
            XCTFail("expected handshake timeout")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .timedOut)
        }
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertGreaterThanOrEqual(elapsed, 0.2)
        XCTAssertLessThan(elapsed, 3.0)
        let running = await host.isProcessRunning(id: "silent")
        XCTAssertFalse(running, "timed-out plugin process must be stopped")
        XCTAssertTrue(host.diagnostics.contains {
            $0.message.contains("failed to start") || $0.message.contains("timed out")
        }, "\(host.diagnostics.map(\.message))")
    }

    func testStaleDuplicateAndOutOfOrderSearchFramesAreDropped() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("stale"), id: "stale", mode: "stale")
        let host = makeHost(paths: paths, store: store, bridge: PluginTestBridge())
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "stale")

        let first = try await plugin.search(SearchRequest(text: "one", limit: 5, isBound: true))
        XCTAssertEqual(first.map(\.id), ["real-1"])
        XCTAssertEqual(first.first?.title, "Real one")

        // The duplicate final response and late notifications for the finished
        // search must not corrupt the next query or degrade the plugin.
        let second = try await plugin.search(SearchRequest(text: "two", limit: 5, isBound: true))
        XCTAssertEqual(second.map(\.id), ["real-1"])
        XCTAssertEqual(second.first?.title, "Real two")
        XCTAssertEqual(host.status(for: "stale"), .ready)
    }

    func testCancelForwardsToPluginAndStaleResponseDoesNotLeak() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        let directory = paths.pluginsDir.appendingPathComponent("race")
        try writePlugin(directory: directory, id: "race", mode: "race")
        let host = makeHost(paths: paths, store: store, bridge: PluginTestBridge())
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "race")

        let slowTask = Task {
            try await plugin.search(SearchRequest(text: "slow", limit: 5, isBound: true))
        }
        let startedFlag = directory.appendingPathComponent("started.flag")
        var waited = 0
        while !FileManager.default.fileExists(atPath: startedFlag.path), waited < 200 {
            try await Task.sleep(nanoseconds: 10_000_000)
            waited += 1
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: startedFlag.path), "plugin never received slow search")

        slowTask.cancel()
        do {
            _ = try await slowTask.value
            XCTFail("expected cancellation")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .cancelled)
        }

        let cancelledFlag = directory.appendingPathComponent("cancelled.flag")
        waited = 0
        while !FileManager.default.fileExists(atPath: cancelledFlag.path), waited < 200 {
            try await Task.sleep(nanoseconds: 10_000_000)
            waited += 1
        }
        let cancelMessage = try String(contentsOf: cancelledFlag, encoding: .utf8)
        XCTAssertTrue(cancelMessage.contains("\"cancel\""), cancelMessage)

        let fresh = try await plugin.search(SearchRequest(text: "fresh2", limit: 5, isBound: true))
        XCTAssertEqual(fresh.map(\.id), ["fresh"])
        XCTAssertEqual(fresh.first?.title, "Fresh fresh2")

        // Let the plugin's late frames for the cancelled search drain, then
        // confirm they never landed in a subsequent result.
        try await Task.sleep(nanoseconds: 150_000_000)
        let again = try await plugin.search(SearchRequest(text: "again", limit: 5, isBound: true))
        XCTAssertEqual(again.map(\.id), ["fresh"])
        XCTAssertEqual(again.first?.title, "Fresh again")
        XCTAssertEqual(host.status(for: "race"), .ready)
    }

    func testCrashRestartsProcessAndRecovers() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("crashonce"), id: "crashonce", mode: "crashonce4")
        let host = makeHost(
            paths: paths,
            store: store,
            bridge: PluginTestBridge(),
            options: PluginHostOptions(
                requestTimeout: .seconds(1),
                handshakeTimeout: .seconds(1),
                idleTimeout: .seconds(30),
                initialRestartDelay: 0.05,
                maxRestartDelay: 0.2
            )
        )
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "crashonce")

        do {
            _ = try await plugin.search(SearchRequest(text: "hello", limit: 5, isBound: true))
            XCTFail("expected the first run to crash")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("status 4"), error.localizedDescription)
        }
        if case .failed = host.status(for: "crashonce") {} else {
            XCTFail("expected failed status after crash, got \(host.status(for: "crashonce"))")
        }

        let recovered = try await plugin.search(SearchRequest(text: "hello", limit: 5, isBound: true))
        XCTAssertEqual(recovered.map(\.id), ["recovered"])
        XCTAssertEqual(recovered.first?.title, "Recovered hello")
        XCTAssertEqual(host.status(for: "crashonce"), .ready)
        let pid = try XCTUnwrap(recovered.first?.subtitle)

        let reused = try await plugin.search(SearchRequest(text: "again", limit: 5, isBound: true))
        XCTAssertEqual(reused.first?.subtitle, pid, "restarted process should be reused")
    }

    // MARK: - Legacy shim

    func testLegacyHelloShimParityWithExternalProvider() async throws {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Examples/hello/main.py")
        XCTAssertTrue(FileManager.default.fileExists(atPath: script.path))
        let manifest = ProviderManifest(
            id: "hello",
            name: "Hello Provider",
            trigger: "hello",
            engine: "command",
            command: ["/usr/bin/env", "python3", script.path],
            timeoutMs: 4_000,
            directory: script.deletingLastPathComponent()
        )

        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        let directBridge = PluginTestBridge()
        let direct = ExternalProvider(manifest: manifest, host: directBridge)
        let directItems = try await direct.search(SearchRequest(text: "world", limit: 10, isBound: true))
        await direct.shutdown()

        let shimBridge = PluginTestBridge()
        let host = makeHost(paths: paths, store: store, bridge: shimBridge, legacy: [manifest])
        addTeardownBlock { await host.shutdownAll() }
        let shim = try XCTUnwrap(host.providers.first { $0.descriptor.id == "hello" })
        XCTAssertEqual(shim.descriptor.trigger, "hello")
        let shimItems = try await shim.search(SearchRequest(text: "world", limit: 10, isBound: true))
        XCTAssertEqual(shimItems, directItems)
        XCTAssertEqual(shimItems.first?.title, "Hello from world")
        XCTAssertEqual(shimItems.first?.providerID, "hello")

        if let item = shimItems.first, let action = item.primaryAction {
            try await shim.activate(item, action: action)
        }
        for _ in 0..<30 where !shimBridge.notifications.contains("Hello from the example provider") {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(shimBridge.notifications.contains("Hello from the example provider"))

        let running = await host.isProcessRunning(id: "hello")
        XCTAssertTrue(running)
        await host.shutdownAll()
        let stopped = await host.isProcessRunning(id: "hello")
        XCTAssertFalse(stopped)

        // Registry disabled semantics stay identical for legacy providers.
        let registry = ProviderRegistry(providers: host.providers, prefix: "/", disabled: ["hello"])
        XCTAssertFalse(registry.providers.contains { $0.descriptor.id == "hello" })
    }

    // MARK: - Rows, invoke, host services

    func testRowActionAndInvokePayloadMapping() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(directory: paths.pluginsDir.appendingPathComponent("rows"), id: "rows")
        let bridge = PluginTestBridge()
        let host = makeHost(paths: paths, store: store, bridge: bridge)
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "rows")
        let items = try await plugin.search(SearchRequest(text: "row", limit: 10, isBound: true))
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.id, "item-1")
        XCTAssertEqual(item.title, "Row Title")
        XCTAssertEqual(item.subtitle, "Row Sub")
        XCTAssertEqual(item.icon, .symbol("star"))
        XCTAssertEqual(item.badge, "NEW")
        XCTAssertEqual(item.group, "Group")
        XCTAssertEqual(item.accent, "#89b4fa")
        XCTAssertEqual(item.score, 0.8, accuracy: 0.0001)
        XCTAssertEqual(item.copyable, ["password", "totp"])
        XCTAssertEqual(item.payload?["secret"]?.stringValue, "payload-1")
        XCTAssertEqual(item.providerID, "rows")
        XCTAssertEqual(item.providerName, "rows")
        XCTAssertEqual(item.actions.map(\.kind), [.copyText, .themeApply, .custom])
        XCTAssertTrue(item.actions[0].concealed)
        XCTAssertEqual(item.actions[0].clearAfterMs, 30000)
        XCTAssertEqual(item.actions[1].value, .text("catppuccin-mocha"))
        XCTAssertEqual(item.actions[2].value, .object(["a": "b"]))

        let custom = item.actions[2]
        let result = try await plugin.invoke(item: item, action: custom)
        XCTAssertTrue(result.ok)
        let message = try XCTUnwrap(result.message)
        XCTAssertTrue(message.contains("custom"), message)
        XCTAssertTrue(message.contains("payload-1"), message)
        XCTAssertTrue(message.contains("a"), message)

        try await plugin.activate(item, action: custom)
        for _ in 0..<30 where !bridge.notifications.contains(where: { $0.contains("payload-1") }) {
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertTrue(bridge.notifications.contains { $0.contains("payload-1") })
        for _ in 0..<30 where !bridge.progress.contains("working") {
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertTrue(bridge.progress.contains("working"))
    }

    func testHostServiceMapping() async throws {
        let root = makeRoot()
        let paths = try makePaths(root)
        let store = try makeStore(root)
        try writePlugin(
            directory: paths.pluginsDir.appendingPathComponent("services"),
            id: "services",
            mode: "hostcall",
            permissions: ["clipboard", "notify", "terminal"]
        )
        let bridge = PluginTestBridge()
        let host = makeHost(
            paths: paths,
            store: store,
            bridge: bridge,
            consent: { await ConsentLog(decision: .allow).ask($0) }
        )
        addTeardownBlock { await host.shutdownAll() }
        let plugin = try provider(host, id: "services")

        let confirm = try await hostcall(plugin, method: "confirm", params: [
            "title": "Sure?", "message": "Go", "confirmTitle": "Yes", "destructive": true,
        ])
        XCTAssertEqual(confirm.subtitle, "{\"confirmed\":true}")
        XCTAssertEqual(bridge.confirms, [ConfirmCall(title: "Sure?", message: "Go", confirmTitle: "Yes", destructive: true)])

        let prompt = try await hostcall(plugin, method: "prompt", params: [
            "kind": "secure_text", "title": "Token", "placeholder": "x",
        ])
        XCTAssertEqual(prompt.subtitle, "{\"cancelled\":false,\"value\":\"typed\"}")

        let picked = try await hostcall(plugin, method: "pickFiles", params: [
            "title": "Pick PDFs", "multiple": true, "extensions": ["pdf", " .PNG "],
        ])
        XCTAssertEqual(picked.subtitle, "{\"cancelled\":false,\"paths\":[\"/tmp/a.pdf\",\"/tmp/b.pdf\"]}")
        XCTAssertEqual(bridge.pickFilesCalls.last?.title, "Pick PDFs")
        XCTAssertEqual(bridge.pickFilesCalls.last?.multiple, true)
        XCTAssertEqual(bridge.pickFilesCalls.last?.extensions, ["pdf", "png"])

        bridge.pickFilesReturn = nil
        let cancelledPick = try await hostcall(plugin, method: "pickFiles", params: ["title": "Pick"])
        XCTAssertEqual(cancelledPick.subtitle, "{\"cancelled\":true,\"paths\":[]}")

        let pickedDirectory = try await hostcall(plugin, method: "pickDirectory", params: ["title": "Pick Folder"])
        XCTAssertEqual(pickedDirectory.subtitle, "{\"cancelled\":false,\"path\":\"/tmp/folder\"}")
        XCTAssertEqual(bridge.pickDirectoryCalls.last, "Pick Folder")

        bridge.pickDirectoryReturn = nil
        let cancelledDirectory = try await hostcall(plugin, method: "pickDirectory", params: ["title": "Pick Folder"])
        XCTAssertEqual(cancelledDirectory.subtitle, "{\"cancelled\":true}")

        let badExtensions = try await hostcall(plugin, method: "pickFiles", params: ["extensions": "pdf"])
        XCTAssertEqual(badExtensions.title, "err -32602")

        let read = try await hostcall(plugin, method: "readClipboard", params: [
            "kind": "text", "concealedOk": true,
        ])
        XCTAssertEqual(read.subtitle, "{\"concealed\":true,\"text\":\"clip-text\"}")
        XCTAssertEqual(bridge.clipboardReads.first?.0, .text)
        XCTAssertEqual(bridge.clipboardReads.first?.1, true)

        let writeText = try await hostcall(plugin, method: "writeClipboard", params: [
            "text": "hello", "concealed": true, "clearAfterMs": 30000,
        ])
        XCTAssertEqual(writeText.subtitle, "{}")
        XCTAssertEqual(bridge.textWrites.first?.0, "hello")
        XCTAssertEqual(bridge.textWrites.first?.1, true)
        XCTAssertEqual(bridge.textWrites.first?.2, 30000)

        let writeImage = try await hostcall(plugin, method: "writeClipboard", params: [
            "base64": "aGk=",
        ])
        XCTAssertEqual(writeImage.subtitle, "{}")
        XCTAssertEqual(bridge.imageWrites.first?.0, "aGk=")

        let terminal = try await hostcall(plugin, method: "openTerminal", params: [
            "command": ["echo", "hi"], "cwd": "/tmp", "title": "T",
        ])
        XCTAssertEqual(terminal.subtitle, "{\"ok\":true}")
        XCTAssertEqual(bridge.terminals.first?.command, ["echo", "hi"])
        XCTAssertEqual(bridge.terminals.first?.cwd, "/tmp")
        XCTAssertEqual(bridge.terminals.first?.title, "T")

        let current = try await hostcall(plugin, method: "theme", params: ["op": "current"])
        XCTAssertEqual(current.subtitle, "{\"id\":\"catppuccin-mocha\"}")
        let list = try await hostcall(plugin, method: "theme", params: ["op": "list"])
        XCTAssertEqual(list.subtitle, "{\"themes\":[\"a\",\"b\"]}")

        let health = try await hostcall(plugin, method: "health", params: ["state": "ready"])
        XCTAssertTrue(health.subtitle?.contains("\"ok\":true") == true, health.subtitle ?? "")
        XCTAssertTrue(health.subtitle?.contains("clipboard") == true, health.subtitle ?? "")

        let notified = try await hostcall(plugin, method: "notify", params: ["level": "warning", "message": "careful"])
        XCTAssertEqual(notified.subtitle, "{}")
        XCTAssertTrue(bridge.notifications.contains("careful"))

        let logged = try await hostcall(plugin, method: "log", params: ["level": "info", "message": "hello log"])
        XCTAssertEqual(logged.subtitle, "{}")
    }

    // MARK: - Config and paths

    func testConfigPluginsParseRenderAndPaths() throws {
        let table = try TOMLTable(string: """
        [plugins]
        disabled = ["bar"]
        [plugins.prefer]
        pw = "sh.1password"
        [plugins.pin]
        "sh.1password" = ">=1.2,<2"
        """)
        var diagnostics: [Diagnostic] = []
        let config = try ConfigLoader.parse(table, diagnostics: &diagnostics)
        XCTAssertEqual(config.plugins.disabled, ["bar"])
        XCTAssertEqual(config.plugins.prefer, ["pw": "sh.1password"])
        XCTAssertEqual(config.plugins.pin, ["sh.1password": ">=1.2,<2"])

        let rendered = ConfigWriter.render(config)
        XCTAssertTrue(rendered.contains("[plugins]"))
        XCTAssertTrue(rendered.contains("[plugins.prefer]"))
        XCTAssertTrue(rendered.contains("[plugins.pin]"))
        let reparsed = try ConfigLoader.parse(TOMLTable(string: rendered), diagnostics: &diagnostics)
        XCTAssertEqual(reparsed.plugins, config.plugins)

        let defaultRendered = ConfigWriter.render(PaletteConfig())
        XCTAssertFalse(defaultRendered.contains("[plugins]"), "default config output must stay unchanged")

        let root = makeRoot()
        let paths = try makePaths(root)
        XCTAssertEqual(paths.pluginsDir.lastPathComponent, "plugins")
        XCTAssertEqual(paths.pluginsDir.deletingLastPathComponent(), paths.configDir)
        XCTAssertEqual(paths.pluginsDatabaseFile.lastPathComponent, "plugins.db")
        XCTAssertEqual(paths.pluginsDatabaseFile.deletingLastPathComponent(), paths.stateDir)
        XCTAssertEqual(paths.socketFile.lastPathComponent, "palette.sock")
        XCTAssertEqual(paths.socketFile.deletingLastPathComponent(), paths.stateDir)
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.pluginsDir.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    // MARK: - Helpers

    private func hostcall(
        _ provider: PluginProvider,
        method: String,
        params: [String: Any]
    ) async throws -> PaletteItem {
        let payload: [String: Any] = ["method": method, "params": params]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [])
        let query = String(decoding: data, as: UTF8.self)
        let items = try await provider.search(SearchRequest(text: query, limit: 5, isBound: true, trigger: "fix"))
        return try XCTUnwrap(items.first, "hostcall \(method) returned no row")
    }
}

// MARK: - Streaming search controller integration

private final class FakeStreamingProvider: StreamingPaletteProvider, @unchecked Sendable {
    let descriptor = ProviderDescriptor(id: "stream", name: "Stream", trigger: "stream", isGlobal: true)

    func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        try await searchStream(request) { _ in }
    }

    func searchStream(
        _ request: SearchRequest,
        onPartial: @escaping @Sendable ([PaletteItem]) -> Void
    ) async throws -> [PaletteItem] {
        let one = PaletteItem(id: "one", title: "One", providerID: "stream")
        let two = PaletteItem(id: "two", title: "Two", providerID: "stream")
        let three = PaletteItem(id: "three", title: "Three", providerID: "stream")
        onPartial([one])
        try await Task.sleep(nanoseconds: 120_000_000)
        onPartial([one, two])
        try await Task.sleep(nanoseconds: 350_000_000)
        return [three, one, two]
    }
}

@MainActor
final class PluginStreamingControllerTests: XCTestCase {
    private var root: URL!
    private var paths: PalettePaths!
    private var store: PaletteStore!
    private var themeManager: ThemeManager!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-plugin-controller-\(UUID().uuidString)", isDirectory: true)
        paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        try paths.createDirectories()
        store = try PaletteStore(path: paths.databaseFile.path)
        themeManager = ThemeManager(paths: paths, selection: ThemeSelection(), store: store)
    }

    override func tearDown() {
        themeManager = nil
        store = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    func testPartialRowsAreVisibleAndSelectionSurvivesRefresh() async throws {
        let provider = FakeStreamingProvider()
        let registry = ProviderRegistry(providers: [provider], prefix: "/", global: ["stream"])
        let controller = SearchController(
            registry: registry,
            configuration: PaletteConfig(),
            paths: paths,
            store: store,
            launcher: LauncherService(),
            pasteboard: PasteboardService(),
            themeManager: themeManager,
            clipboardMonitor: nil
        )
        controller.panelDidShow()
        controller.query = "/stream go"

        let firstDeadline = Date().addingTimeInterval(3)
        while Date() < firstDeadline {
            if controller.items.count == 1, controller.isSearching { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(controller.items.map(\.id), ["one"], "partial rows should appear while searching")
        XCTAssertTrue(controller.isSearching)

        let secondDeadline = Date().addingTimeInterval(3)
        while Date() < secondDeadline {
            if controller.items.count == 2 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(controller.items.map(\.id), ["one", "two"])
        controller.selectionIndex = 1
        XCTAssertEqual(controller.selectedItem?.stableID, "stream:two")

        let finalDeadline = Date().addingTimeInterval(3)
        while Date() < finalDeadline {
            if !controller.isSearching, controller.items.count == 3 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(controller.isSearching)
        XCTAssertEqual(controller.items.map(\.id), ["three", "one", "two"])
        XCTAssertEqual(controller.selectionIndex, 2, "selection should follow the same stable id")
        XCTAssertEqual(controller.selectedItem?.stableID, "stream:two")
    }
    func testPluginHostOptionsInvokeTimeoutDefaultsAndOverrides() {
        let defaults = PluginHostOptions()
        XCTAssertEqual(defaults.requestTimeout, .seconds(10))
        XCTAssertEqual(defaults.invokeTimeout, .seconds(120))
        let custom = PluginHostOptions(invokeTimeout: .seconds(7))
        XCTAssertEqual(custom.invokeTimeout, .seconds(7))
        XCTAssertEqual(custom.requestTimeout, .seconds(10))
    }

}
