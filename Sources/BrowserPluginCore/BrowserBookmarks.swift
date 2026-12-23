import Foundation

public struct BrowserBookmark: Equatable, Sendable {
    public var browser: BrowserSource
    public var title: String
    public var url: String
    public var folderPath: String

    public init(browser: BrowserSource, title: String, url: String, folderPath: String) {
        self.browser = browser
        self.title = title
        self.url = url
        self.folderPath = folderPath
    }
}

/// Parsers for Chromium `Bookmarks` JSON and Safari `Bookmarks.plist`. Both
/// input formats are already-read `Data`; loading from disk stays in
/// `BrowserCore`, which adds the privacy guidance for Safari.
public enum BrowserBookmarksReader {
    private static let maxNodes = 50_000
    private static let maxDepth = 32

    public static func chromiumBookmarks(from data: Data, browser: BrowserSource) throws -> [BrowserBookmark] {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw BrowserReadError.malformed("Bookmarks is not valid JSON: \(error.localizedDescription)")
        }
        guard let root = object as? [String: Any] else {
            throw BrowserReadError.malformed("Bookmarks JSON is not an object")
        }
        guard let roots = root["roots"] as? [String: Any] else {
            throw BrowserReadError.malformed("Bookmarks JSON has no roots")
        }
        let fallbackNames = [
            "bookmark_bar": "Bookmarks Bar",
            "other": "Other Bookmarks",
            "synced": "Mobile Bookmarks",
            "mobile": "Mobile Bookmarks",
        ]
        let knownOrder = ["bookmark_bar", "other", "synced", "mobile"]
        let extraKeys = roots.keys.filter { !knownOrder.contains($0) }.sorted()
        var bookmarks: [BrowserBookmark] = []
        var visitedNodes = 0

        func walk(_ node: [String: Any], path: [String], depth: Int) {
            guard visitedNodes < maxNodes, depth <= maxDepth else { return }
            visitedNodes += 1
            let type = (node["type"] as? String ?? "").lowercased()
            if type == "url" {
                guard let rawURL = node["url"] as? String else { return }
                let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !url.isEmpty else { return }
                let name = (node["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                bookmarks.append(BrowserBookmark(
                    browser: browser,
                    title: name,
                    url: url,
                    folderPath: path.joined(separator: " / ")
                ))
                return
            }
            guard type == "folder" else { return }
            let rawName = (node["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = rawName.isEmpty ? "" : rawName
            let nextPath = name.isEmpty ? path : path + [name]
            let children = node["children"] as? [[String: Any]] ?? []
            for child in children {
                walk(child, path: nextPath, depth: depth + 1)
            }
        }

        for key in knownOrder + extraKeys {
            guard let node = roots[key] as? [String: Any] else { continue }
            var rootNode = node
            if (rootNode["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true,
               let fallback = fallbackNames[key] {
                rootNode["name"] = fallback
            }
            walk(rootNode, path: [], depth: 0)
        }
        return bookmarks
    }

    public static func safariBookmarks(from data: Data) throws -> [BrowserBookmark] {
        let plist: Any
        do {
            plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw BrowserReadError.malformed("Bookmarks.plist could not be read: \(error.localizedDescription)")
        }
        guard let root = plist as? [String: Any] else {
            throw BrowserReadError.malformed("Bookmarks.plist is not a property list dictionary")
        }
        guard let children = root["Children"] as? [[String: Any]] else {
            // A valid empty Safari bookmarks file has no Children.
            return []
        }
        var bookmarks: [BrowserBookmark] = []
        var visitedNodes = 0

        func title(of node: [String: Any]) -> String {
            if let uri = node["URIDictionary"] as? [String: Any],
               let title = uri["title"] as? String,
               !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return title.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return (node["Title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func walk(_ node: [String: Any], path: [String], depth: Int) {
            guard visitedNodes < maxNodes, depth <= maxDepth else { return }
            visitedNodes += 1
            if let rawURL = node["URLString"] as? String {
                let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !url.isEmpty else { return }
                bookmarks.append(BrowserBookmark(
                    browser: .safari,
                    title: title(of: node),
                    url: url,
                    folderPath: path.joined(separator: " / ")
                ))
                return
            }
            guard let kids = node["Children"] as? [[String: Any]] else { return }
            let folder = title(of: node)
            let nextPath = folder.isEmpty ? path : path + [folder]
            for child in kids {
                walk(child, path: nextPath, depth: depth + 1)
            }
        }

        for child in children {
            walk(child, path: [], depth: 0)
        }
        return bookmarks
    }
}
