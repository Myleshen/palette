import AppKit
import PaletteCore
import PalettePlatform
import SwiftUI

/// Per-display thumbnail cache shared by the capture chooser and recording
/// options. Generation runs off the main thread; failures leave the placeholder.
@MainActor
final class DisplayThumbnailCache: ObservableObject {
    static let shared = DisplayThumbnailCache()

    @Published private(set) var images: [String: NSImage] = [:]
    private var loading = Set<String>()
    private var generation = 0
    private var screenObserver: NSObjectProtocol?

    init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.invalidateAll() }
        }
    }

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }

    /// Stable display identity: a display keeps its thumbnail across index
    /// renumbering, while a resolution change gets a fresh entry.
    nonisolated static func key(for display: CaptureDisplay) -> String {
        let identity = display.displayID.map { "id-\($0)" } ?? "index-\(display.index)"
        return "\(identity)-\(display.width)x\(display.height)"
    }

    func load(_ display: CaptureDisplay) {
        let key = Self.key(for: display)
        guard images[key] == nil, !loading.contains(key) else { return }
        loading.insert(key)
        let token = generation
        Task { [weak self] in
            let image = await DisplayThumbnail.generate(display: display)
            guard let self, token == self.generation else { return }
            self.loading.remove(key)
            if let image { self.images[key] = image }
        }
    }

    /// Display reconfiguration renumbers and removes displays; stale entries
    /// would otherwise be reused by index.
    func invalidateAll() {
        generation += 1
        loading.removeAll()
        images.removeAll()
    }
}

struct DisplayThumbnailView: View {
    let display: CaptureDisplay
    let theme: Theme
    let highlighted: Bool
    var width: CGFloat = 112
    var height: CGFloat = 63

    @ObservedObject private var cache = DisplayThumbnailCache.shared

    var body: some View {
        let key = DisplayThumbnailCache.key(for: display)
        ZStack {
            if let image = cache.images[key] {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: width, height: height)
                    .background(theme.color(theme.palette.bg))
            } else {
                LinearGradient(
                    colors: [
                        theme.color(theme.palette.elevated),
                        theme.color(theme.palette.bg),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: "display")
                    .font(.system(size: min(width, height) * 0.34, weight: .regular))
                    .foregroundStyle(theme.color(theme.palette.fgMuted))
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(
                    theme.color(highlighted ? theme.palette.accent : theme.palette.border),
                    lineWidth: 1
                )
        )
        .task(id: key) {
            cache.load(display)
        }
    }
}
