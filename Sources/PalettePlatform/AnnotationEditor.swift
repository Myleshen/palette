import AppKit
import Foundation

/// A mark drawn on a screenshot. Coordinates and sizes are fractions of the
/// image, so the same shape renders at any zoom or window size.
public enum AnnotationShape: Equatable {
    case arrow(from: CGPoint, to: CGPoint, color: NSColor, width: CGFloat)
    case rectangle(rect: CGRect, color: NSColor, width: CGFloat)
    /// `box` is the measured glyph extent as image fractions, so hit-testing
    /// and the selection outline use the same box the text was laid out in.
    case text(at: CGPoint, text: String, size: CGFloat, color: NSColor, box: CGSize)

    public var color: NSColor {
        switch self {
        case let .arrow(_, _, color, _): return color
        case let .rectangle(_, color, _): return color
        case let .text(_, _, _, color, _): return color
        }
    }

    /// Moves the shape by a fraction-of-image delta.
    public func offset(by delta: CGPoint) -> AnnotationShape {
        switch self {
        case let .arrow(from, to, color, width):
            return .arrow(
                from: CGPoint(x: from.x + delta.x, y: from.y + delta.y),
                to: CGPoint(x: to.x + delta.x, y: to.y + delta.y),
                color: color,
                width: width
            )
        case let .rectangle(rect, color, width):
            return .rectangle(rect: rect.offsetBy(dx: delta.x, dy: delta.y), color: color, width: width)
        case let .text(at, text, size, color, box):
            return .text(
                at: CGPoint(x: at.x + delta.x, y: at.y + delta.y),
                text: text,
                size: size,
                color: color,
                box: box
            )
        }
    }
}

public enum AnnotateTool: String, CaseIterable, Identifiable {
    case pointer
    case arrow
    case rectangle
    case text
    case crop

    public var id: String { rawValue }

    public var symbol: String {
        switch self {
        case .pointer: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .text: return "textformat"
        case .crop: return "crop"
        }
    }

    public var title: String {
        switch self {
        case .pointer: return "Pointer"
        case .arrow: return "Arrow"
        case .rectangle: return "Rectangle"
        case .text: return "Text"
        case .crop: return "Crop"
        }
    }
}

/// Everything the annotate window edits: a base image, the marks drawn on it
/// and an undo history. Nothing touches the file until `save` or `copy`.
@MainActor
public final class AnnotationEditor: ObservableObject {
    @Published public var tool: AnnotateTool = .pointer
    @Published public var color: NSColor = .systemRed
    /// Line width and text size as fractions of the image, so marks keep their
    /// weight at any resolution.
    @Published public var lineWidth: CGFloat = 0.004
    /// Text size as a fraction of the image height, adjustable while the text
    /// tool is active.
    @Published public var textSize: CGFloat = 0.05
    public static let minTextSize: CGFloat = 0.01
    public static let maxTextSize: CGFloat = 0.3
    @Published public var shapes: [AnnotationShape] = []
    /// Index of the mark under the last click, for moving and deleting.
    @Published public var selected: Int?
    @Published public private(set) var image: NSImage

    public let sourceURL: URL?
    private let original: NSImage
    private var undoStack: [Snapshot] = []

    private struct Snapshot {
        var image: NSImage
        var shapes: [AnnotationShape]
    }

    public init(image: NSImage, url: URL?) {
        self.image = image
        self.original = image
        self.sourceURL = url
    }

    public var canUndo: Bool { !undoStack.isEmpty }

    private func pushUndo() {
        undoStack.append(Snapshot(image: image, shapes: shapes))
        if undoStack.count > 10 { undoStack.removeFirst() }
    }

    public func add(_ shape: AnnotationShape) {
        pushUndo()
        shapes.append(measured(shape))
        selected = shapes.count - 1
    }

    /// A drag that moves a mark must record one undo step, not one per pixel.
    public func beginChange() {
        pushUndo()
    }

    public func replace(_ index: Int, with shape: AnnotationShape) {
        guard shapes.indices.contains(index) else { return }
        shapes[index] = measured(shape)
    }

    /// Adds a text mark and measures its glyph box once. The box is reused for
    /// hit-testing and the selection outline instead of counting characters.
    public func addText(at point: CGPoint, text: String) {
        add(.text(
            at: point,
            text: text,
            size: textSize,
            color: color,
            box: textBox(text: text, size: textSize)
        ))
    }

