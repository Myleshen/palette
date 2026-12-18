import CoreGraphics
import Foundation

/// Pure sizing rules for the below-list preview card. The launcher reads these
/// so the card hugs its content, stays capped as a share of the panel and
/// leaves the list usable.
public enum PreviewLayoutMetrics {
    public static let minBelowHeight: CGFloat = 112
    public static let maxBelowHeightCap: CGFloat = 320
    public static let belowHeightShare: CGFloat = 0.34
    public static let focusedMinBelowHeight: CGFloat = 220
    public static let focusedMaxBelowHeight: CGFloat = 520
    public static let focusedListReserve: CGFloat = 420
    public static let cardPadding: CGFloat = 12
    public static let stackSpacing: CGFloat = 8
    public static let titleLineHeight: CGFloat = 16
    public static let subtitleLineHeight: CGFloat = 13
    public static let separatorHeight: CGFloat = 1
    public static let captionLineHeight: CGFloat = 13
    public static let captionSpacing: CGFloat = 6
    public static let textInset: CGFloat = 8
    public static let documentBodyHeight: CGFloat = 200
    public static let singleFileBodyHeight: CGFloat = 200
    public static let fileRowHeight: CGFloat = 36
    public static let fileListBaseHeight: CGFloat = 52
    public static let fileListMaxHeight: CGFloat = 260

    public static func maxBelowHeight(panelHeight: CGFloat, focused: Bool) -> CGFloat {
        if focused {
            return min(
                focusedMaxBelowHeight,
                max(focusedMinBelowHeight, panelHeight - focusedListReserve)
            )
        }
        return min(maxBelowHeightCap, max(minBelowHeight, panelHeight * belowHeightShare))
    }

    public static func belowHeight(desired: CGFloat, panelHeight: CGFloat, focused: Bool) -> CGFloat {
        if focused {
            return maxBelowHeight(panelHeight: panelHeight, focused: true)
        }
        let capped = maxBelowHeight(panelHeight: panelHeight, focused: false)
        return min(max(desired, minBelowHeight), capped)
    }

    public static func headerChrome(showsTitle: Bool, showsSubtitle: Bool) -> CGFloat {
        let items = (showsTitle ? 1 : 0) + (showsSubtitle ? 1 : 0)
        guard items > 0 else { return 0 }
        let height = (showsTitle ? titleLineHeight : 0)
            + (showsSubtitle ? subtitleLineHeight : 0)
        return height + separatorHeight + CGFloat(items + 1) * stackSpacing
    }

    public static func imageFitHeight(
        imageWidth: Int,
        imageHeight: Int,
        contentWidth: CGFloat
    ) -> CGFloat {
        guard imageWidth > 0, imageHeight > 0, contentWidth > 0 else { return 0 }
        return contentWidth * CGFloat(imageHeight) / CGFloat(imageWidth)
    }

    public static func fileListBodyHeight(count: Int) -> CGFloat {
        let base = max(minBelowHeight - cardPadding * 2, fileListBaseHeight)
        return min(fileListMaxHeight, max(base, fileListBaseHeight + CGFloat(max(count, 0)) * fileRowHeight))
    }
}
