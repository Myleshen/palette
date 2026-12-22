import AppKit
import PaletteCore
import PalettePlatform
import PaletteProviders
import SwiftUI
import UniformTypeIdentifiers

/// Shared between the AppKit window and the SwiftUI canvas so the close
/// button (and app quit) can see whether anything is unsaved.
@MainActor
final class AnnotateDraftState: ObservableObject {
    @Published var unsaved = false
}

/// Annotate window: a screenshot, a small tool strip, and Save/Copy.
@MainActor
final class AnnotateWindowController: NSWindowController, NSWindowDelegate {
    private let editor: AnnotationEditor
    private let draft = AnnotateDraftState()
    private var terminateObserver: NSObjectProtocol?
    var onClose: (() -> Void)?
    var shapeCount: Int { editor.shapes.count }

    init(
        image: NSImage,
        url: URL?,
        themeManager: ThemeManager,
        /// Copying the annotated image is Palette's own write, which the
        /// monitor skips; the app records it in history through this.
        onCopiedToPasteboard: ((PaletteClipboardCopy) -> Void)? = nil
    ) {
        editor = AnnotationEditor(image: image, url: url)
        let theme = themeManager.theme

        let size = image.size
        let maxSize = NSSize(width: 1180, height: 760)
        let scale = min(1, min(maxSize.width / max(1, size.width), maxSize.height / max(1, size.height)))
        // A panel, not a standard window: tiling WMs (Amethyst) only manage
        // AXStandardWindow, so this stays where it is instead of going
        // full-screen, and a floating level keeps it above the app the user
        // came from.
        // The toolbar needs ~920 pt with the OCR buttons; a small screenshot
        // must not squeeze its buttons to nothing, so the window keeps a floor
        // and letterboxes.
        let width = max(960, size.width * scale)
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: max(360, size.height * scale + 44)),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        window.isFloatingPanel = true
        window.becomesKeyOnlyIfNeeded = false
        window.hidesOnDeactivate = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.setAccessibilitySubrole(.dialog)
        window.title = url?.lastPathComponent ?? "Annotate"
        window.appearance = theme.nsAppearance
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .visible
        window.backgroundColor = theme.nsColor(theme.palette.bg)
        window.isOpaque = false
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 960, height: 320)
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: AnnotateView(
            editor: editor,
            draft: draft,
            themeManager: themeManager,
            onCopiedToPasteboard: onCopiedToPasteboard,
            close: { [weak self] in self?.close() }
        ))
        window.center()
        // App quit does not call `windowShouldClose`; save before the process
        // goes away instead of dropping the shapes.
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.saveForTermination()
            }
        }
    }

    private func saveForTermination() {
        guard draft.unsaved else { return }
        if let saved = persist() {
            Log.shared.info("Annotator: saved to \(saved.path) while quitting", source: "capture")
        } else {
            Log.shared.error(
                "Annotator: could not save annotations while quitting: \(saveError ?? "unknown error")",
                source: "capture"
            )
        }
    }

    private var saveError: String?

    /// The original file when there is one, otherwise a temp copy. Returns the
    /// path actually written so the caller can tell the user.
    private func persist() -> URL? {
        saveError = nil
        if editor.sourceURL != nil {
            do {
                let url = try editor.save()
                draft.unsaved = false
                return url
            } catch {
                saveError = error.localizedDescription
                Log.shared.error("Annotator: could not save annotations: \(error.localizedDescription)", source: "capture")
                return nil
            }
        }
        do {
            let url = try editor.save(to: tempDestination())
            draft.unsaved = false
            return url
        } catch {
            saveError = error.localizedDescription
            Log.shared.error("Annotator: could not save annotations: \(error.localizedDescription)", source: "capture")
            return nil
        }
    }

    private func persistAsync() async -> URL? {
        saveError = nil
        if editor.sourceURL != nil {
            do {
                let url = try await editor.saveAsync()
                draft.unsaved = false
                return url
            } catch {
                saveError = error.localizedDescription
                Log.shared.error("Annotator: could not save annotations: \(error.localizedDescription)", source: "capture")
                return nil
            }
        }
        do {
            let url = try await editor.saveAsync(to: tempDestination())
            draft.unsaved = false
            return url
        } catch {
            saveError = error.localizedDescription
            Log.shared.error("Annotator: could not save annotations: \(error.localizedDescription)", source: "capture")
            return nil
        }
    }

    private func presentSaveError() {
        // Native by necessity: an error the user must acknowledge before closing.
        let alert = NSAlert()
        alert.messageText = "Could not save the annotations"
        alert.informativeText = saveError ?? "The file could not be written."
        alert.alertStyle = .critical
        alert.addButton(withTitle: "OK")
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private func tempDestination() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Palette Annotations", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970)
        return directory.appendingPathComponent("annotated-\(stamp).png")
    }

    private var closePromptText: String {
        if let source = editor.sourceURL {
            return "Save changes to \(source.lastPathComponent)? If Palette quits, they are saved there automatically."
        }
        return "This image has no file yet. Save writes a copy to a temporary file; if Palette quits, it saves there automatically."
    }

    /// Red button, ⌘W and File > Close all land here.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard draft.unsaved else { return true }
        Log.shared.info("Annotator: close prompted with unsaved changes", source: "capture")
        // Native by necessity: a save/discard/cancel sheet on window close.
        let alert = NSAlert()
        alert.messageText = "Save annotations?"
        alert.informativeText = closePromptText
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: sender) { [weak self] response in
            Task { @MainActor in
                guard let self else { return }
                switch response {
                case .alertFirstButtonReturn:
                    if await self.persistAsync() != nil {
                        self.forceClose()
                    } else {
                        self.presentSaveError()
                    }
                case .alertSecondButtonReturn:
                    self.draft.unsaved = false
                    self.forceClose()
                default:
                    break
                }
            }
        }
        return false
    }

    private func forceClose() {
        draft.unsaved = false
        window?.close()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The image canvas keeps its neutral backdrop; only the window chrome follows the theme.
    func apply(theme: Theme) {
        window?.appearance = theme.nsAppearance
        window?.backgroundColor = theme.nsColor(theme.palette.bg)
    }

    func show() {
        guard let window else { return }
        if WindowPresentation.isScripted {
            // The script posts drag events by window number; no focus needed.
            WindowPresentation.present(window)
            return
        }
        // Palette is an accessory app (LSUIElement), so its windows never become
        // key on their own and the canvas would not receive clicks.
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        showWindow(nil)
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        window.makeKeyAndOrderFront(nil)
        window.makeKey()
    }

    func windowWillClose(_ notification: Notification) {
        if let terminateObserver {
            NotificationCenter.default.removeObserver(terminateObserver)
            self.terminateObserver = nil
        }
        onClose?()
    }
}

