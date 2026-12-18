import AppKit
import PaletteCore
import PalettePlatform

/// Tracks whether a recording owns a boundary overlay and reports show/hide
/// through an injectable presenter so lifecycle rules are testable.
@MainActor
final class RecordingBoundaryCoordinator {
    private(set) var active: RecordingOptions?
    var present: ((RecordingOptions?) -> Void)?
    private var screenObserver: NSObjectProtocol?

    var isShowing: Bool { active != nil }

    init(present: ((RecordingOptions?) -> Void)? = nil) {
        self.present = present
    }

    func started(_ options: RecordingOptions) {
        active = options
        startObservingScreenChanges()
        present?(options)
    }

    func stopped() {
        guard active != nil else { return }
        active = nil
        stopObservingScreenChanges()
        present?(nil)
    }

    func failed() {
        stopped()
    }

    func quit() {
        stopped()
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

    /// Re-publishes the active options so the overlay recomputes its boundary
    /// pieces against the new screen list.
    func screenParametersChanged() {
        guard let active else { return }
        present?(active)
    }
}

/// Click-through outline around the area being recorded: no fill or dimming,
/// so the content under it stays readable. `sharingType = .none` keeps the
/// border out of the capture itself.
@MainActor
final class RecordingBoundaryOverlay {
    private var panels: [BoundaryPanel] = []
    private(set) var presented: [BoundaryWindow] = []

    var isVisible: Bool { !panels.isEmpty }
    var views: [NSView] { panels.compactMap(\.contentView) }

    func show(options: RecordingOptions, screens: [NSScreen]? = nil, displays: [CaptureDisplay]? = nil) {
        hide()
        guard !WindowPresentation.isScripted else { return }
        let liveScreens = screens ?? NSScreen.screens
        guard !liveScreens.isEmpty else { return }
        let boundaryScreens = liveScreens.map { screen in
            BoundaryScreen(
                frame: screen.frame,
                displayID: (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
                    .uint32Value
            )
        }
        let liveDisplays = displays ?? CaptureDisplays.active()
        let selectedID = liveDisplays.first { $0.index == options.display }?.displayID
        let models = RecordingBoundary.windows(
            options: options,
            screens: boundaryScreens,
            mainDisplayHeight: CGDisplayBounds(CGMainDisplayID()).height,
            selectedDisplayID: selectedID
        )
        presented = models
        for model in models {
            let panel = BoundaryPanel(
                contentRect: NSRect(origin: .zero, size: model.frame.size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.setFrame(model.frame, display: true)
            panel.isFloatingPanel = true
            panel.level = .statusBar
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.isMovable = false
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.sharingType = .none
            panel.contentView = RecordingBoundaryView(
                frame: NSRect(origin: .zero, size: model.frame.size),
                outline: model.outline
            )
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        Log.shared.info(
            "Recording boundary shown on \(panels.count) screen(s) (target \(options.target.rawValue))",
            source: "capture"
        )
    }

    func hide() {
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
        presented.removeAll()
    }

    /// Script-only render of the boundary views without ordering anything on
    /// screen. Returns one view per computed boundary piece.
    func scriptViews(
        options: RecordingOptions,
        screens: [BoundaryScreen],
        mainDisplayHeight: CGFloat,
        selectedDisplayID: UInt32?
    ) -> [NSView] {
        let models = RecordingBoundary.windows(
            options: options,
            screens: screens,
            mainDisplayHeight: mainDisplayHeight,
            selectedDisplayID: selectedDisplayID
        )
        return models.map { model in
            let view = RecordingBoundaryView(
                frame: NSRect(origin: .zero, size: model.frame.size),
                outline: model.outline
            )
            view.layoutSubtreeIfNeeded()
            return view
        }
    }
}

private final class BoundaryPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class RecordingBoundaryView: NSView {
    let outline: CGRect

    override var isFlipped: Bool { true }

    init(frame: NSRect, outline: CGRect) {
        self.outline = outline
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        // Only the outline: the inside stays untouched so recording content
        // underneath is never obscured.
        let shadow = NSBezierPath(rect: outline)
        shadow.lineWidth = 3
        NSColor.black.withAlphaComponent(0.55).setStroke()
        shadow.stroke()
        let border = NSBezierPath(rect: outline)
        border.lineWidth = 1.5
        NSColor.systemRed.setStroke()
        border.stroke()
        drawRECBadge()
    }

    private func drawRECBadge() {
        let text = "REC"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let dot: CGFloat = 7
        let padding = NSSize(width: 6, height: 4)
        let width = padding.width * 2 + dot + 4 + size.width
        let height = size.height + padding.height * 2
        let x = min(max(outline.minX, 0) + 8, max(0, bounds.width - width - 2))
        let y = min(max(outline.minY, 0) + 8, max(0, bounds.height - height - 2))
        let pill = CGRect(x: x, y: y, width: width, height: height)
        NSColor.systemRed.withAlphaComponent(0.92).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4).fill()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: CGRect(
            x: pill.minX + padding.width,
            y: pill.midY - dot / 2,
            width: dot,
            height: dot
        )).fill()
        (text as NSString).draw(
            at: CGPoint(x: pill.minX + padding.width + dot + 4, y: pill.minY + padding.height),
            withAttributes: attributes
        )
    }
}
