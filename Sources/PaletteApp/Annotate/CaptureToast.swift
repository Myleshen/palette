import PaletteCore
import SwiftUI

/// One timing for the in-window copy confirmation in both capture previews:
/// the screenshot annotator and the recording player.
enum CopyToastTiming {
    static let visible: TimeInterval = 2.5
    static let beforeClose: TimeInterval = 0.7
}

/// The small pill shown over a capture preview when a button confirms work
/// in-window (copied to clipboard, path copied, revealed in Finder).
struct CaptureToastView: View {
    let message: String
    let theme: Theme

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
            Text(message).lineLimit(2)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundColor(theme.color(theme.palette.fg))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            Capsule().fill(theme.color(theme.palette.elevated))
                .overlay(Capsule().strokeBorder(theme.color(theme.palette.border)))
        )
        .padding(.top, 14)
        .transition(.opacity)
    }
}
