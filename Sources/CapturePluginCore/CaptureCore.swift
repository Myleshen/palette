import Foundation
import PaletteCore
import PalettePluginSDK

/// Host services the capture plugins need. The executable adapts this to
/// `PluginContext`; tests use an in-memory double.
public protocol CaptureHost: Sendable {
    func captureState() async throws -> CaptureHostState?
    func beginCapture(mode: String, annotate: Bool) async throws -> Bool
    func stopRecording() async throws -> String?
    func recognizeLastScreenshot(openLink: Bool) async throws -> String?
    func openPath(_ path: String) async throws -> Bool
}

/// Which bundled capture plugin an executable instance is serving. Both point
/// at the same binary; the manifest/plugin id selects the row set.
public enum CaptureProviderKind: String, Sendable, CaseIterable {
    case shot
    case rec

    public var providerID: String { rawValue }

    public var name: String {
        switch self {
        case .shot: return "Screenshot"
        case .rec: return "Recording"
        }
    }

    public var trigger: String { rawValue }
}

/// Simple thread-safe double for tests and previews.
public final class InMemoryCaptureHost: CaptureHost, @unchecked Sendable {
    private let lock = NSLock()
    public var state: CaptureHostState?
    public var beginResult = true
    public var stopResult: String?
    public var recognizeResult: String?
    private var beginStorage: [(mode: String, annotate: Bool)] = []
    private var openedStorage: [String] = []

    public init(state: CaptureHostState? = nil) {
        self.state = state
    }

    public var beginCalls: [(mode: String, annotate: Bool)] {
        lock.withLock { beginStorage }
    }

    public var openedPaths: [String] {
        lock.withLock { openedStorage }
    }

    public func captureState() async throws -> CaptureHostState? {
        lock.withLock { state }
    }

    public func beginCapture(mode: String, annotate: Bool) async throws -> Bool {
        lock.withLock {
            beginStorage.append((mode, annotate))
            return beginResult
        }
    }

    public func stopRecording() async throws -> String? {
        lock.withLock { stopResult }
    }

    public func recognizeLastScreenshot(openLink: Bool) async throws -> String? {
        lock.withLock { recognizeResult }
    }

    public func openPath(_ path: String) async throws -> Bool {
        lock.withLock {
            openedStorage.append(path)
            return true
        }
    }
}

/// Screenshot and recording rows/actions for the bundled capture plugins.
/// All UI, TCC, display choice, annotation and OCR work stays in the kernel;
/// this core only renders rows and asks the host to act.
public struct CaptureCore: Sendable {
    /// Custom action ids `invoke` handles; the scanner keeps these honest.
    public static let handledCustomActions: Set<String> = [
        "screen", "region", "window", "annotate-region", "annotate-screen",
        "ocr-copy", "ocr-open", "start", "stop",
    ]
    public static let hostHandledCustomActions: Set<String> = []

    private static let shotPreview = "Saves to the configured capture directory and copies to the clipboard, depending on [capture] settings.\n\nAnnotate opens the editor with arrow, rectangle, text and crop tools. Region and window use the system selection UI; press Escape to cancel."
    private static let recStartPreview = "Asks for audio, microphone, display and area, then records with the system capture engine.\n\nStop with the same shortcut, /rec, or the menu bar."
    private static let recStopPreview = "Stops the recording, converts it when mp4 is configured, and saves it to the capture directory."

    public let provider: CaptureProviderKind

    public init(provider: CaptureProviderKind) {
        self.provider = provider
    }

    // MARK: - Search

    public func search(query: String, host: any CaptureHost) async throws -> [PluginRow] {
        guard let state = try await host.captureState() else { return [] }
        switch provider {
        case .shot:
            return Self.shotRows(state: state, query: query)
        case .rec:
            return Self.recRows(state: state, query: query)
        }
    }

