import AppKit
import ImageIO
import PaletteCore
import PalettePlatform
import SwiftUI

/// Session cache for markdown images. Only https URLs ever reach the network.
@MainActor
final class AskImageCache {
    static let shared = AskImageCache()

    nonisolated static let maxPixelSize = 1600
    nonisolated static let maxCacheBytes = 32 * 1024 * 1024
    nonisolated static let maxCacheCount = 64
    nonisolated static let maxFailedCount = 128

    private let images: NSCache<NSURL, NSImage>
    private let failed: NSCache<NSURL, NSNumber>
    private let session: URLSession
    private var inflight: [URL: Inflight] = [:]
    private var hideObserver: NSObjectProtocol?

    private struct LoadedImage: @unchecked Sendable {
        let image: NSImage
        let cost: Int
    }

    private struct Inflight {
        let task: Task<LoadedImage?, Never>
        var waiters: Set<UUID>
    }

    private init() {
        images = NSCache<NSURL, NSImage>()
        images.totalCostLimit = Self.maxCacheBytes
        images.countLimit = Self.maxCacheCount
        failed = NSCache<NSURL, NSNumber>()
        failed.countLimit = Self.maxFailedCount
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        // The session retains the guard, which cancels redirects to private hosts.
        session = URLSession(
            configuration: configuration,
            delegate: SafeURL.RedirectGuard(),
            delegateQueue: nil
        )
        // NSCache evicts under memory pressure; also drop images when the app
        // hides so a transcript cannot hold tens of megabytes in the background.
        hideObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            _ = Task { @MainActor in self?.clear() }
        }
    }

    func image(for url: URL) async -> NSImage? {
        guard AskMarkdown.isSafeImageURL(url) else { return nil }
        if let cached = images.object(forKey: url as NSURL) { return cached }
        if failed.object(forKey: url as NSURL) != nil { return nil }
        guard !Task.isCancelled else { return nil }

        let waiter = UUID()
        let task: Task<LoadedImage?, Never>
        if var existing = inflight[url] {
            existing.waiters.insert(waiter)
            inflight[url] = existing
            task = existing.task
        } else {
            let created = Task<LoadedImage?, Never> { [weak self] in
                guard let self else { return nil }
                return await Self.load(url: url, session: self.session)
            }
            inflight[url] = Inflight(task: created, waiters: [waiter])
            task = created
        }

        let loaded = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            _ = Task { @MainActor [weak self] in
                self?.cancelWaiter(waiter, for: url)
            }
        }
        let cancelled = Task.isCancelled
        finish(waiter: waiter, for: url, result: loaded, cancelled: cancelled)
        return cancelled ? nil : loaded?.image
    }

    /// Clears every cached image and failed marker, and cancels in-flight loads.
    func clear() {
        images.removeAllObjects()
        failed.removeAllObjects()
        for (_, entry) in inflight { entry.task.cancel() }
        inflight.removeAll()
    }

    // Read-only bounds exposed for tests.
    var cacheTotalCostLimit: Int { images.totalCostLimit }
    var cacheCountLimit: Int { images.countLimit }
    var failedCountLimit: Int { failed.countLimit }

    private func cancelWaiter(_ waiter: UUID, for url: URL) {
        guard var entry = inflight[url] else { return }
        entry.waiters.remove(waiter)
        if entry.waiters.isEmpty {
            inflight[url] = nil
            entry.task.cancel()
        } else {
            inflight[url] = entry
        }
    }

    private func finish(waiter: UUID, for url: URL, result: LoadedImage?, cancelled: Bool) {
        guard var entry = inflight[url], entry.waiters.remove(waiter) != nil else { return }
        if entry.waiters.isEmpty {
            inflight[url] = nil
            if let result {
                images.setObject(result.image, forKey: url as NSURL, cost: result.cost)
            } else if !cancelled {
                failed.setObject(NSNumber(value: true), forKey: url as NSURL)
            }
        } else {
            inflight[url] = entry
            if let result {
                images.setObject(result.image, forKey: url as NSURL, cost: result.cost)
            }
        }
    }

    private nonisolated static func load(url: URL, session: URLSession) async -> LoadedImage? {
        guard !Task.isCancelled else { return nil }
        guard await SafeURL.isSafeRemoteHTTPSAsync(url) else { return nil }
        guard !Task.isCancelled else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        request.setValue("Palette/1.8 (macOS)", forHTTPHeaderField: "User-Agent")
        let data: Data
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard !Task.isCancelled,
                  let http = response as? HTTPURLResponse,
                  http.statusCode == 200,
                  http.expectedContentLength <= Int64(AskMarkdown.ImagePolicy.maxBytes) else {
                return nil
            }
            var body = Data()
            let limit = AskMarkdown.ImagePolicy.maxBytes
            for try await byte in bytes {
                if Task.isCancelled { return nil }
                body.append(byte)
                if body.count > limit { return nil }
            }
            guard AskMarkdown.ImagePolicy.accepts(
                data: body,
                expectedContentLength: http.expectedContentLength
            ) else { return nil }
            data = body
        } catch {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        return await Task.detached(priority: .userInitiated) {
            Self.thumbnailImage(from: data)
        }.value
    }

    /// Decodes and downsamples off the main thread so an 8K image never keeps a
    /// full-size bitmap in memory just to be shown at 260pt high.
    nonisolated static func thumbnail(from data: Data) -> NSImage? {
        thumbnailImage(from: data)?.image
    }

    private nonisolated static func thumbnailImage(from data: Data) -> LoadedImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              cg.width > 0, cg.height > 0 else { return nil }
        let image = NSImage(
            cgImage: cg,
            size: NSSize(width: CGFloat(cg.width), height: CGFloat(cg.height))
        )
        return LoadedImage(image: image, cost: cg.width * cg.height * 4)
    }
}

