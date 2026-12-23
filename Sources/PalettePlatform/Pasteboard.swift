import AppKit
import ApplicationServices
import CryptoKit
import ImageIO
import PaletteCore

public enum ClipboardCapture: Sendable {
    case text(String)
    case image(png: Data, thumbnail: Data?, width: Int, height: Int)
    case files(paths: [String], thumbnail: Data?)
}

public final class ClipboardMonitor: @unchecked Sendable {
    private let pasteboard = NSPasteboard.general
    private let queue = DispatchQueue(label: "dev.myleshen.palette.clipboard")
    private var timer: DispatchSourceTimer?
    private var lastChangeCount: Int
    private var intervalMs: Int = 500

    deinit {
        timer?.cancel()
    }

    public var onCapture: (@Sendable (ClipboardCapture) -> Void)?

    /// Bundle ids whose copies are never recorded. Read from the poll queue, so
    /// changes go through a lock rather than racing a Settings save.
    private let ignoredAppsLock = NSLock()
    private var ignoredApps: Set<String> = []

    public func setIgnoredApps(_ bundleIDs: [String]) {
        ignoredAppsLock.lock()
        ignoredApps = Set(bundleIDs)
        ignoredAppsLock.unlock()
    }

    /// Change counts Palette wrote itself. Their content is already in history
    /// (or is a save-copy screenshot), so recording it again is noise.
    /// A set keeps a quick second write from overwriting the first count before
    /// the poll queue consumes it.
    nonisolated(unsafe) private static var paletteWrites: Set<Int> = []
    private static let paletteWriteLock = NSLock()

    public static func notePaletteWrite(_ changeCount: Int) {
        paletteWriteLock.lock()
        paletteWrites.insert(changeCount)
        if paletteWrites.count > 64, let oldest = paletteWrites.min() {
            paletteWrites.remove(oldest)
        }
        paletteWriteLock.unlock()
    }

    private static func consumePaletteWrite(_ changeCount: Int) -> Bool {
        paletteWriteLock.lock()
        defer { paletteWriteLock.unlock() }
        return paletteWrites.remove(changeCount) != nil
    }

    public init() {
        lastChangeCount = NSPasteboard.general.changeCount
    }

    public func start(intervalMs: Int, preserveChangeCount: Bool = false) {
        stop()
        self.intervalMs = max(150, intervalMs)
        // A reload restarts polling; keep the last seen count so a copy made
        // during the reload window is still captured. A cold start must skip
        // whatever was already on the clipboard.
        if !preserveChangeCount {
            lastChangeCount = pasteboard.changeCount
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(self.intervalMs), repeating: .milliseconds(self.intervalMs))
        timer.setEventHandler { [weak self] in
            self?.poll()
        }
        timer.resume()
        self.timer = timer
    }

    public func stop() {
        timer?.cancel()
        timer = nil
    }

    public func captureNow() {
        queue.async { [weak self] in
            self?.poll(force: true)
        }
    }

    private func poll(force: Bool = false) {
        let current = pasteboard.changeCount
        guard force || current != lastChangeCount else { return }
        // Sampled only when the pasteboard actually changed: a copy is
        // attributed to whichever app is frontmost when it changes, so the
        // ignore list is checked against that app rather than the one that
        // happened to launch Palette.
        let frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        lastChangeCount = current
        guard !Self.consumePaletteWrite(current) else { return }

        let types = Set(pasteboard.types ?? [])
        ignoredAppsLock.lock()
        let ignored = ignoredApps
        ignoredAppsLock.unlock()
        guard ClipboardCapturePolicy.shouldCapture(
            frontmostBundleID: frontmostBundleID,
            ignoredApps: ignored,
            pasteboardTypes: Set(types.map(\.rawValue))
        ) else { return }

        // Finder copies carry file URLs *and* a text representation of the
        // names, so files must be checked before plain text.
        if let paths = Self.filePaths(from: pasteboard) {
            onCapture?(.files(paths: paths, thumbnail: Self.fileThumbnail(paths.first)))
            return
        }

        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            guard text.utf8.count <= 1_000_000 else { return }
            onCapture?(.text(text))
            return
        }

