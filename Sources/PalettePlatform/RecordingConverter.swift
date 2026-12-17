import AVFoundation
import Foundation
import PaletteCore

/// How a recording reached its final mp4: a passthrough remux or the avconvert
/// fallback transcode.
public enum RecordingConversionMethod: String, Sendable, Equatable {
    case passthrough
    case transcode
}

/// What happened to a stopped recording after it was announced. The source is
/// the raw `.mov` that `screencapture -v` wrote.
public enum RecordingConversionOutcome: Equatable, Sendable {
    case converted(source: URL, final: URL)
    case failed(source: URL, message: String)

    public var source: URL {
        switch self {
        case .converted(let source, _), .failed(let source, _):
            return source
        }
    }
}

/// A stopped recording and whether an mp4 conversion is about to run.
public struct RecordingStoppedFile: Equatable, Sendable {
    public var url: URL
    public var conversionPending: Bool

    public init(url: URL, conversionPending: Bool) {
        self.url = url
        self.conversionPending = conversionPending
    }
}

/// Injectable boundary around the two conversion engines so tests can prove
/// passthrough is tried first and the fallback runs only on failure.
public protocol RecordingConversionBackend: Sendable {
    /// Remux audio and video into an mp4 without re-encoding.
    func passthrough(from source: URL, to target: URL) async throws
    /// Full re-encode through `avconvert --preset PresetHighestQuality`.
    func transcode(from source: URL, to target: URL) async throws
}

public struct AVFoundationRecordingBackend: RecordingConversionBackend {
    public init() {}

    public func passthrough(from source: URL, to target: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetPassthrough
        ) else {
            throw CaptureError.recordingFailed("Passthrough export is not available for this recording")
        }
        guard session.supportedFileTypes.contains(.mp4) else {
            throw CaptureError.recordingFailed("Passthrough export cannot write an mp4")
        }
        try await export(session, to: target)
        guard FileManager.default.fileExists(atPath: target.path) else {
            throw CaptureError.recordingFailed("Passthrough export produced no file")
        }
    }

    public func transcode(from source: URL, to target: URL) async throws {
        let result = try await ProcessRunner.run([
            "/usr/bin/avconvert",
            "--source", source.path,
            "--preset", "PresetHighestQuality",
            "--output", target.path,
        ], timeout: 600)
        guard result.status == 0 else {
            throw CaptureError.recordingFailed(Self.message(result, fallback: "Could not convert the recording to mp4"))
        }
        guard FileManager.default.fileExists(atPath: target.path) else {
            throw CaptureError.recordingFailed("The mp4 conversion produced no file")
        }
    }

    private func export(_ session: AVAssetExportSession, to target: URL) async throws {
        if #available(macOS 15.0, *) {
            try await session.export(to: target, as: .mp4)
            return
        }
        // Deployment target is macOS 14; the async export API starts at 15.
        session.outputURL = target
        session.outputFileType = .mp4
        // The legacy completion handler is @Sendable; AVAssetExportSession is
        // not, so hand the callback a boxed reference instead of capturing it.
        let box = ExportSessionBox(session)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            box.session.exportAsynchronously {
                switch box.session.status {
                case .completed:
                    continuation.resume()
                case .cancelled:
                    continuation.resume(throwing: CaptureError.recordingFailed("The mp4 conversion was cancelled"))
                case .failed:
                    continuation.resume(
                        throwing: box.session.error
                            ?? CaptureError.recordingFailed("Could not convert the recording to mp4")
                    )
                default:
                    continuation.resume(throwing: CaptureError.recordingFailed("The mp4 conversion did not complete"))
                }
            }
        }
    }

    private static func message(_ result: ProcessResult, fallback: String) -> String {
        let stderr = result.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stderr.isEmpty { return stderr }
        return "\(fallback) (exit \(result.status))"
    }
}

private final class ExportSessionBox: @unchecked Sendable {
    let session: AVAssetExportSession

    init(_ session: AVAssetExportSession) {
        self.session = session
    }
}

/// Converts a recorded `.mov` to `.mp4`: passthrough first, avconvert only
/// when the remux fails. Partial output is cleaned up between attempts so the
/// fallback starts on a free destination.
public struct RecordingConverter: Sendable {
    private let backend: any RecordingConversionBackend

    public init(backend: any RecordingConversionBackend = AVFoundationRecordingBackend()) {
        self.backend = backend
    }

    public func convert(from source: URL, to target: URL) async throws -> RecordingConversionMethod {
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw CaptureError.recordingFailed("The recording to convert is missing")
        }
        do {
            try await backend.passthrough(from: source, to: target)
            return .passthrough
        } catch {
            Log.shared.warn(
                "Passthrough remux failed for \(source.lastPathComponent): \(error.localizedDescription)",
                source: "capture"
            )
            try? FileManager.default.removeItem(at: target)
        }
        do {
            try await backend.transcode(from: source, to: target)
            return .transcode
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }
}
