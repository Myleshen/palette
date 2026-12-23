import Foundation
import PaletteCore
import PalettePluginSDK
import FileToolsCore

public enum RenameMode: Equatable, Sendable {
    case prefix(String)
    case suffix(String)
    case replace(find: String, with: String)
    case number(start: Int)
}

public struct RenamePlanItem: Equatable, Sendable {
    public var oldURL: URL
    public var newURL: URL
    public var oldName: String
    public var newName: String

    public init(oldURL: URL, newURL: URL, oldName: String, newName: String) {
        self.oldURL = oldURL
        self.newURL = newURL
        self.oldName = oldName
        self.newName = newName
    }

    public var changed: Bool { oldName != newName }
}

public enum BatchRenameCore {
    public static let pluginID = "batch-rename"
    public static let version = "3.3.0"
    public static let triggers = ["rename"]

    public static let declaration = PluginDeclaration(
        id: pluginID,
        name: "Batch Rename",
        version: version,
        capabilities: ["command"],
        triggers: [
            PluginTriggerDeclaration(trigger: "rename", capability: "command", label: "Batch Rename"),
        ]
    )

    public static let tools: [FileToolDescriptor] = [
        FileToolDescriptor(
            id: "rename",
            title: "Batch Rename Files",
            subtitle: "Prefix, suffix, find/replace or number the files in a folder; previews first and never overwrites.",
            icon: "pencil.and.outline",
            actionTitle: "Choose Folder…",
            keywords: ["rename", "batch", "prefix", "suffix", "replace", "number", "sequential", "files"]
        ),
    ]

    public static func search(request: PluginSearchRequest) -> [PluginRow] {
        search(trigger: request.trigger, query: request.query, limit: request.limit)
    }

    public static func search(trigger: String?, query: String, limit: Int = 20) -> [PluginRow] {
        guard let resolved = FileToolsTrigger.resolve(trigger: trigger, query: query, triggers: triggers) else {
            return []
        }
        return FileToolsRows.search(
            pluginID: pluginID,
            trigger: resolved.trigger,
            badge: "RENAME",
            tools: tools,
            query: resolved.query,
            limit: limit
        )
    }

    public static func invoke(
        actionID: String,
        actionValue: JSONValue? = nil,
        itemPayload: JSONValue? = nil,
        host: any FileToolsHost,
        environment: FileToolsEnvironment = FileToolsEnvironment()
    ) async -> PluginInvokeResult {
        guard let toolID = FileToolsRun.resolveToolID(
            actionID: actionID,
            actionValue: actionValue,
            itemPayload: itemPayload
        ) else {
            return await FileToolsRun.fail(FileToolError("Unknown rename tool '\(actionID)'."), host: host)
        }
        do {
            let result = try await run(toolID: toolID, host: host, environment: environment)
            return await FileToolsRun.finish(result, host: host)
        } catch {
            return await FileToolsRun.fail(error, host: host)
        }
    }