    public static func shotRows(state: CaptureHostState, query: String) -> [PluginRow] {
        let delay = state.delay > 0 ? "After \(Int(state.delay)) seconds" : "All displays"
        var rows: [PluginRow] = [
            PluginRow(
                id: "shot:screen",
                title: "Capture the screen",
                subtitle: delay,
                icon: .symbol("camera.viewfinder"),
                group: "Screenshot",
                score: 9_000,
                preview: .text(shotPreview),
                actions: [PluginAction(id: "screen", title: "Capture the screen", kind: "custom", value: .string("screen"))]
            ),
            PluginRow(
                id: "shot:region",
                title: "Capture a region",
                subtitle: "Drag to select",
                icon: .symbol("camera.viewfinder"),
                group: "Screenshot",
                score: 8_900,
                preview: .text(shotPreview),
                actions: [PluginAction(id: "region", title: "Capture a region", kind: "custom", value: .string("region"))]
            ),
            PluginRow(
                id: "shot:window",
                title: "Capture a window",
                subtitle: "Click a window",
                icon: .symbol("camera.viewfinder"),
                group: "Screenshot",
                score: 8_800,
                preview: .text(shotPreview),
                actions: [PluginAction(id: "window", title: "Capture a window", kind: "custom", value: .string("window"))]
            ),
            PluginRow(
                id: "shot:annotate-region",
                title: "Capture a region and annotate",
                subtitle: "Arrow, rectangle, text, crop",
                icon: .symbol("camera.viewfinder"),
                group: "Screenshot",
                score: 8_700,
                preview: .text(shotPreview),
                actions: [PluginAction(id: "annotate-region", title: "Capture a region and annotate", kind: "custom", value: .string("annotate:region"))]
            ),
            PluginRow(
                id: "shot:annotate-screen",
                title: "Capture the screen and annotate",
                subtitle: "Arrow, rectangle, text, crop",
                icon: .symbol("camera.viewfinder"),
                group: "Screenshot",
                score: 8_600,
                preview: .text(shotPreview),
                actions: [PluginAction(id: "annotate-screen", title: "Capture the screen and annotate", kind: "custom", value: .string("annotate:screen"))]
            ),
        ]
        if let last = state.lastScreenshotPath {
            let path = (last as NSString).expandingTildeInPath
            if !path.isEmpty, FileManager.default.fileExists(atPath: path) {
                let name = URL(fileURLWithPath: path).lastPathComponent
                rows.append(PluginRow(
                    id: "shot:ocr-copy",
                    title: "Copy Text from Last Screenshot",
                    subtitle: name,
                    icon: .symbol("camera.viewfinder"),
                    group: "Screenshot",
                    score: 8_500,
                    preview: .text(shotPreview),
                    actions: [PluginAction(id: "ocr-copy", title: "Copy Text from Last Screenshot", kind: "custom", value: .string("ocr-copy"))]
                ))
                rows.append(PluginRow(
                    id: "shot:ocr-open",
                    title: "Open Detected Link",
                    subtitle: "From \(name)",
                    icon: .symbol("camera.viewfinder"),
                    group: "Screenshot",
                    score: 8_400,
                    preview: .text(shotPreview),
                    actions: [PluginAction(id: "ocr-open", title: "Open Detected Link", kind: "custom", value: .string("ocr-open"))]
                ))
            }
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return rows }
        return rows.filter {
            Ranking.score(query: trimmed, candidate: "\($0.title) \($0.subtitle ?? "")") != nil
        }
    }

    public static func recRows(state: CaptureHostState, query: String) -> [PluginRow] {
        let row: PluginRow
        if state.recording {
            let elapsed = Double(state.elapsedMs) / 1000
            row = PluginRow(
                id: "rec:stop",
                title: "Stop recording",
                subtitle: "Recording for \(TimerDuration.format(elapsed))",
                icon: .symbol("stop.circle.fill"),
                badge: "REC",
                group: "Recording",
                score: 10_000,
                preview: .text(recStopPreview),
                actions: [PluginAction(id: "stop", title: "Stop recording", kind: "custom", value: .string("stop"))]
            )
        } else {
            row = PluginRow(
                id: "rec:start",
                title: "Start recording…",
                subtitle: "Audio, display and area",
                icon: .symbol("record.circle"),
                group: "Recording",
                score: 10_000,
                preview: .text(recStartPreview),
                actions: [PluginAction(id: "start", title: "Start recording…", kind: "custom", value: .string("start"))]
            )
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [row] }
        return Ranking.score(query: trimmed, candidate: "\(row.title) \(row.subtitle ?? "")") != nil ? [row] : []
    }

    // MARK: - Invoke

