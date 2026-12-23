import AppKit
import ApplicationServices
import Foundation
import PaletteCore

/// A lightweight menu tree node, separate from Accessibility elements so
/// flattening and filtering can be tested without a real app.
public struct MenuNode: Equatable, Sendable {
    public var title: String
    public var enabled: Bool
    public var children: [MenuNode]

    public init(title: String, enabled: Bool = true, children: [MenuNode] = []) {
        self.title = title
        self.enabled = enabled
        self.children = children
    }
}

public struct MenuCommand: Equatable, Sendable {
    public var path: [String]

    public init(path: [String]) {
        self.path = path
    }

    public var displayPath: String { path.joined(separator: " > ") }
}

public struct MenuTarget: Equatable, Sendable {
    public var pid: pid_t
    public var name: String

    public init(pid: pid_t, name: String) {
        self.pid = pid
        self.name = name
    }
}

/// Pure tree flattening: leaves become commands, separators and disabled
/// leaves are dropped, depth and count are bounded.
public enum MenuTree {
    public static let pathSeparator = "\u{1F}"
    public static let defaultMaxDepth = 4
    public static let defaultMaxCount = 800

    public static func commands(
        from roots: [MenuNode],
        maxDepth: Int = defaultMaxDepth,
        maxCount: Int = defaultMaxCount
    ) -> [MenuCommand] {
        var result: [MenuCommand] = []
        func visit(_ node: MenuNode, path: [String], depth: Int) {
            guard result.count < maxCount else { return }
            let title = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return }
            let next = path + [title]
            if node.children.isEmpty {
                guard node.enabled, next.count >= 2 else { return }
                result.append(MenuCommand(path: next))
                return
            }
            guard depth < maxDepth else { return }
            for child in node.children {
                guard result.count < maxCount else { return }
                visit(child, path: next, depth: depth + 1)
            }
        }
        for root in roots {
            guard result.count < maxCount else { break }
            visit(root, path: [], depth: 0)
        }
        return result
    }

    public static func encode(_ path: [String]) -> String {
        path.joined(separator: pathSeparator)
    }

    public static func decode(_ raw: String) -> [String] {
        guard !raw.isEmpty else { return [] }
        return raw.components(separatedBy: pathSeparator)
    }
}

public protocol MenuSource: Sendable {
    func commands(for pid: pid_t) async -> [MenuCommand]
    func press(path: [String], pid: pid_t) async -> Bool
}

/// Real Accessibility menu reader. Traversal runs off the cooperative pool
/// because AX calls can block on a busy app.
public final class AXMenuSource: MenuSource, @unchecked Sendable {
    private let maxDepth: Int
    private let maxNodes: Int

    public init(maxDepth: Int = MenuTree.defaultMaxDepth, maxNodes: Int = 2_000) {
        self.maxDepth = maxDepth
        self.maxNodes = maxNodes
    }