/// One markdown image. Loading never blocks the transcript: the alt text acts
/// as the caption until the image arrives, and the image is capped so it can
/// never blow up the window.
struct AskImageView: View {
    var alt: String
    var url: URL
    var theme: Theme

    @State private var image: NSImage?
    @State private var failed = false
    @State private var loading = true
    @State private var availableWidth: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let image {
                let size = displaySize(for: image)
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(theme.color(theme.palette.border).opacity(0.7), lineWidth: 0.5)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture { openInBrowser() }
                    .help("Open image in browser")
                    .accessibilityLabel(alt.isEmpty ? "Image" : alt)
            } else {
                HStack(spacing: 8) {
                    if loading {
                        PaletteSpinner()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(alt.isEmpty ? "Image" : alt)
                            .font(theme.font(size: max(9, theme.typography.size - 2)))
                            .foregroundStyle(theme.color(theme.palette.fgMuted))
                        if failed {
                            Text(url.absoluteString)
                                .font(theme.font(size: max(8, theme.typography.size - 4)))
                                .foregroundStyle(theme.color(theme.palette.fgMuted).opacity(0.8))
                                .lineLimit(2)
                        }
                    }
                    .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.color(theme.palette.elevated).opacity(0.35))
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    if failed { openInBrowser() }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            GeometryReader { geo in
                Color.clear.preference(key: AskImageWidthKey.self, value: geo.size.width)
            }
        }
        .onPreferenceChange(AskImageWidthKey.self) { availableWidth = $0 }
        .task(id: url) {
            image = nil
            failed = false
            loading = true
            let loaded = await AskImageCache.shared.image(for: url)
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
            loading = false
        }
    }

    private func openInBrowser() {
        Task { @MainActor in
            _ = LauncherService().openURL(url.absoluteString)
        }
    }

    /// Cap at 260pt high and the available width, never upscaling.
    private func displaySize(for image: NSImage) -> CGSize {
        let widthLimit = availableWidth > 0 ? availableWidth : 600
        let scale = min(1, 260 / max(1, image.size.height), widthLimit / max(1, image.size.width))
        return CGSize(
            width: max(1, image.size.width * scale),
            height: max(1, image.size.height * scale)
        )
    }
}

private struct AskImageWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