    public func invoke(
        actionID: String,
        actionValue: JSONValue?,
        host: any CaptureHost
    ) async throws -> PluginInvokeResult {
        switch provider {
        case .shot:
            switch actionID {
            case "screen":
                _ = try await host.beginCapture(mode: "screen", annotate: false)
            case "region":
                _ = try await host.beginCapture(mode: "region", annotate: false)
            case "window":
                _ = try await host.beginCapture(mode: "window", annotate: false)
            case "annotate-region":
                _ = try await host.beginCapture(mode: "region", annotate: true)
            case "annotate-screen":
                _ = try await host.beginCapture(mode: "screen", annotate: true)
            case "ocr-copy":
                let message = try await host.recognizeLastScreenshot(openLink: false)
                return PluginInvokeResult(ok: true, message: message)
            case "ocr-open":
                let message = try await host.recognizeLastScreenshot(openLink: true)
                return PluginInvokeResult(ok: true, message: message)
            default:
                break
            }
            return PluginInvokeResult()
        case .rec:
            switch actionID {
            case "start":
                _ = try await host.beginCapture(mode: "recording", annotate: false)
            case "stop":
                _ = try await host.stopRecording()
            default:
                break
            }
            return PluginInvokeResult()
        }
    }

    // MARK: - Capability operations

    public func capabilityBegin(params: JSONValue?, host: any CaptureHost) async throws -> JSONValue {
        let object = params?.objectValue ?? [:]
        guard let kind = object["kind"]?.stringValue,
              ["screenshot", "recording"].contains(kind) else {
            throw JSONRPCError(code: .invalidParams, message: "capture.begin needs kind screenshot or recording")
        }
        let ok: Bool
        if kind == "recording" {
            ok = try await host.beginCapture(mode: "recording", annotate: false)
        } else {
            let mode = object["mode"]?.stringValue ?? "screen"
            guard ["screen", "region", "window"].contains(mode) else {
                throw JSONRPCError(code: .invalidParams, message: "capture.begin mode must be screen, region or window")
            }
            let annotate = object["annotate"]?.boolValue ?? false
            ok = try await host.beginCapture(mode: mode, annotate: annotate)
        }
        return .object(["ok": .bool(ok)])
    }

    public func capabilityStop(params: JSONValue?, host: any CaptureHost) async throws -> JSONValue {
        if let path = try await host.stopRecording() {
            return .object(["ok": .bool(true), "path": .string(path)])
        }
        return .object(["ok": .bool(false)])
    }

    public func capabilityList(params: JSONValue?, host: any CaptureHost) async throws -> JSONValue {
        let object = params?.objectValue ?? [:]
        let query = object["query"]?.stringValue ?? ""
        let limit = object["limit"]?.intValue
        guard let state = try await host.captureState() else {
            return .object(["items": .array([])])
        }
        let rows = Self.captureRows(state: state, query: query, limit: limit)
        return .object(["items": .array(rows.map(\.jsonValue))])
    }

    public func capabilityOpen(params: JSONValue?, host: any CaptureHost) async throws -> JSONValue {
        let object = params?.objectValue ?? [:]
        guard let raw = object["path"]?.stringValue, !raw.isEmpty else {
            throw JSONRPCError(code: .invalidParams, message: "capture.open needs a non-empty path")
        }
        let path = (raw as NSString).expandingTildeInPath
        let ok = try await host.openPath(path)
        return .object(["ok": .bool(ok)])
    }

    // MARK: - Capture directory browser

    public static let captureExtensions: Set<String> = ["png", "jpg", "jpeg", "mov", "mp4"]

