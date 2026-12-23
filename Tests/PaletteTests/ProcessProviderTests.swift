import Foundation
import PaletteCore
import PalettePlatform
import XCTest
@testable import PaletteProviders

final class ProcessProviderTests: XCTestCase {
    private let psOutput = """
      101  12.5  1.2 /Applications/My App.app/Contents/MacOS/My App
      202   0.3  0.4 /opt/über/bin/python3
       77  50.0  8.0 /usr/bin/node
      0   0.0  0.0 kernel_task
         bad line

    """

    private let argsOutput = """
      101 /Applications/My App.app/Contents/MacOS/My App --port 3000
      202 /opt/über/bin/python3 -m http.server 8000
       77 /usr/bin/node server.js --watch
    """

    func testParsePSKeepsCommandSpacesAndDropsInvalidLines() {
        let parsed = ProcessProvider.parsePS(psOutput)
        XCTAssertEqual(parsed.map(\.pid), [101, 202, 77])
        XCTAssertEqual(parsed[0].cpu, 12.5)
        XCTAssertEqual(parsed[0].mem, 1.2)
        XCTAssertEqual(parsed[0].command, "/Applications/My App.app/Contents/MacOS/My App")
        XCTAssertEqual(parsed[0].name, "My App")
        XCTAssertEqual(parsed[1].command, "/opt/über/bin/python3")
        XCTAssertEqual(parsed[1].name, "python3")
    }

    func testParseArgumentsSplitsOnlyTheLeadingPID() {
        let parsed = ProcessProvider.parseArguments(argsOutput)
        XCTAssertEqual(parsed[101], "/Applications/My App.app/Contents/MacOS/My App --port 3000")
        XCTAssertEqual(parsed[77], "/usr/bin/node server.js --watch")
        XCTAssertNil(parsed[999])
    }

    func testEmptyQuerySortsByCPUAndQueryMatchesNameArgsAndPID() {
        var processes = ProcessProvider.parsePS(psOutput)
        let args = ProcessProvider.parseArguments(argsOutput)
        for index in processes.indices {
            if let value = args[processes[index].pid] { processes[index].arguments = value }
        }

        XCTAssertEqual(ProcessProvider.match(processes, query: "").map(\.pid), [77, 101, 202])
        XCTAssertEqual(ProcessProvider.match(processes, query: "python").map(\.pid), [202])
        XCTAssertEqual(ProcessProvider.match(processes, query: "server.js --watch").map(\.pid), [77])
        XCTAssertEqual(ProcessProvider.match(processes, query: "My App").map(\.pid), [101])

        // An exact PID query beats every fuzzy match on arguments.
        XCTAssertEqual(ProcessProvider.match(processes, query: "202").first?.pid, 202)
        XCTAssertTrue(ProcessProvider.match(processes, query: "zzzz-nothing").isEmpty)
    }

    func testSafetyReasonProtectsSystemOwnAndParentProcesses() {
        XCTAssertNotNil(ProcessProvider.safetyReason(pid: 1, ownPID: 500, parentPID: 400))
        XCTAssertNotNil(ProcessProvider.safetyReason(pid: 0, ownPID: 500, parentPID: 400))
        XCTAssertNotNil(ProcessProvider.safetyReason(pid: 500, ownPID: 500, parentPID: 400))
        XCTAssertNotNil(ProcessProvider.safetyReason(pid: 400, ownPID: 500, parentPID: 400))
        XCTAssertNotNil(ProcessProvider.safetyReason(pid: 33, ownPID: 500, parentPID: 400, name: "kernel_task"))
        XCTAssertNotNil(ProcessProvider.safetyReason(pid: 2, ownPID: 500, parentPID: 400, name: "launchd"))
        XCTAssertNil(ProcessProvider.safetyReason(pid: 33, ownPID: 500, parentPID: 400, name: "node"))
    }

