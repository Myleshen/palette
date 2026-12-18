import AppKit
import Combine
import PaletteCore
import PalettePlatform
import SwiftUI

/// Tracks the floating recording control bar through the same lifecycle rules
/// as the boundary overlay: shown once recording starts, dismissed on stop,
/// failure or quit.
@MainActor
final class RecordingControlCoordinator {
    private(set) var active: RecordingOptions?
    var present: ((RecordingOptions) -> Void)?
    var dismiss: (() -> Void)?

    var isShowing: Bool { active != nil }

    init(
        present: ((RecordingOptions) -> Void)? = nil,
        dismiss: (() -> Void)? = nil
    ) {
        self.present = present
        self.dismiss = dismiss
    }

    func started(_ options: RecordingOptions) {
        active = options
        present?(options)
    }

    func stopped() {
        guard active != nil else { return }
        active = nil
        dismiss?()
    }

    func failed() {
        stopped()
    }

    func quit() {
        stopped()
    }
}

@MainActor
final class RecordingControlModel: ObservableObject {
    @Published var elapsed: TimeInterval

    init(elapsed: TimeInterval = 0) {
        self.elapsed = elapsed
    }
}

/// Borderless, non-activating bottom control bar shown while recording. It is
/// clickable (unlike the click-through boundary) and excluded from the capture
/// with `sharingType = .none`. Stop is the only control: there is no pause.
@MainActor
final class RecordingControlBar {
    private var panel: NSPanel?
    private var hostingView: RecordingBarHostingView<RecordingControlBarView>?
    private var model: RecordingControlModel?
    private var elapsedTask: Task<Void, Never>?
    private var startedAt: Date?
    private var elapsedOverride: TimeInterval?
    private var onStop: (() -> Void)?

    var isVisible: Bool { panel?.isVisible == true }
    var panelWindow: NSWindow? { panel }
    var snapshotView: NSView? {
        layoutPanel()
        return panel?.contentView
    }

    func show(theme: Theme, elapsed: TimeInterval = 0, onStop: @escaping () -> Void) {
        hide()
        elapsedOverride = nil
        self.onStop = onStop
        let model = RecordingControlModel(elapsed: elapsed)
        self.model = model
        startedAt = Date().addingTimeInterval(-elapsed)

        let panel = RecordingControlPanel(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: RecordingControlBarView.width,
                height: RecordingControlBarView.height
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Recording Controls"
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
        panel.sharingType = .none
        panel.appearance = theme.nsAppearance

        let root = RecordingControlBarView(
            model: model,
            theme: theme,
            stop: { [weak self] in self?.stopTapped() }
        )
        let hosting = RecordingBarHostingView(rootView: root)
        hostingView = hosting
        panel.contentView = hosting
        self.panel = panel
        layoutPanel()

        if WindowPresentation.isScripted {
            panel.level = .normal
            panel.orderBack(nil)
            Log.shared.info(
                "Script mode: recording control bar shown without activation (appActive=\(NSApp.isActive))",
                source: "app"
            )
        } else {
            panel.orderFrontRegardless()
        }
        startTimer()
    }

    func hide() {
        elapsedTask?.cancel()
        elapsedTask = nil
        startedAt = nil
        elapsedOverride = nil
        onStop = nil
        panel?.orderOut(nil)
        panel = nil
        hostingView = nil
        model = nil
    }

    func scriptSetElapsed(_ seconds: TimeInterval) {
        elapsedOverride = max(0, seconds)
        model?.elapsed = max(0, seconds)
        layoutPanel()
    }

    private func stopTapped() {
        let stop = onStop
        stop?()
    }

    private func startTimer() {
        elapsedTask?.cancel()
        elapsedTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, !Task.isCancelled else { return }
                if let override = self.elapsedOverride {
                    self.model?.elapsed = override
                } else if let startedAt = self.startedAt {
                    self.model?.elapsed = Date().timeIntervalSince(startedAt)
                }
            }
        }
    }

    /// Bottom-center of the pointer screen's visible frame, matching the options
    /// bar so the recording surface sits where the user just confirmed it.
    private func layoutPanel() {
        guard let panel, let hostingView else { return }
        let width = RecordingControlBarView.width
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
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
        }
    }
}

private final class RecordingControlPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct RecordingControlBarView: View {
    static let width: CGFloat = 200
    static let height: CGFloat = 46

    @ObservedObject var model: RecordingControlModel
    let theme: Theme
    var stop: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var shape: Capsule { Capsule() }
    private let recordingRed = Color(red: 0.80, green: 0.10, blue: 0.12)

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Circle()
                    .fill(recordingRed)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(TimerDuration.format(model.elapsed))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(theme.color(theme.palette.fg))
                    .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Recording")
            .accessibilityValue(TimerDuration.format(model.elapsed))

            Rectangle()
                .fill(theme.color(theme.palette.separator))
                .frame(width: 1, height: 18)

            Button(action: stop) {
                HStack(spacing: 6) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(recordingRed)
                    Text("Stop")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.color(theme.palette.fg))
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(
                    Capsule().fill(theme.color(theme.palette.elevated).opacity(0.65))
                )
                .overlay(
                    Capsule().strokeBorder(theme.color(theme.palette.border), lineWidth: 1)
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Stop recording")
            .accessibilityLabel("Stop recording")
            .accessibilityIdentifier("recording-stop")
        }
        .padding(.horizontal, 14)
        .frame(width: Self.width)
        .padding(.vertical, 9)
        .background(barSurface)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                theme.color(theme.palette.border).opacity(contrast == .increased ? 0.9 : 0.55),
                lineWidth: contrast == .increased ? 1.5 : 1
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recording-control-bar")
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
}
