import XCTest
import Foundation
import Darwin
import PaletteCore

// MARK: - Shared test helpers

final class TestBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }

    var current: Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

enum TestWatchMode: Sendable {
    case stream(count: Int, delayMs: UInt64 = 15)
    case endless(delayMs: UInt64 = 15)
    case finalError(JSONRPCError)
}

final class FakeSocketBackend: PaletteSocketBackend, @unchecked Sendable {
    private let lock = NSLock()

    var initializeProtocolVersion = 1
    var hostVersion = "3.0.0-test"
    var capabilities: [String] = ["search", "action", "plugins", "clipboard", "theme"]

    private var _clients: [PaletteClientInfo] = []
    private var _searchRequests: [PaletteSearchRequest] = []
    private var _actionRequests: [(item: JSONValue, action: String?)] = []
    private var _plugins: [JSONValue] = []
    private var _diagnostics: [JSONValue] = []
    private var _enabledIDs: [String] = []
    private var _disabledIDs: [String] = []
    private var _validatedPaths: [String?] = []
    private var _clipboardText: String? = "clipboard text"
    private var _clipboardConcealed = false
    private var _clipboardReadKinds: [String?] = []
    private var _clipboardReadConcealedOks: [Bool] = []
    private var _clipboardWrites: [(text: String?, base64: String?, concealed: Bool, clearAfterMs: Int?)] = []
    private var _themeID: String? = "siri-graphite"
    private var _themes: [String] = ["siri-graphite", "siri-silver"]
    private var _appliedThemes: [String] = []
    private var _themeApplyOK = true
    private var _errors: [String: JSONRPCError] = [:]
    private var _watchMode: TestWatchMode = .stream(count: 2)
    private var _watchRequests: [PaletteSearchRequest] = []
    private var _watchWasCancelled = false
    private var _watchFinished = false

    var actionResult = PaletteActionResult(ok: true, message: "done")
    var searchResponse = PaletteSearchResponse(
        items: [FakeSocketBackend.sampleRow],
        parsed: PaletteParsedQuery(scope: "global", text: "github pr")
    )

    static let sampleRow: JSONValue = .object([
        "id": .string("gh:pr:1842"),
        "title": .string("Provider plugin platform"),
        "subtitle": .string("myleshen/palette · #1842 · 3 checks"),
        "icon": .object(["type": .string("symbol"), "value": .string("pullrequest")]),
        "badge": .string("PR"),
        "group": .string("Pull requests"),
        "accent": .string("#89b4fa"),
        "score": .double(0.8),
        "copyable": .array([.string("url")]),
        "payload": .object(["number": .int(1842), "branch": .string("plugin-api")]),
        "actions": .array([
            .object([
                "id": .string("open"),
                "title": .string("Open pull request"),
                "kind": .string("open_url"),
                "value": .string("https://github.com/myleshen/palette/pull/1842"),
            ]),
            .object([
                "id": .string("copy-url"),
                "title": .string("Copy URL"),
                "kind": .string("copy_text"),
                "value": .string("https://github.com/myleshen/palette/pull/1842"),
                "concealed": .bool(false),
            ]),
            .object([
                "id": .string("details"),
                "title": .string("Show details"),
                "kind": .string("custom"),
            ]),
        ]),
        "repo": .object(["owner": .string("myleshen"), "name": .string("palette")]),
        "ref": .object(["kind": .string("pullRequest"), "number": .int(1842)]),
    ])

    static func row(id: String, title: String? = nil) -> JSONValue {
        .object([
            "id": .string(id),
            "title": .string(title ?? id),
            "subtitle": .string("subtitle \(id)"),
            "badge": .string("ROW"),
            "actions": .array([
                .object(["id": .string("open"), "title": .string("Open"), "kind": .string("custom")]),
            ]),
        ])
    }

    // Configuration

    func setError(_ error: JSONRPCError?, for method: String) {
        lock.lock()
        if let error {
            _errors[method] = error
        } else {
            _errors.removeValue(forKey: method)
        }
        lock.unlock()
    }

    func configure(plugins: [JSONValue] = [], diagnostics: [JSONValue] = []) {
        lock.lock()
        _plugins = plugins
        _diagnostics = diagnostics
        lock.unlock()
    }

    func configureClipboard(text: String? = "clipboard text", concealed: Bool = false) {
        lock.lock()
        _clipboardText = text
        _clipboardConcealed = concealed
        lock.unlock()
    }

    func configureTheme(current: String?, themes: [String], applyOK: Bool = true) {
        lock.lock()
        _themeID = current
        _themes = themes
        _themeApplyOK = applyOK
        lock.unlock()
    }

    func configureWatch(_ mode: TestWatchMode) {
        lock.lock()
        _watchMode = mode
        lock.unlock()
    }

    // Snapshots

    var clients: [PaletteClientInfo] { snapshot(\._clients) }
    var searchRequests: [PaletteSearchRequest] { snapshot(\._searchRequests) }
    var actionRequests: [(item: JSONValue, action: String?)] { snapshot(\._actionRequests) }
    var enabledIDs: [String] { snapshot(\._enabledIDs) }
    var disabledIDs: [String] { snapshot(\._disabledIDs) }
    var validatedPaths: [String?] { snapshot(\._validatedPaths) }
    var clipboardReadKinds: [String?] { snapshot(\._clipboardReadKinds) }
    var clipboardReadConcealedOks: [Bool] { snapshot(\._clipboardReadConcealedOks) }
    var clipboardWrites: [(text: String?, base64: String?, concealed: Bool, clearAfterMs: Int?)] {
        snapshot(\._clipboardWrites)
    }
    var appliedThemes: [String] { snapshot(\._appliedThemes) }
    var watchRequests: [PaletteSearchRequest] { snapshot(\._watchRequests) }
    var watchWasCancelled: Bool { snapshot(\._watchWasCancelled) }
    var watchFinished: Bool { snapshot(\._watchFinished) }

    private func snapshot<T>(_ keyPath: KeyPath<FakeSocketBackend, T>) -> T {
        lock.lock()
        defer { lock.unlock() }
        return self[keyPath: keyPath]
    }

    private func throwIfNeeded(_ method: String) throws {
        lock.lock()
        let error = _errors[method]
        lock.unlock()
        if let error {
            throw error
        }
    }

    private func markWatchCancelled() {
        lock.lock()
        _watchWasCancelled = true
        lock.unlock()
    }

    // PaletteSocketBackend

    func initialize(client: PaletteClientInfo) async throws -> PaletteSocketInitializeResult {
        try throwIfNeeded("initialize")
        lock.lock()
        _clients.append(client)
        let protocolVersion = initializeProtocolVersion
        lock.unlock()
        return PaletteSocketInitializeResult(
            protocolVersion: protocolVersion,
            version: hostVersion,
            capabilities: capabilities
        )
    }

