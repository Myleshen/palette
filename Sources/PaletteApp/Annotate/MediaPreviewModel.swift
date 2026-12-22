import Combine
import Foundation

/// State behind the recording preview: which file the player shows, the
/// conversion status, the in-window toast and the close-after-toast delay.
/// Pure model so the timing and swap rules are testable without a window.
@MainActor
final class MediaPreviewModel: ObservableObject {
    enum ConversionState: Equatable {
        case none
        case pending
        case converted(URL)
        case failed(String)
    }

    typealias Scheduler = @MainActor (_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Void

    nonisolated static let liveScheduler: Scheduler = { delay, action in
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            action()
        }
    }

    /// The raw recording the conversion starts from; identifies updates.
    let sourceURL: URL
    @Published private(set) var url: URL
    @Published private(set) var conversion: ConversionState
    @Published private(set) var toast: String?

    /// Writes the currently displayed file's path to the pasteboard.
    var copyToPasteboard: ((URL) -> Void)?
    /// Like `copyToPasteboard`, but reports whether the write succeeded.
    var copyPathOperation: ((URL) -> Bool)?
    /// Swaps the player when conversion produces the final mp4.
    var onURLChanged: ((URL) -> Void)?
    /// Closes the preview window after a copy toast.
    var closeWindow: (() -> Void)?

    private let scheduler: Scheduler
    private var toastToken = 0

    init(
        sourceURL: URL,
        conversionPending: Bool = false,
        scheduler: @escaping Scheduler = MediaPreviewModel.liveScheduler
    ) {
        self.sourceURL = sourceURL
        self.url = sourceURL
        self.conversion = conversionPending ? .pending : .none
        self.scheduler = scheduler
    }

    var statusMessage: String? {
        switch conversion {
        case .pending:
            return "Converting to MP4…"
        case .failed(let message):
            return "Could not convert to MP4: \(message)"
        case .none, .converted:
            return nil
        }
    }

    var isConversionPending: Bool {
        conversion == .pending
    }

    var isConversionFailed: Bool {
        if case .failed = conversion { return true }
        return false
    }

    /// Swaps playback to the finished mp4; the window title and buttons follow
    /// the same file.
    func conversionSucceeded(url: URL) {
        guard case .pending = conversion else { return }
        self.url = url
        conversion = .converted(url)
        onURLChanged?(url)
    }

    /// Keeps playing the raw recording and surfaces the reason.
    func conversionFailed(_ message: String) {
        guard case .pending = conversion else { return }
        conversion = .failed(message)
    }

    /// Copies the file that exists right now (the mp4 once converted, the mov
    /// while pending or after a failure), shows the toast and closes shortly
    /// after — the same choreography as the screenshot annotator's copy.
    func copyPath() {
        let copied: Bool
        if let copyPathOperation {
            copied = copyPathOperation(url)
        } else {
            copyToPasteboard?(url)
            copied = true
        }
        guard copied else {
            showToast("Could not copy the path to the clipboard")
            return
        }
        showToast("Path copied")
        scheduler(CopyToastTiming.beforeClose) { [weak self] in
            self?.closeWindow?()
        }
    }

    /// In-window confirmation that keeps the window open (Reveal in Finder).
    func notify(_ message: String) {
        showToast(message)
    }

    private func showToast(_ message: String) {
        toast = message
        toastToken += 1
        let token = toastToken
        scheduler(CopyToastTiming.visible) { [weak self] in
            guard let self, self.toastToken == token else { return }
            self.toast = nil
        }
    }
}
