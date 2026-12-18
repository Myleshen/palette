import XCTest
import Foundation
import PaletteCore
import PalettePlatform
@testable import PaletteProviders

final class DockerProviderTests: XCTestCase {
    func testLogsCommandQuotesTheContainerName() {
        let command = DockerProvider.logsCommand(docker: "/opt/homebrew/bin/docker", name: "web; rm -rf ~")
        XCTAssertEqual(command, "'/opt/homebrew/bin/docker' logs -f 'web; rm -rf ~'")
        XCTAssertFalse(command.contains("logs -f web;"), "the name must not escape its quotes")
    }

    private func makeFakeDocker() throws -> (
        script: URL, counter: URL, output: URL, slow: URL, release: URL, dir: URL
    ) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-docker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let counter = dir.appendingPathComponent("calls")
        let output = dir.appendingPathComponent("output")
        let slow = dir.appendingPathComponent("slow")
        let release = dir.appendingPathComponent("release")
        let script = dir.appendingPathComponent("docker")
        try """
        #!/bin/sh
        echo x >> "\(counter.path)"
        if [ "$1" = "ps" ]; then
          if [ -f "\(slow.path)" ]; then
            while [ ! -f "\(release.path)" ]; do sleep 0.02; done
          fi
          cat "\(output.path)"
          exit 0
        fi
        exit 0
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (script, counter, output, slow, release, dir)
    }

    private static func callCount(_ counter: URL) throws -> Int {
        guard FileManager.default.fileExists(atPath: counter.path) else { return 0 }
        return try String(contentsOf: counter, encoding: .utf8).split(separator: "\n").count
    }

    func testStaleListingServesImmediatelyRefreshesOnceAndInvalidates() async throws {
        let clock = StaleTestClock()
        let fake = try makeFakeDocker()
        defer { try? FileManager.default.removeItem(at: fake.dir) }
        let scriptPath = fake.script.path
        let counter = fake.counter
        try "web\trunning\tnginx\tUp 1 minute\n".write(to: fake.output, atomically: true, encoding: .utf8)
        let provider = await MainActor.run {
            DockerProvider(
                launcher: LauncherService(),
                terminalApp: "kitty",
                resolveTool: { scriptPath },
                now: { clock.now }
            )
        }
        let request = SearchRequest(text: "", limit: 20, isBound: true)

        let first = try await provider.search(request)
        XCTAssertEqual(first.map(\.id), ["docker:web"])
        XCTAssertEqual(try Self.callCount(counter), 1)

        clock.advance(6)
        FileManager.default.createFile(atPath: fake.slow.path, contents: Data())
        try "api\trunning\tnginx\tUp 1 minute\n".write(to: fake.output, atomically: true, encoding: .utf8)
        let stale = try await withThrowingTaskGroup(of: [PaletteItem].self) { group in
            for _ in 0..<4 {
                group.addTask { try await provider.search(request) }
            }
            var all: [[PaletteItem]] = []
            for try await items in group { all.append(items) }
            return all
        }
        XCTAssertEqual(stale.map { $0.map(\.id) }, Array(repeating: ["docker:web"], count: 4))
        // One refresh is waiting on the release file, not one per request.
        await waitUntilEventually { (try? Self.callCount(counter)) == 2 }
        FileManager.default.createFile(atPath: fake.release.path, contents: Data())
        await waitUntilEventually {
            let items = try? await provider.search(request)
            return items?.map(\.id) == ["docker:api"]
        }
        XCTAssertEqual(try Self.callCount(counter), 2)

        // A state-changing action discards the snapshot: the next search waits
        // for a fresh build instead of serving the cached row.
        try "db\texited\tpostgres\tExited\n".write(to: fake.output, atomically: true, encoding: .utf8)
        let item = PaletteItem(id: "docker:web", title: "web", providerID: "docker")
        let action = PaletteAction(id: "stop", title: "Stop web", kind: .custom, value: .text("stop:web"))
        try await provider.activate(item, action: action)
        let after = try await provider.search(request)
        XCTAssertEqual(after.map(\.id), ["docker:db"])
        // ps, refresh ps, `docker stop`, and the invalidated search's ps.
        XCTAssertEqual(try Self.callCount(counter), 4)
    }
}
