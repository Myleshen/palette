import XCTest
import Foundation
import PaletteCore
@testable import PalettePluginSDK
@testable import BitwardenPluginCore

private actor RecordingBitwardenHost: BitwardenHost {
    private(set) var prompts: [(PromptKind, String, String?)] = []
    private(set) var notifications: [String] = []
    private(set) var copies: [(String, Bool, Int?)] = []
    private(set) var progress: [String] = []
    private(set) var terminals: [[String]] = []
    var promptValues: [String?]
    var copyError: Error?

    init(promptValues: [String?] = []) {
        self.promptValues = promptValues
    }

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? {
        prompts.append((kind, title, placeholder))
        guard !promptValues.isEmpty else { return nil }
        return promptValues.removeFirst()
    }

    func notify(_ message: String) async {
        notifications.append(message)
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async throws {
        if let copyError { throw copyError }
        copies.append((text, concealed, clearAfterMs))
    }

    func beginProgress(_ message: String) async {
        progress.append(message)
    }

    func openTerminal(command: [String]) async throws -> Bool {
        terminals.append(command)
        return true
    }
}

private func makeFakeTool(body: String) throws -> (dir: URL, script: String, counter: URL) {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("palette-bw-core-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let counter = dir.appendingPathComponent("calls")
    let script = dir.appendingPathComponent("bw")
    try """
    #!/bin/sh
    echo x >> "\(counter.path)"
    \(body)
    """.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return (dir, script.path, counter)
}

final class BitwardenTests: XCTestCase {
    private func statusCalls(_ counter: URL) throws -> Int {
        guard FileManager.default.fileExists(atPath: counter.path) else { return 0 }
        return try String(contentsOf: counter, encoding: .utf8).split(separator: "\n").count
    }

    private func search(
        _ service: BitwardenService,
        query: String = "",
        trigger: String = "bw",
        limit: Int = 20,
        host: any BitwardenHost
    ) async -> [PluginRow] {
        let kind = BitwardenKind(trigger: trigger) ?? .passwords
        return await service.search(
            SearchRequest(text: query, limit: limit, isBound: true, trigger: trigger),
            kind: kind,
            host: host
        )
    }

    func testPrewarmThenSearchRunsStatusOnce() async throws {
        let (dir, tool, counter) = try makeFakeTool(
            body: #"printf '%s' '{"status":"locked","userEmail":"a@example.com"}'"#
        )
        defer { try? FileManager.default.removeItem(at: dir) }

        let service = BitwardenService(
            vault: BitwardenVault(persistCache: false),
            environment: [:],
            resolveTool: { tool }
        )
        await service.prewarm()
        let host = RecordingBitwardenHost()
        let rows = await search(service, host: host)
        XCTAssertEqual(rows.map(\.id), ["unlock"])
        XCTAssertTrue(rows.first?.title.contains("a@example.com") == true)
        XCTAssertEqual(try statusCalls(counter), 1)
    }

    func testPrewarmAndFirstSearchShareOneStatusCall() async throws {
        let (dir, tool, counter) = try makeFakeTool(
            body: #"sleep 0.3; printf '%s' '{"status":"locked"}'"#
        )
        defer { try? FileManager.default.removeItem(at: dir) }

        let service = BitwardenService(
            vault: BitwardenVault(persistCache: false),
            environment: [:],
            resolveTool: { tool }
        )
        let host = RecordingBitwardenHost()
        async let searchRows = search(service, host: host)
        await service.prewarm()
        let rows = await searchRows
        XCTAssertEqual(rows.map(\.id), ["unlock"])
        XCTAssertEqual(try statusCalls(counter), 1)
    }

    func testPrewarmIsSkippedWithoutTheTool() async throws {
        let (dir, _, counter) = try makeFakeTool(body: #"printf '%s' '{"status":"locked"}'"#)
        defer { try? FileManager.default.removeItem(at: dir) }

        let service = BitwardenService(
            vault: BitwardenVault(persistCache: false),
            environment: [:],
            resolveTool: { nil }
        )
        await service.prewarm()
        XCTAssertEqual(try statusCalls(counter), 0)
    }

    func testOnlySessionErrorsClearTheCachedSession() {
        XCTAssertTrue(BitwardenService.looksLikeSessionFailure("Invalid session."))
        XCTAssertTrue(BitwardenService.looksLikeSessionFailure("You are not logged in."))
        XCTAssertTrue(BitwardenService.looksLikeSessionFailure("Vault is locked."))
        XCTAssertFalse(BitwardenService.looksLikeSessionFailure(""))
        XCTAssertFalse(BitwardenService.looksLikeSessionFailure("getaddrinfo ENOTFOUND vaultwarden.example"))
        XCTAssertFalse(BitwardenService.looksLikeSessionFailure("Request timed out"))
    }

    func testListIsCachedUntilCleared() async throws {
        let (dir, tool, counter) = try makeFakeTool(body: #"printf '%s\n' '[{"id":"1","name":"Test"}]'"#)
        defer { try? FileManager.default.removeItem(at: dir) }

        let vault = BitwardenVault(persistCache: false)
        let first = await vault.list(bw: tool, session: "session")
        XCTAssertNotNil(first.data)
        XCTAssertFalse(first.fromCache)
        let second = await vault.list(bw: tool, session: "session")
        XCTAssertTrue(second.fromCache)
        XCTAssertEqual(try String(contentsOf: counter, encoding: .utf8).split(separator: "\n").count, 1)

        let entry = await vault.entryData(id: "1")
        XCTAssertNotNil(entry)

        await vault.clear()
        let third = await vault.list(bw: tool, session: "session")
        XCTAssertFalse(third.fromCache)
        XCTAssertEqual(try String(contentsOf: counter, encoding: .utf8).split(separator: "\n").count, 2)
    }

    func testRefreshForcesRefetch() async throws {
        let (dir, tool, counter) = try makeFakeTool(body: #"printf '%s\n' '[{"id":"1","name":"Test"}]'"#)
        defer { try? FileManager.default.removeItem(at: dir) }

        let vault = BitwardenVault(persistCache: false)
        _ = await vault.list(bw: tool, session: "session")
        let cached = await vault.list(bw: tool, session: "session")
        XCTAssertTrue(cached.fromCache)
        await vault.refresh()
        let refreshed = await vault.list(bw: tool, session: "session")
        XCTAssertFalse(refreshed.fromCache)
        XCTAssertEqual(try String(contentsOf: counter, encoding: .utf8).split(separator: "\n").count, 2)
    }

    func testConcurrentListCallsShareOneProcess() async throws {
        let (dir, tool, counter) = try makeFakeTool(
            body: #"sleep 0.4; printf '%s\n' '[{"id":"1","name":"Test"}]'"#
        )
        defer { try? FileManager.default.removeItem(at: dir) }

        let vault = BitwardenVault(persistCache: false)
        async let first = vault.list(bw: tool, session: "session")
        async let second = vault.list(bw: tool, session: "session")
        let (one, two) = await (first, second)
        XCTAssertNotNil(one.data)
        XCTAssertNotNil(two.data)
        XCTAssertEqual(try String(contentsOf: counter, encoding: .utf8).split(separator: "\n").count, 1)
    }

    func testLocalQueryMatching() {
        let entry: [String: Any] = [
            "name": "Test Login",
            "notes": "success if you can read it",
            "login": ["username": "test", "uris": [["uri": "https://example.com"]]],
        ]
        XCTAssertTrue(BitwardenRows.matches(entry, query: "test"))
        XCTAssertTrue(BitwardenRows.matches(entry, query: "example"))
        XCTAssertTrue(BitwardenRows.matches(entry, query: "read"))
        XCTAssertTrue(BitwardenRows.matches(entry, query: "tst"))
        XCTAssertTrue(BitwardenRows.matches(entry, query: "exmpl"))
        XCTAssertTrue(BitwardenRows.matches(entry, query: "rd"))
        XCTAssertTrue(BitwardenRows.matches(entry, query: "test example"))
        XCTAssertFalse(BitwardenRows.matches(entry, query: "missing"))
    }

    // MARK: - Rows and actions

    func testRowParityForAllFiveTriggers() async throws {
        let items: [[String: Any]] = [[
            "id": "item-1",
            "name": "GitHub",
            "notes": "first line\nsecond line",
            "login": [
                "username": "myleshen",
                "password": "secret",
                "uris": [["uri": "https://github.com"]],
            ],
        ]]
        let data = try JSONSerialization.data(withJSONObject: items)
        let escaped = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "'", with: "'\\''")
        let (dir, tool, _) = try makeFakeTool(body: "printf '%s\\n' '\(escaped)'")
        defer { try? FileManager.default.removeItem(at: dir) }

        let service = BitwardenService(
            vault: BitwardenVault(persistCache: false, session: "s"),
            environment: [:],
            resolveTool: { tool }
        )
        let host = RecordingBitwardenHost()

        let passwords = await search(service, trigger: "bw", host: host)
        XCTAssertEqual(passwords.map(\.title), ["GitHub"])
        XCTAssertEqual(passwords[0].subtitle, "myleshen · https://github.com")
        XCTAssertEqual(passwords[0].badge, "Passwords")
        XCTAssertEqual(passwords[0].icon, .symbol("key.fill"))
        XCTAssertEqual(passwords[0].actions.map(\.id), ["primary", "open-url"])
        XCTAssertEqual(passwords[0].actions[0].title, "Copy Password")
        XCTAssertEqual(passwords[0].actions[0].value, .string("copy-password"))
        XCTAssertEqual(passwords[0].actions[1].kind, "open_url")
        XCTAssertEqual(passwords[0].actions[1].value, .string("https://github.com"))
        // Host status notification fires on a cold read.
        let progress = await host.progress
        let notifications = await host.notifications
        XCTAssertTrue(progress.contains("Reading vault…"))
        XCTAssertTrue(notifications.contains("Vault loaded"))

        let usernames = await search(service, trigger: "bwu", host: host)
        XCTAssertEqual(usernames.map(\.badge), ["Usernames"])
        XCTAssertEqual(usernames[0].actions[0].title, "Copy Username")
        XCTAssertEqual(usernames[0].actions[0].value, .string("copy-username"))

        let totp = await search(service, trigger: "bwt", host: host)
        XCTAssertEqual(totp.map(\.badge), ["Totp"])
        XCTAssertEqual(totp[0].actions[0].value, .string("copy-totp"))

        let notes = await search(service, trigger: "bwn", host: host)
        XCTAssertEqual(notes.map(\.badge), ["Notes"])
        XCTAssertEqual(notes[0].subtitle, "myleshen · first line")
        XCTAssertEqual(notes[0].actions[0].value, .string("copy-notes"))

        let urls = await search(service, trigger: "bwo", host: host)
        XCTAssertEqual(urls.map(\.badge), ["Urls"])
        XCTAssertEqual(urls[0].actions.count, 1)
        XCTAssertEqual(urls[0].actions[0].id, "primary")
        XCTAssertEqual(urls[0].actions[0].title, "Open Website")
        XCTAssertEqual(urls[0].actions[0].kind, "open_url")
        XCTAssertEqual(urls[0].actions[0].value, .string("https://github.com"))
    }

    func testMissingToolLoginAndUnlockRows() async throws {
        let host = RecordingBitwardenHost()
        let missing = BitwardenService(
            vault: BitwardenVault(persistCache: false),
            environment: [:],
            resolveTool: { nil }
        )
        let install = await search(missing, trigger: "bwu", host: host)
        XCTAssertEqual(install.map(\.id), ["install"])
        XCTAssertEqual(install[0].title, "Install Bitwarden CLI")
        XCTAssertEqual(install[0].subtitle, "Run brew install bitwarden-cli, then /bwu again")
        XCTAssertEqual(install[0].icon, .symbol("exclamationmark.triangle"))
        XCTAssertEqual(install[0].score, 10_000)
        XCTAssertEqual(install[0].actions.map(\.id), ["install"])
        XCTAssertEqual(install[0].actions[0].title, "Open Terminal")
        XCTAssertEqual(install[0].trouble?.title, "Install bw")
        XCTAssertEqual(install[0].trouble?.detail, "brew install bitwarden-cli")
        XCTAssertEqual(install[0].trouble?.settingsAnchor, "providers-missing-tools")

        let (dir, tool, _) = try makeFakeTool(
            body: #"printf '%s' '{"status":"unauthenticated","userEmail":"a@example.com"}'"#
        )
        defer { try? FileManager.default.removeItem(at: dir) }
        let signedOut = BitwardenService(
            vault: BitwardenVault(persistCache: false),
            environment: [:],
            resolveTool: { tool }
        )
        let login = await search(signedOut, host: host)
        XCTAssertEqual(login.map(\.id), ["login"])
        XCTAssertEqual(login[0].title, "Log in to Bitwarden")
        XCTAssertEqual(login[0].subtitle, "a@example.com · sign in without leaving Palette")
        XCTAssertEqual(login[0].actions[0].title, "Log In")

        let (lockedDir, lockedTool, _) = try makeFakeTool(
            body: #"printf '%s' '{"status":"locked","userEmail":"a@example.com"}'"#
        )
        defer { try? FileManager.default.removeItem(at: lockedDir) }
        let locked = BitwardenService(
            vault: BitwardenVault(persistCache: false),
            environment: [:],
            resolveTool: { lockedTool }
        )
        let unlock = await search(locked, host: host)
        XCTAssertEqual(unlock.map(\.id), ["unlock"])
        XCTAssertEqual(unlock[0].title, "Unlock Bitwarden — a@example.com")
        XCTAssertEqual(unlock[0].subtitle, "The vault is locked · master password is never stored")
        XCTAssertEqual(unlock[0].actions[0].title, "Unlock Vault")
    }

    func testCopyTOTPAndCredentialsUseConcealedClipboardWithClear() async throws {
        let list = #"[{"id":"item-1","name":"GitHub","notes":"n","login":{"username":"u","password":"p","uris":[{"uri":"https://github.com"}]}}]"#
        let (dir, tool, _) = try makeFakeTool(body: """
        case "$1" in
          list) printf '%s\\n' '\(list)' ;;
          get) if [ "$2" = "totp" ]; then printf '%s\\n' '123456'; else printf '%s\\n' '{"id":"item-1","name":"GitHub","notes":"n","login":{"username":"u","password":"p","uris":[{"uri":"https://github.com"}]}}'; fi ;;
        esac
        """)
        defer { try? FileManager.default.removeItem(at: dir) }

        let service = BitwardenService(
            vault: BitwardenVault(persistCache: false, session: "s"),
            environment: [:],
            resolveTool: { tool }
        )
        let host = RecordingBitwardenHost()
        _ = await search(service, host: host)

        _ = try await service.invoke(itemID: "item-1", actionID: "primary", actionValue: "copy-password", host: host)
        _ = try await service.invoke(itemID: "item-1", actionID: "primary", actionValue: "copy-username", host: host)
        _ = try await service.invoke(itemID: "item-1", actionID: "primary", actionValue: "copy-notes", host: host)
        _ = try await service.invoke(itemID: "item-1", actionID: "primary", actionValue: "copy-totp", host: host)

        let copies = await host.copies
        let notifications = await host.notifications
        XCTAssertEqual(copies.map(\.0), ["p", "u", "n", "123456"])
        XCTAssertTrue(copies.allSatisfy { $0.1 == true && $0.2 == 30000 })
        XCTAssertEqual(notifications.filter { $0 == "Copied securely; clipboard clears in 30 seconds" }.count, 4)
    }

    func testLoginAndUnlockPromptFlowAndInstallCommand() async throws {
        let (dir, tool, _) = try makeFakeTool(body: """
        case "$1" in
          status) printf '%s' '{"status":"unauthenticated","userEmail":"a@example.com"}' ;;
          login|unlock) printf '%s\\n' 'new-session' ;;
        esac
        """)
        defer { try? FileManager.default.removeItem(at: dir) }

        let vault = BitwardenVault(persistCache: false)
        let service = BitwardenService(vault: vault, environment: [:], resolveTool: { tool })
        let host = RecordingBitwardenHost(promptValues: ["a@example.com", "master-pw"])
        _ = try await service.invoke(itemID: "login", actionID: "login", actionValue: "login", host: host)
        let session = await vault.currentSession()
        XCTAssertEqual(session, "new-session")
        let prompts = await host.prompts
        let notifications = await host.notifications
        XCTAssertEqual(prompts.map(\.0), [.text, .secureText])
        XCTAssertEqual(prompts.map(\.1), ["Bitwarden email", "Bitwarden password for a@example.com"])
        XCTAssertTrue(notifications.contains("Bitwarden unlocked"))

        let installHost = RecordingBitwardenHost()
        _ = try await service.invoke(itemID: "install", actionID: "install", actionValue: "install", host: installHost)
        let terminals = await installHost.terminals
        XCTAssertEqual(terminals, [["brew", "install", "bitwarden-cli"]])
    }

    func testCapabilityOpsStatusListGetTOTPOpen() async throws {
        let list = """
        [{"id":"item-1","name":"GitHub","notes":"hello","login":{"username":"u","password":"p","uris":[{"uri":"https://github.com"}]}},
         {"id":"item-2","name":"Note","notes":"secret note"}]
        """
        let (dir, tool, _) = try makeFakeTool(body: """
        case "$1" in
          status) printf '%s' '{"status":"locked","userEmail":"a@example.com"}' ;;
          list) printf '%s\\n' '\(list)' ;;
          get) if [ "$2" = "totp" ]; then printf '%s\\n' '654321'; else printf '%s\\n' '{"id":"item-1","name":"GitHub","notes":"hello","login":{"username":"u","password":"p","uris":[{"uri":"https://github.com"}]}}'; fi ;;
        esac
        """)
        defer { try? FileManager.default.removeItem(at: dir) }

        let opened = OpenedURLs()
        let vault = BitwardenVault(persistCache: false, session: "s")
        let service = BitwardenService(
            vault: vault,
            environment: [:],
            resolveTool: { tool },
            openURL: { url in
                await opened.append(url)
                return true
            }
        )
        let host = RecordingBitwardenHost()
        let status = await service.capabilityStatus()
        XCTAssertEqual(status["state"]?.stringValue, "ok")
        let listResult = try await service.capabilityList(params: .object(["query": .string("github")]))
        let items: [JSONValue] = listResult["items"]?.arrayValue ?? []
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?["id"]?.stringValue, "bw:item-1")
        XCTAssertEqual(items.first?["secretKind"]?.stringValue, "password")
        XCTAssertEqual(items.first?["copyable"]?.arrayValue?.compactMap(\.stringValue), ["password", "username", "totp"])

        let getResult = try await service.capabilityGet(params: .object([
            "id": .string("bw:item-1"), "field": .string("password"),
        ]))
        XCTAssertEqual(getResult["value"]?.stringValue, "p")
        let totp = try await service.capabilityTOTP(params: .object(["id": .string("bw:item-1")]))
        XCTAssertEqual(totp["code"]?.stringValue, "654321")
        let expires = totp["expiresIn"]?.intValue ?? 0
        XCTAssertTrue((1...30).contains(expires))
        let open = try await service.capabilityOpen(params: .object(["id": .string("bw:item-1")]))
        XCTAssertEqual(open["ok"]?.boolValue, true)
        let urls = await opened.values
        XCTAssertEqual(urls, ["https://github.com"])
        let unlock = await service.capabilityUnlock(host: host)
        XCTAssertEqual(unlock["state"]?.stringValue, "ok")
    }

    func testErrorRowAndExpiredSessionRow() async throws {
        let (errorDir, errorTool, _) = try makeFakeTool(body: "echo 'network down' >&2; exit 1")
        defer { try? FileManager.default.removeItem(at: errorDir) }
        let errorHost = RecordingBitwardenHost()
        let errorService = BitwardenService(
            vault: BitwardenVault(persistCache: false, session: "s"),
            environment: [:],
            resolveTool: { errorTool }
        )
        let errorRows = await search(errorService, host: errorHost)
        XCTAssertEqual(errorRows.map(\.id), ["error"])
        XCTAssertEqual(errorRows.first?.title, "Bitwarden error")
        XCTAssertEqual(errorRows.first?.subtitle, "network down")
        XCTAssertEqual(errorRows.first?.icon, .symbol("exclamationmark.triangle"))
        XCTAssertEqual(errorRows.first?.actions.map(\.id), ["retry"])
        XCTAssertEqual(errorRows.first?.actions.first?.title, "Retry")

        let (expiredDir, expiredTool, _) = try makeFakeTool(body: "echo 'Invalid session.' >&2; exit 1")
        defer { try? FileManager.default.removeItem(at: expiredDir) }
        let expiredVault = BitwardenVault(persistCache: false, session: "s")
        let expiredService = BitwardenService(
            vault: expiredVault,
            environment: [:],
            resolveTool: { expiredTool }
        )
        let expiredHost = RecordingBitwardenHost()
        let expiredRows = await search(expiredService, host: expiredHost)
        XCTAssertEqual(expiredRows.map(\.id), ["unlock"])
        XCTAssertEqual(expiredRows.first?.subtitle, "Session expired — unlock again · master password is never stored")
        let sessionAfter = await expiredVault.currentSession()
        XCTAssertNil(sessionAfter)
    }

    func testMissingToolCapabilityStatus() async {
        let service = BitwardenService(
            vault: BitwardenVault(persistCache: false),
            environment: [:],
            resolveTool: { nil }
        )
        let status = await service.capabilityStatus()
        XCTAssertEqual(status["state"]?.stringValue, "missing")
    }
}

private actor OpenedURLs {
    private(set) var values: [String] = []
    func append(_ url: String) { values.append(url) }
}