    public static func run(
        toolID: String,
        host: any FileToolsHost,
        environment: FileToolsEnvironment = FileToolsEnvironment()
    ) async throws -> FileToolResult {
        guard toolID == "rename" else {
            throw FileToolError("Unknown rename tool '\(toolID)'.")
        }
        guard let folder = try await FileToolsPick.directory(
            host: host,
            title: "Choose a folder whose files to rename"
        ) else {
            throw FileToolsCancelled()
        }
        let rawMode = try await FileToolsAsk.text(
            host,
            title: "Rename mode for “\(folder.lastPathComponent)”",
            placeholder: "prefix, suffix, replace or number"
        )
        let mode: RenameMode
        switch rawMode.lowercased() {
        case "prefix":
            let prefix = try await FileToolsAsk.text(host, title: "Prefix to add", placeholder: "e.g. 2026-")
            guard !prefix.isEmpty else { throw FileToolError("Prefix cannot be empty.") }
            mode = .prefix(prefix)
        case "suffix":
            let suffix = try await FileToolsAsk.text(host, title: "Suffix to add", placeholder: "e.g. -final")
            guard !suffix.isEmpty else { throw FileToolError("Suffix cannot be empty.") }
            mode = .suffix(suffix)
        case "replace", "find-replace", "find/replace", "find & replace":
            let find = try await FileToolsAsk.text(host, title: "Text to find in filenames", placeholder: "e.g. IMG_")
            guard !find.isEmpty else { throw FileToolError("Find text cannot be empty.") }
            let replacement = try await FileToolsAsk.text(host, title: "Replace “\(find)” with", placeholder: "Replacement (empty removes it)")
            mode = .replace(find: find, with: replacement)
        case "number", "numbering", "sequential", "sequence":
            let rawStart = try await FileToolsAsk.text(host, title: "Start number", placeholder: "1 (empty = 1)")
            if rawStart.isEmpty {
                mode = .number(start: 1)
            } else {
                guard rawStart.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
                      let start = Int(rawStart) else {
                    throw FileToolError("Start number must be a whole number (0 or greater), got “\(rawStart)”.")
                }
                mode = .number(start: start)
            }
        default:
            throw FileToolError("Unknown rename mode “\(rawMode)”. Use prefix, suffix, replace or number.")
        }

        let plan = try makePlan(in: folder, mode: mode)
        let changed = plan.filter(\.changed)
        guard !changed.isEmpty else {
            if case .replace(let find, _) = mode {
                throw FileToolError("No filenames in “\(folder.lastPathComponent)” contain “\(find)”.")
            }
            throw FileToolError("Nothing to rename — every file would keep its name.")
        }
        let previewLimit = 12
        var lines = changed.prefix(previewLimit).map { "\($0.oldName)  →  \($0.newName)" }
        if changed.count > previewLimit {
            lines.append("… and \(changed.count - previewLimit) more")
        }
        let title = "Rename \(changed.count) file\(changed.count == 1 ? "" : "s") in “\(folder.lastPathComponent)”?"
        let confirmed = await FileToolsAsk.confirm(
            host,
            title: title,
            message: lines.joined(separator: "\n"),
            confirmTitle: "Rename"
        )
        guard confirmed else { throw FileToolsCancelled() }

        var completed: [RenamePlanItem] = []
        do {
            for item in changed {
                try ensureDestinationFree(item)
                try move(from: item.oldURL, to: item.newURL)
                completed.append(item)
            }
        } catch {
            var rollbackFailures: [String] = []
            for item in completed.reversed() {
                do {
                    try move(from: item.newURL, to: item.oldURL)
                } catch {
                    rollbackFailures.append(item.oldName)
                }
            }
            let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            if rollbackFailures.isEmpty {
                throw FileToolError("Rename failed: \(reason) Rolled back \(completed.count) earlier rename\(completed.count == 1 ? "" : "s").")
            }
            throw FileToolError("Rename failed: \(reason) Rollback could not restore: \(rollbackFailures.joined(separator: ", ")).")
        }
        return .success(
            "Renamed \(changed.count) file\(changed.count == 1 ? "" : "s") in “\(folder.lastPathComponent)”.",
            outputs: completed.map(\.newURL.path),
            reveal: folder.path
        )
    }

    /// Plans a collision-safe rename for the visible regular files directly in
    /// `folder`, sorted naturally by filename. Hidden entries, folders and
    /// symlinks are ignored; existing entries (including folders and hidden
    /// files) reserve their names so nothing is overwritten.
    public static func makePlan(in folder: URL, mode: RenameMode) throws -> [RenamePlanItem] {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw FileToolError("Folder not found: “\(folder.lastPathComponent)”.")
        }
        let allNames: [String]
        do {
            allNames = try fm.contentsOfDirectory(atPath: folder.path)
        } catch {
            throw FileToolError("Could not read folder “\(folder.lastPathComponent)”.")
        }
        var files: [URL] = []
        for name in allNames where !name.hasPrefix(".") {
            let url = folder.appendingPathComponent(name)
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isSymbolicLink != true, values?.isRegularFile == true else { continue }
            files.append(url)
        }
        let sorted = FileToolsNaturalOrder.sorted(files)
        guard !sorted.isEmpty else {
            throw FileToolError("No visible files to rename in “\(folder.lastPathComponent)”.")
        }