    func search(_ request: PaletteSearchRequest) async throws -> PaletteSearchResponse {
        try throwIfNeeded("search")
        lock.lock()
        _searchRequests.append(request)
        lock.unlock()
        return searchResponse
    }

    func watch(_ request: PaletteSearchRequest, emit: @escaping @Sendable (PaletteWatchUpdate) -> Void) async throws {
        try throwIfNeeded("watch")
        lock.lock()
        _watchRequests.append(request)
        let mode = _watchMode
        lock.unlock()

        let parsed = PaletteParsedQuery(scope: request.bound ?? "global", text: request.query)
        switch mode {
        case .stream(let count, let delayMs):
            for index in 0..<max(0, count) {
                if Task.isCancelled {
                    markWatchCancelled()
                    return
                }
                emit(PaletteWatchUpdate(
                    items: [FakeSocketBackend.row(id: "row-\(index)")],
                    partial: true,
                    parsed: parsed,
                    query: request.query
                ))
                do {
                    try await Task.sleep(nanoseconds: delayMs * 1_000_000)
                } catch {
                    markWatchCancelled()
                    throw CancellationError()
                }
            }
            if Task.isCancelled {
                markWatchCancelled()
                return
            }
            emit(PaletteWatchUpdate(
                items: (0..<max(0, count)).map { FakeSocketBackend.row(id: "row-\($0)") },
                partial: false,
                parsed: parsed,
                query: request.query
            ))
            lock.lock()
            _watchFinished = true
            lock.unlock()
        case .endless(let delayMs):
            var index = 0
            while true {
                if Task.isCancelled {
                    markWatchCancelled()
                    throw CancellationError()
                }
                emit(PaletteWatchUpdate(
                    items: [FakeSocketBackend.row(id: "row-\(index)")],
                    partial: true,
                    parsed: parsed,
                    query: request.query
                ))
                index += 1
                do {
                    try await Task.sleep(nanoseconds: delayMs * 1_000_000)
                } catch {
                    markWatchCancelled()
                    throw CancellationError()
                }
            }
        case .finalError(let error):
            emit(PaletteWatchUpdate(
                items: [],
                partial: false,
                parsed: parsed,
                error: error,
                query: request.query
            ))
            lock.lock()
            _watchFinished = true
            lock.unlock()
        }
    }

    func action(item: JSONValue, action: String?) async throws -> PaletteActionResult {
        try throwIfNeeded("action")
        lock.lock()
        _actionRequests.append((item: item, action: action))
        lock.unlock()
        return actionResult
    }

    func pluginsList() async throws -> PalettePluginsListResponse {
        try throwIfNeeded("plugins.list")
        lock.lock()
        defer { lock.unlock() }
        return PalettePluginsListResponse(plugins: _plugins, diagnostics: _diagnostics)
    }

    func pluginsEnable(id: String) async throws -> PalettePluginMutationResponse {
        try throwIfNeeded("plugins.enable")
        lock.lock()
        _enabledIDs.append(id)
        lock.unlock()
        return PalettePluginMutationResponse(ok: true)
    }

    func pluginsDisable(id: String) async throws -> PalettePluginMutationResponse {
        try throwIfNeeded("plugins.disable")
        lock.lock()
        _disabledIDs.append(id)
        lock.unlock()
        return PalettePluginMutationResponse(ok: true)
    }

    func pluginsValidate(path: String?) async throws -> PalettePluginValidationResponse {
        try throwIfNeeded("plugins.validate")
        lock.lock()
        _validatedPaths.append(path)
        let diagnostics = _diagnostics
        lock.unlock()
        return PalettePluginValidationResponse(diagnostics: diagnostics)
    }

    func clipboardRead(kind: String?, concealedOk: Bool) async throws -> ClipboardReadResult {
        try throwIfNeeded("clipboard.read")
        lock.lock()
        _clipboardReadKinds.append(kind)
        _clipboardReadConcealedOks.append(concealedOk)
        let text = _clipboardText
        let concealed = _clipboardConcealed
        lock.unlock()
        if kind == "image" {
            return ClipboardReadResult(text: nil, base64: "aW1hZ2U=", concealed: concealed)
        }
        return ClipboardReadResult(text: text, base64: nil, concealed: concealed)
    }

    func clipboardWrite(text: String?, base64: String?, concealed: Bool, clearAfterMs: Int?) async throws {
        try throwIfNeeded("clipboard.write")
        lock.lock()
        _clipboardWrites.append((text: text, base64: base64, concealed: concealed, clearAfterMs: clearAfterMs))
        if let text {
            _clipboardText = text
        }
        lock.unlock()
    }

    func themeCurrent() async throws -> String? {
        try throwIfNeeded("theme.current")
        lock.lock()
        defer { lock.unlock() }
        return _themeID
    }

    func themeList() async throws -> [String] {
        try throwIfNeeded("theme.list")
        lock.lock()
        defer { lock.unlock() }
        return _themes
    }

    func themeApply(id: String) async throws -> Bool {
        try throwIfNeeded("theme.apply")
        lock.lock()
        defer { lock.unlock() }
        guard _themeApplyOK else { return false }
        _appliedThemes.append(id)
        _themeID = id
        return true
    }
}

/// Minimal raw socket peer for malformed frames and pre-handshake requests.
final class RawSocketConnection {
    private var fd: Int32
    private let decoder = JSONRPCStreamDecoder()
    private var buffered: [JSONRPCDecodedFrame] = []

