import AVFoundation
import AppKit
import Foundation
import XCTest
@testable import PaletteCore
@testable import PalettePlatform

private final class FakeConversionBackend: RecordingConversionBackend, @unchecked Sendable {
    enum Call: Equatable {
        case passthrough
        case transcode
    }

    private let lock = NSLock()
    private var _calls: [Call] = []
    var passthroughError: Error?
    var transcodeError: Error?
    var writesPartialOnPassthroughFailure = false
    private var _targetExistedBeforeTranscode = false

    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return _calls
    }

    var targetExistedBeforeTranscode: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _targetExistedBeforeTranscode
    }

    func passthrough(from source: URL, to target: URL) async throws {
        record(.passthrough)
        if let passthroughError {
            if writesPartialOnPassthroughFailure {
                try? Data("partial".utf8).write(to: target)
            }
            throw passthroughError
        }
        try Data("mp4".utf8).write(to: target)
    }

    func transcode(from source: URL, to target: URL) async throws {
        noteTranscodeStart(target: target)
        if let transcodeError { throw transcodeError }
        try Data("mp4".utf8).write(to: target)
    }

    private func noteTranscodeStart(target: URL) {
        lock.lock()
        _targetExistedBeforeTranscode = FileManager.default.fileExists(atPath: target.path)
        _calls.append(.transcode)
        lock.unlock()
    }

    private func record(_ call: Call) {
        lock.lock()
        _calls.append(call)
        lock.unlock()
    }
}

private final class GatedConversionBackend: RecordingConversionBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var _started = false

    var started: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _started
    }

    func release() {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume()
    }

    func passthrough(from source: URL, to target: URL) async throws {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            self.continuation = continuation
            _started = true
            lock.unlock()
        }
        try Data("mp4".utf8).write(to: target)
    }

    func transcode(from source: URL, to target: URL) async throws {
        XCTFail("a passthrough that succeeds must not fall back")
    }
}

private enum FakeConversionError: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let message): return message
        }
    }
}

final class RecordingConverterTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-converter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    func testPassthroughIsChosenWhenItSucceeds() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("rec.mov")
        let target = root.appendingPathComponent("rec.mp4")
        try Data("mov".utf8).write(to: source)

        let backend = FakeConversionBackend()
        let converter = RecordingConverter(backend: backend)
        let method = try await converter.convert(from: source, to: target)

        XCTAssertEqual(method, .passthrough)
        XCTAssertEqual(backend.calls, [.passthrough])
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "the converter never deletes the source")
    }

    func testFallsBackToTranscodeWhenPassthroughFailsAndClearsPartialOutput() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("rec.mov")
        let target = root.appendingPathComponent("rec.mp4")
        try Data("mov".utf8).write(to: source)

        let backend = FakeConversionBackend()
        backend.passthroughError = FakeConversionError.failed("remux unsupported")
        backend.writesPartialOnPassthroughFailure = true
        let converter = RecordingConverter(backend: backend)
        let method = try await converter.convert(from: source, to: target)

        XCTAssertEqual(method, .transcode)
        XCTAssertEqual(backend.calls, [.passthrough, .transcode])
        XCTAssertFalse(backend.targetExistedBeforeTranscode, "a partial mp4 must not block the fallback")
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(try Data(contentsOf: target), Data("mp4".utf8))
    }

    func testBothFailuresLeaveNoPartialOutputAndKeepTheSource() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("rec.mov")
        let target = root.appendingPathComponent("rec.mp4")
        try Data("mov".utf8).write(to: source)

        let backend = FakeConversionBackend()
        backend.passthroughError = FakeConversionError.failed("remux unsupported")
        backend.transcodeError = FakeConversionError.failed("transcode failed")
        backend.writesPartialOnPassthroughFailure = true
        let converter = RecordingConverter(backend: backend)

        do {
            _ = try await converter.convert(from: source, to: target)
            XCTFail("expected conversion to fail")
        } catch {
            XCTAssertEqual(error.localizedDescription, "transcode failed")
        }
        XCTAssertEqual(backend.calls, [.passthrough, .transcode])
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testMissingSourceSkipsBothBackends() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("missing.mov")
        let target = root.appendingPathComponent("missing.mp4")

        let backend = FakeConversionBackend()
        let converter = RecordingConverter(backend: backend)
        do {
            _ = try await converter.convert(from: source, to: target)
            XCTFail("expected missing source to fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("missing"))
        }
        XCTAssertTrue(backend.calls.isEmpty)
    }

    /// Smallest real check of the AVFoundation passthrough path: if ffmpeg is
    /// installed, remux a generated H.264 .mov and open the resulting .mp4.
    func testRealPassthroughProducesPlayableMP4() async throws {
        let ffmpeg = "/opt/homebrew/bin/ffmpeg"
        guard FileManager.default.isExecutableFile(atPath: ffmpeg) else {
            throw XCTSkip("ffmpeg is not installed; real passthrough remux not exercised")
        }
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("sample.mov")
        let target = root.appendingPathComponent("sample.mp4")
        let generated = try await ProcessRunner.run([
            ffmpeg, "-y", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=30:duration=1",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", source.path,
        ], timeout: 30)
        XCTAssertEqual(generated.status, 0, generated.stderrString)

        let converter = RecordingConverter()
        let method = try await converter.convert(from: source, to: target)
        XCTAssertEqual(method, .passthrough)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))

        let asset = AVURLAsset(url: target)
        let duration = try await asset.load(.duration)
        XCTAssertGreaterThan(duration.seconds, 0.5, "the remuxed mp4 must be playable with its video")
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable)
    }
}

