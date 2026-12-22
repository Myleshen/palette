import AppKit
import CoreGraphics
import Foundation
import PaletteCore

/// Active displays, in the order `screencapture -D` numbers them.
public struct CaptureDisplay: Sendable, Equatable, Identifiable {
    public var index: Int        // 1-based, as `-D` expects
    public var name: String
    public var width: Int
    public var height: Int
    /// `CGDirectDisplayID` when the entry came from a real screen; nil for a
    /// scripted fake list.
    public var displayID: UInt32?

    public init(
        index: Int,
        name: String,
        width: Int,
        height: Int,
        displayID: UInt32? = nil
    ) {
        self.index = index
        self.name = name
        self.width = width
        self.height = height
        self.displayID = displayID
    }

    public var id: Int { index }
    public var label: String { "\(name) — \(width)×\(height)" }
}

public enum CaptureDisplays {
    public static func active() -> [CaptureDisplay] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        let screens = NSScreen.screens
        return (0..<Int(count)).map { position in
            let id = ids[position]
            let bounds = CGDisplayBounds(id)
            let name = screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
            }?.localizedName
            return CaptureDisplay(
                index: position + 1,
                name: name ?? (position == 0 ? "Main display" : "Display \(position + 1)"),
                width: Int(bounds.width),
                height: Int(bounds.height),
                displayID: id
            )
        }
    }

    /// The 1-based display index under the pointer, falling back to the main
    /// display and then to the first entry. Pure so the choice is testable.
    public static func pointerDisplayIndex(
        in displays: [CaptureDisplay],
        pointerDisplayID: UInt32?,
        mainDisplayID: UInt32 = CGMainDisplayID()
    ) -> Int {
        if let pointerDisplayID,
           let match = displays.first(where: { $0.displayID == pointerDisplayID }) {
            return match.index
        }
        if let main = displays.first(where: { $0.displayID == mainDisplayID }) {
            return main.index
        }
        return displays.first?.index ?? 1
    }

    /// The display under the mouse pointer in the live screen list.
    @MainActor
    public static func pointerDefault(in displays: [CaptureDisplay]) -> Int {
        let pointerID = PanelController.screenUnderPointer()
            .flatMap { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber }
            .map(\.uint32Value)
        return pointerDisplayIndex(in: displays, pointerDisplayID: pointerID)
    }
}

/// Keyboard highlight over the display chooser: one row per display, pointer
/// display preselected and movement wrapping at both ends.
public struct CaptureDisplayChooserState: Equatable, Sendable {
    public var displays: [CaptureDisplay]
    public var highlightedIndex: Int

    public init(displays: [CaptureDisplay], pointerDisplayIndex: Int) {
        self.displays = displays
        if let row = displays.firstIndex(where: { $0.index == pointerDisplayIndex }) {
            highlightedIndex = row
        } else {
            highlightedIndex = 0
        }
    }

    /// Rebuilds the rows after a screen change, keeping the highlighted
    /// display when it is still connected and otherwise falling back to the
    /// pointer default (then the first row).
    public mutating func reload(displays: [CaptureDisplay], pointerDisplayIndex: Int) {
        let previous = selectedDisplay
        self.displays = displays
        if let previous {
            let row = previous.displayID.flatMap { id in
                displays.firstIndex { $0.displayID == id }
            } ?? (previous.displayID == nil
                ? displays.firstIndex { $0.index == previous.index }
                : nil)
            if let row {
                highlightedIndex = row
                return
            }
        }
        if let row = displays.firstIndex(where: { $0.index == pointerDisplayIndex }) {
            highlightedIndex = row
        } else {
            highlightedIndex = 0
        }
    }

    public var selectedDisplay: CaptureDisplay? {
        displays.indices.contains(highlightedIndex) ? displays[highlightedIndex] : nil
    }

    public var selectedDisplayIndex: Int? { selectedDisplay?.index }

    public mutating func move(_ delta: Int) {
        guard !displays.isEmpty else { return }
        let count = displays.count
        highlightedIndex = ((highlightedIndex + delta) % count + count) % count
    }

    @discardableResult
    public mutating func highlight(displayIndex: Int) -> Bool {
        guard let row = displays.firstIndex(where: { $0.index == displayIndex }) else { return false }
        highlightedIndex = row
        return true
    }
}

/// Decides whether a capture asks for a display. One display skips the chooser
/// and captures that display directly, matching the old behaviour.
public enum CaptureDisplayPlan: Equatable, Sendable {
    case capture(display: Int?)
    case cancelled

    @MainActor
    public static func resolve(
        displays: [CaptureDisplay],
        pointerDisplayIndex: Int,
        choose: @MainActor ([CaptureDisplay], Int) async -> Int?
    ) async -> CaptureDisplayPlan {
        guard displays.count > 1 else {
            return .capture(display: displays.first?.index)
        }
        guard let picked = await choose(displays, pointerDisplayIndex) else {
            return .cancelled
        }
        return .capture(display: picked)
    }

    /// Runs the capture callback only when a display was chosen; a cancel
    /// leaves the callback untouched and returns false.
    @MainActor
    @discardableResult
    public static func run(
        displays: [CaptureDisplay],
        pointerDisplayIndex: Int,
        choose: @MainActor ([CaptureDisplay], Int) async -> Int?,
        capture: @MainActor (Int?) async -> Void
    ) async -> Bool {
        switch await resolve(
            displays: displays,
            pointerDisplayIndex: pointerDisplayIndex,
            choose: choose
        ) {
        case .capture(let display):
            await capture(display)
            return true
        case .cancelled:
            return false
        }
    }
}

/// One downsampled per-display thumbnail for the chooser and recording panel.
/// Off-main, cached by the view layer for the panel's lifetime.
public enum DisplayThumbnail {
    public static func generate(
        display: CaptureDisplay,
        toolPath: String = "/usr/sbin/screencapture"
    ) async -> NSImage? {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-display-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let result = try? await ProcessRunner.run(
            [toolPath, "-x", "-D", String(max(1, display.index)), "-t", "png", temp.path],
            timeout: 10
        ), result.status == 0, FileManager.default.fileExists(atPath: temp.path) else {
            return nil
        }
        return await Task.detached(priority: .userInitiated) {
            ScreenshotThumbnail.image(at: temp, scale: 1)
        }.value
    }
}
