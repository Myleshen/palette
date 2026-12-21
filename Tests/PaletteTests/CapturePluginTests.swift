import XCTest
import Foundation
import PaletteCore
import PaletteRuntime
import PalettePluginSDK
import CapturePluginCore

private final class RecordingCaptureHost: CaptureHost, @unchecked Sendable {
    private let lock = NSLock()
    var state: CaptureHostState?
    var beginResult = true
    var stopResult: String?
    var recognizeResult: String?
    var openResult = true
    private var beginStorage: [(mode: String, annotate: Bool)] = []
    private var stopStorage = 0
    private var recognizeStorage: [Bool] = []
    private var openStorage: [String] = []

    init(state: CaptureHostState? = nil) {
        self.state = state
    }

    var beginCalls: [(mode: String, annotate: Bool)] { lock.withLock { beginStorage } }
    var stopCalls: Int { lock.withLock { stopStorage } }
    var recognizeCalls: [Bool] { lock.withLock { recognizeStorage } }
    var openedPaths: [String] { lock.withLock { openStorage } }

    func captureState() async throws -> CaptureHostState? {
        lock.withLock { state }
    }

    func beginCapture(mode: String, annotate: Bool) async throws -> Bool {
        lock.withLock {
            beginStorage.append((mode, annotate))
            return beginResult
        }
    }

    func stopRecording() async throws -> String? {
        lock.withLock {
            stopStorage += 1
            return stopResult
        }
    }

    func recognizeLastScreenshot(openLink: Bool) async throws -> String? {
        lock.withLock {
            recognizeStorage.append(openLink)
            return recognizeResult
        }
    }

    func openPath(_ path: String) async throws -> Bool {
        lock.withLock {
            openStorage.append(path)
            return openResult
        }
    }
}

private final class CapturePluginBridge: HostBridge, @unchecked Sendable {
    private let lock = NSLock()
    var stateStorage: CaptureHostState
    private var beginStorage: [(mode: String, annotate: Bool)] = []
    private var stopStorage = 0
    private var recognizeStorage: [Bool] = []
    private var openStorage: [String] = []
    private var notifyStorage: [String] = []
    var stopResult: String? = "/tmp/recording.mp4"
    var recognizeResult = "Text copied (4 chars)"

    init(state: CaptureHostState) {
        self.stateStorage = state
    }

    func setState(_ state: CaptureHostState) {
        lock.withLock { stateStorage = state }
    }

    var beginCalls: [(mode: String, annotate: Bool)] { lock.withLock { beginStorage } }
    var stopCalls: Int { lock.withLock { stopStorage } }
    var recognizeCalls: [Bool] { lock.withLock { recognizeStorage } }
    var openedPaths: [String] { lock.withLock { openStorage } }
    var notifications: [String] { lock.withLock { notifyStorage } }

    func prompt(kind: PromptKind, title: String, placeholder: String?) async -> String? { nil }

    func notify(_ message: String) async {
        lock.withLock { notifyStorage.append(message) }
    }

    func copyToClipboard(_ text: String, concealed: Bool, clearAfterMs: Int?) async {}

    func openPath(_ path: String) async -> Bool {
        lock.withLock {
            openStorage.append(path)
            return true
        }
    }

    func captureState() async -> CaptureHostState? {
        lock.withLock { stateStorage }
    }

    func beginCapture(mode: String, annotate: Bool) async -> Bool {
        lock.withLock {
            beginStorage.append((mode, annotate))
            return true
        }
    }

    func stopCaptureRecording() async -> String? {
        lock.withLock {
            stopStorage += 1
            return stopResult
        }
    }

    func recognizeLastScreenshot(openLink: Bool) async -> String? {
        lock.withLock {
            recognizeStorage.append(openLink)
            return recognizeResult
        }
    }
}