    func testSearchBuildsRowsWithPIDCPUAndActions() async throws {
        let provider = try await makeProvider(confirm: nil)
        let items = try await provider.search(SearchRequest(text: "node", limit: 20, isBound: true))
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.id, "ps:77")
        XCTAssertEqual(item.title, "node")
        XCTAssertTrue(item.subtitle?.contains("PID 77") == true)
        XCTAssertTrue(item.subtitle?.contains("50.0% CPU") == true)
        XCTAssertTrue(item.subtitle?.contains("server.js --watch") == true)
        XCTAssertEqual(item.actions.map(\.id), ["kill-term", "kill-force", "copy-pid", "copy-command"])
        XCTAssertEqual(item.actions[2].value.text, "77")
    }

    func testSearchReportsFailureVisibly() async throws {
        let recorder = UtilityCommandRecorder { _ in
            throw ProviderError.failed("ps exploded")
        }
        let bridge = UtilityBridge()
        let launcher = await MainActor.run { LauncherService() }
        let provider = ProcessProvider(
            bridge: bridge,
            run: { args, _, _ in try await recorder.run(args) },
            ownPID: { 500 },
            parentPID: { 400 }
        )
        _ = launcher
        let items = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertEqual(items.map(\.id), ["ps-error"])
        XCTAssertTrue(items.first?.title.contains("Could not list processes") == true)
        XCTAssertTrue(items.first?.subtitle?.contains("ps exploded") == true)
    }

    func testActivateConfirmsBeforeKillingAndProtectsOwnPID() async throws {
        let recorder = UtilityCommandRecorder()
        let bridge = UtilityBridge(confirmAnswer: nil)
        let provider = ProcessProvider(
            bridge: bridge,
            run: { args, _, _ in try await recorder.run(args) },
            ownPID: { 500 },
            parentPID: { 400 }
        )
        let item = PaletteItem(id: "ps:77", title: "node", providerID: "ps")

        // Cancelled confirmation sends no signal and no notification.
        try await provider.activate(item, action: PaletteAction(id: "kill-term", title: "Terminate", kind: .custom, value: .object(["pid": "77", "name": "node"])))
        let cancelled = await bridge.notifications()
        XCTAssertTrue(cancelled.isEmpty)

        // Own PID is refused before any prompt.
        await bridge.setConfirmAnswer("true")
        try await provider.activate(item, action: PaletteAction(id: "kill-force", title: "Force", kind: .custom, value: .object(["pid": "500", "name": "Palette"])))
        let prompts = await bridge.promptTitles()
        XCTAssertEqual(prompts.count, 1, "only the first action reached the confirm prompt")
        let guardMessages = await bridge.notifications()
        XCTAssertEqual(guardMessages, ["Palette cannot stop its own process"])
    }

    func testActivateSendsSIGTERMToRealChildProcess() async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let pid = Int(child.processIdentifier)

        let bridge = UtilityBridge(confirmAnswer: "true")
        let provider = ProcessProvider(
            bridge: bridge,
            ownPID: { 999_999 },
            parentPID: { 999_998 }
        )
        let item = PaletteItem(id: "ps:\(pid)", title: "sleep", providerID: "ps")
        try await provider.activate(item, action: PaletteAction(id: "kill-term", title: "Terminate", kind: .custom, value: .object(["pid": "\(pid)", "name": "sleep"])))
        child.waitUntilExit()

        XCTAssertEqual(child.terminationReason, .uncaughtSignal)
        let messages = await bridge.notifications()
        XCTAssertEqual(messages, ["Sent SIGTERM to PID \(pid)"])
        let prompts = await bridge.promptTitles()
        XCTAssertTrue(prompts.first?.contains("Send SIGTERM to sleep (PID \(pid))") == true)
    }

    func testActivateReportsMissingProcess() async throws {
        let bridge = UtilityBridge(confirmAnswer: "true")
        let provider = ProcessProvider(bridge: bridge, ownPID: { 999_999 }, parentPID: { 999_998 })
        let missing = 999_997
        let item = PaletteItem(id: "ps:\(missing)", title: "ghost", providerID: "ps")
        try await provider.activate(item, action: PaletteAction(id: "kill-term", title: "Terminate", kind: .custom, value: .object(["pid": "\(missing)", "name": "ghost"])))
        let messages = await bridge.notifications()
        XCTAssertEqual(messages.count, 1)
        XCTAssertTrue(messages[0].hasPrefix("Could not signal PID \(missing):"), messages[0])
    }

    private func makeProvider(confirm: String?) async throws -> ProcessProvider {
        let recorder = UtilityCommandRecorder { args in
            if args.contains("pid=,pcpu=,pmem=,comm=") { return utilityResult(stdout: self.psOutput) }
            return utilityResult(stdout: self.argsOutput)
        }
        return ProcessProvider(
            bridge: UtilityBridge(confirmAnswer: confirm),
            run: { args, _, _ in try await recorder.run(args) },
            ownPID: { 500 },
            parentPID: { 400 }
        )
    }
}