    public func commands(for pid: pid_t) async -> [MenuCommand] {
        let maxDepth = self.maxDepth
        let maxNodes = self.maxNodes
        return await withCheckedContinuation { (continuation: CheckedContinuation<[MenuCommand], Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Self.snapshot(pid: pid, maxDepth: maxDepth, maxNodes: maxNodes))
            }
        }
    }

    public func press(path: [String], pid: pid_t) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Self.performPress(path: path, pid: pid))
            }
        }
    }

    // MARK: - AX traversal

    static func snapshot(pid: pid_t, maxDepth: Int, maxNodes: Int) -> [MenuCommand] {
        let app = AXUIElementCreateApplication(pid)
        guard let bar = element(AXAccess.attribute(app, kAXMenuBarAttribute)),
              let items = AXAccess.attribute(bar, kAXChildrenAttribute) as? [AXUIElement] else { return [] }
        var budget = maxNodes
        var roots: [MenuNode] = []
        for item in items {
            guard budget > 0 else { break }
            guard let title = title(of: item), !title.isEmpty else { continue }
            var children: [MenuNode] = []
            for menuItem in menuChildren(of: item) {
                guard budget > 0 else { break }
                if let node = node(from: menuItem, depth: 1, maxDepth: maxDepth + 1, budget: &budget) {
                    children.append(node)
                }
            }
            roots.append(MenuNode(title: title, enabled: true, children: children))
        }
        return MenuTree.commands(from: roots, maxDepth: maxDepth, maxCount: MenuTree.defaultMaxCount)
    }

    static func performPress(path: [String], pid: pid_t) -> Bool {
        guard path.count >= 2 else { return false }
        let app = AXUIElementCreateApplication(pid)
        guard let bar = element(AXAccess.attribute(app, kAXMenuBarAttribute)),
              let top = (AXAccess.attribute(bar, kAXChildrenAttribute) as? [AXUIElement])?
                  .first(where: { title(of: $0) == path[0] }) else { return false }
        var items = menuChildren(of: top)
        let rest = Array(path.dropFirst())
        for (index, component) in rest.enumerated() {
            guard let match = items.first(where: { title(of: $0) == component }) else { return false }
            if index == rest.count - 1 {
                return AXUIElementPerformAction(match, kAXPressAction as CFString) == .success
            }
            guard let submenu = children(of: match).first(where: { role(of: $0) == "AXMenu" }) else { return false }
            items = children(of: submenu)
        }
        return false
    }

    private static func node(from element: AXUIElement, depth: Int, maxDepth: Int, budget: inout Int) -> MenuNode? {
        guard budget > 0 else { return nil }
        budget -= 1
        guard let title = title(of: element), !title.isEmpty else { return nil }
        let enabled = (AXAccess.attribute(element, kAXEnabledAttribute) as? Bool) ?? true
        var submenuNodes: [MenuNode] = []
        if depth < maxDepth {
            for menu in Self.children(of: element) where role(of: menu) == "AXMenu" {
                for child in Self.children(of: menu) {
                    guard budget > 0 else { break }
                    if let childNode = node(from: child, depth: depth + 1, maxDepth: maxDepth, budget: &budget) {
                        submenuNodes.append(childNode)
                    }
                }
            }
        }
        return MenuNode(title: title, enabled: enabled, children: submenuNodes)
    }

    private static func element(_ value: AnyObject?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        AXAccess.attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func title(of element: AXUIElement) -> String? {
        (AXAccess.attribute(element, kAXTitleAttribute) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func role(of element: AXUIElement) -> String {
        AXAccess.attribute(element, kAXRoleAttribute) as? String ?? ""
    }

    /// A menu bar item's children are the AXMenu; its children are the items.
    private static func menuChildren(of item: AXUIElement) -> [AXUIElement] {
        var result: [AXUIElement] = []
        for child in children(of: item) {
            if role(of: child) == "AXMenu" {
                result.append(contentsOf: children(of: child))
            } else {
                result.append(child)
            }
        }
        return result
    }
}

/// Search the frontmost app's menu bar and run the selected command with
/// AXPress. Requires Accessibility permission.
public final class MenuProvider: PaletteProvider, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: "menu",
        name: "Menu Commands",
        trigger: "menu",
        isGlobal: false,
        priority: 45,
        icon: "symbol:menubar.rectangle",
        keywords: ["menu", "menubar", "menu bar", "commands", "app"]
    )

    public static let accessibilitySettingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"

    private let source: any MenuSource
    private let target: @Sendable () -> MenuTarget?
    private let isTrusted: @Sendable () -> Bool
    private let now: @Sendable () -> Date
    private let ttl: TimeInterval
    private let bridge: HostBridge
    private let lock = NSLock()
    private var cached: (pid: pid_t, at: Date, commands: [MenuCommand])?

    public init(
        source: any MenuSource = AXMenuSource(),
        bridge: HostBridge,
        target: @escaping @Sendable () -> MenuTarget? = { MenuProvider.systemTarget() },
        isTrusted: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() },
        now: @escaping @Sendable () -> Date = { Date() },
        ttl: TimeInterval = 3
    ) {
        self.source = source
        self.bridge = bridge
        self.target = target
        self.isTrusted = isTrusted
        self.now = now
        self.ttl = ttl
    }

    public static func systemTarget() -> MenuTarget? {
        let own = ProcessInfo.processInfo.processIdentifier
        let frontmost = NSWorkspace.shared.frontmostApplication
        let chosen: NSRunningApplication?
        if let frontmost, frontmost.processIdentifier != own {
            chosen = frontmost
        } else {
            // Palette is an accessory app: while its panel is key, the menu
            // bar on screen still belongs to the previous app.
            chosen = NSWorkspace.shared.menuBarOwningApplication
        }
        guard let app = chosen, app.processIdentifier != own, !app.isTerminated else { return nil }
        return MenuTarget(pid: app.processIdentifier, name: app.localizedName ?? "App")
    }

    public func search(_ request: SearchRequest) async throws -> [PaletteItem] {
        let query = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isTrusted() else { return [Self.accessibilityRow()] }
        guard let target = target() else {
            return [Self.message(
                id: "menu-no-app",
                title: "No frontmost app",
                subtitle: "Switch to an app, then search /menu again",
                icon: "menubar.rectangle"
            )]
        }
        let commands = await commands(for: target.pid)
        guard !commands.isEmpty else {
            return [Self.message(
                id: "menu-empty",
                title: "No menu commands",
                subtitle: "\(target.name) has no accessible menu bar items",
                icon: "menubar.rectangle"
            )]
        }
        let limit = max(1, min(request.limit, 200))
        let items = Self.rows(commands: commands, query: query, target: target, limit: limit)
        if items.isEmpty {
            return [Self.message(
                id: "menu-none",
                title: "No menu commands match “\(DictionaryProvider.truncate(DictionaryProvider.singleLine(query), to: 48))”",
                subtitle: "in \(target.name)",
                icon: "menubar.rectangle"
            )]
        }
        return items
    }

    public func activate(_ item: PaletteItem, action: PaletteAction) async throws {
        guard action.id == "press",
              let value = action.value.object,
              let rawPID = value["pid"], let pid = Int32(rawPID),
              let encoded = value["path"] else { return }
        let path = MenuTree.decode(encoded)
        guard path.count >= 2 else {
            await bridge.notify("Menu command is missing its path")
            return
        }
        let label = path.joined(separator: " > ")
        if await source.press(path: path, pid: pid) {
            lock.withLock { cached = nil }
            await bridge.notify("Ran \(label)")
        } else {
            await bridge.notify("Could not run \(label)")
        }
    }

    // MARK: - Pure row building

    public static func rows(commands: [MenuCommand], query: String, target: MenuTarget, limit: Int) -> [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var picked: [(command: MenuCommand, index: Int, score: Double)] = []
        for (index, command) in commands.enumerated() {
            let display = command.displayPath
            if trimmed.isEmpty {
                picked.append((command, index, 1_000 - Double(index)))
            } else if let score = Ranking.score(query: trimmed, candidate: display) {
                picked.append((command, index, score))
            }
        }
        if !trimmed.isEmpty {
            picked.sort { lhs, rhs in
                if abs(lhs.score - rhs.score) > 0.0001 { return lhs.score > rhs.score }
                return lhs.index < rhs.index
            }
        }
        return picked.prefix(max(1, limit)).map { entry in
            let command = entry.command
            let leaf = command.path.last ?? command.displayPath
            let parent = command.path.dropLast().joined(separator: " > ")
            let subtitle = [parent.isEmpty ? nil : parent, target.name].compactMap { $0 }.joined(separator: " · ")
            return PaletteItem(
                id: "menu:\(target.pid):\(command.displayPath)",
                title: leaf,
                subtitle: subtitle,
                icon: .symbol("menubar.rectangle"),
                group: target.name,
                score: entry.score,
                actions: [
                    PaletteAction(
                        id: "press",
                        title: "Run \(leaf)",
                        kind: .custom,
                        value: .object(["pid": "\(target.pid)", "path": MenuTree.encode(command.path)])
                    ),
                ],
                preview: .text(command.displayPath),
                providerID: "menu",
                providerName: "Menu Commands"
            )
        }
    }

    static func accessibilityRow() -> PaletteItem {
        let title = "Accessibility permission required"
        let detail = "Allow Palette in System Settings → Privacy & Security → Accessibility, then try again."
        return PaletteItem(
            id: "menu-accessibility",
            title: title,
            subtitle: detail,
            icon: .symbol("hand.raised"),
            score: 10_000,
            actions: [
                PaletteAction(
                    id: "open-accessibility",
                    title: "Open Accessibility Settings",
                    kind: .openURL,
                    value: .text(accessibilitySettingsURL)
                ),
            ],
            trouble: ItemTrouble(title: title, detail: detail),
            providerID: "menu",
            providerName: "Menu Commands"
        )
    }

    private func commands(for pid: pid_t) async -> [MenuCommand] {
        let current = now()
        let hit: [MenuCommand]? = lock.withLock {
            guard let cached, cached.pid == pid, current.timeIntervalSince(cached.at) < ttl else { return nil }
            return cached.commands
        }
        if let hit { return hit }
        let fresh = await source.commands(for: pid)
        lock.withLock { cached = (pid, current, fresh) }
        return fresh
    }

    private static func message(id: String, title: String, subtitle: String, icon: String) -> PaletteItem {
        PaletteItem(
            id: id,
            title: title,
            subtitle: subtitle,
            icon: .symbol(icon),
            score: 10_000,
            actions: [],
            providerID: "menu",
            providerName: "Menu Commands"
        )
    }
}
