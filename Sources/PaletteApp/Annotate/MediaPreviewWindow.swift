import AVKit
import AppKit
import PaletteCore
import PalettePlatform
import SwiftUI

/// Preview for a finished recording: play it, reveal it, or copy its path.
@MainActor
final class MediaPreviewWindowController: NSWindowController, NSWindowDelegate {
    static let frameAutosaveName = "PaletteMediaPreview"

    private let player: AVPlayer
    let model: MediaPreviewModel
    var onClose: (() -> Void)?

    init(
        url: URL,
        conversionPending: Bool = false,
        themeManager: ThemeManager,
        scheduler: @escaping MediaPreviewModel.Scheduler = MediaPreviewModel.liveScheduler
    ) {
        let model = MediaPreviewModel(
            sourceURL: url,
            conversionPending: conversionPending,
            scheduler: scheduler
        )
        self.model = model
        player = AVPlayer(url: url)
        let theme = themeManager.theme
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 540),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        window.isFloatingPanel = true
        window.becomesKeyOnlyIfNeeded = false
        // A preview must survive switching apps; it used to vanish and take the
        // only route to the recording with it.
        window.hidesOnDeactivate = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.setAccessibilitySubrole(.dialog)
        window.title = url.lastPathComponent
        window.appearance = theme.nsAppearance
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = theme.nsColor(theme.palette.bg)
        window.isOpaque = false
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        model.copyPathOperation = { url in
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.setString(url.path, forType: .string) else {
                Log.shared.warn("Media preview: could not copy the path to the clipboard", source: "capture")
                return false
            }
            ClipboardMonitor.notePaletteWrite(pasteboard.changeCount)
            return true
        }
        model.copyToPasteboard = { url in
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            if pasteboard.setString(url.path, forType: .string) {
                ClipboardMonitor.notePaletteWrite(pasteboard.changeCount)
            }
        }
        model.onURLChanged = { [weak self] url in
            guard let self else { return }
            self.player.replaceCurrentItem(with: AVPlayerItem(url: url))
            self.player.play()
            self.window?.title = url.lastPathComponent
        }
        model.closeWindow = { [weak self] in
            self?.player.pause()
            self?.close()
        }
        window.contentView = NSHostingView(rootView: MediaPreviewView(
            model: model,
            player: player,
            themeManager: themeManager,
            reveal: { [weak self] in
                guard let self else { return }
                NSWorkspace.shared.activateFileViewerSelecting([self.model.url])
                self.model.notify("Revealed in Finder")
            },
            close: { [weak self] in
                self?.player.pause()
                self?.close()
            }
        ))
        // One remembered spot instead of a new recording stacking exactly on
        // the last one.
        if !window.setFrameUsingName(Self.frameAutosaveName) {
            window.center()
        }
        window.setFrameAutosaveName(Self.frameAutosaveName)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The player area stays black; only the window chrome follows the theme.
    func apply(theme: Theme) {
        window?.appearance = theme.nsAppearance
        window?.backgroundColor = theme.nsColor(theme.palette.bg)
    }

    /// Applies the conversion outcome to the preview for its own recording.
    func updateConversion(_ outcome: RecordingConversionOutcome) {
        guard model.sourceURL == outcome.source else { return }
        switch outcome {
        case .converted(_, let final):
            model.conversionSucceeded(url: final)
        case .failed(_, let message):
            model.conversionFailed(message)
        }
    }

    func windowWillClose(_ notification: Notification) {
        player.pause()
        onClose?()
    }

    func show() {
        guard let window else { return }
        if WindowPresentation.isScripted {
            WindowPresentation.present(window)
        } else {
            if NSApp.activationPolicy() != .regular {
                NSApp.setActivationPolicy(.regular)
            }
            showWindow(nil)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        player.play()
    }
}

private struct MediaPreviewView: View {
    @ObservedObject var model: MediaPreviewModel
    let player: AVPlayer
    @ObservedObject var themeManager: ThemeManager
    var reveal: () -> Void
    var close: () -> Void

    private var theme: Theme { themeManager.theme }

    var body: some View {
        VStack(spacing: 0) {
            VideoPlayer(player: player)
                .background(Color.black)
                .overlay(alignment: .top) {
                    if let toast = model.toast {
                        CaptureToastView(message: toast, theme: theme)
                    }
                }
                .animation(.easeInOut(duration: 0.15), value: model.toast)
            Divider()
            HStack(spacing: 10) {
                Text(model.url.lastPathComponent)
                    .font(theme.font(size: theme.previewTextSize))
                    .foregroundStyle(theme.color(theme.palette.fgMuted))
                    .lineLimit(1)
                if let status = model.statusMessage {
                    Text(status)
                        .font(theme.font(size: theme.previewTextSize))
                        .foregroundStyle(theme.color(model.isConversionFailed ? theme.palette.danger : theme.palette.fgMuted))
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("Reveal in Finder") { reveal() }
                Button("Copy Path") { model.copyPath() }
                Button("Done") { close() }
                    .keyboardShortcut(.defaultAction)
            }
            .buttonStyle(PillButton(theme: theme))
            .controlSize(.small)
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background {
                ZStack {
                    theme.color(theme.palette.bg)
                    GlassSurface(shape: Rectangle(), tint: theme.color(theme.palette.elevated).opacity(0.55))
                }
            }
        }
        .onDisappear { player.pause() }
    }
}
