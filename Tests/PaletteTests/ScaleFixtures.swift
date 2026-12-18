import Foundation
import PaletteCore
import PalettePlatform

/// One shared 1000-entry workspace for `ProviderScaleTests`. Built once per
/// test run and removed when the class finishes; every provider test reads
/// from the same fixture so generation stays one-off.
final class ScaleFixtures: @unchecked Sendable {
    static let count = 1000
    static let repoCount = 60
    static let dirtyPerRepo = 17
    static let worktreeCount = 10

    // Defaults let the initializer fill and read members in one pass.
    var root = URL(fileURLWithPath: "/")
    var filesDir = URL(fileURLWithPath: "/")
    var gitRoot = URL(fileURLWithPath: "/")
    var repoPaths: [String] = []
    var worktreeMain = URL(fileURLWithPath: "/")
    var worktreeLinks: [URL] = []
    var projectsDir = URL(fileURLWithPath: "/")
    var fakeBin = URL(fileURLWithPath: "/")
    var lsofPayload = ""
    var ghReposJSON = Data()
    var bwItemsJSON = Data()
    var dockerPayload = ""
    var zellijPayload = ""
    var devxPayload = ""
    var appsRoot = URL(fileURLWithPath: "/")
    var atlasHome = URL(fileURLWithPath: "/")
    var atlasStateFile = URL(fileURLWithPath: "/")
    var atlasPreviewDir = URL(fileURLWithPath: "/")
    var themesDir = URL(fileURLWithPath: "/")
    var bookmarksFile = URL(fileURLWithPath: "/")
    var snippetsFile = URL(fileURLWithPath: "/")
    var commandsFile = URL(fileURLWithPath: "/")
    var sshConfig = URL(fileURLWithPath: "/")
    var cheatsheetsDir = URL(fileURLWithPath: "/")
    var screenshotsDir = URL(fileURLWithPath: "/")
    var externalScript = URL(fileURLWithPath: "/")
    var clipboardStore: PaletteStore!
    var buildMillis: Double = 0

    static func make() async throws -> ScaleFixtures {
        let started = ContinuousClock.now
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette-scale-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fixture = try ScaleFixtures(root: root, started: started)
        try await fixture.seedClipboard()
        print(String(format: "SCALE\tfixture-generation\t-\t%.1f\t-\t-\tPASS",
                     fixture.buildMillis))
        return fixture
    }

