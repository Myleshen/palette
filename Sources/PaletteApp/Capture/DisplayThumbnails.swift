import AppKit
import PaletteCore
import PalettePlatform
import SwiftUI

/// Per-display thumbnail cache shared by the capture chooser and recording
/// options. Generation runs off the main thread; failures leave the placeholder.
@MainActor
final class DisplayThumbnailCache: ObservableObject {
    static let shared = DisplayThumbnailCache()

    @Published private(set) var images: [Int: NSImage] = [:]
    private var loading = Set<Int>()

    func load(_ display: CaptureDisplay) {
        let key = display.index
        guard images[key] == nil, !loading.contains(key) else { return }
        loading.insert(key)
        Task { [weak self] in
            let image = await DisplayThumbnail.generate(display: display)
            guard let self else { return }
            self.loading.remove(key)
            if let image { self.images[key] = image }
        }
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
        ZStack {
            if let image = cache.images[display.index] {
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
        .task(id: display.index) {
            cache.load(display)
        }
    }
}
