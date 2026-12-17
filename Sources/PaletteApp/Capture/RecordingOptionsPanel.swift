import AppKit
import Combine
import PaletteCore
import PalettePlatform
import SwiftUI

private func recordingOptionsHeight(for target: RecordingOptions.Target) -> CGFloat {
    switch target {
    case .display: return 430
    case .region: return 330
    case .screen: return 300
    }
}

/// The state the options panel edits. A class so SwiftUI pickers mutate one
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
}

/// Asked once per recording: audio, microphone, display and area. The panel is
/// ordered out before `screencapture` runs so it never lands in the file.
@MainActor
final class RecordingOptionsPanelController: NSWindowController, NSWindowDelegate {
    private let model: RecordingOptionsModel
    var onRecord: ((RecordingOptions) -> Void)?
    var onCancel: (() -> Void)?
    /// Runs the on-screen selector with the current region; nil cancels.
    var chooseRegion: ((CaptureRegion?) async -> CaptureRegion?)?
    private var finished = false
    private var choosingArea = false
    private var targetCancellable: AnyCancellable?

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
        self.onRecord = onRecord
        self.onCancel = onCancel
        let theme = themeManager.theme
        let height = recordingOptionsHeight(for: options.target)
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: height),
            styleMask: [.titled, .closable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        window.title = "Recording Options"
        window.isFloatingPanel = true
        window.becomesKeyOnlyIfNeeded = false
        // A capture HUD that stays up is captured; recording starts only after
        // this panel is ordered out, and switching apps hides it too.
        window.hidesOnDeactivate = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.setAccessibilitySubrole(.dialog)
        window.appearance = theme.nsAppearance
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .visible
        window.backgroundColor = theme.nsColor(theme.palette.bg)
        window.isOpaque = false
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: RecordingOptionsView(
            model: model,
            themeManager: themeManager,
            record: { [weak self] in self?.record() },
            cancel: { [weak self] in self?.cancel() },
            chooseArea: { [weak self] in self?.chooseArea() }
        ))
        window.center()
        targetCancellable = model.$options
            .map(\.target)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] target in
                self?.resize(for: target)
            }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func resize(for target: RecordingOptions.Target) {
        guard let window else { return }
        let height = recordingOptionsHeight(for: target)
        guard abs(window.frame.height - height) > 0.5 else { return }
        let frame = window.frame
        let origin = NSPoint(x: frame.minX, y: frame.maxY - height)
        window.setFrame(NSRect(origin: origin, size: NSSize(width: frame.width, height: height)), display: true)
    }

    func show() {
        guard let window else { return }
        WindowPresentation.present(window)
    }

    func updateDevices(displays: [CaptureDisplay], microphones: [(id: String, name: String)]) {
        model.displays = displays
        model.microphones = microphones
    }

    private func record() {
        guard !finished, model.options.canRecord else { return }
        finished = true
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
        window?.orderOut(nil)
        close()
    }

    private func cancel() {
        guard !finished else { return }
        finished = true
        window?.orderOut(nil)
        onCancel?()
    }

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

    var snapshotView: NSView? { window?.contentView }

    /// The red button counts as Cancel, never as "record with the old values".
    func windowWillClose(_ notification: Notification) {
        guard !finished else { return }
        finished = true
        onCancel?()
    }
}

private struct RecordingOptionsView: View {
    @ObservedObject var model: RecordingOptionsModel
    @ObservedObject var themeManager: ThemeManager
    var record: () -> Void
    var cancel: () -> Void
    var chooseArea: () -> Void

    private var theme: Theme { themeManager.theme }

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
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "record.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Color.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Screen Recording")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Video · \(model.format) · \(areaSummary)")
                        .font(.system(size: 10))
                        .foregroundStyle(theme.color(theme.palette.fgMuted))
                }
                Spacer()
            }

            Divider()

            Toggle("Record audio", isOn: $model.options.audio)
                .toggleStyle(.switch)
                .controlSize(.small)

            HStack {
                Text("Microphone")
                Spacer()
                PaletteMenuPicker(
                    selection: $model.options.microphone,
                    choices: microphoneChoices,
                    theme: theme
                )
                .frame(width: 220)
                .disabled(!model.options.audio)
            }

            HStack {
                Text("Area")
                Spacer()
                PaletteMenuPicker(
                    selection: $model.options.target,
                    choices: [
                        PaletteMenuChoice(value: RecordingOptions.Target.screen, label: "Full Screen"),
                        PaletteMenuChoice(value: RecordingOptions.Target.display, label: "Display"),
                        PaletteMenuChoice(value: RecordingOptions.Target.region, label: "Selection"),
                    ],
                    theme: theme
                )
                .frame(width: 220)
            }

            if model.options.target == .display {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Display")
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
                        .padding(.vertical, 2)
                    }
                }
            }

            if model.options.target == .region {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.options.parsedRegion?.summary ?? "No area selected")
                            .font(.system(size: 12, weight: .medium))
                        if model.options.parsedRegion == nil {
                            Text("Drag on screen to pick the part to record")
                                .font(.system(size: 10))
                                .foregroundStyle(theme.color(theme.palette.fgMuted))
                        }
                    }
                    Spacer()
                    Button(model.options.parsedRegion == nil ? "Choose area…" : "Change…", action: chooseArea)
                        .buttonStyle(PillButton(theme: theme))
                        .accessibilityIdentifier("recording-choose-area")
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                if let reason = model.options.recordDisabledReason {
                    Text(reason)
                        .font(.system(size: 10))
                        .foregroundStyle(theme.color(theme.palette.fgMuted))
                }
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Record", action: record)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.options.canRecord)
            }
            .buttonStyle(PillButton(theme: theme))
        }
        .font(.system(size: 12))
        .foregroundStyle(theme.color(theme.palette.fg))
        .padding(16)
        .frame(
            width: 420,
            height: recordingOptionsHeight(for: model.options.target),
            alignment: .topLeading
        )
        .background(theme.color(theme.palette.bg))
        .accessibilityIdentifier("recording-options")
    }

    private var areaSummary: String {
        switch model.options.target {
        case .screen:
            return "full screen"
        case .display:
            return "display \(model.options.display)"
        case .region:
            guard let region = model.options.parsedRegion else { return "selection" }
            return "selection \(region.summary)"
        }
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
            .padding(8)
            .frame(width: 180, alignment: .leading)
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

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 5) {
            DisplayThumbnailView(
                display: display,
                theme: theme,
                highlighted: selected,
                width: 160,
                height: 90
            )
            HStack(spacing: 4) {
                Text(display.name)
                    .font(theme.font(size: 12, weight: .semibold))
                    .foregroundStyle(primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(primary)
                }
            }
            Text(display.width > 0 ? "\(display.width) × \(display.height)" : "Not connected")
                .font(.system(size: 10))
                .foregroundStyle(secondary)
                .lineLimit(1)
        }
    }
}
