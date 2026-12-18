import AppKit
import PaletteCore
import PalettePlatform
import SwiftUI

@MainActor
final class CaptureDisplayChooserModel: ObservableObject {
    @Published private(set) var state: CaptureDisplayChooserState?

    var displays: [CaptureDisplay] { state?.displays ?? [] }
    var highlightedRow: Int { state?.highlightedIndex ?? 0 }
    var selectedDisplayIndex: Int? { state?.selectedDisplayIndex }

    func present(displays: [CaptureDisplay], pointerDisplayIndex: Int) {
        state = CaptureDisplayChooserState(
            displays: displays,
            pointerDisplayIndex: pointerDisplayIndex
        )
    }

    func move(_ delta: Int) {
        guard var current = state else { return }
        current.move(delta)
        state = current
    }

    @discardableResult
    func highlight(displayIndex: Int) -> Bool {
        guard var current = state else { return false }
        guard current.highlight(displayIndex: displayIndex) else { return false }
        state = current
        return true
    }

    /// Returns false when the refreshed list is too small to keep choosing
    /// (zero or one display), so the caller can cancel instead of capturing.
    @discardableResult
    func reload(displays: [CaptureDisplay], pointerDisplayIndex: Int) -> Bool {
        guard var current = state, displays.count > 1 else { return false }
        current.reload(displays: displays, pointerDisplayIndex: pointerDisplayIndex)
        state = current
        return true
    }
}

/// Non-tracking, non-activating display chooser. Return captures the
/// highlighted display, Escape cancels, arrows/Tab move, and a click selects
/// and captures straight away.
@MainActor
final class CaptureDisplayChooserController: NSWindowController {
    private let model = CaptureDisplayChooserModel()
    private var continuation: CheckedContinuation<Int?, Never>?
    private var screenObserver: NSObjectProtocol?
    var displayProvider: () -> [CaptureDisplay] = { CaptureDisplays.active() }

    var isOpen: Bool { continuation != nil && window?.isVisible == true }
    var snapshotView: NSView? { window?.contentView }
    var selectedDisplayIndex: Int? { model.selectedDisplayIndex }

