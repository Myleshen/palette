import Combine
import Foundation
import XCTest
import PaletteCore
import PalettePlatform
import PaletteRuntime
@testable import PaletteApp

@MainActor
final class LaunchHangsTests: XCTestCase {
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        var isSet: Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func set() {
            lock.lock()
            value = true
            lock.unlock()
        }
    }

    private final class StubProvider: PaletteProvider, @unchecked Sendable {
        let descriptor = ProviderDescriptor(id: "test", name: "Test", trigger: "test", isGlobal: true)

        func search(_ request: SearchRequest) async throws -> [PaletteItem] {
            [PaletteItem(id: "1", title: "Needle", providerID: "test")]
        }
    }

    /// A pending launch maintenance task waits on the gate; the first search's
    /// store reads must finish without waiting behind it.
    func testFirstSearchStoreReadsAreNotBlockedByPendingLaunchMaintenance() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-launch-hangs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = PalettePaths(
            home: root.path,
            configDir: root.appendingPathComponent("config", isDirectory: true),
            stateDir: root.appendingPathComponent("state", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true)
        )
        try paths.createDirectories()
        let store = try PaletteStore(path: paths.databaseFile.path)
        let themeManager = ThemeManager(paths: paths, selection: ThemeSelection(), store: store)
        let controller = SearchController(
            registry: ProviderRegistry(providers: [StubProvider()], prefix: "/", global: ["test"]),
            configuration: PaletteConfig(),
            paths: paths,
            store: store,
            launcher: LauncherService(),
            pasteboard: PasteboardService(),
            themeManager: themeManager,
            clipboardMonitor: nil
        )

        let gate = LaunchMaintenanceGate(delay: .zero, idleFallback: .seconds(3600))
        let maintenanceStarted = Flag()
        let maintenanceTask = Task { @MainActor in
            await gate.waitForLaunchWindow()
            maintenanceStarted.set()
            _ = try? await store.sweepClipboardImages()
            try? await store.vacuumAfterClipboardMigration()
            _ = try? await store.maintain(
                clipboardRetentionDays: 30,
                maxImageBytes: 0,
                askRetentionDays: 30
            )
        }
        for _ in 0..<1_000 where !gate.isWaiting {
            await Task.yield()
        }
        XCTAssertTrue(gate.isWaiting, "maintenance task never reached the gate")

        let notified = expectation(description: "first search notified")
        var notificationCount = 0
        controller.onFirstSearchCompleted = {
            notificationCount += 1
            notified.fulfill()
        }
        let found = expectation(description: "first search results")
        var cancellable: AnyCancellable?
        cancellable = controller.$items.dropFirst().sink { items in
            if items.map(\.stableID) == ["test:1"] { found.fulfill() }
        }
        controller.query = "needle"
        await fulfillment(of: [found, notified], timeout: 2)
        withExtendedLifetime(cancellable) {}
        cancellable = nil

        XCTAssertEqual(controller.items.map(\.stableID), ["test:1"])
        XCTAssertEqual(notificationCount, 1)
        XCTAssertFalse(maintenanceStarted.isSet, "maintenance touched the store before the first search finished")

        gate.markFirstSearchCompleted()
        await maintenanceTask.value
        XCTAssertTrue(maintenanceStarted.isSet, "deferred launch maintenance never ran")
    }

    func testLoginItemPathParsing() {
        let dump = """
        BTM: \\(UUID().uuidString)
            Identifier: 2.com.example.Palette
            URL: /Applications/Palette.app
            Program Arguments: /Applications/Palette.app/Contents/MacOS/Palette
            Identifier: 4.com.apple.other
            URL: /Applications/Other.app
        """
        XCTAssertEqual(
            LoginItemReconciler.recordedPath(in: dump, bundleID: "com.example.Palette"),
            "/Applications/Palette.app"
        )
        XCTAssertNil(LoginItemReconciler.recordedPath(in: dump, bundleID: "com.example.Missing"))
        let nullURL = "Identifier: 2.com.example.Palette\n    URL: (null)\n"
        XCTAssertNil(LoginItemReconciler.recordedPath(in: nullURL, bundleID: "com.example.Palette"))
    }

    /// The launch and prompt paths must never call the blocking `runModal()`.
    func testLaunchPathAndFirstRunPromptsUseNoBlockingModal() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("Sources/PaletteApp/AppDelegate.swift"),
            encoding: .utf8
        )
        let launchStart = try XCTUnwrap(source.range(of: "func applicationDidFinishLaunching"))
        let launchEnd = try XCTUnwrap(source.range(of: "private func runScriptIfRequested"))
        let launch = source[launchStart.lowerBound..<launchEnd.lowerBound]
        XCTAssertFalse(launch.contains("runModal"), "launch must not block the main actor in a modal")
        XCTAssertFalse(launch.contains("registerLoginItemOnFirstLaunch"))

        let promptsStart = try XCTUnwrap(source.range(of: "// MARK: - First-run prompts"))
        let promptsEnd = try XCTUnwrap(source.range(of: "private func retireLegacySeededNeofProvider"))
        let prompts = source[promptsStart.lowerBound..<promptsEnd.lowerBound]
        XCTAssertFalse(prompts.contains("runModal"), "first-run prompts must attach as sheets, not runModal")
        XCTAssertTrue(prompts.contains("beginSheetModal(for:"))
    }
}
