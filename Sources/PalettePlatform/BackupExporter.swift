import Foundation
import PaletteCore
import SQLite3

/// Stages the contents of a Palette backup in a temporary directory. The
/// caller zips that directory. Kept out of the app target so the export
/// contract can be tested: config, themes, providers, history, the database
/// without clipboard text, and the clipboard image files that sit beside it.
/// Both functions block on file IO and `sqlite3`, so the caller runs them off
/// the main thread.
public enum BackupExporter {
    /// Zips a staged directory with the system `ditto`. Blocking; call from a
    /// background task.
    public static func zip(_ staged: URL, to destination: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", staged.path, destination.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "PaletteBackup", code: Int(process.terminationStatus))
        }
        // The archive holds config, database and API-key blobs; keep it owner-only.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: destination.path
        )
    }

    /// Copies the user state into `temp` and returns the top-level names that
    /// made it. Creates `temp` if needed.
    public static func stage(paths: PalettePaths, into temp: URL) throws -> [String] {
        let manager = FileManager.default
        do {
            try manager.createDirectory(
                at: temp,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: temp.path)
            var included: [String] = []

            func copy(_ source: URL, as name: String) {
                guard manager.fileExists(atPath: source.path) else { return }
                if (try? manager.copyItem(at: source, to: temp.appendingPathComponent(name))) != nil {
                    included.append(name)
                }
            }

            copy(paths.configFile, as: "config.toml")
            copy(paths.themesDir, as: "themes")
            copy(paths.providersDir, as: "providers")
            // The key itself stays on this Mac; shipping it beside the sealed blob
            // would make the pair readable by anyone who has the zip.
            copy(paths.configDir.appendingPathComponent("ask-keys.bin"), as: "ask-keys.bin")
            copy(paths.configDir.appendingPathComponent("linkwarden-token.bin"), as: "linkwarden-token.bin")
            copy(paths.bookmarksFile, as: "bookmarks.toml")
            copy(paths.cronFile, as: "cron.toml")
            copy(paths.configDir.appendingPathComponent("commands.toml"), as: "commands.toml")
            copy(paths.configDir.appendingPathComponent("snippets.toml"), as: "snippets.toml")
            // Image bytes live outside SQLite now, so the archive must carry them.
            copy(paths.clipboardImagesDir, as: "clipboard")

            // Pasted text is the sensitive part of the clipboard history. Copy
            // the live database through SQLite's online backup API so a
            // concurrent write or checkpoint cannot tear the snapshot, then
            // drop text rows and vacuum so no deleted page survives in the zip.
            let database = temp.appendingPathComponent("palette.sqlite")
            if manager.fileExists(atPath: paths.databaseFile.path) {
                try snapshotDatabase(from: paths.databaseFile.path, to: database)
                included.append("palette.sqlite")
            }

            let readme = """
            Palette backup
            ==============
            Included in this archive:
            \(included.map { "- \($0)" }.joined(separator: "\n"))

            ask-keys.bin holds Ask API keys and linkwarden-token.bin holds the
            Linkwarden API token; both are sealed with a key that stays on this
            Mac, so those files cannot be read on another machine. Everything else
            is plain text or a normal SQLite database. Clipboard history is
            included without its text entries.
            clipboard/ holds the image and file-icon files the database points at.
            """
            try readme.write(to: temp.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
            restrictPermissions(of: temp, manager: manager)
            return included
        } catch {
            try? manager.removeItem(at: temp)
            throw error
        }
    }

    private static func snapshotDatabase(from sourcePath: String, to destinationURL: URL) throws {
        var source: OpaquePointer?
        guard sqlite3_open_v2(sourcePath, &source, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let message = source.map { String(cString: sqlite3_errmsg($0)) } ?? "Could not open the database"
            if let source { sqlite3_close(source) }
            throw NSError(domain: "PaletteBackup", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        defer { sqlite3_close(source) }

        var destination: OpaquePointer?
        guard sqlite3_open(destinationURL.path, &destination) == SQLITE_OK else {
            let message = destination.map { String(cString: sqlite3_errmsg($0)) } ?? "Could not create the snapshot"
            if let destination { sqlite3_close(destination) }
            throw NSError(domain: "PaletteBackup", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }
        defer { sqlite3_close(destination) }

        guard let backup = sqlite3_backup_init(destination, "main", source, "main") else {
            let message = String(cString: sqlite3_errmsg(destination))
            throw NSError(domain: "PaletteBackup", code: 3, userInfo: [NSLocalizedDescriptionKey: message])
        }
        let stepResult = sqlite3_backup_step(backup, -1)
        let finishResult = sqlite3_backup_finish(backup)
        guard stepResult == SQLITE_DONE, finishResult == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(destination))
            throw NSError(domain: "PaletteBackup", code: 4, userInfo: [NSLocalizedDescriptionKey: message])
        }

        var errorMessage: UnsafeMutablePointer<CChar>?
        let sql = "PRAGMA journal_mode=DELETE; DELETE FROM clipboard WHERE kind = 'text'; VACUUM;"
        let result = sqlite3_exec(destination, sql, nil, nil, &errorMessage)
        if result != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(destination))
            if let errorMessage { sqlite3_free(errorMessage) }
            throw NSError(domain: "PaletteBackup", code: Int(result), userInfo: [NSLocalizedDescriptionKey: message])
        }
        for suffix in ["-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: destinationURL.path + suffix))
        }
    }

    private static func restrictPermissions(of directory: URL, manager: FileManager) {
        let keys: [URLResourceKey] = [.isDirectoryKey]
        guard let enumerator = manager.enumerator(
            at: directory,
            includingPropertiesForKeys: keys,
            options: []
        ) else { return }
        for case let url as URL in enumerator {
            let isDirectory = (try? url.resourceValues(forKeys: Set(keys)).isDirectory) ?? false
            try? manager.setAttributes(
                [.posixPermissions: isDirectory ? 0o700 : 0o600],
                ofItemAtPath: url.path
            )
        }
    }
}
