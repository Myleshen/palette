import Foundation

/// What a click on the menu-bar status item should do.
public enum StatusItemClick: Equatable, Sendable {
    case stopRecording
    case togglePanel
}

/// The status item's recording indicator text and tooltip.
public struct StatusItemState: Equatable, Sendable {
    public var isRecording: Bool
    public var title: String
    public var toolTip: String

    public init(isRecording: Bool, title: String, toolTip: String) {
        self.isRecording = isRecording
        self.title = title
        self.toolTip = toolTip
    }
}

/// Pure menu-bar recording rules so the title format and click behaviour can be
/// tested without an `NSStatusItem`.
public enum StatusItemDisplay {
    public static func recordingTitle(elapsed: TimeInterval) -> String {
        " \(TimerDuration.format(elapsed))"
    }

    public static func state(
        isRecording: Bool,
        elapsed: TimeInterval,
        baseToolTip: String
    ) -> StatusItemState {
        guard isRecording else {
            return StatusItemState(isRecording: false, title: "", toolTip: baseToolTip)
        }
        let time = TimerDuration.format(elapsed)
        return StatusItemState(
            isRecording: true,
            title: recordingTitle(elapsed: elapsed),
            toolTip: "Recording · \(time) — click to stop"
        )
    }

    /// A left click while recording stops it; right click always opens the
    /// status panel, and a left click while idle toggles the panel as before.
    public static func click(isRecording: Bool, isRightClick: Bool) -> StatusItemClick {
        isRecording && !isRightClick ? .stopRecording : .togglePanel
    }
}