        guard let image = Self.imageData(from: pasteboard) else { return }
        onCapture?(.image(
            png: image.data,
            thumbnail: Self.thumbnailPNG(from: image.data),
            width: image.width,
            height: image.height
        ))
    }

    private static func filePaths(from pasteboard: NSPasteboard) -> [String]? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] else { return nil }
        let paths = urls.filter(\.isFileURL).map { $0.path }
        return paths.isEmpty ? nil : paths
    }

    static func fileThumbnail(_ path: String?) -> Data? {
        guard let path else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 128, height: 128)
        guard let tiff = icon.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    private static func imageData(from pasteboard: NSPasteboard) -> (data: Data, width: Int, height: Int)? {
        let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff)
        guard let data, !data.isEmpty, data.count <= 20_000_000,
              let size = imageSize(of: data) else { return nil }
        return (data, size.width, size.height)
    }

    /// Pixel size of image bytes from the pasteboard or a file Palette saved.
    static func imageSize(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        return (width, height)
    }

    static func thumbnailPNG(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 320,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

/// A clipboard clear that has to survive quitting Palette: the secret's
/// deadline, its SHA-256, and the pasteboard changeCount at write time.
struct PendingClipboardClear: Codable, Equatable, Sendable {
    var expiresAt: Double
    var hash: String
    var changeCount: Int

    func isDue(at date: Date = Date()) -> Bool {
        expiresAt <= date.timeIntervalSince1970
    }

    /// Only the recorded value is cleared. An unrelated clipboard survives.
    func shouldClear(currentHash: String?, at date: Date = Date()) -> Bool {
        isDue(at: date) && currentHash == hash
    }
}

/// What happened after the clipboard was written. `.pasted` means the target
/// took focus and the delivery was scheduled; it is only returned after the
/// activation poll succeeds.
public enum PasteOutcome: Equatable, Sendable {
    /// A menu press or keystroke was scheduled for the target.
    case pasted
    /// Clipboard written; the target would mangle an injected shortcut.
    case copiedOnly
    /// Clipboard written; Accessibility is missing so nothing was injected.
    case needsAccessibility
    /// Clipboard written; there is no previous app to paste into.
    case noTarget
    /// Clipboard written; the target never came forward, so nothing was typed.
    case activationFailed
}

public extension PasteOutcome {
    /// Text the host shows when the clipboard was written but no paste was
    /// delivered. Nil means the panel may hide.
    var fallbackStatus: String? {
        switch self {
        case .pasted: return nil
        case .copiedOnly, .noTarget: return "Copied — paste with ⌘V"
        case .needsAccessibility: return "Copied — enable Accessibility to paste automatically."
        case .activationFailed: return "Could not paste — the target app did not come forward; press ⌘V"
        }
    }
}

/// Clipboard contents captured before a paste so they can be put back
/// afterwards. `concealed` preserves the nspasteboard.org private marker.
public struct ClipboardSnapshot: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case text(String)
        case image(data: Data, type: String)
        case files([String])
    }

    public var content: Content
    public var concealed: Bool

    public init(content: Content, concealed: Bool = false) {
        self.content = content
        self.concealed = concealed
    }
}

/// Pure restore decision, kept apart from AppKit so tests drive it directly.
public enum ClipboardRestorePolicy {
    /// Restore only after a paste that actually reached the target, only when
    /// enabled and a snapshot exists, and only while the pasteboard still
    /// holds what Palette wrote (the user has not copied something else).
    public static func shouldRestore(
        restoreAfterPaste: Bool,
        outcome: PasteOutcome,
        writtenChangeCount: Int,
        currentChangeCount: Int,
        hasSnapshot: Bool
    ) -> Bool {
        restoreAfterPaste
            && hasSnapshot
            && outcome == .pasted
            && currentChangeCount == writtenChangeCount
    }
}