/// Plain capsules instead of AppKit push buttons: the stock bezel drew a
/// white pill with invisible text inside a dark window.
struct PillButton: ButtonStyle {
    var theme: Theme

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(theme.color(theme.palette.fg))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(theme.color(theme.palette.elevated).opacity(configuration.isPressed ? 0.5 : 0.85))
                    .overlay(Capsule().strokeBorder(theme.color(theme.palette.border), lineWidth: 0.5))
            )
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Capsule())
    }
}

struct AnnotateView: View {
    @ObservedObject var editor: AnnotationEditor
    @ObservedObject var draft: AnnotateDraftState
    @ObservedObject var themeManager: ThemeManager
    var onCopiedToPasteboard: ((PaletteClipboardCopy) -> Void)?
    var close: () -> Void

    @State private var dragStart: CGPoint?
    @State private var dragCurrent: CGPoint?
    @State private var moving: Moving?
    @State private var resizing: Resizing?
    @State private var changeBegun = false
    @State private var textEntry: TextEntry?
    @State private var zoom: CGFloat = 1
    @State private var toast: String?
    @State private var toastToken = 0
    @FocusState private var textFocused: Bool

    private struct Moving {
        var index: Int
        var original: AnnotationShape
        var start: CGPoint
    }

    private struct Resizing {
        var index: Int
        var original: AnnotationShape
    }

