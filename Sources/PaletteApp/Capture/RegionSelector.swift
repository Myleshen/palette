import AppKit
import PaletteCore
import PalettePlatform

/// Interactive drag-to-select region tool shown over every display. One
/// borderless panel covers each screen; only the screen dragged on matters.
@MainActor
final class RegionSelectorController {
    private var panels: [RegionSelectorPanel] = []
    private var views: [RegionSelectorView] = []
    private var continuation: CheckedContinuation<CaptureRegion?, Never>?
    private var active = false
    private var currentExisting: CaptureRegion?
    private var screenObserver: NSObjectProtocol?
    var screenProvider: () -> [NSScreen] = { NSScreen.screens }

    var isPresented: Bool { active }
    var snapshotView: NSView? { views.first }

    func select(existing: CaptureRegion?) async -> CaptureRegion? {
        if active { finish(nil) }
        // A scripted run must not paint over the user's desktop.
        if WindowPresentation.isScripted {
            Log.shared.info("Script mode: region selector suppressed", source: "app")
            return nil
        }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            active = true
            currentExisting = existing
            startObservingScreenChanges()
            present(existing: existing, interactive: true)
        }
    }

    private func present(existing: CaptureRegion?, interactive: Bool, only screen: NSScreen? = nil) {
        closePanels()
        let screens = screen.map { [$0] } ?? screenProvider()
        guard !screens.isEmpty else {
            finish(nil)
            return
        }
        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
        let pointer = NSEvent.mouseLocation
        let keyScreen = screens.first { $0.frame.contains(pointer) } ?? NSScreen.main ?? screens[0]
        for screen in screens {
            let frame = screen.frame
            let panel = RegionSelectorPanel(
                contentRect: NSRect(origin: .zero, size: frame.size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.level = .screenSaver
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = false
            panel.isMovable = false
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.setFrame(frame, display: true)

            let view = RegionSelectorView(
                frame: NSRect(origin: .zero, size: frame.size),
                panelFrame: frame,
                mainDisplayHeight: mainHeight
            )
            var existingLocal: CGRect?
            if let existing {
                let local = RegionGeometry.cgToLocal(
                    existing.cgRect,
                    inPanel: frame,
                    mainDisplayHeight: mainHeight
                )
                if local.intersects(CGRect(origin: .zero, size: frame.size)) {
                    existingLocal = local
                }
            }
            view.existingRect = existingLocal
            if interactive {
                view.onConfirm = { [weak self] region in self?.finish(region) }
                view.onCancel = { [weak self] in self?.finish(nil) }
                panel.contentView = view
                panel.makeFirstResponder(view)
            } else {
                panel.contentView = view
            }
            panels.append(panel)
            views.append(view)
        }
        guard interactive else { return }
        NSApp.activate()
        for panel in panels {
            if panel === keyScreenPanel(keyScreen, screens: screens) {
                panel.makeKeyAndOrderFront(nil)
            } else {
                panel.orderFrontRegardless()
            }
        }
        Log.shared.info("Region selector shown over \(panels.count) screen(s)", source: "app")
    }

    private func keyScreenPanel(_ keyScreen: NSScreen, screens: [NSScreen]) -> NSWindow? {
        guard let index = screens.firstIndex(of: keyScreen), index < panels.count else { return panels.first }
        return panels[index]
    }

    private func startObservingScreenChanges() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.screenParametersChanged() }
        }
    }

    private func stopObservingScreenChanges() {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        screenObserver = nil
    }

    func screenParametersChanged() {
        guard active, continuation != nil else { return }
        present(existing: currentExisting, interactive: true)
    }

    private func finish(_ region: CaptureRegion?) {
        let pending = continuation
        continuation = nil
        active = false
        currentExisting = nil
        stopObservingScreenChanges()
        closePanels()
        pending?.resume(returning: region)
    }

    private func closePanels() {
        for panel in panels where panel.isVisible {
            panel.orderOut(nil)
        }
        panels.removeAll()
        views.removeAll()
    }

    // MARK: - Scripted preview (never ordered onto the screen)

    func showScripted(existing: CaptureRegion?, screen: NSScreen? = nil) {
        guard WindowPresentation.isScripted else { return }
        present(
            existing: existing,
            interactive: false,
            only: screen ?? NSScreen.main ?? NSScreen.screens.first
        )
    }

    func scriptDrag(from start: CGPoint, to end: CGPoint) {
        (snapshotView as? RegionSelectorView)?.scriptDrag(from: start, to: end)
    }

    var scriptedRegion: CaptureRegion? {
        (snapshotView as? RegionSelectorView)?.currentRegion
    }

    func scriptCancel() {
        closePanels()
    }
}

