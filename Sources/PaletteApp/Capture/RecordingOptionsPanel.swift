import AppKit
import Combine
import PaletteCore
import PalettePlatform
import SwiftUI

/// The state the options bar edits. A class so SwiftUI pickers mutate one
/// copy that the controller reads back on Record.
@MainActor
final class RecordingOptionsModel: ObservableObject {
    @Published var options: RecordingOptions
    /// Filled from a cache first, then from background discovery.
    @Published var displays: [CaptureDisplay]
    @Published var microphones: [(id: String, name: String)]
    let format: String

    init(
        options: RecordingOptions,
        displays: [CaptureDisplay],
        microphones: [(id: String, name: String)],
        format: String
    ) {
        self.options = options
        self.displays = displays
        self.microphones = microphones
        self.format = format.uppercased()
    }

    static func resolvedDisplay(
        keeping current: Int,
        previousDisplayID: UInt32?,
        in displays: [CaptureDisplay],
        pointerDisplayIndex: Int
    ) -> Int {
        guard !displays.isEmpty else { return current }
        if let previousDisplayID {
            if let match = displays.first(where: { $0.displayID == previousDisplayID }) {
                return match.index
            }
        } else if displays.contains(where: { $0.index == current }) {
            return current
        }
        if displays.contains(where: { $0.index == pointerDisplayIndex }) { return pointerDisplayIndex }
        return displays[0].index
    }

    func refreshDisplays(_ displays: [CaptureDisplay], pointerDisplayIndex: Int) {
        let previous = self.displays.first { $0.index == options.display }
        let resolved = Self.resolvedDisplay(
            keeping: options.display,
            previousDisplayID: previous?.displayID,
            in: displays,
            pointerDisplayIndex: pointerDisplayIndex
        )
        self.displays = displays
        options.display = resolved
    }
}

/// Asked once per recording: audio, microphone, display and area. The bar is
/// ordered out before `screencapture` runs so it never lands in the file.
@MainActor
final class RecordingOptionsPanelController: NSWindowController, NSWindowDelegate {
    private let model: RecordingOptionsModel
    private let themeManager: ThemeManager
    private var hostingView: NSHostingView<RecordingOptionsBarView>!
    var onRecord: ((RecordingOptions) -> Void)?
    var onCancel: (() -> Void)?
    /// Runs the on-screen selector with the current region; nil cancels.
    var chooseRegion: ((CaptureRegion?) async -> CaptureRegion?)?
    private var finished = false
    private var choosingArea = false
    private var targetCancellable: AnyCancellable?
    private var screenObserver: NSObjectProtocol?
    var displayProvider: () -> [CaptureDisplay] = { CaptureDisplays.active() }

    var isOpen: Bool { window?.isVisible == true }