    public static func captureRows(
        state: CaptureHostState,
        query: String,
        limit: Int? = nil
    ) -> [PluginRow] {
        let directory = URL(
            fileURLWithPath: (state.directory as NSString).expandingTildeInPath,
            isDirectory: true
        )
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
        )) ?? []
        var entries: [(url: URL, date: Date, bytes: Int, isVideo: Bool)] = files.compactMap { file in
            let ext = file.pathExtension.lowercased()
            guard captureExtensions.contains(ext) else { return nil }
            if state.gallery == "palette" {
                let name = file.lastPathComponent.lowercased()
                guard name.hasPrefix("shot-") || name.hasPrefix("rec-") else { return nil }
            }
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return (
                url: file,
                date: values?.contentModificationDate ?? .distantPast,
                bytes: values?.fileSize ?? 0,
                isVideo: ext == "mov" || ext == "mp4"
            )
        }
        entries.sort { $0.date > $1.date }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !trimmed.isEmpty {
            entries = entries.compactMap { entry -> (url: URL, date: Date, bytes: Int, isVideo: Bool)? in
                guard Ranking.score(query: trimmed, candidate: entry.url.lastPathComponent.lowercased()) != nil else {
                    return nil
                }
                return entry
            }
        }
        if let limit {
            entries = Array(entries.prefix(max(0, limit)))
        }
        return entries.map { entry in
            let name = entry.url.lastPathComponent
            let details = "\(age(entry.date)) · \(size(entry.bytes))"
            let kind = entry.isVideo ? "recording" : "screenshot"
            let durationMs = entry.isVideo ? (movieDurationMs(url: entry.url) ?? 0) : 0
            return PluginRow(
                id: "capture:\(entry.url.path)",
                title: name,
                subtitle: details,
                icon: .file(entry.url.path),
                badge: entry.isVideo ? "MOV" : "SHOT",
                group: day(entry.date),
                score: 10_000 - Double(entry.date.timeIntervalSinceNow) / 3600,
                preview: .text("\(entry.url.path)\n\n\(details)"),
                path: entry.url.path,
                kind: kind,
                durationMs: durationMs,
                actions: [
                    PluginAction(id: "open", title: "Open \(name)", kind: "open_path", value: .string(entry.url.path)),
                    PluginAction(id: "reveal", title: "Reveal in Finder", kind: "reveal", value: .string(entry.url.path)),
                ]
            )
        }
    }

    private static func age(_ date: Date) -> String {
        let seconds = max(0, -date.timeIntervalSinceNow)
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3600)) h ago" }
        return "\(Int(seconds / 86_400)) d ago"
    }

    private static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM"
        return formatter.string(from: date)
    }

    // MARK: - Movie duration

    /// Reads `moov/mvhd` from an ISO-BMFF/QuickTime file without loading the
    /// media payload. Returns nil for unreadable or unknown durations.
    static func movieDurationMs(url: URL) -> Int? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        guard fileSize >= 8 else { return nil }

        func be32(_ data: Data) -> UInt32 {
            data.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
        func be64(_ data: Data) -> UInt64 {
            data.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        }
        func read(_ offset: UInt64, _ count: Int) -> Data {
            guard offset <= fileSize, count > 0 else { return Data() }
            try? handle.seek(toOffset: offset)
            return (try? handle.read(upToCount: count)) ?? Data()
        }
        /// Returns the payload range of the first child atom named `type` in
        /// `[start, end)`, or nil.
        func findAtom(_ type: String, in range: Range<UInt64>) -> (payload: Range<UInt64>, atomEnd: UInt64)? {
            var offset = range.lowerBound
            while offset <= range.upperBound, range.upperBound - offset >= 8 {
                guard let header = read(offset, 8).nilIfEmpty, header.count == 8 else { return nil }
                var atomSize = UInt64(be32(header.prefix(4)))
                let atomType = String(decoding: header.suffix(4), as: UTF8.self)
                var headerSize: UInt64 = 8
                if atomSize == 1 {
                    let (extendedOffset, offsetOverflow) = offset.addingReportingOverflow(8)
                    guard !offsetOverflow,
                          let extended = read(extendedOffset, 8).nilIfEmpty,
                          extended.count == 8 else { return nil }
                    atomSize = be64(extended)
                    headerSize = 16
                } else if atomSize == 0 {
                    atomSize = range.upperBound - offset
                }
                guard atomSize >= headerSize else { return nil }
                let (rawEnd, endOverflow) = offset.addingReportingOverflow(atomSize)
                guard !endOverflow else { return nil }
                let atomEnd = min(range.upperBound, rawEnd)
                let (payloadStart, payloadOverflow) = offset.addingReportingOverflow(headerSize)
                guard !payloadOverflow, payloadStart <= atomEnd else { return nil }
                if atomType == type {
                    return (payloadStart..<atomEnd, atomEnd)
                }
                guard rawEnd <= range.upperBound else { return nil }
                offset = rawEnd
            }
            return nil
        }

        guard let moov = findAtom("moov", in: 0..<fileSize),
              let mvhd = findAtom("mvhd", in: moov.payload) else { return nil }
        let payload = read(mvhd.payload.lowerBound, min(32, Int(mvhd.payload.upperBound - mvhd.payload.lowerBound)))
        guard payload.count >= 20 else { return nil }
        let version = payload[payload.startIndex]
        let timescale: UInt32
        let duration: UInt64
        if version == 1 {
            guard payload.count >= 32 else { return nil }
            let base = payload.startIndex
            timescale = be32(payload[(base + 20)..<(base + 24)])
            duration = be64(payload[(base + 24)..<(base + 32)])
        } else {
            let base = payload.startIndex
            timescale = be32(payload[(base + 12)..<(base + 16)])
            duration = UInt64(be32(payload[(base + 16)..<(base + 20)]))
        }
        guard timescale > 0, duration != UInt64.max, duration != UInt64(UInt32.max) else { return nil }
        return Int((Double(duration) * 1000 / Double(timescale)).rounded())
    }
}

private extension Data {
    var nilIfEmpty: Data? { isEmpty ? nil : self }
}