private final class RegionSelectorPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class RegionSelectorView: NSView {
    let panelFrame: CGRect
    let mainDisplayHeight: CGFloat
    var existingRect: CGRect?
    var onConfirm: ((CaptureRegion) -> Void)?
    var onCancel: (() -> Void)?

    private var dragStart: CGPoint?
    private var dragCurrent: CGPoint?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(frame: NSRect, panelFrame: CGRect, mainDisplayHeight: CGFloat) {
        self.panelFrame = panelFrame
        self.mainDisplayHeight = mainDisplayHeight
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Geometry

    private var boundsRect: CGRect {
        CGRect(origin: .zero, size: bounds.size)
    }

    /// The live drag rectangle, or nil when the drag is too small.
    private var draftRect: CGRect? {
        guard let start = dragStart, let current = dragCurrent else { return nil }
        return RegionGeometry.normalized(from: start, to: current, in: boundsRect)
    }

    private var highlightRect: CGRect? {
        if let draft = draftRect { return draft }
        return existingRect
    }

    var currentRegion: CaptureRegion? {
        guard let local = highlightRect else { return nil }
        let cg = RegionGeometry.localToCG(
            local,
            inPanel: panelFrame,
            mainDisplayHeight: mainDisplayHeight
        )
        return CaptureRegion(cgRect: cg)
    }

    // MARK: - Events

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = localPoint(event)
        dragStart = point
        dragCurrent = point
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragCurrent = localPoint(event)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragCurrent = localPoint(event)
        if let region = currentRegion {
            onConfirm?(region)
        } else {
            dragStart = nil
            dragCurrent = nil
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // Esc
            onCancel?()
        case 36, 76: // Return, keypad Enter
            if let region = currentRegion {
                onConfirm?(region)
            }
        default:
            super.keyDown(with: event)
        }
    }

    private func localPoint(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(
            x: min(max(point.x, 0), bounds.width),
            y: min(max(point.y, 0), bounds.height)
        )
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        NSCursor.crosshair.set()
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let dim = NSColor.black.withAlphaComponent(0.28)
        if let rect = highlightRect, rect.width > 0, rect.height > 0 {
            let mask = NSBezierPath(rect: boundsRect)
            mask.appendRect(rect)
            mask.windingRule = .evenOdd
            dim.setFill()
            mask.fill()

            let shadow = NSBezierPath(rect: rect)
            shadow.lineWidth = 3
            NSColor.black.withAlphaComponent(0.55).setStroke()
            shadow.stroke()
            let border = NSBezierPath(rect: rect)
            border.lineWidth = 1.5
            NSColor.white.setStroke()
            border.stroke()
            drawSizeLabel(for: rect)
        } else {
            dim.setFill()
            NSBezierPath(rect: boundsRect).fill()
        }
        drawHint()
    }

    private func drawHint() {
        let text = "Drag to select an area · Return confirms · Esc cancels"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let padding = NSSize(width: 12, height: 7)
        let pill = CGRect(
            x: (bounds.width - size.width) / 2 - padding.width,
            y: 18,
            width: size.width + padding.width * 2,
            height: size.height + padding.height * 2
        )
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 8, yRadius: 8).fill()
        (text as NSString).draw(
            at: CGPoint(x: pill.minX + padding.width, y: pill.minY + padding.height),
            withAttributes: attributes
        )
    }

    private func drawSizeLabel(for rect: CGRect) {
        let text = "\(Int(rect.width.rounded())) × \(Int(rect.height.rounded()))"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let padding = NSSize(width: 8, height: 4)
        let labelWidth = size.width + padding.width * 2
        let labelHeight = size.height + padding.height * 2
        let above = rect.minY - labelHeight - 6
        let y = above >= 0 ? above : rect.minY + 6
        let pill = CGRect(
            x: min(max(rect.minX, 4), bounds.width - labelWidth - 4),
            y: y,
            width: labelWidth,
            height: labelHeight
        )
        NSColor.black.withAlphaComponent(0.78).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4).fill()
        (text as NSString).draw(
            at: CGPoint(x: pill.minX + padding.width, y: pill.minY + padding.height),
            withAttributes: attributes
        )
    }

    // MARK: - Scripted preview

    func scriptDrag(from start: CGPoint, to end: CGPoint) {
        dragStart = CGPoint(
            x: min(max(start.x, 0), bounds.width),
            y: min(max(start.y, 0), bounds.height)
        )
        dragCurrent = CGPoint(
            x: min(max(end.x, 0), bounds.width),
            y: min(max(end.y, 0), bounds.height)
        )
        needsDisplay = true
    }
}