final class CapturePluginTests: XCTestCase {
    // MARK: - Fixtures

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-capture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func pluginBinary(named name: String = "CapturePlugin") throws -> URL {
        let root = repoRoot()
        let builds = [".build-m5d", ".build-m5", ".build"]
        let suffixes = [
            "debug/\(name)",
            "arm64-apple-darwin/debug/\(name)",
            "arm64-apple-macosx/debug/\(name)",
            "x86_64-apple-macosx/debug/\(name)",
        ]
        for build in builds {
            for suffix in suffixes {
                let candidate = root.appendingPathComponent("\(build)/\(suffix)")
                if FileManager.default.isExecutableFile(atPath: candidate.path) {
                    return candidate
                }
            }
        }
        throw XCTSkip("\(name) executable not built; run `swift build --product \(name)`")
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

    private func installPlugin(
        id: String,
        binary: URL,
        in root: URL,
        manifest: String? = nil
    ) throws -> URL {
        let bundled = root.appendingPathComponent("bundled", isDirectory: true)
        let directory = bundled.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manifestURL = directory.appendingPathComponent("plugin.toml")
        if let manifest {
            try manifest.write(to: manifestURL, atomically: true, encoding: .utf8)
        } else {
            let source = repoRoot().appendingPathComponent("Resources/Plugins/\(id)/plugin.toml")
            try FileManager.default.copyItem(at: source, to: manifestURL)
        }
        let target = directory.appendingPathComponent("capture-plugin")
        try FileManager.default.copyItem(at: binary, to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        return bundled
    }

    private func makeHost(
        root: URL,
        bundledDirectory: URL,
        bridge: HostBridge,
        consent: @escaping PluginConsentHandler = { _ in .allow }
    ) throws -> PluginHost {
        let paths = try makePaths(root)
        let store = try makeStore(root)
        return PluginHost(
            bundledDirectory: bundledDirectory,
            userDirectory: paths.pluginsDir,
            paths: paths,
            store: store,
            bridge: bridge,
            consent: consent,
            options: PluginHostOptions(
                requestTimeout: .seconds(5),
                handshakeTimeout: .seconds(3),
                idleTimeout: .seconds(60),
                initialRestartDelay: 0.05,
                maxRestartDelay: 0.2
            ),
            hostVersion: "3.0.0-test"
        )
    }

    // MARK: - CaptureCore row/action parity

    func testShotRowsMatchOldProviderParity() throws {
        let root = try makeRoot()
        let last = root.appendingPathComponent("shot-last.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: last)
        let state = CaptureHostState(
            delay: 3,
            hidePalette: true,
            directory: root.path,
            gallery: "all",
            screenshotFormat: "png",
            recording: false,
            elapsedMs: 0,
            lastScreenshotPath: last.path
        )
        let rows = CaptureCore.shotRows(state: state, query: "")
        XCTAssertEqual(rows.map(\.id), [
            "shot:screen", "shot:region", "shot:window",
            "shot:annotate-region", "shot:annotate-screen",
            "shot:ocr-copy", "shot:ocr-open",
        ])
        XCTAssertEqual(rows.map(\.score), [9_000, 8_900, 8_800, 8_700, 8_600, 8_500, 8_400])
        XCTAssertEqual(rows[0].title, "Capture the screen")
        XCTAssertEqual(rows[0].subtitle, "After 3 seconds")
        XCTAssertEqual(rows[0].icon, .symbol("camera.viewfinder"))
        XCTAssertEqual(rows[0].group, "Screenshot")
        XCTAssertEqual(rows[0].actions.map(\.id), ["screen"])
        XCTAssertEqual(rows[0].actions.map(\.title), ["Capture the screen"])
        XCTAssertEqual(rows[0].actions.map(\.kind), ["custom"])
        XCTAssertEqual(rows[0].actions.first?.value, .string("screen"))
        XCTAssertEqual(rows[1].subtitle, "Drag to select")
        XCTAssertEqual(rows[1].actions.first?.value, .string("region"))
        XCTAssertEqual(rows[2].subtitle, "Click a window")
        XCTAssertEqual(rows[2].actions.first?.value, .string("window"))
        XCTAssertEqual(rows[3].subtitle, "Arrow, rectangle, text, crop")
        XCTAssertEqual(rows[3].actions.map(\.id), ["annotate-region"])
        XCTAssertEqual(rows[3].actions.first?.value, .string("annotate:region"))
        XCTAssertEqual(rows[4].actions.first?.value, .string("annotate:screen"))
        XCTAssertEqual(rows[5].title, "Copy Text from Last Screenshot")
        XCTAssertEqual(rows[5].subtitle, "shot-last.png")
        XCTAssertEqual(rows[5].actions.first?.id, "ocr-copy")
        XCTAssertEqual(rows[5].actions.first?.value, .string("ocr-copy"))
        XCTAssertEqual(rows[6].title, "Open Detected Link")
        XCTAssertEqual(rows[6].subtitle, "From shot-last.png")
        XCTAssertEqual(rows[6].actions.first?.id, "ocr-open")
        XCTAssertEqual(rows[6].actions.first?.value, .string("ocr-open"))
        XCTAssertEqual(rows[0].preview, .text(
            "Saves to the configured capture directory and copies to the clipboard, depending on [capture] settings.\n\nAnnotate opens the editor with arrow, rectangle, text and crop tools. Region and window use the system selection UI; press Escape to cancel."
        ))

        let noDelay = CaptureCore.shotRows(
            state: CaptureHostState(delay: 0, lastScreenshotPath: root.appendingPathComponent("missing.png").path),
            query: ""
        )
        XCTAssertEqual(noDelay.first?.subtitle, "All displays")
        XCTAssertEqual(noDelay.count, 5, "a missing last screenshot hides the OCR rows")

        let filtered = CaptureCore.shotRows(state: state, query: "annotate")
        XCTAssertEqual(filtered.map(\.id), ["shot:annotate-region", "shot:annotate-screen"])
        XCTAssertTrue(CaptureCore.shotRows(state: state, query: "zzzznomatch").isEmpty)
    }

    func testRecRowsMatchOldProviderParity() {
        let idle = CaptureCore.recRows(state: CaptureHostState(), query: "")
        XCTAssertEqual(idle.map(\.id), ["rec:start"])
        let start = idle[0]
        XCTAssertEqual(start.title, "Start recording…")
        XCTAssertEqual(start.subtitle, "Audio, display and area")
        XCTAssertEqual(start.icon, .symbol("record.circle"))
        XCTAssertEqual(start.group, "Recording")
        XCTAssertEqual(start.score, 10_000)
        XCTAssertNil(start.badge)
        XCTAssertEqual(start.actions.map(\.id), ["start"])
        XCTAssertEqual(start.actions.map(\.kind), ["custom"])
        XCTAssertEqual(start.actions.first?.value, .string("start"))
        XCTAssertEqual(
            start.preview,
            .text("Asks for audio, microphone, display and area, then records with the system capture engine.\n\nStop with the same shortcut, /rec, or the menu bar.")
        )

        let recording = CaptureCore.recRows(
            state: CaptureHostState(recording: true, elapsedMs: 65_000),
            query: ""
        )
        XCTAssertEqual(recording.map(\.id), ["rec:stop"])
        let stop = recording[0]
        XCTAssertEqual(stop.title, "Stop recording")
        XCTAssertEqual(stop.subtitle, "Recording for 1:05")
        XCTAssertEqual(stop.icon, .symbol("stop.circle.fill"))
        XCTAssertEqual(stop.badge, "REC")
        XCTAssertEqual(stop.score, 10_000)
        XCTAssertEqual(stop.actions.map(\.id), ["stop"])
        XCTAssertEqual(stop.actions.first?.value, .string("stop"))
        XCTAssertEqual(
            stop.preview,
            .text("Stops the recording, converts it when mp4 is configured, and saves it to the capture directory.")
        )
        XCTAssertEqual(CaptureCore.recRows(state: CaptureHostState(recording: true, elapsedMs: 65_000), query: "stop").map(\.id), ["rec:stop"])
        XCTAssertTrue(CaptureCore.recRows(state: CaptureHostState(), query: "zzzznomatch").isEmpty)
    }

    func testSearchUsesHostCaptureState() async throws {
        let host = RecordingCaptureHost(state: CaptureHostState(recording: true, elapsedMs: 2_000))
        let recRows = try await CaptureCore(provider: .rec).search(query: "", host: host)
        XCTAssertEqual(recRows.map(\.id), ["rec:stop"])
        XCTAssertEqual(recRows.first?.subtitle, "Recording for 0:02")

        let nilHost = RecordingCaptureHost(state: nil)
        let rows = try await CaptureCore(provider: .shot).search(query: "", host: nilHost)
        XCTAssertTrue(rows.isEmpty)
    }

    func testInvokeRoutesCustomActionsThroughHost() async throws {
        let host = RecordingCaptureHost(state: CaptureHostState())
        host.recognizeResult = "Text copied (3 chars)"
        let shot = CaptureCore(provider: .shot)
        for action in ["screen", "region", "window", "annotate-region", "annotate-screen"] {
            _ = try await shot.invoke(actionID: action, actionValue: nil, host: host)
        }
        XCTAssertEqual(host.beginCalls.map(\.mode), ["screen", "region", "window", "region", "screen"])
        XCTAssertEqual(host.beginCalls.map(\.annotate), [false, false, false, true, true])

        let copyResult = try await shot.invoke(actionID: "ocr-copy", actionValue: nil, host: host)
        XCTAssertEqual(copyResult.message, "Text copied (3 chars)")
        let openResult = try await shot.invoke(actionID: "ocr-open", actionValue: nil, host: host)
        XCTAssertEqual(openResult.message, "Text copied (3 chars)")
        XCTAssertEqual(host.recognizeCalls, [false, true])

        let rec = CaptureCore(provider: .rec)
        host.stopResult = "/tmp/out.mov"
        _ = try await rec.invoke(actionID: "start", actionValue: nil, host: host)
        XCTAssertEqual(host.beginCalls.last?.mode, "recording")
        XCTAssertEqual(host.beginCalls.last?.annotate, false)
        _ = try await rec.invoke(actionID: "stop", actionValue: nil, host: host)
        XCTAssertEqual(host.stopCalls, 1)
    }

    // MARK: - Capability operations

    func testCapabilityBeginStopAndOpen() async throws {
        let host = RecordingCaptureHost(state: CaptureHostState())
        host.stopResult = "/tmp/rec.mov"
        let core = CaptureCore(provider: .shot)

        let begin = try await core.capabilityBegin(
            params: .object([
                "kind": .string("screenshot"),
                "mode": .string("region"),
                "annotate": .bool(true),
            ]),
            host: host
        )
        XCTAssertEqual(begin["ok"]?.boolValue, true)
        XCTAssertEqual(host.beginCalls.last?.mode, "region")
        XCTAssertEqual(host.beginCalls.last?.annotate, true)

        _ = try await core.capabilityBegin(
            params: .object(["kind": .string("recording")]),
            host: host
        )
        XCTAssertEqual(host.beginCalls.last?.mode, "recording")

        do {
            _ = try await core.capabilityBegin(params: .object(["kind": .string("video")]), host: host)
            XCTFail("unknown kind must fail")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.invalidParams.rawValue)
        }
        do {
            _ = try await core.capabilityBegin(
                params: .object(["kind": .string("screenshot"), "mode": .string("windowish")]),
                host: host
            )
            XCTFail("unknown mode must fail")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.invalidParams.rawValue)
        }

        let stop = try await core.capabilityStop(params: nil, host: host)
        XCTAssertEqual(stop["ok"]?.boolValue, true)
        XCTAssertEqual(stop["path"]?.stringValue, "/tmp/rec.mov")

        host.openResult = true
        let open = try await core.capabilityOpen(
            params: .object(["path": .string("/tmp/capture.png")]),
            host: host
        )
        XCTAssertEqual(open["ok"]?.boolValue, true)
        XCTAssertEqual(host.openedPaths, ["/tmp/capture.png"])
        do {
            _ = try await core.capabilityOpen(params: .object([:]), host: host)
            XCTFail("missing path must fail")
        } catch let error as JSONRPCError {
            XCTAssertEqual(error.code, JSONRPCErrorCode.invalidParams.rawValue)
        }
    }

    func testCapabilityListScansDirectoryAndEmitsRowExtras() async throws {
        let root = try makeRoot()
        let png = root.appendingPathComponent("shot-0001.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: png)
        let mov = root.appendingPathComponent("rec-0002.mov")
        try minimalMovie(timescale: 1000, duration: 1500).write(to: mov)
        let other = root.appendingPathComponent("other.mp4")
        try Data("not a movie".utf8).write(to: other)
        let ignored = root.appendingPathComponent("notes.txt")
        try Data("ignored".utf8).write(to: ignored)

        let host = RecordingCaptureHost(state: CaptureHostState(directory: root.path, gallery: "all"))
        let core = CaptureCore(provider: .shot)
        let all = try await core.capabilityList(params: .object(["limit": .int(10)]), host: host)
        let items = all["items"]?.arrayValue ?? []
        XCTAssertEqual(items.count, 3, "only png/jpg/jpeg/mov/mp4 entries are listed")
        let movItem = try XCTUnwrap(items.first { $0["title"]?.stringValue == "rec-0002.mov" })
        XCTAssertEqual(movItem["kind"]?.stringValue, "recording")
        let movPath = try XCTUnwrap(movItem["path"]?.stringValue)
        XCTAssertEqual(movPath, mov.path.replacingOccurrences(of: "/var/", with: "/private/var/"))
        XCTAssertEqual(movItem["durationMs"]?.intValue, 1500)
        let pngItem = try XCTUnwrap(items.first { $0["title"]?.stringValue == "shot-0001.png" })
        XCTAssertEqual(pngItem["kind"]?.stringValue, "screenshot")
        let pngPath = try XCTUnwrap(pngItem["path"]?.stringValue)
        XCTAssertEqual(pngPath, png.path.replacingOccurrences(of: "/var/", with: "/private/var/"))
        XCTAssertEqual(pngItem["durationMs"]?.intValue, 0)

        let filtered = try await core.capabilityList(
            params: .object(["query": .string("shot-0001"), "limit": .int(5)]),
            host: host
        )
        XCTAssertEqual(filtered["items"]?.arrayValue?.map { $0["title"]?.stringValue }, ["shot-0001.png"])

        let limited = try await core.capabilityList(params: .object(["limit": .int(1)]), host: host)
        XCTAssertEqual(limited["items"]?.arrayValue?.count, 1)

        host.state = CaptureHostState(directory: root.path, gallery: "palette")
        let paletteOnly = try await core.capabilityList(params: nil, host: host)
        let names = paletteOnly["items"]?.arrayValue?.compactMap { $0["title"]?.stringValue } ?? []
        XCTAssertEqual(Set(names), ["shot-0001.png", "rec-0002.mov"], "palette gallery hides non shot-/rec- files")
    }

    private func minimalMovie(timescale: UInt32, duration: UInt32) -> Data {
        func be32(_ value: UInt32) -> Data {
            Data([
                UInt8((value >> 24) & 0xFF),
                UInt8((value >> 16) & 0xFF),
                UInt8((value >> 8) & 0xFF),
                UInt8(value & 0xFF),
            ])
        }
        var payload = Data()
        payload.append(be32(0))         // version + flags
        payload.append(be32(0))         // creation
        payload.append(be32(0))         // modification
        payload.append(be32(timescale))
        payload.append(be32(duration))
        payload.append(Data(count: 80)) // remaining mvhd fields
        var mvhd = Data()
        mvhd.append(be32(UInt32(8 + payload.count)))
        mvhd.append(contentsOf: Array("mvhd".utf8))
        mvhd.append(payload)
        var moov = Data()
        moov.append(be32(UInt32(8 + mvhd.count)))
        moov.append(contentsOf: Array("moov".utf8))
        moov.append(mvhd)
        return moov
    }

    // MARK: - Manifest, descriptor and rail parity

    func testManifestDescriptorRailAndGenericTriggerPrecedence() async throws {
        let binary = try pluginBinary()
        let root = try makeRoot()
        let bundled = try installPlugin(id: "shot", binary: binary, in: root)
        _ = try installPlugin(id: "rec", binary: binary, in: root, manifest: nil)

        // Reuse the same bundled directory for both manifests.
        let shotDir = bundled.appendingPathComponent("shot", isDirectory: true)
        let recDir = bundled.appendingPathComponent("rec", isDirectory: true)
        let shotManifestResult = PluginManifestLoader.load(fromDirectory: shotDir, isBundled: true)
        XCTAssertTrue(shotManifestResult.isValid, "\(shotManifestResult.diagnostics.map(\.rendered))")
        let shotManifest = try XCTUnwrap(shotManifestResult.manifest)
        XCTAssertEqual(shotManifest.id, "shot")
        XCTAssertEqual(shotManifest.name, "Screenshot")
        XCTAssertEqual(shotManifest.version, "3.0.0")
        XCTAssertEqual(shotManifest.protocolVersion, 1)
        XCTAssertEqual(shotManifest.entry, ["./capture-plugin"])
        XCTAssertEqual(shotManifest.capabilities, ["capture"])
        XCTAssertEqual(shotManifest.permissions, ["files.read", "notify"])
        XCTAssertEqual(shotManifest.priority, 47)
        XCTAssertEqual(shotManifest.triggers.map(\.trigger), ["shot"])
        XCTAssertEqual(shotManifest.triggers.first?.capability, "capture")
        XCTAssertEqual(shotManifest.triggers.first?.label, "Screenshot")
        XCTAssertEqual(shotManifest.triggers.first?.shortName, "Screenshot")
        XCTAssertEqual(shotManifest.triggers.first?.icon, "camera.viewfinder")

        let recManifestResult = PluginManifestLoader.load(fromDirectory: recDir, isBundled: true)
        XCTAssertTrue(recManifestResult.isValid, "\(recManifestResult.diagnostics.map(\.rendered))")
        let recManifest = try XCTUnwrap(recManifestResult.manifest)
        XCTAssertEqual(recManifest.id, "rec")
        XCTAssertEqual(recManifest.name, "Recording")
        XCTAssertEqual(recManifest.capabilities, ["capture"])
        XCTAssertEqual(recManifest.permissions, ["files.read", "notify"])
        XCTAssertEqual(recManifest.priority, 47)
        XCTAssertEqual(recManifest.triggers.map(\.trigger), ["rec"])
        XCTAssertEqual(recManifest.triggers.first?.label, "Recording")
        XCTAssertEqual(recManifest.triggers.first?.shortName, "Recording")
        XCTAssertEqual(recManifest.triggers.first?.icon, "record.circle")
        XCTAssertFalse(shotManifest.triggers.contains { $0.trigger == "cap" })
        XCTAssertFalse(recManifest.triggers.contains { $0.trigger == "cap" })
        XCTAssertEqual(CapabilityTriggers.capability(forTrigger: "cap"), "capture")

        let bridge = CapturePluginBridge(state: CaptureHostState())
        let host = try makeHost(root: root, bundledDirectory: bundled, bridge: bridge)
        addTeardownBlock { await host.shutdownAll() }
        let shotProvider = try XCTUnwrap(host.providers.first { $0.descriptor.id == "shot" })
        let recProvider = try XCTUnwrap(host.providers.first { $0.descriptor.id == "rec" })
        let shotDescriptor = shotProvider.descriptor
        let recDescriptor = recProvider.descriptor
        XCTAssertEqual(shotDescriptor.name, "Screenshot")
        XCTAssertEqual(shotDescriptor.trigger, "shot")
        XCTAssertEqual(shotDescriptor.priority, 47)
        XCTAssertEqual(shotDescriptor.icon, "symbol:camera.viewfinder")
        XCTAssertEqual(shotDescriptor.capabilities, ["capture"])
        XCTAssertEqual(recDescriptor.name, "Recording")
        XCTAssertEqual(recDescriptor.trigger, "rec")
        XCTAssertEqual(recDescriptor.priority, 47)
        XCTAssertEqual(recDescriptor.icon, "symbol:record.circle")
        XCTAssertEqual(recDescriptor.capabilities, ["capture"])

        let entries = ProviderRail.entries(for: [shotDescriptor, recDescriptor])
        XCTAssertEqual(entries.map(\.id), ["everything", "apps", "shot", "rec"])
        XCTAssertEqual(entries[2].title, "Screenshot")
        XCTAssertEqual(entries[2].trigger, "shot")
        XCTAssertEqual(entries[2].icon, "symbol:camera.viewfinder")
        XCTAssertEqual(entries[3].title, "Recording")
        XCTAssertEqual(entries[3].trigger, "rec")
        XCTAssertEqual(entries[3].icon, "symbol:record.circle")

        // Both plugins implement `capture` at priority 47; the selector's id
        // tie-break makes /cap route to rec unless shot is preferred/selected.
        let registry = ProviderRegistry(providers: host.providers, prefix: "/")
        XCTAssertEqual(registry.parser.parse("/shot").providerID, "shot")
        XCTAssertEqual(registry.parser.parse("/rec").providerID, "rec")
        XCTAssertEqual(registry.parser.parse("/cap").providerID, "rec")
        let preferred = ProviderRegistry(providers: host.providers, prefix: "/", prefer: ["cap": "shot"])
        XCTAssertEqual(preferred.parser.parse("/cap").providerID, "shot")
        let selected = ProviderRegistry(
            providers: host.providers,
            prefix: "/",
            capabilitySelection: ["capture": "shot"]
        )
        XCTAssertEqual(selected.parser.parse("/cap").providerID, "shot")
    }

    // MARK: - Host wire integration

    func testPluginHostWireSearchInvokeCapabilitiesAndRecBranch() async throws {
        let binary = try pluginBinary()
        let root = try makeRoot()
        let activeDir = root.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: activeDir, withIntermediateDirectories: true)
        let png = activeDir.appendingPathComponent("shot-a.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: png)
        let mov = activeDir.appendingPathComponent("rec-b.mov")
        try minimalMovie(timescale: 1000, duration: 2500).write(to: mov)

        let bundled = try installPlugin(id: "shot", binary: binary, in: root)
        _ = try installPlugin(id: "rec", binary: binary, in: root)
        let state = CaptureHostState(
            delay: 0,
            hidePalette: true,
            directory: activeDir.path,
            gallery: "all",
            screenshotFormat: "png",
            recording: false,
            elapsedMs: 0,
            lastScreenshotPath: png.path
        )
        let bridge = CapturePluginBridge(state: state)
        let host = try makeHost(root: root, bundledDirectory: bundled, bridge: bridge)
        addTeardownBlock { await host.shutdownAll() }

        let shot = try XCTUnwrap(host.providers.first { $0.descriptor.id == "shot" })
        let shotItems = try await shot.search(SearchRequest(text: "", isBound: true, trigger: "shot"))
        XCTAssertEqual(shotItems.first?.id, "shot:screen")
        XCTAssertEqual(shotItems.first?.providerID, "shot")
        XCTAssertEqual(shotItems.first?.providerName, "Screenshot")
        XCTAssertEqual(shotItems.first?.actions.first?.id, "screen")
        XCTAssertEqual(shotItems.first?.actions.first?.kind, .custom)
        XCTAssertEqual(shotItems.first?.actions.first?.value, .text("screen"))
        XCTAssertTrue(shotItems.contains { $0.id == "shot:ocr-copy" })
        let screen = try XCTUnwrap(shotItems.first { $0.id == "shot:screen" })
        try await shot.activate(screen, action: try XCTUnwrap(screen.primaryAction))
        XCTAssertEqual(bridge.beginCalls.last?.mode, "screen")
        XCTAssertEqual(bridge.beginCalls.last?.annotate, false)

        let ocr = try XCTUnwrap(shotItems.first { $0.id == "shot:ocr-copy" })
        try await shot.activate(ocr, action: try XCTUnwrap(ocr.primaryAction))
        XCTAssertEqual(bridge.recognizeCalls, [false])
        for _ in 0..<30 where !bridge.notifications.contains("Text copied (4 chars)") {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(bridge.notifications.contains("Text copied (4 chars)"))

        let begin = try await host.capabilityRequest(
            pluginID: "shot",
            method: "capture.begin",
            params: .object([
                "kind": .string("screenshot"),
                "mode": .string("region"),
                "annotate": .bool(true),
            ])
        )
        XCTAssertEqual(begin["ok"]?.boolValue, true)
        XCTAssertEqual(bridge.beginCalls.last?.mode, "region")
        XCTAssertEqual(bridge.beginCalls.last?.annotate, true)

        let stop = try await host.capabilityRequest(pluginID: "shot", method: "capture.stop")
        XCTAssertEqual(stop["ok"]?.boolValue, true)
        XCTAssertEqual(stop["path"]?.stringValue, "/tmp/recording.mp4")

        let open = try await host.capabilityRequest(
            pluginID: "shot",
            method: "capture.open",
            params: .object(["path": .string(png.path)])
        )
        XCTAssertEqual(open["ok"]?.boolValue, true)
        XCTAssertEqual(bridge.openedPaths.last, png.path)

        let list = try await host.capabilityRequest(
            pluginID: "shot",
            method: "capture.list",
            params: .object(["limit": .int(10)])
        )
        let items = list["items"]?.arrayValue ?? []
        XCTAssertEqual(items.count, 2)
        let listedVideo = try XCTUnwrap(items.first { $0["title"]?.stringValue == "rec-b.mov" })
        XCTAssertEqual(listedVideo["kind"]?.stringValue, "recording")
        XCTAssertEqual(listedVideo["durationMs"]?.intValue, 2500)
        XCTAssertEqual(
            listedVideo["path"]?.stringValue,
            mov.path.replacingOccurrences(of: "/var/", with: "/private/var/")
        )

        // The same executable serves the rec manifest via PALETTE_PLUGIN_ID.
        let rec = try XCTUnwrap(host.providers.first { $0.descriptor.id == "rec" })
        let recItems = try await rec.search(SearchRequest(text: "", isBound: true, trigger: "rec"))
        XCTAssertEqual(recItems.map(\.id), ["rec:start"])
        XCTAssertEqual(recItems.first?.providerID, "rec")
        XCTAssertEqual(recItems.first?.providerName, "Recording")
        try await rec.activate(recItems[0], action: try XCTUnwrap(recItems[0].primaryAction))
        XCTAssertEqual(bridge.beginCalls.last?.mode, "recording")

        bridge.setState(CaptureHostState(directory: activeDir.path, recording: true, elapsedMs: 65_000))
        let stopItems = try await rec.search(SearchRequest(text: "", isBound: true, trigger: "rec"))
        XCTAssertEqual(stopItems.map(\.id), ["rec:stop"])
        XCTAssertEqual(stopItems.first?.title, "Stop recording")
        XCTAssertEqual(stopItems.first?.subtitle, "Recording for 1:05")
        XCTAssertEqual(stopItems.first?.badge, "REC")
        let stopCallsBefore = bridge.stopCalls
        try await rec.activate(stopItems[0], action: try XCTUnwrap(stopItems[0].primaryAction))
        XCTAssertEqual(bridge.stopCalls, stopCallsBefore + 1)
    }

    func testCaptureCapabilityAndPermissionGatingShowsVisibleFailure() async throws {
        let binary = try pluginBinary()
        let root = try makeRoot()

        // Undeclared capability: state call itself is denied -32001 and the
        // search surfaces the visible permission row.
        let undeclaredManifest = """
        id = "shot-undeclared"
        name = "Capture Test"
        version = "3.0.0"
        protocol = 1
        entry = ["./capture-plugin"]
        capabilities = ["passwords"]
        permissions = []
        priority = 1

        [[triggers]]
        trigger = "captest"
        capability = "passwords"
        label = "Capture Test"
        """
        let undeclaredRoot = root.appendingPathComponent("undeclared", isDirectory: true).creatingDirectory()
        let undeclaredBundled = try installPlugin(
            id: "shot-undeclared",
            binary: binary,
            in: undeclaredRoot,
            manifest: undeclaredManifest
        )
        let undeclaredBridge = CapturePluginBridge(state: CaptureHostState())
        let undeclaredHost = try makeHost(
            root: undeclaredRoot,
            bundledDirectory: undeclaredBundled,
            bridge: undeclaredBridge
        )
        addTeardownBlock { await undeclaredHost.shutdownAll() }
        let undeclaredProvider = try XCTUnwrap(undeclaredHost.providers.first { $0.descriptor.id == "shot-undeclared" })
        let undeclaredResult = await ProviderRegistry(providers: [undeclaredProvider], prefix: "/", boundDeadline: .seconds(5))
            .search(raw: "/captest")
        XCTAssertTrue(undeclaredResult.items.contains { $0.title == "Permission required" && $0.badge == "PERMISSION" })
        XCTAssertTrue(undeclaredResult.diagnostics.contains { $0.message.contains("does not declare the 'capture' capability") })
        XCTAssertTrue(undeclaredBridge.beginCalls.isEmpty)

        // Declared capability, denied notify permission: state stays free,
        // while begin/stop/recognize are gated with -32001.
        let deniedRoot = root.appendingPathComponent("denied", isDirectory: true).creatingDirectory()
        let deniedBundled = try installPlugin(id: "shot", binary: binary, in: deniedRoot)
        let deniedBridge = CapturePluginBridge(state: CaptureHostState())
        let deniedHost = try makeHost(
            root: deniedRoot,
            bundledDirectory: deniedBundled,
            bridge: deniedBridge,
            consent: { _ in .deny }
        )
        addTeardownBlock { await deniedHost.shutdownAll() }
        let deniedProvider = try XCTUnwrap(deniedHost.providers.first { $0.descriptor.id == "shot" })
        let rows = try await deniedProvider.search(SearchRequest(text: "", isBound: true, trigger: "shot"))
        XCTAssertEqual(rows.first?.id, "shot:screen", "capture.state is a free read")
        do {
            try await deniedProvider.activate(rows[0], action: try XCTUnwrap(rows[0].primaryAction))
            XCTFail("denied notify permission must fail capture.begin")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .unauthorized)
        }
        XCTAssertTrue(deniedBridge.beginCalls.isEmpty)
        do {
            _ = try await deniedHost.capabilityRequest(
                pluginID: "shot",
                method: "capture.begin",
                params: .object(["kind": .string("screenshot")])
            )
            XCTFail("denied notify permission must fail capture.begin with -32001")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .unauthorized)
        }
        XCTAssertTrue(deniedBridge.beginCalls.isEmpty)
    }
}

private extension URL {
    func creatingDirectory() -> URL {
        try? FileManager.default.createDirectory(at: self, withIntermediateDirectories: true)
        return self
    }
}