    /// The rendered extent of `text` at `size`, as fractions of the image.
    public func textBox(text: String, size: CGFloat) -> CGSize {
        let pixels = image.pixelSize
        guard pixels.width > 0, pixels.height > 0 else { return .zero }
        let fontSize = max(6, size * pixels.height)
        let string = NSAttributedString(
            string: text,
            attributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)]
        )
        let rect = string.boundingRect(
            with: NSSize(width: pixels.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin]
        )
        return CGSize(width: rect.width / pixels.width, height: rect.height / pixels.height)
    }

    /// Fills in a text shape's measured box the first time it is added or
    /// replaced. A moved shape keeps the box it was laid out with.
    private func measured(_ shape: AnnotationShape) -> AnnotationShape {
        guard case let .text(at, text, size, color, box) = shape, box == .zero else { return shape }
        return .text(at: at, text: text, size: size, color: color, box: textBox(text: text, size: size))
    }

    /// The text mark at `index` rendered at `size`, clamped to a legible range
    /// and re-measured so the outline and hit box follow the glyphs. Returns
    /// nil for any other kind of mark.
    public func resizedText(at index: Int, to size: CGFloat) -> AnnotationShape? {
        guard shapes.indices.contains(index),
              case let .text(at, text, _, color, _) = shapes[index] else { return nil }
        let clamped = min(Self.maxTextSize, max(Self.minTextSize, size))
        return .text(at: at, text: text, size: clamped, color: color, box: textBox(text: text, size: clamped))
    }

    public func remove(at index: Int) {
        guard shapes.indices.contains(index) else { return }
        pushUndo()
        shapes.remove(at: index)
        selected = nil
    }

    public func removeSelected() {
        guard let selected else { return }
        remove(at: selected)
    }

    /// Top-most mark under a point, in image fractions. Arrows are hit along
    /// their shaft, rectangles anywhere inside, text in its estimated box.
    public func hitTest(_ point: CGPoint) -> Int? {
        for index in shapes.indices.reversed() {
            if contains(shapes[index], point) { return index }
        }
        return nil
    }

    private func contains(_ shape: AnnotationShape, _ point: CGPoint) -> Bool {
        switch shape {
        case let .arrow(from, to, _, width):
            let dx = to.x - from.x
            let dy = to.y - from.y
            let lengthSquared = dx * dx + dy * dy
            let tolerance = max(0.012, width * 2)
            guard lengthSquared > 0 else {
                return hypot(point.x - from.x, point.y - from.y) < tolerance
            }
            var t = ((point.x - from.x) * dx + (point.y - from.y) * dy) / lengthSquared
            t = min(1, max(0, t))
            let closest = CGPoint(x: from.x + t * dx, y: from.y + t * dy)
            return hypot(point.x - closest.x, point.y - closest.y) < tolerance

        case let .rectangle(rect, _, width):
            let pad = max(0.006, width)
            return rect.insetBy(dx: -pad, dy: -pad).contains(point)

        case let .text(at, text, size, _, box):
            let pixels = image.pixelSize
            guard pixels.width > 0, pixels.height > 0 else { return false }
            let measured = box == .zero ? textBox(text: text, size: size) : box
            let rect = CGRect(
                x: at.x * pixels.width,
                y: at.y * pixels.height,
                width: max(1, measured.width * pixels.width),
                height: max(1, measured.height * pixels.height)
            )
            let inPixels = CGPoint(x: point.x * pixels.width, y: point.y * pixels.height)
            return rect.contains(inPixels)
        }
    }

    public func undo() {
        guard let last = undoStack.popLast() else { return }
        image = last.image
        shapes = last.shapes
    }

    public func revert() {
        pushUndo()
        image = original
        shapes = []
    }

    /// Crops destructively but remaps every mark so nothing drawn is lost.
    public func crop(to rect: CGRect) {
        let clamped = rect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard clamped.width > 0.02, clamped.height > 0.02 else { return }
        pushUndo()
        guard let cropped = image.cropped(toFraction: clamped) else { return }

        func remap(_ point: CGPoint) -> CGPoint {
            CGPoint(
                x: (point.x - clamped.minX) / clamped.width,
                y: (point.y - clamped.minY) / clamped.height
            )
        }
        shapes = shapes.map { shape in
            switch shape {
            case let .arrow(from, to, color, width):
                return .arrow(from: remap(from), to: remap(to), color: color, width: width)
            case let .rectangle(rect, color, width):
                let new = CGRect(
                    x: (rect.minX - clamped.minX) / clamped.width,
                    y: (rect.minY - clamped.minY) / clamped.height,
                    width: rect.width / clamped.width,
                    height: rect.height / clamped.height
                )
                return .rectangle(rect: new, color: color, width: width)
            case let .text(at, text, size, color, box):
                return .text(
                    at: remap(at),
                    text: text,
                    size: size,
                    color: color,
                    box: CGSize(width: box.width / clamped.width, height: box.height / clamped.height)
                )
            }
        }
        image = cropped
    }

    // MARK: - Output

    private struct RenderSnapshot: @unchecked Sendable {
        let image: NSImage
        let shapes: [AnnotationShape]
    }

    private struct SendableImage: @unchecked Sendable {
        let image: NSImage
    }

    private struct CopyPayload: @unchecked Sendable {
        let image: NSImage
        let png: Data?
    }

    private func renderSnapshot() -> RenderSnapshot {
        RenderSnapshot(image: image, shapes: shapes)
    }

    public func rendered() -> NSImage {
        Self.render(renderSnapshot())
    }

    /// Renders off the main actor so a 5K screenshot's bitmap pass never
    /// stalls the UI. Callers update published state back on the main actor.
    public func renderedAsync() async -> NSImage {
        let snapshot = renderSnapshot()
        return await Task.detached(priority: .userInitiated) {
            SendableImage(image: Self.render(snapshot))
        }.value.image
    }

    private nonisolated static func render(_ snapshot: RenderSnapshot) -> NSImage {
        let image = snapshot.image
        let points = image.size
        let pixels = image.pixelSize
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(pixels.width),
            pixelsHigh: Int(pixels.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep, let context = NSGraphicsContext(bitmapImageRep: rep) else {
            return image
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        // Draw in pixels, not points: on a 2x display a 100 pt image has a
        // 200 px rep, and using points left three quarters of it transparent.
        image.draw(in: CGRect(origin: .zero, size: pixels))
        for shape in snapshot.shapes {
            draw(shape, in: pixels)
        }
        NSGraphicsContext.restoreGraphicsState()
        let output = NSImage(size: points)
        output.addRepresentation(rep)
        return output
    }

    private nonisolated static func draw(_ shape: AnnotationShape, in size: CGSize) {
        switch shape {
        case let .arrow(from, to, color, width):
            // Fractions are top-left; this context is bottom-left.
            let start = CGPoint(x: from.x * size.width, y: (1 - from.y) * size.height)
            let end = CGPoint(x: to.x * size.width, y: (1 - to.y) * size.height)
            let line = max(1, width * size.width)
            color.setStroke()
            let path = NSBezierPath()
            path.lineWidth = line
            path.lineCapStyle = .round
            path.move(to: start)
            path.line(to: end)
            path.stroke()

            // Arrow head: two barbs either side of the shaft.
            let angle = atan2(end.y - start.y, end.x - start.x)
            let head = max(line * 4.5, 12)
            let barb = CGFloat.pi / 7
            let headPath = NSBezierPath()
            headPath.lineWidth = line
            headPath.lineCapStyle = .round
            headPath.move(to: CGPoint(x: end.x - head * cos(angle - barb), y: end.y - head * sin(angle - barb)))
            headPath.line(to: end)
            headPath.line(to: CGPoint(x: end.x - head * cos(angle + barb), y: end.y - head * sin(angle + barb)))
            headPath.stroke()

        case let .rectangle(rect, color, width):
            let target = CGRect(
                x: rect.minX * size.width,
                y: (1 - rect.maxY) * size.height,
                width: rect.width * size.width,
                height: rect.height * size.height
            )
            color.setStroke()
            let path = NSBezierPath(rect: target)
            path.lineWidth = max(1, width * size.width)
            path.stroke()

        case let .text(at, text, sizeFraction, color, _):
            let fontSize = max(6, sizeFraction * size.height)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: color,
            ]
            let string = NSAttributedString(string: text, attributes: attributes)
            // AppKit draws from the bottom-left; the model stores top-left.
            let box = string.boundingRect(
                with: NSSize(width: size.width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin]
            )
            string.draw(at: CGPoint(
                x: at.x * size.width,
                y: size.height - (at.y * size.height) - box.height
            ))
        }
    }

    public func save(to url: URL) throws -> URL {
        guard let data = Self.encodedData(renderSnapshot(), for: url) else {
            throw AnnotationError.encodeFailed
        }
        try Self.write(data: data, to: url)
        return url
    }

    /// Encodes and writes off the main actor, matching `save(to:)`.
    public func saveAsync(to url: URL) async throws -> URL {
        let snapshot = renderSnapshot()
        let encoded: Data? = await Task.detached(priority: .userInitiated) {
            Self.encodedData(snapshot, for: url)
        }.value
        guard let data = encoded else {
            throw AnnotationError.encodeFailed
        }
        try await Task.detached(priority: .userInitiated) {
            try Self.write(data: data, to: url)
        }.value
        return url
    }

    private nonisolated static func write(data: Data, to url: URL) throws {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        // replaceItemAt consumes the temp on success; a failed write/replace
        // must not leave a hidden .tmp behind.
        defer { try? FileManager.default.removeItem(at: temp) }
        try data.write(to: temp)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
    }

    @discardableResult
    public func save() throws -> URL {
        guard let sourceURL else { throw AnnotationError.noDestination }
        return try save(to: sourceURL)
    }

    /// Async save to the editor's own file.
    @discardableResult
    public func saveAsync() async throws -> URL {
        guard let sourceURL else { throw AnnotationError.noDestination }
        return try await saveAsync(to: sourceURL)
    }

    private nonisolated static func encodedData(_ snapshot: RenderSnapshot, for url: URL) -> Data? {
        let image = render(snapshot)
        if ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) {
            return image.jpegData(compression: 0.92)
        }
        return image.pngData()
    }

    public func renderedPNG() -> Data? {
        let image = rendered()
        return image.pngData()
    }

    public func renderedPNGAsync() async -> Data? {
        let snapshot = renderSnapshot()
        return await Task.detached(priority: .userInitiated) {
            Self.render(snapshot).pngData()
        }.value
    }

    private nonisolated static func makeCopyPayload(_ snapshot: RenderSnapshot) -> CopyPayload {
        let image = render(snapshot)
        return CopyPayload(image: image, png: image.pngData())
    }

    @discardableResult
    private static func writeCopyPayload(_ payload: CopyPayload) -> Data? {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.writeObjects([payload.image]) else { return nil }
        ClipboardMonitor.notePaletteWrite(pasteboard.changeCount)
        return payload.png
    }

    /// Writes the rendered image and returns its PNG bytes, so the app can
    /// also record Palette's own copy in clipboard history.
    @discardableResult
    public func copy() -> Data? {
        Self.writeCopyPayload(Self.makeCopyPayload(renderSnapshot()))
    }

    /// Prepares the clipboard bytes off the main actor and writes them on it.
    /// Returns nil when the pasteboard rejects the write.
    @discardableResult
    public func copyAsync() async -> Data? {
        let snapshot = renderSnapshot()
        let payload = await Task.detached(priority: .userInitiated) {
            Self.makeCopyPayload(snapshot)
        }.value
        return Self.writeCopyPayload(payload)
    }

    public enum AnnotationError: LocalizedError {
        case noDestination
        case encodeFailed

        public var errorDescription: String? {
            switch self {
            case .noDestination: return "This image has no file to save to"
            case .encodeFailed: return "Could not encode the annotated image"
            }
        }
    }
}