    init(
        options: RecordingOptions,
        displays: [CaptureDisplay],
        microphones: [(id: String, name: String)],
        format: String,
        themeManager: ThemeManager,
        onRecord: @escaping (RecordingOptions) -> Void,
        onCancel: @escaping () -> Void
    ) {
        model = RecordingOptionsModel(
            options: options,
            displays: displays,
            microphones: microphones,
            format: format
        )
        self.themeManager = themeManager
        self.onRecord = onRecord
        self.onCancel = onCancel
        let theme = themeManager.theme
        let panel = RecordingBarPanel(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: RecordingOptionsBarView.width,
                height: 64
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Recording Options"
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.setAccessibilitySubrole(.dialog)
        panel.appearance = theme.nsAppearance
        super.init(window: panel)
        window?.delegate = self
        let root = RecordingOptionsBarView(
            model: model,
            themeManager: themeManager,
            record: { [weak self] in self?.record() },
            cancel: { [weak self] in self?.cancel() },
            chooseArea: { [weak self] in self?.chooseArea() }
        )
        let hosting = RecordingBarHostingView(rootView: root)
        hostingView = hosting
        window?.contentView = hosting
        panel.onKeyDown = { [weak self] event in self?.handleKey(event) ?? false }
        targetCancellable = model.$options
            .map(\.target)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.layoutPanel()
            }
        layoutPanel()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Bottom-center of the pointer screen's visible frame, like the system
    /// screenshot toolbar.
    private func layoutPanel() {
        guard let window, let hostingView else { return }
        let width = RecordingOptionsBarView.width
        hostingView.frame = NSRect(x: 0, y: 0, width: width, height: 1)
        hostingView.layoutSubtreeIfNeeded()
        let height = ceil(max(1, hostingView.fittingSize.height))
        let screen = PanelController.screenUnderPointer() ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let margin: CGFloat = 24
        let x = min(
            max(visible.minX + 8, visible.midX - width / 2),
            max(visible.minX + 8, visible.maxX - width - 8)
        )
        let y = visible.minY + margin
        let frame = NSRect(x: x, y: y, width: width, height: height)
        hostingView.frame = NSRect(origin: .zero, size: frame.size)
        if window.frame != frame {
            window.setFrame(frame, display: true)
        }
    }

    func show() {
        guard let window else { return }
        layoutPanel()
        startObservingScreenChanges()
        if WindowPresentation.isScripted {
            window.level = .normal
            window.orderBack(nil)
            Log.shared.info(
                "Script mode: 'Recording Options' shown without activation (appActive=\(NSApp.isActive))",
                source: "app"
            )
        } else {
            window.level = .statusBar
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            window.makeFirstResponder(nil)
        }
    }

    func updateDevices(displays: [CaptureDisplay], microphones: [(id: String, name: String)]) {
        model.displays = displays
        model.microphones = microphones
        layoutPanel()
    }

    private func startObservingScreenChanges() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshDisplaysFromSystem() }
        }
    }

    private func stopObservingScreenChanges() {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        screenObserver = nil
    }

    func refreshDisplaysFromSystem() {
        let displays = displayProvider()
        let pointer = CaptureDisplays.pointerDefault(in: displays)
        model.refreshDisplays(displays, pointerDisplayIndex: pointer)
        layoutPanel()
    }

    private func record() {
        guard !finished, model.options.canRecord else { return }
        finished = true
        stopObservingScreenChanges()
        let choice = model.options
        onRecord?(choice)
    }

    private func chooseArea() {
        guard !finished, !choosingArea, let chooseRegion else { return }
        choosingArea = true
        let existing = model.options.parsedRegion
        window?.orderOut(nil)
        Task { @MainActor [weak self] in
            let result = await chooseRegion(existing)
            guard let self, !self.finished else { return }
            self.choosingArea = false
            if let result { self.model.options.region = result.formatted }
            self.show()
        }
    }

    /// Close without reporting Cancel: used when a new panel replaces this one.
    func discard() {
        finished = true
        stopObservingScreenChanges()
        window?.orderOut(nil)
        close()
    }

    private func cancel() {
        guard !finished else { return }
        finished = true
        stopObservingScreenChanges()
        window?.orderOut(nil)
        onCancel?()
    }

    private func moveTarget(_ delta: Int) {
        let all = RecordingOptions.Target.allCases
        guard let index = all.firstIndex(of: model.options.target) else { return }
        let next = ((index + delta) % all.count + all.count) % all.count
        model.options.target = all[next]
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 53: // Esc
            cancel()
            return true
        case 36, 76: // Return, keypad Enter
            record()
            return true
        case 123, 126: // Left, Up
            moveTarget(-1)
            return true
        case 124, 125: // Right, Down
            moveTarget(1)
            return true
        default:
            return false
        }
    }

    func scriptKey(_ event: NSEvent) -> Bool { handleKey(event) }

    // MARK: - Script hooks

    var scriptOptions: RecordingOptions { model.options }

    func scriptSetTarget(_ target: RecordingOptions.Target) {
        model.options.target = target
    }

    func scriptSetDisplay(_ display: Int) {
        model.options.display = max(1, display)
    }

    func scriptSetRegion(_ region: String) {
        model.options.region = region
    }

    var snapshotView: NSView? {
        layoutPanel()
        return window?.contentView
    }

    /// The red button counts as Cancel, never as "record with the old values".
    func windowWillClose(_ notification: Notification) {
        stopObservingScreenChanges()
        guard !finished else { return }
        finished = true
        onCancel?()
    }
}