    private init(root: URL, started: ContinuousClock.Instant) throws {
        self.root = root
        let fm = FileManager.default
        func dir(_ name: String) throws -> URL {
            let url = root.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }

        filesDir = try dir("files")
        gitRoot = try dir("git")
        projectsDir = try dir("projects")
        fakeBin = try dir("bin")
        let payloads = try dir("payloads")
        appsRoot = try dir("apps")
        atlasHome = try dir("atlas")
        atlasStateFile = atlasHome.appendingPathComponent(".config/atlas/state.json")
        atlasPreviewDir = atlasHome.appendingPathComponent(".cache/atlas/preview", isDirectory: true)
        themesDir = try dir("themes")
        cheatsheetsDir = try dir("cheatsheets")
        screenshotsDir = try dir("screenshots")
        let externalDir = try dir("external")

        // 1000 files, one directory.
        for index in 0..<Self.count {
            let file = filesDir.appendingPathComponent(String(format: "scale-file-%04d.txt", index))
            try Data("scale file \(index)\n".utf8).write(to: file)
        }

        // 60 real repositories with 17 dirty files each (1020 dirty-file rows).
        var repos: [String] = []
        for repo in 0..<Self.repoCount {
            let url = gitRoot.appendingPathComponent(String(format: "repo-%02d", repo))
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try Self.runGit(["init", "-q", url.path])
            for dirty in 0..<Self.dirtyPerRepo {
                let file = url.appendingPathComponent(String(format: "dirty-%02d.txt", dirty))
                try Data("dirty\n".utf8).write(to: file)
            }
            repos.append(url.path)
        }
        repoPaths = repos

        // One repository with ten linked worktrees, used by the project preview.
        let worktreesRoot = try dir("worktrees")
        worktreeMain = worktreesRoot.appendingPathComponent("main", isDirectory: true)
        try fm.createDirectory(at: worktreeMain, withIntermediateDirectories: true)
        try Self.runGit(["init", "-q", worktreeMain.path])
        try Self.runGit(["-C", worktreeMain.path,
                         "-c", "user.email=scale@example.com", "-c", "user.name=Scale",
                         "commit", "--allow-empty", "-q", "-m", "init"])
        var links: [URL] = []
        for index in 0..<Self.worktreeCount {
            let link = worktreesRoot
                .appendingPathComponent(".worktrees/main", isDirectory: true)
                .appendingPathComponent(String(format: "wt-%02d", index), isDirectory: true)
            try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.runGit(["-C", worktreeMain.path, "worktree", "add", "-q", "--detach", link.path])
            links.append(link)
        }
        worktreeLinks = links

        // 1000 project directories plus a fake devx listing them.
        for index in 0..<Self.count {
            try fm.createDirectory(
                at: projectsDir.appendingPathComponent(String(format: "p%04d", index)),
                withIntermediateDirectories: true
            )
        }
        devxPayload = (0..<Self.count).map { index in
            String(format: "p%04d\t%@/p%04d", index, projectsDir.path, index)
        }.joined(separator: "\n") + "\n"
        try devxPayload.write(to: payloads.appendingPathComponent("devx.txt"), atomically: true, encoding: .utf8)

        // 1000-row payloads for the shell-out providers.
        var lsof = ""
        for index in 0..<Self.count {
            lsof += "p\(1000 + index)\ncserver\(index)\nLpalette\nn127.0.0.1:\(3000 + index)\n"
        }
        lsofPayload = lsof
        try lsof.write(to: payloads.appendingPathComponent("lsof.txt"), atomically: true, encoding: .utf8)

        let reposJSON = (0..<Self.count).map { index -> [String: Any] in
            [
                "nameWithOwner": String(format: "scale-owner/repo-%04d", index),
                "description": String(format: "Scale repository %04d", index),
                "isPrivate": index % 2 == 0,
                "updatedAt": "2026-12-18T00:00:00Z",
                "url": String(format: "https://github.com/scale-owner/repo-%04d", index),
            ]
        }
        ghReposJSON = try JSONSerialization.data(withJSONObject: reposJSON)
        try ghReposJSON.write(to: payloads.appendingPathComponent("gh-repos.json"))

        let vaultItems = (0..<Self.count).map { index -> [String: Any] in
            [
                "id": String(format: "bw-%04d", index),
                "name": String(format: "Scale Item %04d", index),
                "login": [
                    "username": String(format: "user%04d@example.com", index),
                    "password": String(format: "secret-%04d", index),
                    "uris": [["uri": String(format: "https://vault.example.com/%04d", index)]],
                ],
            ]
        }
        bwItemsJSON = try JSONSerialization.data(withJSONObject: vaultItems)
        try bwItemsJSON.write(to: payloads.appendingPathComponent("bw-items.json"))

        dockerPayload = (0..<Self.count).map { index in
            let state = index % 3 == 0 ? "exited" : "running"
            return String(format: "container-%04d\t%@\talpine:3\t%@", index, state,
                          state == "running" ? "Up 1 minute" : "Exited (0) 1 minute ago")
        }.joined(separator: "\n") + "\n"
        try dockerPayload.write(to: payloads.appendingPathComponent("docker.tsv"), atomically: true, encoding: .utf8)

        zellijPayload = (0..<Self.count).map { String(format: "scale-session-%04d", $0) }
            .joined(separator: "\n") + "\n"
        try zellijPayload.write(to: payloads.appendingPathComponent("zellij.txt"), atomically: true, encoding: .utf8)

        try Self.writeScript(fakeBin, name: "gh", body: "#!/bin/sh\nprintf '%s\\n' '[]'\n")
        try Self.writeScript(
            fakeBin,
            name: "bw",
            body: "#!/bin/sh\n/bin/sleep 0.15\n/bin/cat '\(payloads.appendingPathComponent("bw-items.json").path)'\n"
        )
        try Self.writeScript(
            fakeBin,
            name: "lsof",
            body: """
            #!/bin/sh
            /bin/sleep 0.15
            case "$*" in
              *"-d cwd"*) exit 0 ;;
              *) /bin/cat '\(payloads.appendingPathComponent("lsof.txt").path)' ;;
            esac
            """
        )
        try Self.writeScript(
            fakeBin,
            name: "docker",
            body: "#!/bin/sh\n/bin/sleep 0.15\n/bin/cat '\(payloads.appendingPathComponent("docker.tsv").path)'\n"
        )
        try Self.writeScript(
            fakeBin,
            name: "zellij",
            body: "#!/bin/sh\n/bin/sleep 0.15\n/bin/cat '\(payloads.appendingPathComponent("zellij.txt").path)'\n"
        )
        try Self.writeScript(
            fakeBin,
            name: "devx",
            body: "#!/bin/sh\n/bin/sleep 0.15\n/bin/cat '\(payloads.appendingPathComponent("devx.txt").path)'\n"
        )
        try Self.writeScript(fakeBin, name: "kitty", body: "#!/bin/sh\nexit 0\n")

        // 1000 fake application bundles.
        for index in 0..<Self.count {
            let name = String(format: "Scale App %04d", index)
            let bundle = appsRoot.appendingPathComponent("\(name).app", isDirectory: true)
            try fm.createDirectory(
                at: bundle.appendingPathComponent("Contents", isDirectory: true),
                withIntermediateDirectories: true
            )
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
            <key>CFBundleDisplayName</key><string>\(name)</string>
            <key>CFBundleName</key><string>\(name)</string>
            <key>CFBundleIdentifier</key><string>dev.palette.scale.app\(String(format: "%04d", index))</string>
            </dict>
            </plist>
            """
            try plist.write(
                to: bundle.appendingPathComponent("Contents/Info.plist"),
                atomically: true,
                encoding: .utf8
            )
        }

        // Atlas: 1000 entries in state.json plus their 1000 markdown files.
        let atlasDocs = atlasHome.appendingPathComponent("dev/atlas", isDirectory: true)
        try fm.createDirectory(at: atlasDocs, withIntermediateDirectories: true)
        try fm.createDirectory(at: atlasStateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: atlasPreviewDir, withIntermediateDirectories: true)
        var atlasFiles: [String: Any] = [:]
        for index in 0..<Self.count {
            let file = atlasDocs.appendingPathComponent(String(format: "note-%04d.md", index))
            try Data("# Note \(String(format: "%04d", index))\n\nScale fixture.\n".utf8).write(to: file)
            atlasFiles[file.path] = [
                "title": String(format: "Note %04d", index),
                "summary": "Scale atlas entry",
                "project": "atlas",
                "kind": "artifact",
                "last_seen": String(format: "2026-12-18T00:00:%02dZ", index % 60),
            ]
        }
        let atlasJSON = try JSONSerialization.data(withJSONObject: ["files": atlasFiles])
        try atlasJSON.write(to: atlasStateFile)

        // 1000 user theme TOMLs.
        for index in 0..<Self.count {
            let theme = """
            name = "Scale %04d"
            appearance = "dark"

            [palette]
            bg = "#101010"
            fg = "#f0f0f0"
            accent = "#4488ff"
            """
            let text = String(format: theme, index)
            try text.write(
                to: themesDir.appendingPathComponent(String(format: "scale-%04d.toml", index)),
                atomically: true,
                encoding: .utf8
            )
        }

        bookmarksFile = root.appendingPathComponent("bookmarks.toml")
        snippetsFile = root.appendingPathComponent("snippets.toml")
        commandsFile = root.appendingPathComponent("commands.toml")
        var bookmarks = ""
        var snippets = ""
        var commands = ""
        for index in 0..<Self.count {
            bookmarks += """
            [[bookmark]]
            name = "Scale Bookmark \(String(format: "%04d", index))"
            url = "https://example.com/\(index)"
            keywords = ["scale", "bookmark"]

            """
            snippets += """
            [[snippet]]
            title = "Scale Snippet \(String(format: "%04d", index))"
            keywords = ["scale", "snippet"]
            text = "scale snippet \(index)"

            """
            commands += """
            [[command]]
            title = "Scale Command \(String(format: "%04d", index))"
            keywords = ["scale", "command"]
            executable = "/bin/true"
            args = ["\(index)"]
            terminal = false

            """
        }
        try bookmarks.write(to: bookmarksFile, atomically: true, encoding: .utf8)
        try snippets.write(to: snippetsFile, atomically: true, encoding: .utf8)
        try commands.write(to: commandsFile, atomically: true, encoding: .utf8)

        sshConfig = root.appendingPathComponent("ssh_config")
        var ssh = ""
        for index in 0..<Self.count {
            ssh += String(format: "Host host-%04d\n  HostName host-%04d.example.com\n  User scale\n  Port 22\n\n", index, index)
        }
        try ssh.write(to: sshConfig, atomically: true, encoding: .utf8)

        for index in 0..<Self.count {
            let file = cheatsheetsDir.appendingPathComponent(String(format: "cheat-%04d.md", index))
            try Data("# Cheat \(String(format: "%04d", index))\n".utf8).write(to: file)
        }

        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        for index in 0..<Self.count {
            let file = screenshotsDir.appendingPathComponent(String(format: "shot-%04d.png", index))
            try png.write(to: file)
        }

        // External NDJSON provider emitting 1000 rows per query.
        externalScript = externalDir.appendingPathComponent("main.py")
        let script = """
        #!/usr/bin/env python3
        import json
        import sys

        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            message = json.loads(line)
            kind = message.get("type")
            if kind == "query":
                items = [
                    {
                        "id": "scale-%04d" % i,
                        "title": "Scale External %04d" % i,
                        "subtitle": "NDJSON scale fixture",
                        "actions": [{"id": "copy", "title": "Copy", "kind": "copy_text", "value": "scale-%04d" % i}],
                    }
                    for i in range(\(Self.count))
                ]
                print(json.dumps({"type": "results", "id": message.get("id"), "items": items}), flush=True)
                print(json.dumps({"type": "done", "id": message.get("id")}), flush=True)
            elif kind == "shutdown":
                break
        """
        try script.write(to: externalScript, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: externalScript.path)

        let stateDir = root.appendingPathComponent("state", isDirectory: true)
        try fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
        clipboardStore = try PaletteStore(
            path: stateDir.appendingPathComponent("palette.sqlite").path,
            imagesDirectory: stateDir.appendingPathComponent("clipboard", isDirectory: true)
        )

        let elapsed = started.duration(to: ContinuousClock.now)
        buildMillis = Double(elapsed.components.seconds) * 1000
            + Double(elapsed.components.attoseconds) / 1e15
    }

    private func seedClipboard() async throws {
        for index in 0..<Self.count {
            _ = try await clipboardStore.insertClipboard(
                text: String(format: "ScaleClip %04d — clipboard scale fixture", index),
                maxEntries: Self.count * 2,
                at: Date(timeIntervalSince1970: 1_700_000_000 + Double(index))
            )
        }
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    private static func writeScript(_ directory: URL, name: String, body: String) throws {
        let url = directory.appendingPathComponent(name)
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private static func runGit(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        let errors = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(
                domain: "ScaleFixtures",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "git \(arguments.joined(separator: " ")) failed: \(message)"]
            )
        }
    }
}

/// Process-wide fixture cache so every test method shares one generated tree.
actor ScaleFixtureBox {
    static let shared = ScaleFixtureBox()
    private var value: ScaleFixtures?

    func fixtures() async throws -> ScaleFixtures {
        if let value { return value }
        let fresh = try await ScaleFixtures.make()
        value = fresh
        return fresh
    }

    func cleanup() {
        value?.cleanup()
        value = nil
    }
}