extension NSImage {
    /// Backing pixel size, which differs from `size` on Retina screenshots.
    public var pixelSize: CGSize {
        if let rep = representations.first {
            return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        }
        return size
    }

    /// Crops by fraction, working entirely in pixels. Asking for a CGImage
    /// through `cgImage(forProposedRect:)` rasters at the screen scale, which
    /// upscaled a 1x screenshot on a 2x display.
    fileprivate func cropped(toFraction rect: CGRect) -> NSImage? {
        guard let tiff = tiffRepresentation,
              let source = NSBitmapImageRep(data: tiff),
              let cg = source.cgImage else { return nil }
        let width = CGFloat(source.pixelsWide)
        let height = CGFloat(source.pixelsHigh)
        let crop = CGRect(
            x: rect.minX * width,
            y: rect.minY * height,
            width: rect.width * width,
            height: rect.height * height
        )
        guard let output = cg.cropping(to: crop) else { return nil }
        let image = NSImage(size: NSSize(width: size.width * rect.width, height: size.height * rect.height))
        image.addRepresentation(NSBitmapImageRep(cgImage: output))
        return image
    }

    public func pngData() -> Data? {
        guard let tiff = tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    fileprivate func jpegData(compression: Double) -> Data? {
        guard let tiff = tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: compression])
    }
}