    private struct TextEntry {
        var point: CGPoint
        var value: String
    }

    private let palette: [NSColor] = [.systemRed, .systemYellow, .systemGreen, .systemBlue, .white, .black]
    /// Image editing gets a fixed neutral backdrop; the theme must not tint it.
    private let canvasBackdrop = Color(white: 0.10)

    private var theme: Theme { themeManager.theme }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            GeometryReader { geo in
                let base = fittedSize(in: geo.size)
                let canvas = CGSize(width: base.width * zoom, height: base.height * zoom)
                ScrollView([.horizontal, .vertical]) {
                    ZStack {
                        canvasBackdrop
                        canvasView(canvas)
                    }
                    .frame(
                        width: max(canvas.width, geo.size.width),
                        height: max(canvas.height, geo.size.height)
                    )
                }
                .background(canvasBackdrop)
                .overlay(alignment: .top) { toastView }
                .task(id: toastToken) {
                    guard toast != nil else { return }
                    try? await Task.sleep(nanoseconds: UInt64(CopyToastTiming.visible * 1_000_000_000))
                    withAnimation { toast = nil }
                }
            }
        }
        .onKeyPress(.delete) {
            guard editor.selected != nil else { return .ignored }
            editor.removeSelected()
            draft.unsaved = true
            return .handled
        }
        .onKeyPress(.deleteForward) {
            guard editor.selected != nil else { return .ignored }
            editor.removeSelected()
            draft.unsaved = true
            return .handled
        }
        .onKeyPress(.escape) {
            if textEntry != nil {
                textEntry = nil
                return .handled
            }
            return cancelDrag() ? .handled : .ignored
        }
    }

    // MARK: - Canvas

    private func canvasView(_ size: CGSize) -> some View {
        let rect = CGRect(origin: .zero, size: size)
        return Canvas { context, _ in
            context.draw(Image(nsImage: editor.image), in: rect)
            for (index, shape) in editor.shapes.enumerated() {
                draw(shape, context: &context, fitted: rect)
                if index == editor.selected {
                    drawSelection(shape, context: &context, fitted: rect)
                }
            }
            drawDragPreview(context: &context, fitted: rect)
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .overlay {
            CanvasRightClick { point, size in
                showCanvasMenu(at: point, size: size, screen: NSEvent.mouseLocation)
            }
        }
        .gesture(drag(in: rect))
        .overlay(alignment: .topLeading) { textFieldOverlay(size) }
    }

    private func textFieldOverlay(_ size: CGSize) -> some View {
        Group {
            if let entry = textEntry {
                TextField("Text", text: Binding(
                    get: { textEntry?.value ?? "" },
                    set: { textEntry?.value = $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .font(theme.font(size: theme.previewTextSize))
                .frame(width: 180)
                .focused($textFocused)
                .onSubmit { commitText() }
                .position(x: entry.point.x * size.width, y: entry.point.y * size.height)
            }
        }
    }

    private var toastView: some View {
        Group {
            if let toast {
                CaptureToastView(message: toast, theme: theme)
            }
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 8) {
            ForEach(AnnotateTool.allCases) { tool in
                toolButton(tool)
            }
            Divider().frame(height: 18)
            ForEach(palette, id: \.self) { colour in
                Button {
                    editor.color = colour
                } label: {
                    Circle()
                        .fill(Color(nsColor: colour))
                        .frame(width: 14, height: 14)
                        .overlay(
                            Circle().strokeBorder(
                                theme.color(theme.palette.fg).opacity(editor.color == colour ? 0.9 : 0.2),
                                lineWidth: 1.5
                            )
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Colour")
            }
            if editor.tool == .text {
                Stepper(value: $editor.textSize, in: 0.02...0.15, step: 0.005) {
                    Text("Aa \(Int(editor.textSize * 100))").font(.system(size: 10)).monospacedDigit()
                }
                .frame(width: 92)
                .accessibilityLabel("Text size")
            } else {
                Slider(value: $editor.lineWidth, in: 0.001...0.02)
                    .frame(width: 70)
                    .accessibilityLabel("Line width")
            }
            Divider().frame(height: 18)
            Button { zoom = max(0.25, zoom / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }
                .keyboardShortcut("-", modifiers: .command)
                .buttonStyle(.plain)
                .accessibilityLabel("Zoom out")
            Text("\(Int((zoom * 100).rounded()))%")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 38)
            Button { zoom = min(4, zoom * 1.25) } label: { Image(systemName: "plus.magnifyingglass") }
                .keyboardShortcut("=", modifiers: .command)
                .buttonStyle(.plain)
                .accessibilityLabel("Zoom in")
            Button { zoom = 1 } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .keyboardShortcut("0", modifiers: .command)
                .buttonStyle(.plain)
                .accessibilityLabel("Fit")
            Spacer()
            Button("Undo") { undo() }
                .disabled(!editor.canUndo)
                .keyboardShortcut("z", modifiers: .command)
            Button("Copy") { copyImage() }
                .keyboardShortcut("c", modifiers: .command)
            Button("Copy Text") { recognizeText(openLink: false) }
            Button("Open Link") { recognizeText(openLink: true) }
            Button("Save As") { saveAs() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            Button("Save") { saveTapped() }
                .keyboardShortcut("s", modifiers: .command)
            Button("Pin") {
                // The pin reuses the file already captured, never a fresh shot.
                guard let path = editor.sourceURL?.path else { return }
                NotificationCenter.default.post(name: .palettePinRequest, object: path)
            }
            .disabled(editor.sourceURL == nil)
            .help("Float the shot above other windows; hold ⌥ to move, resize or zoom")
            .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Done") { finish() }
                .keyboardShortcut(.escape, modifiers: [])
        }
        .buttonStyle(PillButton(theme: theme))
        .controlSize(.small)
        .padding(.horizontal, 10)
        .frame(height: 44)
        .background {
            ZStack {
                theme.color(theme.palette.bg)
                GlassSurface(shape: Rectangle(), tint: theme.color(theme.palette.elevated).opacity(0.55))
            }
        }
    }

    private func toolButton(_ tool: AnnotateTool) -> some View {
        Button {
            editor.tool = tool
            editor.selected = nil
        } label: {
            Label(tool.title, systemImage: tool.symbol)
                .labelStyle(.iconOnly)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(editor.tool == tool ? theme.color(theme.palette.accent).opacity(0.25) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help(tool.title)
        .accessibilityLabel(tool.title)
    }

    // MARK: - Geometry

    private func fittedSize(in view: CGSize) -> CGSize {
        let image = editor.image.size
        guard image.width > 0, image.height > 0 else { return .zero }
        let scale = min(view.width / image.width, view.height / image.height)
        return CGSize(width: image.width * scale, height: image.height * scale)
    }

    private func fraction(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        guard rect.width > 0, rect.height > 0 else { return .zero }
        return CGPoint(
            x: min(1, max(0, (point.x - rect.minX) / rect.width)),
            y: min(1, max(0, (point.y - rect.minY) / rect.height))
        )
    }

    // MARK: - Drawing

    private func draw(_ shape: AnnotationShape, context: inout GraphicsContext, fitted: CGRect) {
        let colour = Color(nsColor: shape.color)
        switch shape {
        case let .arrow(from, to, _, width):
            let start = CGPoint(x: fitted.minX + from.x * fitted.width, y: fitted.minY + from.y * fitted.height)
            let end = CGPoint(x: fitted.minX + to.x * fitted.width, y: fitted.minY + to.y * fitted.height)
            let line = max(1, width * fitted.width)
            var path = Path()
            path.move(to: start)
            path.addLine(to: end)
            let angle = atan2(end.y - start.y, end.x - start.x)
            let head = max(line * 4.5, 10)
            let barb = CGFloat.pi / 7
            path.move(to: CGPoint(x: end.x - head * cos(angle - barb), y: end.y - head * sin(angle - barb)))
            path.addLine(to: end)
            path.addLine(to: CGPoint(x: end.x - head * cos(angle + barb), y: end.y - head * sin(angle + barb)))
            context.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))

        case let .rectangle(rect, _, width):
            let target = CGRect(
                x: fitted.minX + rect.minX * fitted.width,
                y: fitted.minY + rect.minY * fitted.height,
                width: rect.width * fitted.width,
                height: rect.height * fitted.height
            )
            context.stroke(Path(target), with: .color(colour), lineWidth: max(1, width * fitted.width))

        case let .text(at, text, size, _, _):
            let fontSize = max(7, size * fitted.height)
            var resolved = context.resolve(
                Text(text).font(.system(size: fontSize, weight: .semibold)).foregroundColor(colour)
            )
            resolved.shading = .color(colour)
            context.draw(resolved, at: CGPoint(x: fitted.minX + at.x * fitted.width, y: fitted.minY + at.y * fitted.height), anchor: .topLeading)
        }
    }

    private func drawSelection(_ shape: AnnotationShape, context: inout GraphicsContext, fitted: CGRect) {
        func point(_ p: CGPoint) -> CGPoint {
            CGPoint(x: fitted.minX + p.x * fitted.width, y: fitted.minY + p.y * fitted.height)
        }
        let accent = theme.color(theme.palette.accent)
        let box: CGRect
        switch shape {
        case let .arrow(from, to, _, _):
            box = CGRect(
                x: min(point(from).x, point(to).x),
                y: min(point(from).y, point(to).y),
                width: abs(point(to).x - point(from).x),
                height: abs(point(to).y - point(from).y)
            )
        case let .rectangle(rect, _, _):
            box = CGRect(
                x: fitted.minX + rect.minX * fitted.width,
                y: fitted.minY + rect.minY * fitted.height,
                width: rect.width * fitted.width,
                height: rect.height * fitted.height
            )
        case let .text(at, _, _, _, measured):
            box = CGRect(
                x: fitted.minX + at.x * fitted.width,
                y: fitted.minY + at.y * fitted.height,
                width: measured.width * fitted.width,
                height: measured.height * fitted.height
            )
        }
        let padded = box.insetBy(dx: -4, dy: -4)
        context.stroke(Path(padded), with: .color(accent), style: StrokeStyle(lineWidth: 1))
        // Text is single-line and scales by font size, so the only handle is
        // the bottom-right corner that grows or shrinks it.
        if case .text = shape {
            let handle = CGRect(x: padded.maxX - 3.5, y: padded.maxY - 3.5, width: 7, height: 7)
            context.fill(Path(handle), with: .color(accent))
        }
    }

    private func resizeHandle(_ shape: AnnotationShape, in fitted: CGRect) -> CGPoint? {
        guard case let .text(at, _, _, _, box) = shape else { return nil }
        // The same 4 pt outset the selection outline uses, so the drawn square
        // and the grab point are the same spot.
        return CGPoint(
            x: fitted.minX + (at.x + box.width) * fitted.width + 4,
            y: fitted.minY + (at.y + box.height) * fitted.height + 4
        )
    }

    /// True when a canvas point (image fractions) lands on the selected text's
    /// bottom-right handle, within a comfortable grab radius in view points.
    private func isOnResizeHandle(_ point: CGPoint, in fitted: CGRect) -> Bool {
        guard let selected = editor.selected,
              editor.shapes.indices.contains(selected),
              let handle = resizeHandle(editor.shapes[selected], in: fitted) else { return false }
        let local = CGPoint(x: fitted.minX + point.x * fitted.width, y: fitted.minY + point.y * fitted.height)
        return hypot(local.x - handle.x, local.y - handle.y) <= 8
    }

    /// The text size a corner drag asks for: the drag is projected onto the
    /// box diagonal so the handle follows the corner instead of jumping when
    /// the pointer wobbles off-axis.
    private func resizedSize(_ original: AnnotationShape, delta: CGPoint, in fitted: CGRect) -> CGFloat? {
        guard case let .text(_, _, size, _, box) = original, box.width > 0, box.height > 0 else { return nil }
        let diagonal = CGPoint(x: box.width * fitted.width, y: box.height * fitted.height)
        let lengthSquared = diagonal.x * diagonal.x + diagonal.y * diagonal.y
        guard lengthSquared > 0 else { return nil }
        let drag = CGPoint(x: delta.x * fitted.width, y: delta.y * fitted.height)
        let scale = 1 + (drag.x * diagonal.x + drag.y * diagonal.y) / lengthSquared
        return size * scale
    }

    private func drawDragPreview(context: inout GraphicsContext, fitted: CGRect) {
        guard moving == nil, let start = dragStart, let current = dragCurrent else { return }
        let colour = Color(nsColor: editor.color)
        let line = max(1, editor.lineWidth * fitted.width)
        switch editor.tool {
        case .pointer:
            break
        case .arrow:
            var path = Path()
            path.move(to: start)
            path.addLine(to: current)
            context.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: line, lineCap: .round))
        case .rectangle:
            let rect = CGRect(
                x: min(start.x, current.x),
                y: min(start.y, current.y),
                width: abs(current.x - start.x),
                height: abs(current.y - start.y)
            )
            context.stroke(Path(rect), with: .color(colour), lineWidth: line)
        case .crop:
            let rect = CGRect(
                x: min(start.x, current.x),
                y: min(start.y, current.y),
                width: abs(current.x - start.x),
                height: abs(current.y - start.y)
            )
            context.stroke(Path(rect), with: .color(colour), lineWidth: 1.5)
            let outside = Path(fitted).subtracting(Path(rect))
            context.fill(outside, with: .color(Color.black.opacity(0.45)))
        case .text:
            break
        }
    }

    // MARK: - Gestures

    private func drag(in rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if dragStart == nil {
                    dragStart = value.startLocation
                    let startFraction = fraction(value.startLocation, in: rect)
                    if editor.tool == .pointer {
                        if isOnResizeHandle(startFraction, in: rect), let index = editor.selected {
                            resizing = Resizing(index: index, original: editor.shapes[index])
                        } else if let index = editor.hitTest(startFraction) {
                            editor.selected = index
                            moving = Moving(index: index, original: editor.shapes[index], start: startFraction)
                            changeBegun = false
                        } else {
                            editor.selected = nil
                        }
                    }
                }
                dragCurrent = value.location

                if let resizing {
                    let current = fraction(value.location, in: rect)
                    let start = fraction(value.startLocation, in: rect)
                    let delta = CGPoint(x: current.x - start.x, y: current.y - start.y)
                    if delta != .zero, !changeBegun {
                        editor.beginChange()
                        changeBegun = true
                    }
                    if changeBegun, let size = resizedSize(resizing.original, delta: delta, in: rect),
                       let shape = editor.resizedText(at: resizing.index, to: size) {
                        editor.replace(resizing.index, with: shape)
                    }
                    return
                }

                if let moving {
                    let current = fraction(value.location, in: rect)
                    let delta = CGPoint(x: current.x - moving.start.x, y: current.y - moving.start.y)
                    // A click that selects without moving must not add an undo
                    // step; the first real movement records one.
                    if delta != .zero, !changeBegun {
                        editor.beginChange()
                        changeBegun = true
                    }
                    if changeBegun {
                        editor.replace(moving.index, with: moving.original.offset(by: delta))
                    }
                }
            }
            .onEnded { value in
                defer {
                    dragStart = nil
                    dragCurrent = nil
                    changeBegun = false
                }
                if self.resizing != nil {
                    self.resizing = nil
                    let distance = hypot(value.location.x - value.startLocation.x, value.location.y - value.startLocation.y)
                    if distance > 1 { draft.unsaved = true }
                    return
                }
                if self.moving != nil {
                    self.moving = nil
                    let distance = hypot(value.location.x - value.startLocation.x, value.location.y - value.startLocation.y)
                    if distance > 1 { draft.unsaved = true }
                    return
                }
                guard editor.tool != .pointer else { return }
                let start = fraction(value.startLocation, in: rect)
                let end = fraction(value.location, in: rect)
                switch editor.tool {
                case .pointer:
                    return
                case .arrow:
                    guard hypot(end.x - start.x, end.y - start.y) > 0.01 else { return }
                    editor.add(.arrow(from: start, to: end, color: editor.color, width: editor.lineWidth))
                    draft.unsaved = true
                case .rectangle:
                    let box = CGRect(
                        x: min(start.x, end.x),
                        y: min(start.y, end.y),
                        width: abs(end.x - start.x),
                        height: abs(end.y - start.y)
                    )
                    guard box.width > 0.01, box.height > 0.01 else { return }
                    editor.add(.rectangle(rect: box, color: editor.color, width: editor.lineWidth))
                    draft.unsaved = true
                case .text:
                    textEntry = TextEntry(point: start, value: "")
                    DispatchQueue.main.async { textFocused = true }
                case .crop:
                    let box = CGRect(
                        x: min(start.x, end.x),
                        y: min(start.y, end.y),
                        width: abs(end.x - start.x),
                        height: abs(end.y - start.y)
                    )
                    editor.crop(to: box)
                    draft.unsaved = true
                    notify("Cropped · ⌘Z to undo")
                }
            }
    }

    private func commitText() {
        guard let entry = textEntry else { return }
        let text = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
        textEntry = nil
        guard !text.isEmpty else { return }
        editor.addText(at: entry.point, text: text)
        draft.unsaved = true
    }

    /// Right-click selects the mark under the pointer and offers Delete in the
    /// non-tracking palette menu, so global hotkeys keep working while it is up.
    private func showCanvasMenu(at point: CGPoint, size: CGSize, screen: NSPoint) {
        guard let index = editor.hitTest(fraction(point, in: CGRect(origin: .zero, size: size))) else {
            editor.selected = nil
            return
        }
        editor.selected = index
        PaletteMenuController.shared.show(
            items: [PaletteMenuItem(id: "delete", title: "Delete", shortcut: "⌫")],
            at: screen,
            theme: theme
        ) { [editor, draft] id in
            guard id == "delete" else { return }
            editor.removeSelected()
            draft.unsaved = true
        }
    }

    // MARK: - Actions

    private func notify(_ message: String) {
        Log.shared.info("Annotator: \(message)", source: "capture")
        withAnimation { toast = message }
        toastToken += 1
    }

    private func undo() {
        editor.undo()
    }

    private func copyImage() {
        Task { @MainActor in
            guard let data = await editor.copyAsync() else {
                notify("Could not copy to the clipboard")
                return
            }
            onCopiedToPasteboard?(.image(PaletteClipboardImage(png: data)))
            draft.unsaved = false
            notify("Copied to the clipboard")
            closeAfterToast()
        }
    }

    /// On-device Vision read of the image being edited. The window stays open so
    /// the result is visible; links are validated as http(s) before opening.
    private func recognizeText(openLink: Bool) {
        let image = editor.image
        Task { @MainActor in
            guard let recognition = try? await ImageTextRecognition.recognize(image) else {
                notify("Text recognition failed")
                return
            }
            if openLink {
                guard let raw = recognition.firstLink,
                      ImageTextRecognition.isOpenable(raw),
                      let url = URL(string: raw) else {
                    notify("No link found")
                    return
                }
                guard NSWorkspace.shared.open(url) else {
                    Log.shared.error("Annotator: could not open \(url.absoluteString)", source: "capture")
                    notify("Could not open \(url.host ?? raw)")
                    return
                }
                notify("Opened \(url.host ?? raw)")
            } else {
                guard !recognition.text.isEmpty else {
                    notify("No text found")
                    return
                }
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                guard pasteboard.setString(recognition.text, forType: .string) else {
                    notify("Could not copy text to the clipboard")
                    return
                }
                ClipboardMonitor.notePaletteWrite(pasteboard.changeCount)
                notify("Text copied (\(recognition.text.count) chars)")
            }
        }
    }

    private func closeAfterToast() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(CopyToastTiming.beforeClose * 1_000_000_000))
            close()
        }
    }

    @discardableResult
    private func save() async -> Bool {
        do {
            let url = try await editor.saveAsync()
            draft.unsaved = false
            notify("Saved \(url.lastPathComponent)")
            closeAfterToast()
            return true
        } catch {
            Log.shared.error("Annotator: save failed: \(error.localizedDescription)", source: "capture")
            notify("Save failed: \(error.localizedDescription)")
            return false
        }
    }

    private func saveAs() {
        guard let source = editor.sourceURL else {
            notify("This image has no source to copy from")
            return
        }
        // Native by necessity: the file browser is macOS-owned.
        let panel = NSSavePanel()
        let base = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension.isEmpty ? "png" : source.pathExtension
        panel.nameFieldStringValue = "\(base)-annotated.\(ext)"
        panel.allowedContentTypes = ext.lowercased() == "jpg" || ext.lowercased() == "jpeg" ? [.jpeg] : [.png]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            do {
                _ = try await editor.saveAsync(to: url)
                draft.unsaved = false
                notify("Saved \(url.lastPathComponent)")
                closeAfterToast()
            } catch {
                notify("Save failed: \(error.localizedDescription)")
            }
        }
    }

    private func saveTapped() {
        Task { @MainActor in
            _ = await save()
        }
    }

    private func finish() {
        // Escape owns a drag in flight before it owns "Done": the Done button
        // carries the shortcut, so a cancel must be handled here too.
        if cancelDrag() { return }
        Task { @MainActor in
            if draft.unsaved, !(await save()) { return }
            close()
        }
    }

    /// Puts a move or resize still under the mouse back where it started. The
    /// gesture keeps delivering events until the button is released, so the
    /// drag state is dropped and the rest of the gesture is ignored.
    @discardableResult
    private func cancelDrag() -> Bool {
        if let resizing {
            editor.replace(resizing.index, with: resizing.original)
            self.resizing = nil
        } else if let moving {
            editor.replace(moving.index, with: moving.original)
            self.moving = nil
        } else {
            return false
        }
        return true
    }
}

/// Catches right-clicks on the canvas and reports the point in the view's own
/// flipped (top-left) space, which is the same space the Canvas draws in. Left
/// clicks and drags pass straight through to the SwiftUI gesture.
private struct CanvasRightClick: NSViewRepresentable {
    let onRightClick: (CGPoint, CGSize) -> Void

    func makeNSView(context: Context) -> CanvasRightClickView {
        let view = CanvasRightClickView()
        view.onRightClick = onRightClick
        return view
    }

    func updateNSView(_ nsView: CanvasRightClickView, context: Context) {
        nsView.onRightClick = onRightClick
    }
}

private final class CanvasRightClickView: NSView {
    var onRightClick: ((CGPoint, CGSize) -> Void)?

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard NSApp.currentEvent?.type == .rightMouseDown else { return nil }
        return super.hitTest(point)
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?(convert(event.locationInWindow, from: nil), bounds.size)
    }
}
