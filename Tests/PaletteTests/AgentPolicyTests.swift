import XCTest
import Foundation
import Darwin
import PaletteCore

private final class ApprovalRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [AgentConsentRequest] = []
    private var _decision: AgentApprovalDecision

    init(decision: AgentApprovalDecision) {
        self._decision = decision
    }

    var requests: [AgentConsentRequest] {
        lock.lock()
        defer { lock.unlock() }
        return _requests
    }

    var count: Int { requests.count }

    func approve(_ request: AgentConsentRequest) async -> AgentApprovalDecision {
        lock.lock()
        _requests.append(request)
        let decision = _decision
        lock.unlock()
        return decision
    }
}

final class AgentPolicyTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-agent-policy-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func fileMode(_ url: URL) -> Int {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return -1 }
        return Int(info.st_mode & 0o777)
    }

    // MARK: Capabilities and status

    func testReadOnlyCapabilitiesAuthorizeWithoutPromptAndStoreDoesNotAudit() async throws {
        let store = AgentPolicyStore(directory: try makeTempDirectory())
        let recorder = ApprovalRecorder(decision: .denyAlways)

        XCTAssertEqual(AgentCapability.allCases.count, 9)
        XCTAssertEqual(AgentCapability.snippetsRead.rawValue, "snippets.read")
        XCTAssertEqual(AgentCapability.cronRun.rawValue, "cron.run")
        XCTAssertTrue(AgentCapability.cronRead.isReadOnly)
        XCTAssertFalse(AgentCapability.cronRun.isReadOnly)
        XCTAssertFalse(AgentCapability.cronWrite.isReadOnly)
        XCTAssertTrue(AgentCapability.allCases.allSatisfy { !$0.summary.isEmpty })

        let result = await store.authorize(
            capability: .snippetsRead,
            clientName: "agent-cli",
            clientVersion: "1.0",
            method: "snippets.list",
            summary: "summary",
            approve: recorder.approve
        )
        XCTAssertEqual(result, AgentAuthorization(capability: .snippetsRead, decision: .read, isAllowed: true))
        XCTAssertEqual(recorder.count, 0)
        XCTAssertTrue(store.policySnapshot().allowed.isEmpty)
        XCTAssertTrue(store.auditEntries().isEmpty)

        let statuses = store.status()
        XCTAssertEqual(statuses.map(\.capability), AgentCapability.allCases)
        XCTAssertEqual(statuses.first(where: { $0.capability == .snippetsRead })?.status, "read")
        XCTAssertEqual(statuses.first(where: { $0.capability == .snippetsWrite })?.status, "ask")
        XCTAssertTrue(statuses.allSatisfy { $0.readOnly == $0.capability.isReadOnly })
    }

    func testDenyAllOverridesReadOnlyAuthorization() async throws {
        let store = AgentPolicyStore(directory: try makeTempDirectory())
        try store.deny(.bookmarksRead)
        let recorder = ApprovalRecorder(decision: .allowAlways)

        let result = await store.authorize(
            capability: .bookmarksRead,
            clientName: "agent-cli",
            clientVersion: "1.0",
            method: "bookmarks.list",
            summary: "summary",
            approve: recorder.approve
        )
        XCTAssertEqual(result.decision, .deniedPersisted)
        XCTAssertFalse(result.isAllowed)
        XCTAssertEqual(recorder.count, 0)

        let status = store.status().first(where: { $0.capability == .bookmarksRead })
        XCTAssertEqual(status?.readOnly, true)
        XCTAssertEqual(status?.status, "denied")
    }

    // MARK: Prompt decisions

    func testPromptDecisionsAndPersistence() async throws {
        let store = AgentPolicyStore(directory: try makeTempDirectory())

        // allowOnce: allowed, not persisted, prompts again next time.
        let onceRecorder = ApprovalRecorder(decision: .allowOnce)
        let once = await store.authorize(
            capability: .snippetsWrite,
            clientName: "agent-cli",
            clientVersion: "2.0",
            method: "snippets.save",
            summary: "Create snippet",
            approve: onceRecorder.approve
        )
        XCTAssertEqual(once.decision, .approvedOnce)
        XCTAssertTrue(once.isAllowed)
        XCTAssertEqual(onceRecorder.count, 1)
        let request = try XCTUnwrap(onceRecorder.requests.first)
        XCTAssertEqual(request, AgentConsentRequest(
            capability: .snippetsWrite,
            method: "snippets.save",
            clientName: "agent-cli",
            clientVersion: "2.0",
            summary: "Create snippet"
        ))
        XCTAssertFalse(store.policySnapshot().allowed.contains(.snippetsWrite))
        _ = await store.authorize(
            capability: .snippetsWrite,
            clientName: "agent-cli",
            clientVersion: "2.0",
            method: "snippets.save",
            summary: "Create snippet",
            approve: onceRecorder.approve
        )
        XCTAssertEqual(onceRecorder.count, 2)

        // allowAlways: persists; subsequent calls are granted without prompting.
        let alwaysRecorder = ApprovalRecorder(decision: .allowAlways)
        let always = await store.authorize(
            capability: .bookmarksWrite,
            clientName: "agent-cli",
            clientVersion: "2.0",
            method: "bookmarks.add",
            summary: "Add bookmark",
            approve: alwaysRecorder.approve
        )
        XCTAssertEqual(always.decision, .approvedAlways)
        XCTAssertTrue(always.isAllowed)
        XCTAssertTrue(store.policySnapshot().allowed.contains(.bookmarksWrite))
        let granted = await store.authorize(
            capability: .bookmarksWrite,
            clientName: "agent-cli",
            clientVersion: "2.0",
            method: "bookmarks.add",
            summary: "Add bookmark",
            approve: alwaysRecorder.approve
        )
        XCTAssertEqual(granted.decision, .granted)
        XCTAssertTrue(granted.isAllowed)
        XCTAssertEqual(alwaysRecorder.count, 1)
        XCTAssertEqual(store.status().first(where: { $0.capability == .bookmarksWrite })?.status, "allowed")

        // deny: denied once, not persisted.
        let denyRecorder = ApprovalRecorder(decision: .deny)
        let denied = await store.authorize(
            capability: .webappsWrite,
            clientName: "agent-cli",
            clientVersion: "2.0",
            method: "webapps.add",
            summary: "Add web app",
            approve: denyRecorder.approve
        )
        XCTAssertEqual(denied.decision, .denied)
        XCTAssertFalse(denied.isAllowed)
        XCTAssertTrue(store.policySnapshot().denied.isEmpty)
        _ = await store.authorize(
            capability: .webappsWrite,
            clientName: "agent-cli",
            clientVersion: "2.0",
            method: "webapps.add",
            summary: "Add web app",
            approve: denyRecorder.approve
        )
        XCTAssertEqual(denyRecorder.count, 2)

        // denyAlways: persists; subsequent calls stay denied without prompting.
        let denyAlwaysRecorder = ApprovalRecorder(decision: .denyAlways)
        let deniedAlways = await store.authorize(
            capability: .cronRun,
            clientName: "agent-cli",
            clientVersion: "2.0",
            method: "cron.run",
            summary: "Run script",
            approve: denyAlwaysRecorder.approve
        )
        XCTAssertEqual(deniedAlways.decision, .deniedPersisted)
        XCTAssertFalse(deniedAlways.isAllowed)
        XCTAssertTrue(store.policySnapshot().denied.contains(.cronRun))
        let persisted = await store.authorize(
            capability: .cronRun,
            clientName: "agent-cli",
            clientVersion: "2.0",
            method: "cron.run",
            summary: "Run script",
            approve: denyAlwaysRecorder.approve
        )
        XCTAssertEqual(persisted.decision, .deniedPersisted)
        XCTAssertFalse(persisted.isAllowed)
        XCTAssertEqual(denyAlwaysRecorder.count, 1)
    }

    // MARK: Policy persistence

    func testAllowDenyRevokeMoveSetsAndPersistSorted() throws {
        let directory = try makeTempDirectory()
        let store = AgentPolicyStore(directory: directory)
        XCTAssertEqual(store.policyFileURL, directory.appendingPathComponent("agent-policy.json"))
        XCTAssertEqual(store.auditFileURL, directory.appendingPathComponent("agent-audit.jsonl"))

        try store.allow(.snippetsWrite)
        try store.allow(.bookmarksRead)
        try store.allow(.cronWrite)
        try store.deny(.cronWrite)
        try store.allow(.webappsWrite)
        try store.deny(.webappsWrite)
        try store.revoke(.webappsWrite)
        try store.deny(.cronRun)
        try store.revoke(.cronRun)
        try store.allow(.cronWrite)

        let snapshot = store.policySnapshot()
        XCTAssertEqual(snapshot.allowed, [.snippetsWrite, .bookmarksRead, .cronWrite])
        XCTAssertEqual(snapshot.denied, [])

        let data = try Data(contentsOf: store.policyFileURL)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [String]])
        XCTAssertEqual(object["allowed"], ["bookmarks.read", "cron.write", "snippets.write"])
        XCTAssertEqual(object["denied"], [])

        // Reopening the store reads persisted policy.
        let reopened = AgentPolicyStore(directory: directory)
        XCTAssertEqual(reopened.policySnapshot().allowed, snapshot.allowed)
        XCTAssertEqual(reopened.status().first(where: { $0.capability == .snippetsWrite })?.status, "allowed")
        XCTAssertEqual(reopened.status().first(where: { $0.capability == .snippetsRead })?.status, "read")
    }

    func testCorruptPolicyFailsClosed() async throws {
        let directory = try makeTempDirectory()
        let store = AgentPolicyStore(directory: directory)
        try Data("{not valid json".utf8).write(to: store.policyFileURL)

        let snapshot = store.policySnapshot()
        XCTAssertTrue(snapshot.allowed.isEmpty)
        XCTAssertTrue(snapshot.denied.isEmpty)
        XCTAssertEqual(store.status().first(where: { $0.capability == .snippetsWrite })?.status, "ask")

        let recorder = ApprovalRecorder(decision: .allowOnce)
        let result = await store.authorize(
            capability: .snippetsWrite,
            clientName: "agent-cli",
            clientVersion: "1.0",
            method: "snippets.save",
            summary: "Save",
            approve: recorder.approve
        )
        XCTAssertEqual(result.decision, .approvedOnce)
        XCTAssertEqual(recorder.count, 1)

        // Wrong-shape JSON also fails closed.
        try Data(#"{"allowed":"snippets.write","denied":[]}"#.utf8).write(to: store.policyFileURL)
        XCTAssertTrue(store.policySnapshot().allowed.isEmpty)
    }

    // MARK: Permissions

    func testDirectoryAndFilePermissions() throws {
        let directory = try makeTempDirectory()
        let store = AgentPolicyStore(directory: directory)
        XCTAssertEqual(fileMode(directory), 0o700)

        try store.allow(.snippetsWrite)
        XCTAssertEqual(fileMode(store.policyFileURL), 0o600)
        XCTAssertEqual(fileMode(directory), 0o700)

        store.appendAudit(
            clientName: "agent-cli",
            clientVersion: "1.0",
            method: "snippets.save",
            capability: .snippetsWrite,
            decision: "approvedOnce",
            outcome: "ok"
        )
        XCTAssertEqual(fileMode(store.auditFileURL), 0o600)
        XCTAssertEqual(fileMode(directory), 0o700)

        // An existing looser directory is tightened on init.
        let existing = try makeTempDirectory()
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        _ = chmod(existing.path, 0o755)
        _ = AgentPolicyStore(directory: existing)
        XCTAssertEqual(fileMode(existing), 0o700)
    }

    // MARK: Audit

    func testAuditEntryFormatAndLimitAndCorruptLines() throws {
        let directory = try makeTempDirectory()
        let store = AgentPolicyStore(directory: directory)
        XCTAssertTrue(store.auditEntries().isEmpty)
        XCTAssertTrue(store.auditEntries(limit: 5).isEmpty)

        store.appendAudit(
            clientName: "agent-cli",
            clientVersion: "1.0",
            method: "snippets.list",
            capability: .snippetsRead,
            decision: "read",
            outcome: "ok",
            target: "snippet"
        )
        store.appendAudit(
            clientName: "agent-cli",
            clientVersion: "1.0",
            method: "snippets.save",
            capability: .snippetsWrite,
            decision: "approvedOnce",
            outcome: "ok"
        )
        store.appendAudit(
            clientName: "agent-cli",
            clientVersion: "1.0",
            method: "snippets.delete",
            capability: .snippetsWrite,
            decision: "denied",
            outcome: "denied",
            target: "0-Title",
            error: "Not allowed"
        )

        var entries = store.auditEntries()
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries[0].method, "snippets.list")
        XCTAssertEqual(entries[0].capability, "snippets.read")
        XCTAssertEqual(entries[0].target, "snippet")
        XCTAssertNil(entries[0].error)
        XCTAssertEqual(entries[2].capability, "snippets.write")
        XCTAssertEqual(entries[2].outcome, "denied")
        XCTAssertEqual(entries[2].error, "Not allowed")
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        XCTAssertNotNil(formatter.date(from: entries[0].timestamp))

        XCTAssertEqual(store.auditEntries(limit: 2).map(\.method), ["snippets.save", "snippets.delete"])
        XCTAssertEqual(store.auditEntries(limit: 10).count, 3)
        XCTAssertTrue(store.auditEntries(limit: 0).isEmpty)
        XCTAssertTrue(store.auditEntries(limit: -3).isEmpty)

        // Each line is compact sorted-key JSON.
        let raw = try String(contentsOf: store.auditFileURL, encoding: .utf8)
        let lines = raw.split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        let firstLine = String(lines[0])
        XCTAssertTrue(firstLine.hasPrefix("{\"capability\":"))
        XCTAssertFalse(firstLine.contains("\n"))

        // Corrupt lines are skipped.
        try (raw + "not json\n" + "{\"partial\":true}\n").write(to: store.auditFileURL, atomically: true, encoding: .utf8)
        entries = store.auditEntries()
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(store.auditEntries(limit: 1).map(\.method), ["snippets.delete"])
    }

    func testAuditRotationKeepsTwoFiles() throws {
        let directory = try makeTempDirectory()
        let store = AgentPolicyStore(directory: directory)
        let sampleLine = #"{"timestamp":"2026-01-01T00:00:00.000Z","clientName":"bulk","clientVersion":"1.0","method":"m","decision":"read","outcome":"ok"}"# + "\n"
        let repeatCount = (1_048_576 / sampleLine.utf8.count) + 2
        let bulk = String(repeating: sampleLine, count: repeatCount)
        XCTAssertGreaterThan(bulk.utf8.count, 1_048_576)

        try bulk.write(to: store.auditFileURL, atomically: true, encoding: .utf8)
        _ = chmod(store.auditFileURL.path, 0o600)
        store.appendAudit(
            clientName: "agent-cli",
            clientVersion: "1.0",
            method: "snippets.list",
            capability: .snippetsRead,
            decision: "read",
            outcome: "ok"
        )

        let rotatedURL = directory.appendingPathComponent("agent-audit.jsonl.1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: rotatedURL.path))
        XCTAssertEqual(fileMode(rotatedURL), 0o600)
        XCTAssertEqual(fileMode(store.auditFileURL), 0o600)
        XCTAssertEqual(store.auditEntries().map(\.method), ["snippets.list"])
        let rotatedSize = try FileManager.default.attributesOfItem(atPath: rotatedURL.path)[.size] as? NSNumber
        XCTAssertEqual(rotatedSize?.intValue, bulk.utf8.count)

        // A second rotation replaces the .1 file; no .2 file appears.
        try bulk.write(to: store.auditFileURL, atomically: true, encoding: .utf8)
        store.appendAudit(
            clientName: "agent-cli",
            clientVersion: "1.0",
            method: "snippets.save",
            capability: .snippetsWrite,
            decision: "approvedAlways",
            outcome: "ok"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: rotatedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: rotatedURL.path + ".2"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("agent-audit.jsonl.2").path))
        XCTAssertEqual(store.auditEntries().map(\.method), ["snippets.save"])
    }

    // MARK: Concurrency

    func testConcurrentAuthorizeAndAuditAreSafe() async throws {
        let directory = try makeTempDirectory()
        let store = AgentPolicyStore(directory: directory)
        let recorder = ApprovalRecorder(decision: .allowAlways)

        let results = await withTaskGroup(of: AgentAuthorization.self) { group in
            for index in 0..<16 {
                group.addTask {
                    await store.authorize(
                        capability: .snippetsWrite,
                        clientName: "client-\(index)",
                        clientVersion: "1.0",
                        method: "snippets.save",
                        summary: "Save",
                        approve: recorder.approve
                    )
                }
            }
            var collected: [AgentAuthorization] = []
            for await result in group {
                collected.append(result)
            }
            return collected
        }

        XCTAssertEqual(results.count, 16)
        XCTAssertTrue(results.allSatisfy(\.isAllowed))
        XCTAssertTrue(results.allSatisfy { [.approvedAlways, .granted].contains($0.decision) })
        XCTAssertTrue(store.policySnapshot().allowed.contains(.snippetsWrite))
        XCTAssertFalse(store.policySnapshot().denied.contains(.snippetsWrite))

        await withTaskGroup(of: Void.self) { group in
            for index in 0..<40 {
                group.addTask {
                    store.appendAudit(
                        clientName: "client-\(index)",
                        clientVersion: "1.0",
                        method: "snippets.save",
                        capability: .snippetsWrite,
                        decision: "approvedAlways",
                        outcome: "ok"
                    )
                }
            }
            await group.waitForAll()
        }
        let entries = store.auditEntries()
        XCTAssertEqual(entries.count, 40)
        XCTAssertEqual(Set(entries.map(\.clientName)).count, 40)
    }
}