    init(path: String) throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: "RawSocketConnection", code: Int(errno)) }
        var address = RawSocketConnection.makeAddress(path: path)
        let result = RawSocketConnection.withAddress(&address) { pointer, length in
            Darwin.connect(fd, pointer, length)
        }
        guard result == 0 else {
            let code = errno
            Darwin.close(fd)
            throw NSError(domain: "RawSocketConnection", code: Int(code))
        }
        var timeout = timeval()
        timeout.tv_sec = 3
        timeout.tv_usec = 0
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    deinit {
        close()
    }

    func sendLine(_ line: String) {
        sendData(Data((line + "\n").utf8))
    }

    func sendData(_ data: Data) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let written = Darwin.send(fd, base.advanced(by: offset), data.count - offset, 0)
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }

    func readFrame() throws -> JSONRPCDecodedFrame {
        while buffered.isEmpty {
            var buffer = [UInt8](repeating: 0, count: 65_536)
            let count = recv(fd, &buffer, buffer.count, 0)
            guard count > 0 else {
                throw NSError(domain: "RawSocketConnection", code: 1, userInfo: [NSLocalizedDescriptionKey: "timed out or closed"])
            }
            buffered.append(contentsOf: decoder.append(Data(buffer[0..<count])))
        }
        return buffered.removeFirst()
    }

    func readResponse(id: JSONRPCID? = nil) throws -> JSONRPCResponse {
        while true {
            let frame = try readFrame()
            guard case .message(.response(let response)) = frame else { continue }
            if let id, response.id != id { continue }
            return response
        }
    }

    func readSearchNotification() throws -> PaletteWatchUpdate {
        while true {
            let frame = try readFrame()
            guard case .message(.notification(let notification)) = frame,
                  notification.method == PaletteSocketProtocol.searchNotificationMethod,
                  let params = notification.params,
                  let update = PaletteWatchUpdate(jsonValue: params) else {
                continue
            }
            return update
        }
    }

    func close() {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }

    static func createStaleSocket(at path: String) throws {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw NSError(domain: "RawSocketConnection", code: Int(errno)) }
        defer { Darwin.close(descriptor) }
        var address = makeAddress(path: path)
        let result = withAddress(&address) { pointer, length in
            Darwin.bind(descriptor, pointer, length)
        }
        guard result == 0 else {
            throw NSError(domain: "RawSocketConnection", code: Int(errno))
        }
    }

    private static func makeAddress(path: String) -> sockaddr_un {
        var address = sockaddr_un()
        let bytes = Array(path.utf8) + [0]
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { destination in
                for (index, byte) in bytes.enumerated() where index < capacity {
                    destination[index] = CChar(bitPattern: byte)
                }
            }
        }
        return address
    }

    private static func withAddress<R>(
        _ address: inout sockaddr_un,
        _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> R
    ) rethrows -> R {
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        return try withUnsafePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                try body(sockaddrPointer, length)
            }
        }
    }
}

/// Backend that also serves the optional agent method protocol, forwarding the
/// typed socket methods to `FakeSocketBackend`.
final class AgentFakeSocketBackend: PaletteSocketBackend, PaletteAgentSocketBackend, @unchecked Sendable {
    let base = FakeSocketBackend()
    private let lock = NSLock()
    private var _calls: [(method: String, params: JSONValue, client: PaletteClientInfo?)] = []
    private let agentHandler: (@Sendable (String, JSONValue, PaletteClientInfo?) async throws -> JSONValue)?

    init(agentHandler: (@Sendable (String, JSONValue, PaletteClientInfo?) async throws -> JSONValue)? = nil) {
        self.agentHandler = agentHandler
    }

    var calls: [(method: String, params: JSONValue, client: PaletteClientInfo?)] {
        lock.lock()
        defer { lock.unlock() }
        return _calls
    }

    func initialize(client: PaletteClientInfo) async throws -> PaletteSocketInitializeResult {
        try await base.initialize(client: client)
    }

    func search(_ request: PaletteSearchRequest) async throws -> PaletteSearchResponse {
        try await base.search(request)
    }

    func watch(_ request: PaletteSearchRequest, emit: @escaping @Sendable (PaletteWatchUpdate) -> Void) async throws {
        try await base.watch(request, emit: emit)
    }

    func action(item: JSONValue, action: String?) async throws -> PaletteActionResult {
        try await base.action(item: item, action: action)
    }

    func pluginsList() async throws -> PalettePluginsListResponse {
        try await base.pluginsList()
    }

    func pluginsEnable(id: String) async throws -> PalettePluginMutationResponse {
        try await base.pluginsEnable(id: id)
    }

    func pluginsDisable(id: String) async throws -> PalettePluginMutationResponse {
        try await base.pluginsDisable(id: id)
    }

    func pluginsValidate(path: String?) async throws -> PalettePluginValidationResponse {
        try await base.pluginsValidate(path: path)
    }

    func clipboardRead(kind: String?, concealedOk: Bool) async throws -> ClipboardReadResult {
        try await base.clipboardRead(kind: kind, concealedOk: concealedOk)
    }

    func clipboardWrite(text: String?, base64: String?, concealed: Bool, clearAfterMs: Int?) async throws {
        try await base.clipboardWrite(text: text, base64: base64, concealed: concealed, clearAfterMs: clearAfterMs)
    }

    func themeCurrent() async throws -> String? {
        try await base.themeCurrent()
    }

    func themeList() async throws -> [String] {
        try await base.themeList()
    }

    func themeApply(id: String) async throws -> Bool {
        try await base.themeApply(id: id)
    }

    func handleAgentMethod(
        _ method: String,
        params: JSONValue,
        client: PaletteClientInfo?
    ) async throws -> JSONValue {
        lock.lock()
        _calls.append((method: method, params: params, client: client))
        lock.unlock()
        if let agentHandler {
            return try await agentHandler(method, params, client)
        }
        if method == "agent.fail" {
            throw JSONRPCError(code: .permissionDenied, message: "agent backend denied")
        }
        return .object([
            "method": .string(method),
            "params": params,
            "client": client?.jsonValue ?? .null,
        ])
    }
}

// MARK: - Tests

