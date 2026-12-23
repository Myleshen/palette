import Foundation

/// Persisted emoji usage so recently and frequently used emoji rank first.
/// A small JSON file; a missing or corrupt file simply starts empty.
public final class EmojiUsageStore: @unchecked Sendable {
    public struct Record: Codable, Equatable, Sendable {
        public var uses: Int
        public var lastUsed: Date

        public init(uses: Int, lastUsed: Date) {
            self.uses = uses
            self.lastUsed = lastUsed
        }
    }

    private static let maxRecords = 500

    private let fileURL: URL?
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var records: [String: Record]

    public init(fileURL: URL? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.fileURL = fileURL
        self.now = now
        self.records = Self.load(from: fileURL)
    }

    /// Exponentially decayed count: a use one half-life ago is worth half as
    /// much as a use now.
    public static func frecency(uses: Int, lastUsed: Date, now: Date, halfLifeDays: Double = 14) -> Double {
        guard uses > 0 else { return 0 }
        let age = max(0, now.timeIntervalSince(lastUsed))
        let decay = pow(0.5, age / (halfLifeDays * 86_400))
        return log1p(Double(uses)) * decay
    }

    /// How much history adds to a match score. Small enough to only reorder
    /// comparable matches, large enough to put a regular emoji first.
    public func boost(for glyph: String) -> Double {
        let current = now()
        return lock.withLock {
            guard let record = records[glyph] else { return 0 }
            return 20 * Self.frecency(uses: record.uses, lastUsed: record.lastUsed, now: current)
        }
    }

    public func usageCount(for glyph: String) -> Int {
        lock.withLock { records[glyph]?.uses ?? 0 }
    }

    public func record(glyph: String, at date: Date? = nil) {
        let timestamp = date ?? now()
        lock.withLock {
            var record = records[glyph] ?? Record(uses: 0, lastUsed: timestamp)
            record.uses += 1
            record.lastUsed = timestamp
            records[glyph] = record
            if records.count > Self.maxRecords,
               let oldest = records.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key {
                records[oldest] = nil
            }
            saveLocked()
        }
    }

    private static func load(from url: URL?) -> [String: Record] {
        guard let url,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: Record].self, from: data) else {
            return [:]
        }
        return decoded.filter { $0.value.uses > 0 }
    }

    private func saveLocked() {
        guard let fileURL else { return }
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
