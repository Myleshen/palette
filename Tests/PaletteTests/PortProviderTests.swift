import Foundation
import XCTest
import PaletteCore
import PalettePlatform
@testable import PaletteProviders

private actor PortTestBridge: HostBridge {
    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? { nil }
    func notify(_ message: String) async {}
    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}
}

final class PortProviderTests: XCTestCase {
    private let lsof = """
    p123
    cnode
    Lmyles
    n127.0.0.1:3000
    """

    func testParsePSOutputPreservesArgumentsSpacesAndUnicode() {
        let output = """
          101 /Users/me/My App/bin/node server.js --port 3000
         202 /opt/über/bin/python3 -m http.server 8000
        """

        let parsed = PortProvider.parsePS(output)

        XCTAssertEqual(parsed[101], "/Users/me/My App/bin/node server.js --port 3000")
        XCTAssertEqual(parsed[202], "/opt/über/bin/python3 -m http.server 8000")
        XCTAssertNil(parsed[999])
    }

    func testItemShowsFullCommandLineAndExecutablePath() async throws {
        let provider = await makeProvider(
            lsof: lsof,
            cwd: "p123\nn/Users/me/My Project\n",
            commands: "  123 /Users/me/My App/bin/node server.js --port 3000\n",
            executables: "  123 /Users/me/My App/bin/node\n"
        )

        let items = try await provider.search(SearchRequest(text: ""))

        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.title, "localhost:3000")
        XCTAssertEqual(item.subtitle, "myles · node · /Users/me/My Project")
        XCTAssertEqual(item.actions.map(\.id), [
            "open", "copy-port", "copy-pid", "kill-term", "kill-force", "reveal", "term-here",
        ])
        guard case .text(let preview)? = item.preview else {
            return XCTFail("expected a text preview")
        }
        XCTAssertTrue(preview.contains("Command: /Users/me/My App/bin/node server.js --port 3000"))
        XCTAssertTrue(preview.contains("Executable: /Users/me/My App/bin/node"))
        XCTAssertTrue(preview.contains("PID: 123 · User: myles"))
        XCTAssertTrue(preview.contains("CWD: /Users/me/My Project"))
    }

    func testSearchMatchesArgumentsAndExecutablePath() async throws {
        let provider = await makeProvider(
            lsof: lsof,
            cwd: "p123\nn/Users/me/My Project\n",
            commands: "  123 /Users/me/My App/bin/node server.js --port 3000\n",
            executables: "  123 /Users/me/My App/bin/node\n"
        )

        let byArgument = try await provider.search(SearchRequest(text: "server.js --port 3000"))
        let byPath = try await provider.search(SearchRequest(text: "My App/bin/node"))
        let missing = try await provider.search(SearchRequest(text: "zzzz"))

        XCTAssertEqual(byArgument.map(\.title), ["localhost:3000"])
        XCTAssertEqual(byPath.map(\.title), ["localhost:3000"])
        XCTAssertTrue(missing.isEmpty)
    }

    func testProcessDisappearingBetweenLsofAndPSFallsBackToLsofName() async throws {
        let provider = await makeProvider(
            lsof: """
            p202
            cpython3
            Lmyles
            n127.0.0.1:8000
            p101
            cnode
            Lmyles
            n127.0.0.1:3000
            """,
            cwd: "p101\nn/Users/me/Project\n",
            commands: "  101 /usr/local/bin/node index.js\n",
            executables: "  101 /usr/local/bin/node\n"
        )

        let items = try await provider.search(SearchRequest(text: ""))

        XCTAssertEqual(items.map(\.title), ["localhost:3000", "localhost:8000"])
        let fallback = try XCTUnwrap(items.last)
        XCTAssertEqual(fallback.subtitle, "myles · python3")
        guard case .text(let preview)? = fallback.preview else {
            return XCTFail("expected a text preview")
        }
        XCTAssertTrue(preview.contains("Command: python3"))
        XCTAssertTrue(preview.contains("Executable: python3"))
    }

    func testPSFailureStillReturnsItems() async throws {
        let provider = await makeProvider(
            lsof: lsof,
            cwd: "p123\nn/Users/me/Project\n",
            commands: "",
            executables: "",
            failPS: true
        )

        let items = try await provider.search(SearchRequest(text: ""))

        XCTAssertEqual(items.map(\.title), ["localhost:3000"])
        XCTAssertEqual(items.first?.subtitle, "myles · node · /Users/me/Project")
    }

    // MARK: - Helpers

    private func makeProvider(
        lsof: String,
        cwd: String,
        commands: String,
        executables: String,
        failPS: Bool = false
    ) async -> PortProvider {
        let launcher = await MainActor.run { LauncherService() }
        return PortProvider(
            launcher: launcher,
            bridge: PortTestBridge(),
            run: { args, _, _ in
                if args.first == "/usr/sbin/lsof" {
                    let output = args.contains("-d") ? cwd : lsof
                    return ProcessResult(status: 0, stdout: Data(output.utf8), stderr: Data())
                }
                if failPS {
                    throw ProviderError.failed("ps failed")
                }
                let output = args.contains("pid=,command=") ? commands : executables
                return ProcessResult(status: 0, stdout: Data(output.utf8), stderr: Data())
            }
        )
    }
}