    init() {
        let panel = CaptureChooserPanel(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: CaptureDisplayChooserView.width,
                height: CaptureDisplayChooserView.height(displayCount: 1)
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Choose a Display"
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        super.init(window: panel)
        panel.onKeyDown = { [weak self] event in self?.handleKey(event) ?? false }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(
        displays: [CaptureDisplay],
        pointerDisplayIndex: Int,
        theme: Theme
    ) async -> Int? {
        if continuation != nil { finish(nil) }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            model.present(displays: displays, pointerDisplayIndex: pointerDisplayIndex)
            let root = CaptureDisplayChooserView(
                model: model,
                theme: theme,
                confirm: { [weak self] index in self?.finish(index) },
                cancel: { [weak self] in self?.finish(nil) }
            )
            let size = NSSize(
                width: CaptureDisplayChooserView.width,
                height: CaptureDisplayChooserView.height(displayCount: displays.count)
            )
            let hosting: NSHostingView<CaptureDisplayChooserView>
            if let existing = window?.contentView as? NSHostingView<CaptureDisplayChooserView> {
                existing.rootView = root
                hosting = existing
            } else {
                hosting = NSHostingView(rootView: root)
                window?.contentView = hosting
            }
            hosting.sizingOptions = []
            layoutWindow(size: size)

            guard let window else { return }
            startObservingScreenChanges()
            if WindowPresentation.isScripted {
                window.orderFront(nil)
                Log.shared.info(
                    "Script mode: capture display chooser shown without activation (appActive=\(NSApp.isActive))",
                    source: "app"
                )
            } else {
                window.makeKeyAndOrderFront(nil)
                window.makeFirstResponder(nil)
            }
        }
    }

    private func layoutWindow(size: NSSize) {
        (window?.contentView as? NSHostingView<CaptureDisplayChooserView>)?.frame = NSRect(origin: .zero, size: size)
        let screen = PanelController.screenUnderPointer() ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = min(
            max(visible.minX + 8, visible.midX - size.width / 2),
            visible.maxX - size.width - 8
        )
        let y = min(
            max(visible.minY + 8, visible.midY - size.height / 2),
            visible.maxY - size.height - 8
        )
        let frame = NSRect(origin: NSPoint(x: x, y: y), size: size)
        window?.setFrame(frame, display: true)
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
        guard isOpen else { return }
        let displays = displayProvider()
        let pointer = CaptureDisplays.pointerDefault(in: displays)
        guard model.reload(displays: displays, pointerDisplayIndex: pointer) else {
            Log.shared.info(
                "Capture display chooser cancelled: displays changed (\(displays.count) active)",
                source: "app"
            )
            finish(nil)
            return
        }
        let size = NSSize(
            width: CaptureDisplayChooserView.width,
            height: CaptureDisplayChooserView.height(displayCount: displays.count)
        )
        layoutWindow(size: size)
    }

    private func finish(_ displayIndex: Int?) {
        guard let continuation else { return }
        self.continuation = nil
        stopObservingScreenChanges()
        window?.orderOut(nil)
        continuation.resume(returning: displayIndex)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 53: // Esc
            finish(nil)
            return true
        case 36, 76: // Return, keypad Enter
            if let index = model.selectedDisplayIndex { finish(index) }
            return true
        case 125, 124: // Down, Right
            model.move(1)
            return true
        case 126, 123: // Up, Left
            model.move(-1)
            return true
        case 48: // Tab
            model.move(event.modifierFlags.contains(.shift) ? -1 : 1)
            return true
        default:
            return false
        }
    }

    func scriptKey(_ event: NSEvent) -> Bool { handleKey(event) }

    @discardableResult
    func scriptSelect(displayIndex: Int) -> Bool {
        guard isOpen else { return false }
        let selected = model.highlight(displayIndex: displayIndex)
        Log.shared.info(
            "Capture display chooser select \(displayIndex): selected=\(model.selectedDisplayIndex ?? 0), appActive=\(NSApp.isActive)",
            source: "app"
        )
        return selected
    }

    @discardableResult
    func scriptConfirm() -> Bool {
        guard isOpen, let index = model.selectedDisplayIndex else { return false }
        Log.shared.info("Capture display chooser confirm: display \(index)", source: "app")
        finish(index)
        return true
    }

    @discardableResult
    func scriptCancel() -> Bool {
        guard isOpen else { return false }
        Log.shared.info("Capture display chooser cancel", source: "app")
        finish(nil)
        return true
    }
}

private final class CaptureChooserPanel: NSPanel {
    var onKeyDown: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) == true { return }
        super.keyDown(with: event)
    }
}

struct CaptureDisplayChooserView: View {
    static let width: CGFloat = 380
    static let rowHeight: CGFloat = 79
    static let rowSpacing: CGFloat = 8
    static let headerHeight: CGFloat = 42
    static let footerHeight: CGFloat = 36
    static let rowsPadding: CGFloat = 10
    static let maxHeight: CGFloat = 560
    static let maxRowsHeight: CGFloat = maxHeight - headerHeight - 2 - footerHeight

    static func rowContentHeight(displayCount: Int) -> CGFloat {
        let count = max(1, displayCount)
        return CGFloat(count) * rowHeight + CGFloat(max(0, count - 1)) * rowSpacing + rowsPadding * 2
    }

    static func rowViewportHeight(displayCount: Int) -> CGFloat {
        min(rowContentHeight(displayCount: displayCount), maxRowsHeight)
    }

    static func height(displayCount: Int) -> CGFloat {
        headerHeight + 1 + rowViewportHeight(displayCount: displayCount) + 1 + footerHeight
    }