        switch mode {
        case .prefix(let text):
            guard !text.contains("/"), !text.contains("\0") else {
                throw FileToolError("Rename text cannot contain “/” or null characters.")
            }
        case .suffix(let text):
            guard !text.contains("/"), !text.contains("\0") else {
                throw FileToolError("Rename text cannot contain “/” or null characters.")
            }
        case .replace(let find, let with):
            guard !find.isEmpty else { throw FileToolError("Find text cannot be empty.") }
            guard !find.contains("/"), !with.contains("/"), !with.contains("\0") else {
                throw FileToolError("Rename text cannot contain “/” or null characters.")
            }
        case .number(let start):
            guard start >= 0 else { throw FileToolError("Start number must be 0 or greater.") }
        }
        let numberedNames: [String]
        if case .number(let start) = mode {
            let width = max(2, String(start + sorted.count - 1).count)
            numberedNames = (0..<sorted.count).map { index in
                String(format: "%0\(width)lld", Int64(start + index))
            }
        } else {
            numberedNames = []
        }

        var occupied = Set(allNames.map { $0.lowercased() })
        var plan: [RenamePlanItem] = []
        for (index, url) in sorted.enumerated() {
            let oldName = url.lastPathComponent
            let nsName = oldName as NSString
            let ext = nsName.pathExtension
            let base = ext.isEmpty ? oldName : nsName.deletingPathExtension
            let newBase: String
            let desiredName: String
            switch mode {
            case .prefix(let prefix):
                newBase = prefix + base
            case .suffix(let suffix):
                newBase = base + suffix
            case .replace(let find, let with):
                newBase = base.replacingOccurrences(of: find, with: with)
            case .number:
                newBase = numberedNames[index]
            }
            if newBase == base {
                desiredName = oldName
            } else {
                guard !newBase.isEmpty, newBase != ".", newBase != "..",
                      !newBase.contains("/"), !newBase.contains("\0") else {
                    throw FileToolError("Renaming “\(oldName)” would produce an invalid filename.")
                }
                desiredName = ext.isEmpty ? newBase : "\(newBase).\(ext)"
            }
            var chosen = desiredName
            if desiredName != oldName {
                let desiredLower = desiredName.lowercased()
                if occupied.contains(desiredLower), desiredLower != oldName.lowercased() {
                    var counter = 2
                    while true {
                        let candidateBase = "\(newBase) \(counter)"
                        let candidate = ext.isEmpty ? candidateBase : "\(candidateBase).\(ext)"
                        let candidateLower = candidate.lowercased()
                        if !occupied.contains(candidateLower), candidateLower != oldName.lowercased() {
                            chosen = candidate
                            break
                        }
                        counter += 1
                    }
                }
                occupied.insert(chosen.lowercased())
            }
            plan.append(RenamePlanItem(
                oldURL: url,
                newURL: folder.appendingPathComponent(chosen),
                oldName: oldName,
                newName: chosen
            ))
        }
        return plan
    }

    private static func ensureDestinationFree(_ item: RenamePlanItem) throws {
        if item.oldURL.deletingLastPathComponent().path == item.newURL.deletingLastPathComponent().path,
           item.oldName.lowercased() == item.newName.lowercased() {
            return
        }
        guard !FileManager.default.fileExists(atPath: item.newURL.path) else {
            throw FileToolError("“\(item.newName)” already exists.")
        }
    }

    /// Moves a file; case-only renames go through a hidden temp name because
    /// APFS (case-insensitive) treats the target as the same file.
    private static func move(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        let caseOnly = source.deletingLastPathComponent().path == destination.deletingLastPathComponent().path
            && source.lastPathComponent.lowercased() == destination.lastPathComponent.lowercased()
            && source.lastPathComponent != destination.lastPathComponent
        if caseOnly {
            let temp = source.deletingLastPathComponent()
                .appendingPathComponent(".rename-\(UUID().uuidString).tmp")
            try fm.moveItem(at: source, to: temp)
            do {
                try fm.moveItem(at: temp, to: destination)
            } catch {
                try? fm.moveItem(at: temp, to: source)
                throw error
            }
        } else {
            try fm.moveItem(at: source, to: destination)
        }
    }
}