final class PaletteSocketTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        // sockaddr_un caps sun_path at 104 bytes, so keep test socket paths short.
        let name = String(UUID().uuidString.prefix(8)).lowercased()
        let directory = URL(fileURLWithPath: "/tmp/palette-m6-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func startServer(
        backend: FakeSocketBackend = FakeSocketBackend()
    ) throws -> (server: PaletteSocketServer, socket: URL, directory: URL) {
        let directory = try makeTempDirectory()
        let socket = directory.appendingPathComponent("palette.sock")
        let server = PaletteSocketServer(path: socket, backend: backend)
        try server.start()
        addTeardownBlock { server.stop() }
        return (server, socket, directory)
    }

    private func connectClient(
        to socket: URL,
        handshake: Bool = true
    ) async throws -> (PaletteSocketClient, PaletteSocketInitializeResult?) {
        let client = PaletteSocketClient(path: socket, timeout: 3)
        try client.connect()
        addTeardownBlock { client.close() }
        if handshake {
            return (client, try await client.handshake())
        }
        return (client, nil)
    }

    private func fileMode(_ path: String) -> Int {
        var info = stat()
        guard lstat(path, &info) == 0 else { return -1 }
        return Int(info.st_mode & 0o777)
    }

    private func waitFor(_ condition: @escaping () -> Bool, timeout: TimeInterval = 2) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    // MARK: Handshake

    func testInitializeHandshakeAndVersion() async throws {
        let backend = FakeSocketBackend()
        let (_, socket, _) = try startServer(backend: backend)
        let (client, _) = try await connectClient(to: socket, handshake: false)
        let handshake = try await client.handshake()
        XCTAssertEqual(handshake.protocolVersion, 1)
        XCTAssertEqual(handshake.version, "3.0.0-test")
        XCTAssertEqual(handshake.capabilities, backend.capabilities)
        XCTAssertEqual(backend.clients, [PaletteClientInfo(name: "palette-cli", version: "1.0")])
    }

    func testInitializeRejectsUnsupportedProtocolFromClient() async throws {
        let (_, socket, _) = try startServer()
        let (client, _) = try await connectClient(to: socket, handshake: false)
        do {
            _ = try await client.request(
                method: "initialize",
                params: .object([
                    "protocol": .int(2),
                    "client": PaletteClientInfo.paletteCLI.jsonValue,
                ])
            )
            XCTFail("expected protocol error")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.unsupportedProtocolVersion.rawValue)
        }
    }

    func testClientRejectsUnsupportedHostProtocolAndHandshakeRequired() async throws {
        let backend = FakeSocketBackend()
        backend.initializeProtocolVersion = 2
        let (_, socket, _) = try startServer(backend: backend)
        let (client, _) = try await connectClient(to: socket, handshake: false)
        do {
            _ = try await client.handshake()
            XCTFail("expected protocol error")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.unsupportedProtocolVersion.rawValue)
        }

        let backend2 = FakeSocketBackend()
        let (_, socket2, _) = try startServer(backend: backend2)
        let (client2, _) = try await connectClient(to: socket2, handshake: false)
        do {
            _ = try await client2.request(method: "search", params: .object(["query": .string("x")]))
            XCTFail("expected notReady")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.notReady.rawValue)
        }
    }

    // MARK: Search and action

    func testSearchReturnsRowsAndParsedWithFullRowFields() async throws {
        let backend = FakeSocketBackend()
        let (_, socket, _) = try startServer(backend: backend)
        let (client, _) = try await connectClient(to: socket)
        let result = try await client.request(
            method: "search",
            params: .object([
                "query": .string("github pr"),
                "limit": .int(20),
                "bound": .string("ghp"),
            ])
        )
        XCTAssertEqual(backend.searchRequests, [
            PaletteSearchRequest(query: "github pr", limit: 20, bound: "ghp"),
        ])
        let parsed = try XCTUnwrap(PaletteSearchResponse(jsonValue: result))
        XCTAssertEqual(parsed.items, [FakeSocketBackend.sampleRow])
        XCTAssertEqual(parsed.parsed, PaletteParsedQuery(scope: "global", text: "github pr"))
        let row = try XCTUnwrap(parsed.items.first)
        XCTAssertEqual(row["badge"]?.stringValue, "PR")
        XCTAssertEqual(row["actions"]?.arrayValue?.count, 3)
        XCTAssertEqual(row["payload"]?["number"]?.intValue, 1842)
        XCTAssertEqual(row["repo"]?["owner"]?.stringValue, "myleshen")
        XCTAssertEqual(row["ref"]?["kind"]?.stringValue, "pullRequest")
    }

    func testActionAcceptsIDAndRowObjectAndRelaysErrors() async throws {
        let backend = FakeSocketBackend()
        let (_, socket, _) = try startServer(backend: backend)
        let (client, _) = try await connectClient(to: socket)

        let byID = try await client.request(
            method: "action",
            params: .object(["item": .string("gh:pr:1842"), "action": .string("open")])
        )
        XCTAssertEqual(PaletteActionResult(jsonValue: byID), PaletteActionResult(ok: true, message: "done"))

        let row = FakeSocketBackend.sampleRow
        let byRow = try await client.request(
            method: "action",
            params: .object(["item": row])
        )
        XCTAssertEqual(byRow["ok"]?.boolValue, true)

        let recorded = backend.actionRequests
        XCTAssertEqual(recorded.count, 2)
        XCTAssertEqual(recorded[0].item, .string("gh:pr:1842"))
        XCTAssertEqual(recorded[0].action, "open")
        XCTAssertEqual(recorded[1].item, row)
        XCTAssertNil(recorded[1].action)

        backend.actionResult = PaletteActionResult(ok: false, message: "nothing to copy")
        let failed = try await client.request(
            method: "action",
            params: .object(["item": .string("x")])
        )
        XCTAssertEqual(PaletteActionResult(jsonValue: failed), PaletteActionResult(ok: false, message: "nothing to copy"))

        backend.setError(JSONRPCError(code: .permissionDenied, message: "denied"), for: "action")
        do {
            _ = try await client.request(method: "action", params: .object(["item": .string("x")]))
            XCTFail("expected permission denied")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.permissionDenied.rawValue)
            XCTAssertEqual(error.message, "denied")
        }
    }

    // MARK: Watch

    func testWatchStreamsPartialAndFinal() async throws {
        let backend = FakeSocketBackend()
        backend.configureWatch(.stream(count: 3, delayMs: 5))
        let (_, socket, _) = try startServer(backend: backend)
        let (client, _) = try await connectClient(to: socket)

        let updates = TestBox<[PaletteWatchUpdate]>([])
        let handle = try await client.watch(query: "github pr", limit: 10, bound: "ghp") { update in
            updates.withLock { $0.append(update) }
        }
        try await handle.wait()

        let received = updates.current
        XCTAssertEqual(received.count, 4)
        XCTAssertEqual(received.prefix(3).map(\.partial), [true, true, true])
        XCTAssertEqual(received.last?.partial, false)
        XCTAssertEqual(received.map { $0.items.count }, [1, 1, 1, 3])
        XCTAssertEqual(received.last?.items.count, 3)
        XCTAssertEqual(received.first?.watchId, handle.watchId)
        XCTAssertEqual(received.first?.query, "github pr")
        XCTAssertEqual(received.first?.parsed, PaletteParsedQuery(scope: "ghp", text: "github pr"))
        XCTAssertEqual(received.last?.parsed, PaletteParsedQuery(scope: "ghp", text: "github pr"))
        XCTAssertTrue(backend.watchRequests.first == PaletteSearchRequest(query: "github pr", limit: 10, bound: "ghp"))
        XCTAssertTrue(backend.watchFinished)
    }

    func testWatchCancelProtocolAndClientCancel() async throws {
        let backend = FakeSocketBackend()
        backend.configureWatch(.endless(delayMs: 10))
        let (_, socket, _) = try startServer(backend: backend)

        // Raw protocol: watch -> partial notifications -> cancel -> final cancelled error.
        let raw = try RawSocketConnection(path: socket.path)
        defer { raw.close() }
        raw.sendLine(#"{"jsonrpc":"2.0","id":"r1","method":"initialize","params":{"client":{"name":"raw","version":"1"}}}"#)
        let initResponse = try raw.readResponse(id: "r1")
        XCTAssertEqual(initResponse.result?["protocol"]?.intValue, 1)
        raw.sendLine(#"{"jsonrpc":"2.0","id":"w1","method":"watch","params":{"query":"stream"}}"#)
        let watchResponse = try raw.readResponse(id: "w1")
        XCTAssertEqual(watchResponse.result?["ok"]?.boolValue, true)
        XCTAssertEqual(watchResponse.result?["watchId"]?.stringValue, "w1")

        let first = try raw.readSearchNotification()
        XCTAssertEqual(first.watchId, "w1")
        XCTAssertEqual(first.partial, true)
        XCTAssertFalse(first.items.isEmpty)
        XCTAssertEqual(first.query, "stream")

        raw.sendLine(#"{"jsonrpc":"2.0","method":"cancel","params":{"watchId":"w1"}}"#)
        var cancelled: PaletteWatchUpdate?
        for _ in 0..<10 {
            let update = try raw.readSearchNotification()
            if update.error?.code == JSONRPCErrorCode.cancelled.rawValue {
                cancelled = update
                break
            }
        }
        let final = try XCTUnwrap(cancelled)
        XCTAssertEqual(final.watchId, "w1")
        XCTAssertEqual(final.partial, false)

        let wasCancelled = await waitFor { backend.watchWasCancelled }
        XCTAssertTrue(wasCancelled)
        raw.sendLine(#"{"jsonrpc":"2.0","id":"t1","method":"theme.current"}"#)
        let themeResponse = try raw.readResponse(id: "t1")
        XCTAssertEqual(themeResponse.result?["id"]?.stringValue, "siri-graphite")

        // Client cancel path.
        let (client, _) = try await connectClient(to: socket)
        let gotFirst = expectation(description: "first partial")
        let lock = NSLock()
        var signalled = false
        let handle = try await client.watch(query: "client-stream") { _ in
            lock.lock()
            let shouldSignal = !signalled
            signalled = true
            lock.unlock()
            if shouldSignal { gotFirst.fulfill() }
        }
        await fulfillment(of: [gotFirst], timeout: 2)
        handle.cancel()
        try await handle.wait()
        let theme = try await client.request(method: "theme.current")
        XCTAssertEqual(theme["id"]?.stringValue, "siri-graphite")

        // A final backend error notification ends the stream with that error.
        backend.configureWatch(.finalError(JSONRPCError(code: .locked, message: "vault locked")))
        let errorHandle = try await client.watch(query: "fails") { _ in }
        do {
            try await errorHandle.wait()
            XCTFail("expected watch error")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.locked.rawValue)
            XCTAssertEqual(error.message, "vault locked")
        }
    }

    // MARK: Plugins, clipboard, theme

    func testPluginsListEnableDisableValidate() async throws {
        let backend = FakeSocketBackend()
        let plugin: JSONValue = .object([
            "id": .string("sh.1password"),
            "name": .string("1Password"),
            "version": .string("1.0.0"),
            "status": .string("ready"),
            "triggers": .array([.string("pw")]),
            "capabilities": .array([.string("passwords")]),
        ])
        let diagnostic: JSONValue = .object([
            "level": .string("warning"),
            "source": .string("acme"),
            "field": .string("triggers"),
            "message": .string("duplicate trigger"),
        ])
        backend.configure(plugins: [plugin], diagnostics: [diagnostic])
        let (_, socket, _) = try startServer(backend: backend)
        let (client, _) = try await connectClient(to: socket)

        let list = try await client.request(method: "plugins.list")
        XCTAssertEqual(list["plugins"]?[0], plugin)
        XCTAssertEqual(list["diagnostics"]?[0], diagnostic)

        let enabled = try await client.request(method: "plugins.enable", params: .object(["id": .string("sh.1password")]))
        XCTAssertEqual(enabled["ok"]?.boolValue, true)
        let disabled = try await client.request(method: "plugins.disable", params: .object(["id": .string("sh.1password")]))
        XCTAssertEqual(disabled["ok"]?.boolValue, true)
        XCTAssertEqual(backend.enabledIDs, ["sh.1password"])
        XCTAssertEqual(backend.disabledIDs, ["sh.1password"])

        let validated = try await client.request(method: "plugins.validate", params: .object(["path": .string("/tmp/plugins")]))
        XCTAssertEqual(validated["diagnostics"]?[0], diagnostic)
        let validatedDefault = try await client.request(method: "plugins.validate")
        XCTAssertEqual(validatedDefault["diagnostics"]?[0], diagnostic)
        XCTAssertEqual(backend.validatedPaths, ["/tmp/plugins", nil])

        backend.setError(JSONRPCError(code: .invalidParams, message: "Unknown plugin: nope"), for: "plugins.enable")
        do {
            _ = try await client.request(method: "plugins.enable", params: .object(["id": .string("nope")]))
            XCTFail("expected error")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.invalidParams.rawValue)
        }
    }

    func testClipboardReadWrite() async throws {
        let backend = FakeSocketBackend()
        let (_, socket, _) = try startServer(backend: backend)
        let (client, _) = try await connectClient(to: socket)

        let read = try await client.request(method: "clipboard.read")
        XCTAssertEqual(read["text"]?.stringValue, "clipboard text")
        XCTAssertEqual(read["concealed"]?.boolValue, false)
        XCTAssertNil(read["base64"])

        backend.configureClipboard(text: nil, concealed: true)
        let image = try await client.request(
            method: "clipboard.read",
            params: .object(["kind": .string("image"), "concealedOk": .bool(true)])
        )
        XCTAssertEqual(image["base64"]?.stringValue, "aW1hZ2U=")
        XCTAssertEqual(image["concealed"]?.boolValue, true)
        XCTAssertNil(image["text"])
        XCTAssertEqual(backend.clipboardReadKinds, [nil, "image"])
        XCTAssertEqual(backend.clipboardReadConcealedOks, [false, true])

        let writeText = try await client.request(
            method: "clipboard.write",
            params: .object([
                "text": .string("secret"),
                "concealed": .bool(true),
                "clearAfterMs": .int(30_000),
            ])
        )
        XCTAssertEqual(writeText, .object([:]))
        let writeImage = try await client.request(
            method: "clipboard.write",
            params: .object(["base64": .string("aW1hZ2U=")])
        )
        XCTAssertEqual(writeImage, .object([:]))
        let writes = backend.clipboardWrites
        XCTAssertEqual(writes.count, 2)
        XCTAssertEqual(writes[0].text, "secret")
        XCTAssertNil(writes[0].base64)
        XCTAssertEqual(writes[0].concealed, true)
        XCTAssertEqual(writes[0].clearAfterMs, 30_000)
        XCTAssertNil(writes[1].text)
        XCTAssertEqual(writes[1].base64, "aW1hZ2U=")
        XCTAssertEqual(writes[1].concealed, false)
        XCTAssertNil(writes[1].clearAfterMs)
    }

    func testThemeCurrentListApply() async throws {
        let backend = FakeSocketBackend()
        let (_, socket, _) = try startServer(backend: backend)
        let (client, _) = try await connectClient(to: socket)

        let current = try await client.request(method: "theme.current")
        XCTAssertEqual(current["id"]?.stringValue, "siri-graphite")
        let list = try await client.request(method: "theme.list")
        XCTAssertEqual(list["themes"], .array([.string("siri-graphite"), .string("siri-silver")]))

        let applied = try await client.request(method: "theme.apply", params: .object(["id": .string("solarized")]))
        XCTAssertEqual(applied["ok"]?.boolValue, true)
        XCTAssertEqual(backend.appliedThemes, ["solarized"])
        let after = try await client.request(method: "theme.current")
        XCTAssertEqual(after["id"]?.stringValue, "solarized")

        backend.configureTheme(current: nil, themes: [], applyOK: false)
        let none = try await client.request(method: "theme.current")
        XCTAssertEqual(none, .object([:]))
        let refused = try await client.request(method: "theme.apply", params: .object(["id": .string("missing")]))
        XCTAssertEqual(refused["ok"]?.boolValue, false)
    }

    // MARK: Errors

    func testUnknownMethodInvalidParamsAndParseErrors() async throws {
        let backend = FakeSocketBackend()
        let (_, socket, _) = try startServer(backend: backend)
        let (client, _) = try await connectClient(to: socket)

        func expectError(_ method: String, _ params: JSONValue?, code: JSONRPCErrorCode, file: StaticString = #filePath, line: UInt = #line) async {
            do {
                _ = try await client.request(method: method, params: params)
                XCTFail("expected error for \(method)", file: file, line: line)
            } catch let error as JSONRPCError {
                XCTAssertEqual(error.code, code.rawValue, file: file, line: line)
            } catch {
                XCTFail("unexpected error \(error)", file: file, line: line)
            }
        }

        await expectError("bogus", nil, code: .methodNotFound)
        await expectError("search", .object([:]), code: .invalidParams)
        await expectError("search", .object(["query": .string("x"), "limit": .int(0)]), code: .invalidParams)
        await expectError("search", .object(["query": .string("x"), "bound": .string("")]), code: .invalidParams)
        await expectError("search", .array([.string("x")]), code: .invalidParams)
        await expectError("action", .object([:]), code: .invalidParams)
        await expectError("action", .object(["item": .int(1)]), code: .invalidParams)
        await expectError("action", .object(["item": .string("x"), "action": .string("")]), code: .invalidParams)
        await expectError("plugins.enable", .object([:]), code: .invalidParams)
        await expectError("plugins.disable", .object(["id": .string("")]), code: .invalidParams)
        await expectError("clipboard.read", .object(["kind": .string("files")]), code: .invalidParams)
        await expectError("preclipboard", nil, code: .methodNotFound)
        await expectError("clipboard.write", .object([:]), code: .invalidParams)
        await expectError(
            "clipboard.write",
            .object(["text": .string("a"), "base64": .string("b")]),
            code: .invalidParams
        )
        await expectError("clipboard.write", .object(["text": .string("a"), "clearAfterMs": .int(-1)]), code: .invalidParams)
        await expectError("theme.apply", .object([:]), code: .invalidParams)
        await expectError("theme.apply", .object(["id": .string("")]), code: .invalidParams)
        await expectError("plugins.validate", .object(["path": .string("")]), code: .invalidParams)

        // Connection is still healthy after all errors.
        let theme = try await client.request(method: "theme.current")
        XCTAssertEqual(theme["id"]?.stringValue, "siri-graphite")

        // Raw parse error and pre-handshake request keep the connection alive.
        let raw = try RawSocketConnection(path: socket.path)
        defer { raw.close() }
        raw.sendLine("not json")
        let parseResponse = try raw.readResponse()
        XCTAssertNil(parseResponse.id)
        XCTAssertEqual(parseResponse.error?.code, JSONRPCErrorCode.parseError.rawValue)

        raw.sendLine(#"{"jsonrpc":"2.0","id":"p1","method":"search","params":{"query":"x"}}"#)
        let notReady = try raw.readResponse(id: "p1")
        XCTAssertEqual(notReady.error?.code, JSONRPCErrorCode.notReady.rawValue)

        raw.sendLine(#"{"jsonrpc":"2.0","id":"p2","method":"initialize","params":{"client":{"name":"raw","version":"1"}}}"#)
        let initialized = try raw.readResponse(id: "p2")
        XCTAssertEqual(initialized.result?["protocol"]?.intValue, 1)

        raw.sendLine(#"{"jsonrpc":"2.0","id":"p3","method":"bogus"}"#)
        let unknown = try raw.readResponse(id: "p3")
        XCTAssertEqual(unknown.error?.code, JSONRPCErrorCode.methodNotFound.rawValue)

        raw.sendLine(#"{"jsonrpc":"2.0","method":"unknown/notification"}"#)
        raw.sendLine(#"{"jsonrpc":"2.0","id":"p4","method":"theme.current"}"#)
        let afterNotification = try raw.readResponse(id: "p4")
        XCTAssertEqual(afterNotification.result?["id"]?.stringValue, "siri-graphite")
    }

    // MARK: Filesystem, lifecycle, concurrency

    func testSocketPermissionsParentDirectoryAndCleanup() async throws {
        let directory = try makeTempDirectory()
        _ = chmod(directory.path, 0o755)
        XCTAssertEqual(fileMode(directory.path), 0o755)
        let socket = directory.appendingPathComponent("palette.sock")
        let backend = FakeSocketBackend()
        let server = PaletteSocketServer(path: socket, backend: backend)
        try server.start()
        XCTAssertEqual(fileMode(directory.path), 0o700)
        XCTAssertEqual(fileMode(socket.path), 0o600)
        XCTAssertTrue(FileManager.default.fileExists(atPath: socket.path))

        let (client, _) = try await connectClient(to: socket)
        let result = try await client.request(method: "theme.current")
        XCTAssertEqual(result["id"]?.stringValue, "siri-graphite")
        client.close()

        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socket.path))
        server.stop()

        // A fresh server can bind the same path after stop.
        let restarted = PaletteSocketServer(path: socket, backend: backend)
        try restarted.start()
        addTeardownBlock { restarted.stop() }
        let (client2, _) = try await connectClient(to: socket)
        let result2 = try await client2.request(method: "theme.current")
        XCTAssertEqual(result2["id"]?.stringValue, "siri-graphite")
    }

    func testStaleSocketCleanedAndSecondServerRefused() async throws {
        let directory = try makeTempDirectory()
        let socket = directory.appendingPathComponent("palette.sock")
        try RawSocketConnection.createStaleSocket(at: socket.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: socket.path))

        let backend = FakeSocketBackend()
        let server = PaletteSocketServer(path: socket, backend: backend)
        try server.start()
        addTeardownBlock { server.stop() }
        XCTAssertEqual(fileMode(socket.path), 0o600)

        let second = PaletteSocketServer(path: socket, backend: backend)
        XCTAssertThrowsError(try second.start()) { error in
            guard case PaletteSocketServerError.alreadyRunning = error else {
                return XCTFail("expected alreadyRunning, got \(error)")
            }
        }

        // The first server still serves clients after the failed second start.
        let (client, _) = try await connectClient(to: socket)
        let result = try await client.request(method: "theme.current")
        XCTAssertEqual(result["id"]?.stringValue, "siri-graphite")
    }

    func testNonSocketPathIsNotReplaced() async throws {
        let directory = try makeTempDirectory()
        let path = directory.appendingPathComponent("palette.sock")
        try "keep me".write(to: path, atomically: true, encoding: .utf8)
        let server = PaletteSocketServer(path: path, backend: FakeSocketBackend())
        XCTAssertThrowsError(try server.start()) { error in
            guard case PaletteSocketServerError.pathExists = error else {
                return XCTFail("expected pathExists, got \(error)")
            }
        }
        XCTAssertEqual(try String(contentsOf: path, encoding: .utf8), "keep me")
    }

    func testConcurrentClients() async throws {
        let backend = FakeSocketBackend()
        let (_, socket, _) = try startServer(backend: backend)
        let failures = TestBox<[String]>([])

        await withTaskGroup(of: Void.self) { group in
            for index in 0..<8 {
                group.addTask {
                    let client = PaletteSocketClient(path: socket, timeout: 3)
                    defer { client.close() }
                    do {
                        try client.connect()
                        let handshake = try await client.handshake()
                        XCTAssertEqual(handshake.protocolVersion, 1)
                        let search = try await client.request(
                            method: "search",
                            params: .object(["query": .string("q-\(index)")])
                        )
                        XCTAssertEqual(search["items"]?.arrayValue?.count, 1)
                        let theme = try await client.request(method: "theme.current")
                        XCTAssertEqual(theme["id"]?.stringValue, "siri-graphite")
                        _ = try await client.request(method: "action", params: .object(["item": .string("id-\(index)")]))
                    } catch {
                        failures.withLock { $0.append("\(index): \(error)") }
                    }
                }
            }
            await group.waitForAll()
        }

        XCTAssertEqual(failures.current, [])
        XCTAssertEqual(backend.searchRequests.count, 8)
        XCTAssertEqual(Set(backend.searchRequests.map(\.query)).count, 8)
        XCTAssertEqual(backend.actionRequests.count, 8)
        XCTAssertEqual(backend.clients.count, 8)
    }

    func testClientNotRunningWhenSocketMissingOrStale() throws {
        let directory = try makeTempDirectory()
        let missing = directory.appendingPathComponent("absent.sock")
        let client = PaletteSocketClient(path: missing, timeout: 1)
        XCTAssertThrowsError(try client.connect()) { error in
            XCTAssertEqual(error as? PaletteSocketClientError, .notRunning)
            XCTAssertEqual(error.localizedDescription, "Palette is not running")
        }

        let stale = directory.appendingPathComponent("stale.sock")
        try RawSocketConnection.createStaleSocket(at: stale.path)
        let staleClient = PaletteSocketClient(path: stale, timeout: 1)
        XCTAssertThrowsError(try staleClient.connect()) { error in
            XCTAssertEqual(error as? PaletteSocketClientError, .notRunning)
        }

        let regular = directory.appendingPathComponent("file.sock")
        try "not a socket".write(to: regular, atomically: true, encoding: .utf8)
        let regularClient = PaletteSocketClient(path: regular, timeout: 1)
        XCTAssertThrowsError(try regularClient.connect()) { error in
            XCTAssertEqual(error as? PaletteSocketClientError, .notRunning)
        }
    }

    func testServerDisconnectCancelsWatchAndFailsPending() async throws {
        let backend = FakeSocketBackend()
        backend.configureWatch(.endless(delayMs: 10))
        let (_, socket, _) = try startServer(backend: backend)
        let client = PaletteSocketClient(path: socket, timeout: 3)
        try client.connect()
        _ = try await client.handshake()
        let handle = try await client.watch(query: "dies") { _ in }
        client.close()
        do {
            try await handle.wait()
            XCTFail("expected connection closed")
        } catch let error as PaletteSocketClientError {
            XCTAssertEqual(error, .connectionClosed)
        }
        let cancelled = await waitFor { backend.watchWasCancelled }
        XCTAssertTrue(cancelled)
    }

    // MARK: Agent tools

    func testAgentBackendDispatchesRawMethodsAndPassesStoredClient() async throws {
        let backend = AgentFakeSocketBackend()
        let directory = try makeTempDirectory()
        let socket = directory.appendingPathComponent("palette.sock")
        let server = PaletteSocketServer(path: socket, backend: backend)
        try server.start()
        addTeardownBlock { server.stop() }

        let client = PaletteSocketClient(path: socket, timeout: 3)
        try client.connect()
        addTeardownBlock { client.close() }
        let info = PaletteClientInfo(name: "agent-cli", version: "9.9")
        let handshake = try await client.handshake(client: info)
        XCTAssertEqual(handshake.protocolVersion, 1)

        // No params defaults to an empty object and carries the handshake client.
        let list = try await client.request(PaletteSocketProtocol.snippetsListMethod)
        XCTAssertEqual(list["method"]?.stringValue, "snippets.list")
        XCTAssertEqual(list["params"], .object([:]))
        XCTAssertEqual(list["client"], info.jsonValue)

        let params: JSONValue = .object(["title": .string("x"), "text": .string("body")])
        let saved = try await client.request(PaletteSocketProtocol.snippetsSaveMethod, params: params)
        XCTAssertEqual(saved["method"]?.stringValue, "snippets.save")
        XCTAssertEqual(saved["params"], params)
        XCTAssertEqual(saved["client"], info.jsonValue)

        let calls = backend.calls
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls[0].method, "snippets.list")
        XCTAssertEqual(calls[0].params, .object([:]))
        XCTAssertEqual(calls[0].client, info)
        XCTAssertEqual(calls[1].method, "snippets.save")
        XCTAssertEqual(calls[1].params, params)
        XCTAssertEqual(calls[1].client, info)

        // Typed socket methods still route to the typed backend.
        let theme = try await client.request(method: PaletteSocketProtocol.themeCurrentMethod)
        XCTAssertEqual(theme["id"]?.stringValue, "siri-graphite")
        let applied = try await client.request(
            method: PaletteSocketProtocol.themeApplyMethod,
            params: .object(["id": .string("solarized")])
        )
        XCTAssertEqual(applied["ok"]?.boolValue, true)
        XCTAssertEqual(backend.base.appliedThemes, ["solarized"])

        // Non-object params are rejected before reaching the agent backend.
        do {
            _ = try await client.request(PaletteSocketProtocol.snippetsListMethod, params: .array([]))
            XCTFail("expected invalid params")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.invalidParams.rawValue)
        }

        // Backend errors are relayed as JSON-RPC errors.
        do {
            _ = try await client.request("agent.fail")
            XCTFail("expected backend error")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.permissionDenied.rawValue)
            XCTAssertEqual(error.message, "agent backend denied")
        }

        // The handshake gate applies before agent dispatch.
        let rawClient = PaletteSocketClient(path: socket, timeout: 3)
        try rawClient.connect()
        addTeardownBlock { rawClient.close() }
        do {
            _ = try await rawClient.request(PaletteSocketProtocol.agentListMethod)
            XCTFail("expected not ready")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.notReady.rawValue)
        }
    }

    func testUnknownMethodWithoutAgentBackendRemainsMethodNotFound() async throws {
        let (_, socket, _) = try startServer()
        let (client, _) = try await connectClient(to: socket)
        do {
            _ = try await client.request(PaletteSocketProtocol.snippetsListMethod)
            XCTFail("expected method not found")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.methodNotFound.rawValue)
            XCTAssertEqual(error.message, "Method not found: snippets.list")
        }
    }

    func testClientRawRequestHelperDefaultsAndForwardsParams() async throws {
        let backend = AgentFakeSocketBackend()
        let directory = try makeTempDirectory()
        let socket = directory.appendingPathComponent("palette.sock")
        let server = PaletteSocketServer(path: socket, backend: backend)
        try server.start()
        addTeardownBlock { server.stop() }

        let client = PaletteSocketClient(path: socket, timeout: 3)
        try client.connect()
        addTeardownBlock { client.close() }
        _ = try await client.handshake()

        let defaulted = try await client.request(PaletteSocketProtocol.agentListMethod)
        XCTAssertEqual(defaulted["params"], .object([:]))
        XCTAssertEqual(defaulted["client"], PaletteClientInfo.paletteCLI.jsonValue)

        let explicitParams: JSONValue = .object(["limit": .int(5), "includeAudit": .bool(true)])
        let withParams = try await client.request(PaletteSocketProtocol.agentAuditMethod, params: explicitParams)
        XCTAssertEqual(withParams["method"]?.stringValue, "agent.audit")
        XCTAssertEqual(withParams["params"], explicitParams)

        XCTAssertEqual(backend.calls.map(\.method), ["agent.list", "agent.audit"])
    }

    // MARK: Option A cancellation and approval timeout

    func testClientTimeoutSendsCancelNotificationAndCancelsBackend() async throws {
        let cancelled = TestBox(false)
        let started = TestBox(false)
        let backend = AgentFakeSocketBackend { method, _, _ in
            if method == "snippets.list" {
                started.withLock { $0 = true }
                do {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                } catch {
                    cancelled.withLock { $0 = true }
                    throw error
                }
            }
            return .object([:])
        }
        let directory = try makeTempDirectory()
        let socket = directory.appendingPathComponent("palette.sock")
        let server = PaletteSocketServer(path: socket, backend: backend)
        try server.start()
        addTeardownBlock { server.stop() }

        let client = PaletteSocketClient(path: socket, timeout: 3)
        try client.connect()
        addTeardownBlock { client.close() }
        _ = try await client.handshake()

        do {
            _ = try await client.request(
                method: "snippets.list",
                params: .object([:]),
                timeout: 0.05
            )
            XCTFail("expected timeout")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.timeout.rawValue)
        }
        let didStart = await waitFor { started.current }
        XCTAssertTrue(didStart)
        let didCancel = await waitFor { cancelled.current }
        XCTAssertTrue(didCancel, "timeout must cancel the server task")
    }

    func testClientDisconnectCancelsInFlightBackendRequest() async throws {
        let cancelled = TestBox(false)
        let started = TestBox(false)
        let backend = AgentFakeSocketBackend { method, _, _ in
            if method == "snippets.list" {
                started.withLock { $0 = true }
                do {
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                } catch {
                    cancelled.withLock { $0 = true }
                    throw error
                }
            }
            return .object([:])
        }
        let directory = try makeTempDirectory()
        let socket = directory.appendingPathComponent("palette.sock")
        let server = PaletteSocketServer(path: socket, backend: backend)
        try server.start()
        addTeardownBlock { server.stop() }

        let client = PaletteSocketClient(path: socket, timeout: 10)
        try client.connect()
        _ = try await client.handshake()

        let task = Task { () -> Error? in
            do {
                _ = try await client.request("snippets.list", params: .object([:]))
                return nil
            } catch {
                return error
            }
        }
        let didStart = await waitFor { started.current }
        XCTAssertTrue(didStart)
        client.close()
        _ = await task.value
        let didCancel = await waitFor { cancelled.current }
        XCTAssertTrue(didCancel, "disconnect must cancel the in-flight request")
    }

    func testApprovalMethodsUseApprovalTimeoutWhileOtherMethodsUseClientTimeout() async throws {
        let backend = AgentFakeSocketBackend { _, _, _ in
            try await Task.sleep(nanoseconds: 250_000_000)
            return .object(["ok": .bool(true)])
        }
        let directory = try makeTempDirectory()
        let socket = directory.appendingPathComponent("palette.sock")
        let server = PaletteSocketServer(path: socket, backend: backend)
        try server.start()
        addTeardownBlock { server.stop() }

        let client = PaletteSocketClient(path: socket, timeout: 0.05)
        try client.connect()
        addTeardownBlock { client.close() }
        _ = try await client.handshake()

        let saved = try await client.request(PaletteSocketProtocol.snippetsSaveMethod, params: .object([:]))
        XCTAssertEqual(saved["ok"]?.boolValue, true)

        do {
            _ = try await client.request("snippets.list", params: .object([:]))
            XCTFail("expected short timeout")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.timeout.rawValue)
        }
    }

}