private final class RecordingBarPanel: NSPanel {
    var onKeyDown: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) == true { return }
        super.keyDown(with: event)
    }
}

/// First click reaches a SwiftUI control even when the panel is not key yet.
final class RecordingBarHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

extension RecordingOptions.Target {
    var displayName: String {
        switch self {
        case .screen: return "Full Screen"
        case .display: return "Display"
        case .region: return "Selection"
        }
    }

    var symbolName: String {
        switch self {
        case .screen: return "arrow.up.left.and.arrow.down.right"
        case .display: return "display"
        case .region: return "rectangle.dashed"
        }
    }
}

private struct RecordingOptionsBarView: View {
    static let width: CGFloat = 680

    @ObservedObject var model: RecordingOptionsModel
    @ObservedObject var themeManager: ThemeManager
    var record: () -> Void
    var cancel: () -> Void
    var chooseArea: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var theme: Theme { themeManager.theme }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
    }

    private var microphoneChoices: [PaletteMenuChoice<String>] {
        var choices = [PaletteMenuChoice(value: "", label: "System default")]
        choices += model.microphones.map { PaletteMenuChoice(value: $0.id, label: $0.name) }
        if !model.options.microphone.isEmpty,
           !model.microphones.contains(where: { $0.id == model.options.microphone }) {
            choices.append(PaletteMenuChoice(
                value: model.options.microphone,
                label: "\(model.options.microphone) (missing)"
            ))
        }
        return choices
    }

    private var displayEntries: [CaptureDisplay] {
        var entries = model.displays
        if !entries.contains(where: { $0.index == model.options.display }) {
            entries.append(CaptureDisplay(
                index: model.options.display,
                name: "Display \(model.options.display) (missing)",
                width: 0,
                height: 0
            ))
        }
        return entries
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            controls
            if model.options.target == .display {
                displayStrip
            }
            if model.options.target == .region {
                selectionRow
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: Self.width, alignment: .leading)
        .background(barSurface)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                theme.color(theme.palette.border).opacity(contrast == .increased ? 0.9 : 0.55),
                lineWidth: contrast == .increased ? 1.5 : 1
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recording-options")
    }

    private var barSurface: some View {
        let opaque = reduceTransparency || contrast == .increased
        return ZStack {
            if !opaque {
                GlassBackdrop(material: .hudWindow)
            }
            GlassSurface(
                shape: shape,
                tint: theme.color(theme.palette.bg).opacity(opaque ? 1 : 0.68)
            )
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            targetSegments
            Rectangle()
                .fill(theme.color(theme.palette.separator))
                .frame(width: 1, height: 22)
            audioButton
            Image(systemName: "mic.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(theme.color(theme.palette.fgMuted))
                .opacity(model.options.audio ? 1 : 0.4)
                .accessibilityHidden(true)
            PaletteMenuPicker(
                selection: $model.options.microphone,
                choices: microphoneChoices,
                theme: theme
            )
            .frame(width: 150)
            .disabled(!model.options.audio)
            .opacity(model.options.audio ? 1 : 0.45)
            .help("Microphone")
            .accessibilityLabel("Microphone")
            Spacer(minLength: 8)
            if let reason = model.options.recordDisabledReason {
                Text(reason)
                    .font(.system(size: 10))
                    .foregroundStyle(theme.color(theme.palette.fgMuted))
                    .lineLimit(1)
                    .fixedSize()
            }
            cancelButton
            recordButton
        }
    }

    private var targetSegments: some View {
        HStack(spacing: 2) {
            ForEach(RecordingOptions.Target.allCases, id: \.self) { target in
                RecordingTargetButton(
                    target: target,
                    selected: model.options.target == target,
                    theme: theme,
                    action: { model.options.target = target }
                )
            }
        }
        .padding(3)
        .background(Capsule().fill(theme.color(theme.palette.elevated).opacity(0.55)))
        .overlay(Capsule().strokeBorder(theme.color(theme.palette.border), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording area")
    }

    private var audioButton: some View {
        Button {
            model.options.audio.toggle()
        } label: {
            Image(systemName: model.options.audio ? "speaker.wave.2.fill" : "speaker.slash.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(
                    model.options.audio
                        ? theme.color(theme.palette.accent)
                        : theme.color(theme.palette.fgMuted)
                )
                .frame(width: 30, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.color(theme.palette.elevated).opacity(model.options.audio ? 0.75 : 0.3))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(theme.color(theme.palette.border), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(model.options.audio ? "System audio on" : "System audio off")
        .accessibilityLabel("Record audio")
        .accessibilityValue(model.options.audio ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
    }

    private var cancelButton: some View {
        Button(action: cancel) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.color(theme.palette.fgMuted))
                .frame(width: 28, height: 28)
                .background(Circle().fill(theme.color(theme.palette.elevated).opacity(0.55)))
                .overlay(Circle().strokeBorder(theme.color(theme.palette.border), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Cancel")
        .accessibilityLabel("Cancel")
        .accessibilityIdentifier("recording-cancel")
    }

    private var recordButton: some View {
        Button(action: record) {
            HStack(spacing: 6) {
                Image(systemName: "record.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                Text("Record")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(
                Capsule().fill(Color(red: 0.80, green: 0.10, blue: 0.12))
            )
            .opacity(model.options.canRecord ? 1 : 0.4)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!model.options.canRecord)
        .help(model.options.recordDisabledReason ?? "Start recording")
        .accessibilityLabel("Record")
        .accessibilityIdentifier("recording-record")
    }

    private var displayStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(displayEntries) { display in
                    RecordingDisplayCard(
                        display: display,
                        selected: display.index == model.options.display,
                        theme: theme,
                        action: { model.options.display = display.index }
                    )
                }
            }
            .padding(.horizontal, 1)
            .padding(.vertical, 2)
        }
        .frame(height: 142)
    }

    private var selectionRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.dashed")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.color(theme.palette.accent))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.options.parsedRegion?.summary ?? "No area selected")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.color(theme.palette.fg))
                if model.options.parsedRegion == nil {
                    Text("Drag on screen to pick the part to record")
                        .font(.system(size: 10))
                        .foregroundStyle(theme.color(theme.palette.fgMuted))
                }
            }
            Spacer(minLength: 8)
            Button(model.options.parsedRegion == nil ? "Choose area…" : "Change…", action: chooseArea)
                .buttonStyle(PillButton(theme: theme))
                .accessibilityIdentifier("recording-choose-area")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(theme.color(theme.palette.elevated).opacity(0.35))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(theme.color(theme.palette.border).opacity(0.6), lineWidth: 1)
        )
    }
}

private struct RecordingTargetButton: View {
    let target: RecordingOptions.Target
    let selected: Bool
    let theme: Theme
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: target.symbolName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(
                    selected
                        ? theme.color(theme.palette.accentFg)
                        : theme.color(theme.palette.fgMuted)
                )
                .frame(width: 34, height: 28)
                .background(
                    Capsule().fill(selected ? theme.color(theme.palette.accent) : Color.clear)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(target.displayName)
        .accessibilityLabel(Text(target.displayName))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("recording-target-\(target.rawValue)")
    }
}

private struct RecordingDisplayCard: View {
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
        cardContent
            .padding(7)
            .frame(width: 176, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fill))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(stroke, lineWidth: selected ? 2 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onTapGesture(perform: action)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(display.name))
            .accessibilityValue(Text(selected ? "Selected" : ""))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topTrailing) {
                DisplayThumbnailView(
                    display: display,
                    theme: theme,
                    highlighted: selected,
                    width: 160,
                    height: 90
                )
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(theme.color(theme.palette.accentFg))
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(theme.color(theme.palette.accent)))
                        .padding(5)
                }
            }
            HStack(spacing: 4) {
                Text(display.name)
                    .font(theme.font(size: 12, weight: .semibold))
                    .foregroundStyle(primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            Text(display.width > 0 ? "\(display.width) × \(display.height)" : "Not connected")
                .font(.system(size: 10))
                .foregroundStyle(secondary)
                .lineLimit(1)
        }
    }
}
