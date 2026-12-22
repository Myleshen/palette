import Foundation

nonisolated(unsafe) private var crashLogURL: URL?

/// Minimal crash breadcrumb: uncaught Objective-C exceptions are written next
/// to the app log. Fatal signals are left to macOS's own crash reports.
public enum CrashReporter {
    public static func install(url: URL) {
        crashLogURL = url
        let manager = FileManager.default
        let directory = url.deletingLastPathComponent()
        if !directory.path.isEmpty, directory.path != "/" {
            try? manager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
        if !manager.fileExists(atPath: url.path) {
            manager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        } else {
            try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        NSSetUncaughtExceptionHandler(paletteUncaughtExceptionHandler)
    }
}

private func paletteUncaughtExceptionHandler(_ exception: NSException) {
    guard let crashLogURL else { return }
    let lines = [
        "Palette crash \(Date())",
        "name: \(exception.name.rawValue)",
        "reason: \(exception.reason ?? "unknown")",
        exception.callStackSymbols.joined(separator: "\n"),
    ]
    try? lines.joined(separator: "\n").write(to: crashLogURL, atomically: true, encoding: .utf8)
    // Atomic replacement resets the mode; keep the crash breadcrumb owner-only.
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: crashLogURL.path)
}