    @ObservedObject var model: CaptureDisplayChooserModel
    let theme: Theme
    let confirm: (Int) -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle()
                .fill(theme.color(theme.palette.separator))
                .frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: model.displays.count > 5) {
                    VStack(spacing: Self.rowSpacing) {
                        ForEach(Array(model.displays.enumerated()), id: \.element.index) { row, display in
                            CaptureDisplayChooserRow(
                                display: display,
                                selected: row == model.highlightedRow,
                                theme: theme,
                                action: { confirm(display.index) }
                            )
                            .frame(height: Self.rowHeight)
                            .id(display.index)
                        }
                    }
                    .padding(Self.rowsPadding)
                }
                .frame(height: Self.rowViewportHeight(displayCount: model.displays.count))
                .onChange(of: model.highlightedRow) { _, row in
                    guard model.displays.indices.contains(row) else { return }
                    proxy.scrollTo(model.displays[row].index, anchor: .center)
                }
            }
            Rectangle()
                .fill(theme.color(theme.palette.separator))
                .frame(height: 1)
            footer
        }
        .frame(
            width: Self.width,
            height: Self.height(displayCount: model.displays.count),
            alignment: .top
        )
        .background(theme.color(theme.palette.bg))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(theme.color(theme.palette.border), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture-display-chooser")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.color(theme.palette.accent))
            Text("Choose a display")
                .font(theme.font(size: 13, weight: .semibold))
                .foregroundStyle(theme.color(theme.palette.fg))
            Spacer()
            Text(model.displays.count == 1 ? "1 display" : "\(model.displays.count) displays")
                .font(.system(size: 11))
                .foregroundStyle(theme.color(theme.palette.fgMuted))
        }
        .padding(.horizontal, 14)
        .frame(height: Self.headerHeight)
    }

    private var footer: some View {
        HStack(spacing: 7) {
            keyCap("↑↓ Tab")
            Text("Move")
            keyCap("↩")
            Text("Capture")
            Spacer(minLength: 6)
            keyCap("esc")
            Text("Cancel")
        }
        .font(.system(size: 11))
        .foregroundStyle(theme.color(theme.palette.fgMuted))
        .padding(.horizontal, 14)
        .frame(height: Self.footerHeight)
    }

    private func keyCap(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(theme.color(theme.palette.fg))
            .padding(.horizontal, 5)
            .frame(minWidth: 20, minHeight: 17)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(theme.color(theme.palette.elevated))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(theme.color(theme.palette.border), lineWidth: 0.5)
            )
    }
}

private struct CaptureDisplayChooserRow: View {
    let display: CaptureDisplay
    let selected: Bool
    let theme: Theme
    let action: () -> Void

    private var primary: Color {
        theme.color(selected ? theme.palette.selectionFg : theme.palette.fg)
    }

    private var secondary: Color {
        theme.color(selected ? theme.palette.selectionFg : theme.palette.fgMuted)
    }

    private var fill: Color {
        selected
            ? theme.color(theme.palette.selectionBg)
            : theme.color(theme.palette.elevated).opacity(0.35)
    }

    private var stroke: Color {
        selected ? theme.color(theme.palette.accent) : theme.color(theme.palette.border)
    }

    var body: some View {
        rowContent
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(stroke, lineWidth: selected ? 2 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .onTapGesture(perform: action)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(display.name))
            .accessibilityValue(Text(selected ? "Selected" : ""))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            DisplayThumbnailView(
                display: display,
                theme: theme,
                highlighted: selected,
                width: 112,
                height: 63
            )
            VStack(alignment: .leading, spacing: 3) {
                Text(display.name)
                    .font(theme.font(size: 13, weight: .semibold))
                    .foregroundStyle(primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("Display \(display.index) · \(display.width) × \(display.height)")
                    .font(.system(size: 11))
                    .foregroundStyle(secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.color(theme.palette.selectionFg))
            }
        }
    }
}