@MainActor
public final class PasteboardService {
    nonisolated(unsafe) private var clearWorkItem: DispatchWorkItem?
    private var clearGeneration = 0
    nonisolated(unsafe) private var restoreWorkItem: DispatchWorkItem?
    private var restoreGeneration = 0
    private var writtenChangeCount: Int = -1
    private let stateQueue = DispatchQueue(label: "dev.myleshen.palette.clipboard-state", qos: .utility)
    private static let defaultConcealedClearMs = 30_000
    private static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    deinit {
        clearWorkItem?.cancel()
        restoreWorkItem?.cancel()
    }

    /// `stateDir/clipboard-clear.json`. Nil keeps clears in memory only.
    public var stateFile: URL?
    /// When > 0, a non-concealed Palette write or paste clears the clipboard
    /// after this many milliseconds, provided the clipboard still holds that
    /// value. Concealed writes keep their own `clearAfterMs` rule.
    public var autoClearAfterMs = 0
    /// Tests shorten the restore delay instead of waiting the real 450 ms.
    var restoreDelayMilliseconds = 450
    /// Called right before a TCC Accessibility prompt is requested so the
    /// launcher can drop below the system dialog.
    public var onPermissionPrompt: (() -> Void)?
    /// Tests drive paste scheduling without triggering the Accessibility prompt.
    var requestsAccessibility = true
    /// Tests pin the trust answer instead of depending on the runner's grant.
    var accessibilityTrustedOverride: Bool?
    /// Tests pin the frontmost answer so activation can be driven headlessly.
    var frontmostApplicationOverride: (() -> NSRunningApplication?)?
    /// Tests pin the delivery outcome so restore scheduling can be exercised
    /// without posting synthetic keystrokes.
    var deliverOutcomeOverride: PasteOutcome?
    /// Tests poll faster than the real 50 ms.
    var activationPollMilliseconds = 50
    /// Every clipboard write, so a test can prove a paste writes only once.
    private(set) var writes = 0

    public init() {}

    /// Called on launch before any write: clear a secret whose deadline passed
    /// while Palette was closed, or re-arm the remaining time.
    public func resumePendingClear(now: Date = Date()) {
        guard let record = readPendingClear() else { return }
        if record.shouldClear(currentHash: Self.fingerprint(), at: now) {
            NSPasteboard.general.clearContents()
            Log.shared.info("Cleared a clipboard value left over from a previous run", source: "clipboard")
            clearPendingClear()
            return
        }
        if record.isDue(at: now) {
            // The value on the pasteboard is no longer the one we wrote.
            clearPendingClear()
            return
        }
        scheduleClear(
            changeCount: record.changeCount,
            expiresAt: Date(timeIntervalSince1970: record.expiresAt)
        )
    }

    public var isAccessibilityTrusted: Bool {
        accessibilityTrustedOverride ?? AXIsProcessTrusted()
    }

