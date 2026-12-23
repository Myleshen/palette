import Foundation
import PaletteCore
import PalettePlatform

/// Actions for the text or files the user had selected in the frontmost app.
/// The app captures the context before the panel opens and stores it in a
/// shared `SelectionContextBox`; rows are shaped here without touching AX.
public final class SelectionProvider: PaletteProvider, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: "selection",
        name: "Actions for Selection",
        trigger: "selection",
        isGlobal: false,
        priority: 46,
        icon: "symbol:text.cursor",
        keywords: ["actions", "selected", "selection"]
    )

    private let box: SelectionContextBox
    private let engines: [WebSearchEngine]
    private let webSearchEnabled: Bool

    public init(
        box: SelectionContextBox,
        engines: [WebSearchEngine] = WebSearchEngine.defaults,
        webSearchEnabled: Bool = true
    ) {
        self.box = box
        self.engines = engines
        self.webSearchEnabled = webSearchEnabled
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let items = Self.items(
            for: box.current,
            engines: engines,
            webSearchEnabled: webSearchEnabled,
            provider: descriptor
        )
        guard !items.isEmpty else { return [] }
        // Status rows (no selection, permission, error) are never hidden by typing.
        if items.allSatisfy(Self.isStatusItem) { return items }
        guard !request.terms.isEmpty else { return items }
        return items.filter { item in
            if Self.isStatusItem(item) { return true }
            let haystack = "\(item.title) \(item.subtitle ?? "")"
            return Ranking.score(terms: request.terms, candidate: haystack) != nil
        }
    }

    public func activate(_ item: PaletteItem, action: PaletteAction) async throws {
        // Open/reveal/copy/paste/custom actions are all handled by the host.
    }

    static func isStatusItem(_ item: PaletteItem) -> Bool {
        ["selection:empty", "selection:permission", "selection:error"].contains(item.id)
    }

    // MARK: - Row shaping

    public static func items(
        for result: SelectionCaptureResult?,
        engines: [WebSearchEngine],
        webSearchEnabled: Bool,
        provider: ProviderDescriptor,
        isDirectory: (String) -> Bool = { path in
            var flag: ObjCBool = false
            FileManager.default.fileExists(atPath: path, isDirectory: &flag)
            return flag.boolValue
        }
    ) -> [PaletteItem] {
        guard let result else { return [hintItem(provider: provider)] }
        switch result {
        case .empty:
            return [hintItem(provider: provider)]
        case .accessibilityDenied:
            return [permissionItem(provider: provider)]
        case .failed(let message):
            return [errorItem(message: message, provider: provider)]
        case .files(let paths):
            return fileItems(paths: paths, provider: provider, isDirectory: isDirectory)
        case .text(let raw):
            return textItems(raw: raw, engines: engines, webSearchEnabled: webSearchEnabled, provider: provider)
        }
    }

    private static func hintItem(provider: ProviderDescriptor) -> PaletteItem {
        PaletteItem(
            id: "selection:empty",
            title: "No text or files selected",
            subtitle: "Select text in an app or files in Finder, then press your Actions for Selection hotkey (bind action = \"selection\").",
            icon: .symbol("text.cursor"),
            badge: "SELECTION",
            score: 10_000,
            actions: [PaletteAction(id: "selection-retry", title: "Read Selection Again", kind: .custom, value: .text("retry"))],
            providerID: provider.id,
            providerName: provider.name
        )
    }

    private static func permissionItem(provider: ProviderDescriptor) -> PaletteItem {
        let title = "Accessibility permission needed"
        let detail = "Allow Palette in System Settings → Privacy & Security → Accessibility to read selected text."
        return PaletteItem(
            id: "selection:permission",
            title: title,
            subtitle: detail,
            icon: .symbol("lock.trianglebadge.exclamationmark"),
            badge: "PERMISSION",
            score: 10_000,
            actions: [
                PaletteAction(id: "selection-retry", title: "Check Again", kind: .custom, value: .text("retry")),
                PaletteAction(id: "open-settings", title: "Open Settings", kind: .custom, value: .text("permissions")),
            ],
            trouble: ItemTrouble(title: title, detail: detail, settingsAnchor: "general-permissions"),
            providerID: provider.id,
            providerName: provider.name
        )
    }

    private static func errorItem(message: String, provider: ProviderDescriptor) -> PaletteItem {
        PaletteItem(
            id: "selection:error",
            title: "Could not read selection",
            subtitle: message,
            icon: .symbol("exclamationmark.triangle"),
            badge: "SELECTION",
            score: 10_000,
            actions: [PaletteAction(id: "selection-retry", title: "Try Again", kind: .custom, value: .text("retry"))],
            trouble: ItemTrouble(title: "Could not read selection", detail: message),
            providerID: provider.id,
            providerName: provider.name
        )
    }

    private static func textItems(
        raw: String,
        engines: [WebSearchEngine],
        webSearchEnabled: Bool,
        provider: ProviderDescriptor
    ) -> [PaletteItem] {
        let preview = raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespaces)
        let shortened = String(preview.prefix(80))
        var items: [PaletteItem] = []
        var score = 1_200.0

        if let url = SelectionText.openableURL(in: raw) {
            items.append(PaletteItem(
                id: "selection:open-url",
                title: "Open \(url.absoluteString)",
                subtitle: "Open the selected URL in the default browser",
                icon: .symbol("link"),
                badge: "URL",
                score: score,
                actions: [
                    PaletteAction(id: "open-url", title: "Open URL", kind: .openURL, value: .text(url.absoluteString)),
                    PaletteAction(id: "copy-url", title: "Copy URL", kind: .copyText, value: .text(url.absoluteString)),
                ],
                preview: .text(raw),
                providerID: provider.id,
                providerName: provider.name
            ))
            score -= 10
        }

        if webSearchEnabled {
            let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let usable = engines.filter {
                !$0.name.trimmingCharacters(in: .whitespaces).isEmpty && $0.urlTemplate.contains("{query}")
            }
            for engine in usable {
                guard let url = WebSearchProvider.url(for: engine, query: query) else { continue }
                var value = ["url": url.absoluteString]
                if !engine.browser.isEmpty { value["browser"] = engine.browser }
                if engine.appMode { value["mode"] = "app" }
                items.append(PaletteItem(
                    id: "selection:search:\(engine.id)",
                    title: "Search \(engine.name) for “\(shortened)”",
                    subtitle: url.host ?? engine.name,
                    icon: .symbol("magnifyingglass"),
                    badge: "SEARCH",
                    score: score,
                    actions: [
                        PaletteAction(id: "open", title: "Open in Browser", kind: .openURL, value: .object(value)),
                        PaletteAction(id: "copy-url", title: "Copy Search URL", kind: .copyText, value: .text(url.absoluteString)),
                    ],
                    providerID: provider.id,
                    providerName: provider.name
                ))
                score -= 10
            }
        }

        items.append(PaletteItem(
            id: "selection:copy",
            title: "Copy Selection",
            subtitle: shortened.isEmpty ? "\(raw.count) chars" : "\(raw.count) chars · \(shortened)",
            icon: .symbol("doc.on.doc"),
            badge: "COPY",
            score: score,
            actions: [
                PaletteAction(id: "copy", title: "Copy", kind: .copyText, value: .text(raw)),
                PaletteAction(id: "paste", title: "Paste", kind: .pasteText, value: .text(raw)),
            ],
            preview: .text(raw),
            providerID: provider.id,
            providerName: provider.name
        ))
        score -= 10

        items.append(PaletteItem(
            id: "selection:ask",
            title: "Ask About Selection",
            subtitle: "Open Ask with the selected text as the question",
            icon: .symbol("sparkles"),
            badge: "ASK",
            score: score,
            actions: [PaletteAction(id: "selection-ask", title: "Ask About Selection", kind: .custom, value: .text(raw))],
            preview: .text(raw),
            providerID: provider.id,
            providerName: provider.name
        ))
        score -= 10

        for transform in ClipboardTransform.allCases {
            guard let output = transform.apply(to: raw), !output.isEmpty, output != raw else { continue }
            let outputPreview = output
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
            items.append(PaletteItem(
                id: "selection:transform:\(transform.rawValue)",
                title: "Transform: \(transform.title)",
                subtitle: String(outputPreview.prefix(140)),
                icon: .symbol("wand.and.stars"),
                badge: "TRANSFORM",
                score: score,
                actions: [
                    PaletteAction(id: "copy", title: "Copy Result", kind: .copyText, value: .text(output)),
                    PaletteAction(id: "paste", title: "Paste Result", kind: .pasteText, value: .text(output)),
                ],
                preview: .text(output),
                providerID: provider.id,
                providerName: provider.name
            ))
            score -= 5
        }
        return items
    }

    private static func fileItems(
        paths: [String],
        provider: ProviderDescriptor,
        isDirectory: (String) -> Bool
    ) -> [PaletteItem] {
        let cleaned = paths.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return [hintItem(provider: provider)] }
        var items: [PaletteItem] = []
        if cleaned.count > 1 {
            let names = cleaned.map { ($0 as NSString).lastPathComponent }
            let detail = names.prefix(3).joined(separator: ", ") + (names.count > 3 ? ", …" : "")
            items.append(PaletteItem(
                id: "selection:files:all",
                title: "\(cleaned.count) Finder Items Selected",
                subtitle: detail,
                icon: .symbol("square.stack.3d.up"),
                badge: "FILES",
                score: 1_100,
                actions: [
                    PaletteAction(id: "copy-files", title: "Copy Files", kind: .copyFiles, value: .list(cleaned)),
                    PaletteAction(id: "copy-paths", title: "Copy Paths", kind: .copyText, value: .text(cleaned.joined(separator: "\n"))),
                    PaletteAction(id: "reveal", title: "Reveal First in Finder", kind: .reveal, value: .text(cleaned[0])),
                ],
                preview: .files(paths: cleaned),
                providerID: provider.id,
                providerName: provider.name
            ))
        }
        for path in cleaned {
            let url = URL(fileURLWithPath: path)
            let name = url.lastPathComponent.isEmpty ? path : url.lastPathComponent
            let parent = url.deletingLastPathComponent().path
                .replacingOccurrences(of: NSHomeDirectory(), with: "~")
            items.append(PaletteItem(
                id: "selection:file:\(path)",
                title: name,
                subtitle: parent,
                icon: .symbol(isDirectory(path) ? "folder" : "doc"),
                badge: "FINDER",
                score: 1_000,
                actions: [
                    PaletteAction(id: "open", title: "Open", kind: .openPath, value: .text(path)),
                    PaletteAction(id: "reveal", title: "Reveal in Finder", kind: .reveal, value: .text(path)),
                    PaletteAction(id: "copy-path", title: "Copy Path", kind: .copyText, value: .text(path)),
                    PaletteAction(id: "copy-files", title: "Copy File", kind: .copyFiles, value: .list([path])),
                ],
                preview: .files(paths: [path]),
                providerID: provider.id,
                providerName: provider.name
            ))
        }
        return items
    }
}