@MainActor
final class RecordingStopTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-stop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func service(
        format: String,
        action: CaptureAction,
        backend: RecordingConversionBackend
    ) -> CaptureService {
        var config = CaptureConfig()
        config.recordingFormat = format
        config.recordingAction = action
        let service = CaptureService(config: config)
        service.converter = RecordingConverter(backend: backend)
        return service
    }

    private func fileURLsOnPasteboard() -> [String] {
        let objects = NSPasteboard.general.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        return objects.map(\.path)
    }

    func testMovStopAnnouncesImmediatelyAndCopiesTheMov() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let mov = root.appendingPathComponent("rec.mov")
        try Data("mov".utf8).write(to: mov)
        NSPasteboard.general.clearContents()

        let service = service(format: "mov", action: .copy, backend: FakeConversionBackend())
        var statuses: [String] = []
        var stopped: [RecordingStoppedFile] = []
        var outcomes: [RecordingConversionOutcome] = []
        var copiedPaths: [String] = []
        service.onStatus = { statuses.append($0) }
        service.onRecordingStopped = { stopped.append($0) }
        service.onRecordingConversion = { outcomes.append($0) }
        service.onCopiedToPasteboard = { copy in
            if case .files(let paths, _) = copy { copiedPaths.append(contentsOf: paths) }
        }

        let final = await service.finishRecording(mov)

        XCTAssertEqual(final, mov)
        XCTAssertEqual(stopped, [RecordingStoppedFile(url: mov, conversionPending: false)])
        XCTAssertTrue(outcomes.isEmpty)
        XCTAssertEqual(statuses, ["Saved rec.mov"])
        XCTAssertEqual(copiedPaths, [mov.path])
        XCTAssertEqual(fileURLsOnPasteboard(), [mov.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: mov.path))
    }

    func testMP4StopOpensPreviewBeforeConversionThenSwapsAndCopiesTheMP4() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let mov = root.appendingPathComponent("rec.mov")
        let mp4 = root.appendingPathComponent("rec.mp4")
        try Data("mov".utf8).write(to: mov)
        NSPasteboard.general.clearContents()

        let backend = GatedConversionBackend()
        let service = service(format: "mp4", action: .copy, backend: backend)
        var statuses: [String] = []
        var stopped: [RecordingStoppedFile] = []
        var outcomes: [RecordingConversionOutcome] = []
        var copiedPaths: [String] = []
        service.onStatus = { statuses.append($0) }
        service.onRecordingStopped = { stopped.append($0) }
        service.onRecordingConversion = { outcomes.append($0) }
        service.onCopiedToPasteboard = { copy in
            if case .files(let paths, _) = copy { copiedPaths.append(contentsOf: paths) }
        }

        let task = Task { await service.finishRecording(mov) }
        let deadline = Date().addingTimeInterval(5)
        while (!backend.started || stopped.isEmpty) && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(stopped, [RecordingStoppedFile(url: mov, conversionPending: true)],
                       "preview is told about the mov before conversion finishes")
        XCTAssertTrue(backend.started)
        XCTAssertTrue(FileManager.default.fileExists(atPath: mov.path), "mov stays until conversion succeeds")
        XCTAssertFalse(FileManager.default.fileExists(atPath: mp4.path))
        XCTAssertTrue(outcomes.isEmpty)
        XCTAssertTrue(copiedPaths.isEmpty, "clipboard must not point at the mov that is about to be deleted")
        XCTAssertEqual(statuses, ["Saved rec.mov"])

        backend.release()
        let final = await task.value

        XCTAssertEqual(final, mp4)
        XCTAssertEqual(statuses, ["Saved rec.mov", "Converted to rec.mp4"])
        XCTAssertEqual(outcomes, [.converted(source: mov, final: mp4)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: mov.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: mp4.path))
        XCTAssertEqual(copiedPaths, [mp4.path])
        XCTAssertEqual(fileURLsOnPasteboard(), [mp4.path])
    }

    func testMP4ConversionFailureKeepsMovCopiesItAndReportsTheError() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let mov = root.appendingPathComponent("rec.mov")
        let mp4 = root.appendingPathComponent("rec.mp4")
        try Data("mov".utf8).write(to: mov)
        NSPasteboard.general.clearContents()

        let backend = FakeConversionBackend()
        backend.passthroughError = FakeConversionError.failed("remux unsupported")
        backend.transcodeError = FakeConversionError.failed("transcode failed")
        let service = service(format: "mp4", action: .copy, backend: backend)
        var statuses: [String] = []
        var stopped: [RecordingStoppedFile] = []
        var outcomes: [RecordingConversionOutcome] = []
        var copiedPaths: [String] = []
        service.onStatus = { statuses.append($0) }
        service.onRecordingStopped = { stopped.append($0) }
        service.onRecordingConversion = { outcomes.append($0) }
        service.onCopiedToPasteboard = { copy in
            if case .files(let paths, _) = copy { copiedPaths.append(contentsOf: paths) }
        }

        let final = await service.finishRecording(mov)

        XCTAssertEqual(final, mov)
        XCTAssertEqual(stopped, [RecordingStoppedFile(url: mov, conversionPending: true)])
        XCTAssertEqual(outcomes, [.failed(source: mov, message: "transcode failed")])
        XCTAssertEqual(statuses, ["Saved rec.mov", "Could not convert to MP4: transcode failed"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: mov.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mp4.path))
        XCTAssertEqual(copiedPaths, [mov.path])
        XCTAssertEqual(fileURLsOnPasteboard(), [mov.path])
    }

    func testMP4StopFallsBackToTranscodeAndDeletesTheMov() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let mov = root.appendingPathComponent("rec.mov")
        let mp4 = root.appendingPathComponent("rec.mp4")
        try Data("mov".utf8).write(to: mov)

        let backend = FakeConversionBackend()
        backend.passthroughError = FakeConversionError.failed("remux unsupported")
        let service = service(format: "mp4", action: .save, backend: backend)
        var outcomes: [RecordingConversionOutcome] = []
        service.onRecordingConversion = { outcomes.append($0) }

        let final = await service.finishRecording(mov)

        XCTAssertEqual(final, mp4)
        XCTAssertEqual(backend.calls, [.passthrough, .transcode])
        XCTAssertEqual(outcomes, [.converted(source: mov, final: mp4)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: mov.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: mp4.path))
    }

    func testStopPollIntervalIsTwentyFiveMilliseconds() {
        XCTAssertEqual(CaptureService.stopPollInterval, 0.025, accuracy: 0.000_001)
        XCTAssertLessThanOrEqual(CaptureService.stopPollInterval, 0.03)
    }
}