    public func requestAccessibility() {
        onPermissionPrompt?()
        // Native by necessity: macOS owns the TCC permission prompt.
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    @discardableResult
    public func write(text: String, concealed: Bool = false, clearAfterMs: Int? = nil) -> Int {
        writes += 1
        cancelPendingClear()
        cancelPendingRestore()
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if concealed {
            item.setData(Data(), forType: Self.concealedType)
        }
        pasteboard.writeObjects([item])
        let changeCount = pasteboard.changeCount
        writtenChangeCount = changeCount
        ClipboardMonitor.notePaletteWrite(changeCount)

        if let clearAfterMs = Self.effectiveClear(clearAfterMs, concealed: concealed, autoClearMs: autoClearAfterMs),
           clearAfterMs > 0 {
            scheduleClear(
                changeCount: changeCount,
                expiresAt: Date().addingTimeInterval(Double(clearAfterMs) / 1000),
                hash: Self.digest(Data(text.utf8))
            )
        }
        return changeCount
    }

    private static func effectiveClear(_ clearAfterMs: Int?, concealed: Bool, autoClearMs: Int) -> Int? {
        if let clearAfterMs { return clearAfterMs }
        if concealed { return defaultConcealedClearMs }
        return autoClearMs > 0 ? autoClearMs : nil
    }

    @discardableResult
    public func write(image: Data, concealed: Bool = false, clearAfterMs: Int? = nil) -> Int {
        let tiff = Self.tiffData(from: image)
        return write(image: image, tiff: tiff, concealed: concealed, clearAfterMs: clearAfterMs)
    }

    /// Async variant so the TIFF conversion for a large screenshot runs off
    /// the main actor. The sync overload stays for source compatibility.
    @discardableResult
    public func writeAsync(image: Data, concealed: Bool = false, clearAfterMs: Int? = nil) async -> Int {
        let tiff = await Task.detached(priority: .utility) {
            Self.tiffData(from: image)
        }.value
        return write(image: image, tiff: tiff, concealed: concealed, clearAfterMs: clearAfterMs)
    }

    private nonisolated static func tiffData(from png: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData, "public.tiff" as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    private func write(image: Data, tiff: Data?, concealed: Bool, clearAfterMs: Int?) -> Int {
        writes += 1
        cancelPendingClear()
        cancelPendingRestore()
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        let item = NSPasteboardItem()
        item.setData(image, forType: .png)
        if let tiff {
            item.setData(tiff, forType: .tiff)
        }
        if concealed {
            item.setData(Data(), forType: Self.concealedType)
        }
        pasteboard.writeObjects([item])
        let changeCount = pasteboard.changeCount
        writtenChangeCount = changeCount
        ClipboardMonitor.notePaletteWrite(changeCount)

        if let clearAfterMs = Self.effectiveClear(clearAfterMs, concealed: concealed, autoClearMs: autoClearAfterMs),
           clearAfterMs > 0 {
            scheduleClear(
                changeCount: changeCount,
                expiresAt: Date().addingTimeInterval(Double(clearAfterMs) / 1000),
                hash: Self.digest(image)
            )
        }
        return changeCount
    }

    @discardableResult
    public func write(files paths: [String], concealed: Bool = false, clearAfterMs: Int? = nil) -> Int {
        writes += 1
        cancelPendingClear()
        cancelPendingRestore()
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let concealedType = Self.concealedType
        let items = paths.map { path -> NSPasteboardItem in
            let item = NSPasteboardItem()
            item.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
            if concealed {
                item.setData(Data(), forType: concealedType)
            }
            return item
        }
        pasteboard.writeObjects(items)
        let changeCount = pasteboard.changeCount
        writtenChangeCount = changeCount
        ClipboardMonitor.notePaletteWrite(changeCount)

        if let clearAfterMs = Self.effectiveClear(clearAfterMs, concealed: concealed, autoClearMs: autoClearAfterMs),
           clearAfterMs > 0 {
            scheduleClear(
                changeCount: changeCount,
                expiresAt: Date().addingTimeInterval(Double(clearAfterMs) / 1000),
                hash: Self.digest(Data(paths.joined(separator: "\0").utf8))
            )
        }
        return changeCount
    }

    /// Re-arms the auto-clear from the end of the paste delivery, so a slow
    /// target activation cannot make the clipboard vanish before the keystroke.
    /// Explicit `clearAfterMs` and concealed writes keep their own schedule.
    private func deferAutoClear(changeCount: Int, concealed: Bool, clearAfterMs: Int?) {
        guard clearAfterMs == nil, !concealed, autoClearAfterMs > 0 else { return }
        cancelPendingClear()
        guard NSPasteboard.general.changeCount == changeCount, let hash = Self.fingerprint() else { return }
        scheduleClear(
            changeCount: changeCount,
            expiresAt: Date().addingTimeInterval(Double(autoClearAfterMs) / 1000),
            hash: hash
        )
    }

    private func scheduleClear(changeCount: Int, expiresAt: Date, hash: String) {
        persistPendingClear(PendingClipboardClear(
            expiresAt: expiresAt.timeIntervalSince1970,
            hash: hash,
            changeCount: changeCount
        ))
        scheduleClear(changeCount: changeCount, expiresAt: expiresAt)
    }

    private func scheduleClear(changeCount: Int, expiresAt: Date) {
        clearGeneration &+= 1
        let generation = clearGeneration
        let delay = max(0, expiresAt.timeIntervalSinceNow)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.clearGeneration == generation else { return }
                if NSPasteboard.general.changeCount == changeCount {
                    NSPasteboard.general.clearContents()
                }
                self.clearWorkItem = nil
                self.clearPendingClear()
            }
        }
        clearWorkItem?.cancel()
        clearWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelPendingClear() {
        clearGeneration &+= 1
        clearWorkItem?.cancel()
        clearWorkItem = nil
        clearPendingClear()
    }

    private func cancelPendingRestore() {
        restoreGeneration &+= 1
        restoreWorkItem?.cancel()
        restoreWorkItem = nil
    }

    /// Snapshot of what is on the clipboard now, in the same precedence the
    /// monitor captures with: files before text before image.
    nonisolated static func snapshot(of pasteboard: NSPasteboard = .general) -> ClipboardSnapshot? {
        let concealed = pasteboard.types?.contains(concealedType) == true
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] {
            let paths = urls.filter(\.isFileURL).map(\.path)
            if !paths.isEmpty {
                return ClipboardSnapshot(content: .files(paths), concealed: concealed)
            }
        }
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            return ClipboardSnapshot(content: .text(text), concealed: concealed)
        }
        if let png = pasteboard.data(forType: .png), !png.isEmpty {
            return ClipboardSnapshot(
                content: .image(data: png, type: NSPasteboard.PasteboardType.png.rawValue),
                concealed: concealed
            )
        }
        if let tiff = pasteboard.data(forType: .tiff), !tiff.isEmpty {
            return ClipboardSnapshot(
                content: .image(data: tiff, type: NSPasteboard.PasteboardType.tiff.rawValue),
                concealed: concealed
            )
        }
        return nil
    }

    private func restoreIfWanted(
        _ snapshot: ClipboardSnapshot?,
        restoreAfterPaste: Bool,
        outcome: PasteOutcome,
        changeCount: Int
    ) {
        let current = NSPasteboard.general.changeCount
        guard ClipboardRestorePolicy.shouldRestore(
            restoreAfterPaste: restoreAfterPaste,
            outcome: outcome,
            writtenChangeCount: changeCount,
            currentChangeCount: current,
            hasSnapshot: snapshot != nil
        ), let snapshot else { return }
        scheduleRestore(snapshot, writtenChangeCount: changeCount)
    }

    private func scheduleRestore(_ snapshot: ClipboardSnapshot, writtenChangeCount: Int) {
        restoreGeneration &+= 1
        let generation = restoreGeneration
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.restoreGeneration == generation else { return }
                self.restoreWorkItem = nil
                guard ClipboardRestorePolicy.shouldRestore(
                    restoreAfterPaste: true,
                    outcome: .pasted,
                    writtenChangeCount: writtenChangeCount,
                    currentChangeCount: NSPasteboard.general.changeCount,
                    hasSnapshot: true
                ) else { return }
                self.restore(snapshot)
            }
        }
        restoreWorkItem?.cancel()
        restoreWorkItem = work
        let delay = Double(max(0, restoreDelayMilliseconds)) / 1000
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Puts the pre-paste clipboard back without recording it as a new copy.
    /// The changeCount guard has already run in `scheduleRestore`.
    private func restore(_ snapshot: ClipboardSnapshot) {
        cancelPendingClear()
        writes += 1
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        switch snapshot.content {
        case .text(let text):
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            if snapshot.concealed {
                item.setData(Data(), forType: Self.concealedType)
            }
            pasteboard.writeObjects([item])
        case .image(let data, let type):
            let item = NSPasteboardItem()
            item.setData(data, forType: NSPasteboard.PasteboardType(rawValue: type))
            if type == NSPasteboard.PasteboardType.png.rawValue, let tiff = Self.tiffData(from: data) {
                item.setData(tiff, forType: .tiff)
            }
            if snapshot.concealed {
                item.setData(Data(), forType: Self.concealedType)
            }
            pasteboard.writeObjects([item])
        case .files(let paths):
            let items = paths.map { path -> NSPasteboardItem in
                let item = NSPasteboardItem()
                item.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
                if snapshot.concealed {
                    item.setData(Data(), forType: Self.concealedType)
                }
                return item
            }
            pasteboard.writeObjects(items)
        }
        let changeCount = pasteboard.changeCount
        writtenChangeCount = changeCount
        ClipboardMonitor.notePaletteWrite(changeCount)
        // A restored private value keeps its automatic clear countdown.
        if snapshot.concealed, let hash = Self.fingerprint() {
            scheduleClear(
                changeCount: changeCount,
                expiresAt: Date().addingTimeInterval(Double(Self.defaultConcealedClearMs) / 1000),
                hash: hash
            )
        }
    }

    private func persistPendingClear(_ record: PendingClipboardClear) {
        guard let stateFile else { return }
        stateQueue.async {
            do {
                let data = try JSONEncoder().encode(record)
                try data.write(to: stateFile, options: .atomic)
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: stateFile.path
                )
            } catch {
                Log.shared.warn("Could not persist the clipboard clear: \(error.localizedDescription)", source: "clipboard")
            }
        }
    }

    private func readPendingClear() -> PendingClipboardClear? {
        guard let stateFile else { return nil }
        return stateQueue.sync { () -> PendingClipboardClear? in
            guard let data = try? Data(contentsOf: stateFile) else { return nil }
            guard let record = try? JSONDecoder().decode(PendingClipboardClear.self, from: data) else {
                try? FileManager.default.removeItem(at: stateFile)
                return nil
            }
            return record
        }
    }

    private func clearPendingClear() {
        guard let stateFile else { return }
        stateQueue.async {
            try? FileManager.default.removeItem(at: stateFile)
        }
    }

    /// SHA-256 of the pasteboard's current value in the same shape the writes
    /// above use. Files come before text because Finder copies carry both.
    nonisolated static func fingerprint(of pasteboard: NSPasteboard = .general) -> String? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
           !urls.filter(\.isFileURL).isEmpty {
            let paths = urls.filter(\.isFileURL).map(\.path)
            return digest(Data(paths.joined(separator: "\0").utf8))
        }
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            return digest(Data(text.utf8))
        }
        if let image = pasteboard.data(forType: .png) {
            return digest(image)
        }
        if let image = pasteboard.data(forType: .tiff) {
            return digest(image)
        }
        return nil
    }

    nonisolated static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Copies and, when Accessibility is granted, hands the clipboard to the
    /// given app. `route` is resolved here only when the caller did not.
    @discardableResult
    public func paste(
        text: String,
        concealed: Bool = false,
        clearAfterMs: Int? = nil,
        restoreAfterPaste: Bool = false,
        into app: NSRunningApplication?,
        route: PasteTarget.Route? = nil
    ) async -> PasteOutcome {
        let snapshot = restoreAfterPaste ? Self.snapshot() : nil
        // History holds plain text only, and `write(text:)` clears every other
        // representation first, so rich RTF/HTML on the clipboard cannot leak in.
        let changeCount = write(text: text, concealed: concealed, clearAfterMs: clearAfterMs)
        let outcome = await deliver(to: app, route: route)
        deferAutoClear(changeCount: changeCount, concealed: concealed, clearAfterMs: clearAfterMs)
        restoreIfWanted(snapshot, restoreAfterPaste: restoreAfterPaste, outcome: outcome, changeCount: changeCount)
        return outcome
    }

    /// Plain paste: writes only `public.utf8-plain-text` and sends ⌘V, so the
    /// target app cannot pick up rich formatting. Clipboard history is already
    /// plain text, so this is the same write as `paste(text:)` made explicit.
    @discardableResult
    public func pastePlain(
        text: String,
        concealed: Bool = false,
        clearAfterMs: Int? = nil,
        restoreAfterPaste: Bool = false,
        into app: NSRunningApplication?,
        route: PasteTarget.Route? = nil
    ) async -> PasteOutcome {
        await paste(
            text: text,
            concealed: concealed,
            clearAfterMs: clearAfterMs,
            restoreAfterPaste: restoreAfterPaste,
            into: app,
            route: route
        )
    }

    @discardableResult
    public func paste(
        image: Data,
        concealed: Bool = false,
        clearAfterMs: Int? = nil,
        restoreAfterPaste: Bool = false,
        into app: NSRunningApplication?,
        route: PasteTarget.Route? = nil
    ) async -> PasteOutcome {
        let snapshot = restoreAfterPaste ? Self.snapshot() : nil
        let changeCount = await writeAsync(image: image, concealed: concealed, clearAfterMs: clearAfterMs)
        // TUI editors such as OpenCode read images from the clipboard when
        // they receive Ctrl+V; Cmd+V only reaches the terminal's text paste.
        let outcome = await deliver(to: app, route: route, modifiers: Self.imagePasteModifiers(for: app), isImage: true)
        deferAutoClear(changeCount: changeCount, concealed: concealed, clearAfterMs: clearAfterMs)
        restoreIfWanted(snapshot, restoreAfterPaste: restoreAfterPaste, outcome: outcome, changeCount: changeCount)
        return outcome
    }

    @discardableResult
    public func paste(
        files paths: [String],
        concealed: Bool = false,
        clearAfterMs: Int? = nil,
        restoreAfterPaste: Bool = false,
        into app: NSRunningApplication?,
        route: PasteTarget.Route? = nil
    ) async -> PasteOutcome {
        let snapshot = restoreAfterPaste ? Self.snapshot() : nil
        let changeCount = write(files: paths, concealed: concealed, clearAfterMs: clearAfterMs)
        let outcome = await deliver(to: app, route: route)
        deferAutoClear(changeCount: changeCount, concealed: concealed, clearAfterMs: clearAfterMs)
        restoreIfWanted(snapshot, restoreAfterPaste: restoreAfterPaste, outcome: outcome, changeCount: changeCount)
        return outcome
    }

    private func deliver(
        to app: NSRunningApplication?,
        route: PasteTarget.Route?,
        modifiers: CGEventFlags = .maskCommand,
        isImage: Bool = false
    ) async -> PasteOutcome {
        if let deliverOutcomeOverride { return deliverOutcomeOverride }
        guard isAccessibilityTrusted else {
            Log.shared.warn("Paste skipped: Accessibility is not trusted", source: "clipboard")
            if requestsAccessibility { requestAccessibility() }
            return .needsAccessibility
        }

        // An explicit copy-only route needs no live target: writing the
        // clipboard is all that happens.
        if route == .copyOnly {
            Log.shared.info("Paste copied only (no synthetic shortcut)", source: "clipboard")
            return .copiedOnly
        }

        guard let app, !app.isTerminated else {
            Log.shared.warn("Paste skipped: the previous application is gone", source: "clipboard")
            return .noTarget
        }

        let route = route ?? PasteTarget.route(
            bundleID: app.bundleIdentifier,
            menuAvailable: Self.canPasteViaMenu(into: app),
            image: isImage
        )
        guard route != .copyOnly else {
            Log.shared.info("Paste copied only target=\(app.localizedName ?? "nil")", source: "clipboard")
            return .copiedOnly
        }

        Log.shared.info(
            "Paste requested target=\(app.localizedName ?? "nil") route=\(route) modifiers=\(modifiers.rawValue)",
            source: "clipboard"
        )
        // Hand focus back explicitly. Without yielding, macOS may keep Palette
        // active and the synthetic paste goes to the launcher instead of the
        // terminal/editor behind it.
        NSApplication.shared.yieldActivation(to: app)
        activate(app)
        guard await waitForActivation(of: app, route: route, modifiers: modifiers, attempt: 0) else {
            return .activationFailed
        }
        return .pasted
    }

    /// True when the app exposes an enabled Edit ▸ Paste item (⌘V).
    public func canPasteViaMenu(into app: NSRunningApplication?) -> Bool {
        guard let app, !app.isTerminated else { return false }
        return Self.canPasteViaMenu(into: app)
    }

    private func activate(_ app: NSRunningApplication) {
        if app.isHidden { app.unhide() }
        app.activate(options: [.activateAllWindows])
    }

    /// Activation is asynchronous, and 0.22 s was not enough after hiding the
    /// panel. Poll until the target is frontmost, then give the window a beat.
    /// Palette must never still be frontmost when the key or menu press goes
    /// out, so a target that never takes focus is abandoned rather than typed
    /// into whatever is in front. Returns false when the budget ran out.
    private func waitForActivation(
        of app: NSRunningApplication,
        route: PasteTarget.Route,
        modifiers: CGEventFlags,
        attempt: Int
    ) async -> Bool {
        let front = frontmostApplication()
        if front?.processIdentifier == app.processIdentifier {
            Log.shared.info(
                "Paste delivering target=\(app.localizedName ?? "nil") route=\(route)",
                source: "clipboard"
            )
            try? await Task.sleep(for: .milliseconds(120))
            Self.perform(route: route, in: app, modifiers: modifiers)
            return true
        }

        if attempt >= 20 {
            Log.shared.warn(
                "Paste aborted: \(app.localizedName ?? "target") did not take focus (frontmost=\(front?.localizedName ?? "nil"))",
                source: "clipboard"
            )
            return false
        }

        if attempt % 4 == 0 {
            NSApplication.shared.yieldActivation(to: app)
            activate(app)
        }
        try? await Task.sleep(for: .milliseconds(activationPollMilliseconds))
        return await waitForActivation(of: app, route: route, modifiers: modifiers, attempt: attempt + 1)
    }

    private func frontmostApplication() -> NSRunningApplication? {
        frontmostApplicationOverride?() ?? NSWorkspace.shared.frontmostApplication
    }

    private static func perform(route: PasteTarget.Route, in app: NSRunningApplication, modifiers: CGEventFlags) {
        if route == .menu, pressPasteMenuItem(in: app) {
            Log.shared.info("Paste delivered via the Edit menu", source: "clipboard")
            return
        }
        // Neovide must not get a bare ⌘V: it would hand nvim `<d+v>`. It keeps
        // the clipboard-only behaviour when the menu press did not work.
        if let bundleID = app.bundleIdentifier, PasteTarget.copyOnlyWhenNoMenuBundleIDs.contains(bundleID) {
            Log.shared.warn("Paste skipped: no usable Edit menu in \(bundleID)", source: "clipboard")
            return
        }
        sendPaste(modifiers: modifiers)
    }

    // MARK: - Edit ▸ Paste through Accessibility

    private static func canPasteViaMenu(into app: NSRunningApplication) -> Bool {
        findPasteMenuItem(in: app) != nil
    }

    @discardableResult
    private static func pressPasteMenuItem(in app: NSRunningApplication) -> Bool {
        guard let item = findPasteMenuItem(in: app) else { return false }
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }

    /// The app's Edit menu item that owns ⌘V. Matched by shortcut rather than
    /// title so a localised menu ("Bearbeiten ▸ Einsetzen") still resolves.
    private static func findPasteMenuItem(in app: NSRunningApplication) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.5) // a hung target must not freeze the panel
        guard let menuBar = elementAttribute(appElement, kAXMenuBarAttribute),
              let barItems = attribute(menuBar, kAXChildrenAttribute) as? [AXUIElement] else {
            return nil
        }
        for barItem in barItems {
            guard let menu = (attribute(barItem, kAXChildrenAttribute) as? [AXUIElement])?.first,
                  let items = attribute(menu, kAXChildrenAttribute) as? [AXUIElement] else { continue }
            if let paste = items.first(where: isPasteItem) { return paste }
        }
        return nil
    }

    private static func isPasteItem(_ item: AXUIElement) -> Bool {
        // ⌘ only: shift, option and control are off in the AX modifier sum.
        let modifiers = attribute(item, kAXMenuItemCmdModifiersAttribute) as? Int ?? -1
        guard attribute(item, kAXMenuItemCmdCharAttribute) as? String == "v",
              modifiers & 0b111 == 0,
              attribute(item, kAXEnabledAttribute) as? Bool == true else { return false }
        return true
    }

    private static func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func imagePasteModifiers(for app: NSRunningApplication?) -> CGEventFlags {
        if let id = app?.bundleIdentifier, PasteTarget.imageControlPasteBundleIDs.contains(id) {
            return .maskControl
        }
        return .maskCommand
    }

    private static func sendPaste(modifiers: CGEventFlags) {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }
        let keyCode: CGKeyCode = 9 // V
        if let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true) {
            down.flags = modifiers
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
            up.flags = modifiers
            up.post(tap: .cghidEventTap)
        }
    }
}
