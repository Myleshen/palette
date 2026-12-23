import AppKit
import ApplicationServices
import Foundation
import PaletteCore

/// Result of asking Accessibility for the focused element's selected text.
public enum AXReadOutcome: Equatable, Sendable {
    case text(String)
    case empty
    case unsupported
    case apiDisabled
    case failed(String)
}

/// The system Accessibility calls behind a protocol so capture routing is
/// testable without touching TCC or a live app.
public protocol AXReading: Sendable {
    func isTrusted() -> Bool
    func selectedText(pid: pid_t) -> AXReadOutcome
}

public enum FinderReadOutcome: Equatable, Sendable {
    case paths([String])
    case empty
    case failed(String)
}

/// Reads the Finder selection. The real implementation runs AppleScript, which
/// needs Automation permission for Finder.
public protocol FinderReading: Sendable {
    func selectedPaths() -> FinderReadOutcome
}

public struct SystemAXReader: AXReading {
    public init() {}

    public func isTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    public func selectedText(pid: pid_t) -> AXReadOutcome {
        let app = AXUIElementCreateApplication(pid)
        var sawElement = false
        // The focused element is the usual answer; some apps expose the selected
        // text only on the focused window, so fall back to it.
        for attribute in [kAXFocusedUIElementAttribute, kAXFocusedWindowAttribute] {
            var focused: CFTypeRef?
            let focusResult = AXUIElementCopyAttributeValue(app, attribute as CFString, &focused)
            if focusResult == .apiDisabled { return .apiDisabled }
            guard focusResult == .success, let focused else { continue }
            sawElement = true
            let element = focused as! AXUIElement
            var value: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value)
            switch result {
            case .success:
                if let text = value as? String { return .text(text) }
                return .empty
            case .apiDisabled:
                return .apiDisabled
            case .attributeUnsupported, .notImplemented, .noValue:
                continue
            case .cannotComplete, .invalidUIElement:
                return .unsupported
            default:
                return .failed("Accessibility could not read selected text (error \(result.rawValue)).")
            }
        }
        return sawElement ? .unsupported : .empty
    }
}

public struct ScriptFinderSelection: FinderReading {
    public init() {}

    public func selectedPaths() -> FinderReadOutcome {
        // Static script, no user input: nothing is interpolated into the shell
        // or AppleScript.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", FinderSelection.script]
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return .failed("Could not run AppleScript for the Finder selection: \(error.localizedDescription)")
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let detail = String(data: errorData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if detail.contains("-1743")
                || detail.localizedCaseInsensitiveContains("not authorized")
                || detail.localizedCaseInsensitiveContains("automation") {
                return .failed("Allow Palette to control Finder in System Settings → Privacy & Security → Automation, then try again.")
            }
            return .failed(detail.isEmpty ? "Could not read the Finder selection." : "Finder selection failed: \(detail)")
        }
        let paths = FinderSelection.parsePaths(String(data: data, encoding: .utf8) ?? "")
        return paths.isEmpty ? .empty : .paths(paths)
    }
}

public enum SelectionCapture {
    /// Reads the frontmost app's selected text (or Finder's selected files).
    public static func capture() -> SelectionCaptureResult {
        let front = NSWorkspace.shared.frontmostApplication
        return capture(
            frontmostBundleID: front?.bundleIdentifier,
            frontmostPID: front?.processIdentifier,
            ax: SystemAXReader(),
            finder: ScriptFinderSelection()
        )
    }

    /// Pure routing over the injected readers. Finder is asked first so a file
    /// selection never degrades to Finder's name strings; everywhere else
    /// Accessibility is checked before use.
    public static func capture(
        frontmostBundleID: String?,
        frontmostPID: pid_t?,
        ax: any AXReading,
        finder: any FinderReading,
        ownBundleID: String? = Bundle.main.bundleIdentifier
    ) -> SelectionCaptureResult {
        guard let frontmostBundleID, let frontmostPID else { return .empty }
        if let ownBundleID, frontmostBundleID == ownBundleID { return .empty }
        if frontmostBundleID == "com.apple.finder" {
            switch finder.selectedPaths() {
            case .paths(let paths):
                let cleaned = paths.filter { $0.hasPrefix("/") }
                return cleaned.isEmpty ? .empty : .files(cleaned)
            case .empty:
                return .empty
            case .failed(let message):
                return .failed(message)
            }
        }
        guard ax.isTrusted() else { return .accessibilityDenied }
        switch ax.selectedText(pid: frontmostPID) {
        case .text(let text):
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .empty : .text(text)
        case .empty:
            return .empty
        case .apiDisabled:
            return .accessibilityDenied
        case .unsupported:
            let name = NSRunningApplication
                .runningApplications(withBundleIdentifier: frontmostBundleID)
                .first?.localizedName
                ?? frontmostBundleID.split(separator: ".").last.map(String.init)
                ?? "This app"
            return .failed("\(name) does not expose selected text through Accessibility. Copy the text and use /clip instead.")
        case .failed(let message):
            return .failed(message)
        }
    }
}
