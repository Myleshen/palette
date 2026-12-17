import AppKit
import CoreGraphics
import Foundation

/// A capture rectangle in global Quartz/top-left points, the coordinate space
/// `screencapture -R x,y,w,h` expects.
public struct CaptureRegion: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(cgRect: CGRect) {
        self.init(
            x: Double(cgRect.origin.x),
            y: Double(cgRect.origin.y),
            width: Double(cgRect.width),
            height: Double(cgRect.height)
        )
    }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    /// Accepts the stored `x,y,w,h` form. Rejects missing or non-positive sizes.
    public static func parse(_ raw: String) -> CaptureRegion? {
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 4 else { return nil }
        let numbers = parts.compactMap(Double.init)
        guard numbers.count == 4, numbers.allSatisfy(\.isFinite) else { return nil }
        guard numbers[2] > 0, numbers[3] > 0 else { return nil }
        return CaptureRegion(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }

    /// The canonical config/`-R` string, rounded to whole screen points.
    public var formatted: String {
        "\(Int(x.rounded())),\(Int(y.rounded())),\(Int(width.rounded())),\(Int(height.rounded()))"
    }

    /// Human-readable summary for the options panel.
    public var summary: String {
        "\(Int(width.rounded())) × \(Int(height.rounded())) at \(Int(x.rounded())), \(Int(y.rounded()))"
    }
}

public enum RegionGeometry {
    /// Smallest drag accepted as a real selection.
    public static let minimumSize = CGSize(width: 8, height: 8)

    /// Turns a drag in top-left local view points into a positive rect clamped
    /// to `bounds`; nil when the drag is smaller than `minimumSize`.
    public static func normalized(
        from start: CGPoint,
        to end: CGPoint,
        in bounds: CGRect,
        minimumSize: CGSize = RegionGeometry.minimumSize
    ) -> CGRect? {
        let a = CGPoint(
            x: min(max(start.x, bounds.minX), bounds.maxX),
            y: min(max(start.y, bounds.minY), bounds.maxY)
        )
        let b = CGPoint(
            x: min(max(end.x, bounds.minX), bounds.maxX),
            y: min(max(end.y, bounds.minY), bounds.maxY)
        )
        let rect = CGRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: abs(b.x - a.x),
            height: abs(b.y - a.y)
        )
        guard rect.width >= minimumSize.width, rect.height >= minimumSize.height else { return nil }
        return rect
    }

    /// Panel-local top-left rect → global AppKit bottom-left rect. Handles
    /// secondary screens with negative origins or different heights.
    public static func localToAppKit(_ rect: CGRect, inPanel panelFrame: CGRect) -> CGRect {
        CGRect(
            x: panelFrame.minX + rect.minX,
            y: panelFrame.minY + (panelFrame.height - rect.maxY),
            width: rect.width,
            height: rect.height
        )
    }

    /// Global AppKit bottom-left rect → `screencapture -R` global top-left rect.
    public static func appKitToCG(_ rect: CGRect, mainDisplayHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX,
            y: mainDisplayHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    public static func cgToAppKit(_ rect: CGRect, mainDisplayHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX,
            y: mainDisplayHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    public static func localToCG(
        _ local: CGRect,
        inPanel panelFrame: CGRect,
        mainDisplayHeight: CGFloat
    ) -> CGRect {
        appKitToCG(localToAppKit(local, inPanel: panelFrame), mainDisplayHeight: mainDisplayHeight)
    }

    public static func cgToLocal(
        _ cg: CGRect,
        inPanel panelFrame: CGRect,
        mainDisplayHeight: CGFloat
    ) -> CGRect {
        let appKit = cgToAppKit(cg, mainDisplayHeight: mainDisplayHeight)
        return CGRect(
            x: appKit.minX - panelFrame.minX,
            y: panelFrame.maxY - appKit.maxY,
            width: appKit.width,
            height: appKit.height
        )
    }
}

/// One screen the boundary overlay can cover, in AppKit coordinates.
public struct BoundaryScreen: Equatable, Sendable {
    public var frame: CGRect
    public var displayID: UInt32?

    public init(frame: CGRect, displayID: UInt32? = nil) {
        self.frame = frame
        self.displayID = displayID
    }
}

/// One click-through panel of the boundary overlay: `frame` is its AppKit
/// screen-clipped frame and `outline` is the full boundary in flipped
/// top-left panel coordinates (it can extend past the panel bounds so a region
/// spanning displays is split cleanly by clipping).
public struct BoundaryWindow: Equatable, Sendable {
    public var frame: CGRect
    public var outline: CGRect
    public var regionFrame: CGRect

    public init(frame: CGRect, outline: CGRect, regionFrame: CGRect) {
        self.frame = frame
        self.outline = outline
        self.regionFrame = regionFrame
    }
}

/// Pure frame computation for the persistent recording boundary overlay.
public enum RecordingBoundary {
    public static func windows(
        options: RecordingOptions,
        screens: [BoundaryScreen],
        mainDisplayHeight: CGFloat,
        selectedDisplayID: UInt32?
    ) -> [BoundaryWindow] {
        switch options.target {
        case .screen:
            // `-v` with no -D/-R records the whole capture surface; there is no
            // sub-area to outline.
            return []
        case .display:
            let screen = screens.first { $0.displayID == selectedDisplayID }
                ?? screens.first(where: { $0.displayID == CGMainDisplayID() })
                ?? screens.first
            guard let screen else { return [] }
            return [BoundaryWindow(
                frame: screen.frame,
                outline: CGRect(origin: .zero, size: screen.frame.size),
                regionFrame: screen.frame
            )]
        case .region:
            guard let region = CaptureRegion.parse(options.region) else { return [] }
            let regionAppKit = RegionGeometry.cgToAppKit(
                region.cgRect,
                mainDisplayHeight: mainDisplayHeight
            )
            return screens.compactMap { screen in
                let frame = screen.frame.intersection(regionAppKit)
                guard !frame.isNull, frame.width > 0, frame.height > 0 else { return nil }
                let outline = CGRect(
                    x: regionAppKit.minX - frame.minX,
                    y: frame.maxY - regionAppKit.maxY,
                    width: regionAppKit.width,
                    height: regionAppKit.height
                )
                return BoundaryWindow(frame: frame, outline: outline, regionFrame: regionAppKit)
            }
        }
    }
}
