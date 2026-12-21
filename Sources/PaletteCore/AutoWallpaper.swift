import Foundation

/// How auto wallpaper picks the next picture from the folder.
public enum AutoWallpaperOrder: String, Sendable, Equatable, CaseIterable {
    case sequential
    case shuffled
    case shuffleEachCycle = "shuffle_each_cycle"

    public var title: String {
        switch self {
        case .sequential: return "Sequential"
        case .shuffled: return "Shuffled"
        case .shuffleEachCycle: return "Shuffle each cycle"
        }
    }
}

/// One folder's persisted rotation: the computed order, its seed and where the
/// timer currently is. Stored in SQLite so a restart does not reshuffle.
public struct AutoWallpaperState: Sendable, Equatable {
    public var directory: String
    public var mode: AutoWallpaperOrder
    public var seed: Int64
    /// File names in the order they will be shown. Names, not paths, so the
    /// directory is the key and can move without rewriting every row.
    public var files: [String]
    /// Index into `files` of the picture currently shown, or -1 before the
    /// first rotation picks one.
    public var currentIndex: Int
    public var nextDue: Date

    public init(
        directory: String,
        mode: AutoWallpaperOrder,
        seed: Int64,
        files: [String],
        currentIndex: Int,
        nextDue: Date
    ) {
        self.directory = directory
        self.mode = mode
        self.seed = seed
        self.files = files
        self.currentIndex = currentIndex
        self.nextDue = nextDue
    }

    public var currentFile: String? {
        guard files.indices.contains(currentIndex) else { return nil }
        return files[currentIndex]
    }
}

/// Pure rotation planning: deterministic shuffles, folder reconciliation and
/// advancing one step when the timer is due.
public enum AutoWallpaperPlanner {
    public static let intervalRange = 10...1440

    public static func clampedInterval(_ minutes: Int) -> Int {
        min(intervalRange.upperBound, max(intervalRange.lowerBound, minutes))
    }

    public static func intervalSeconds(_ minutes: Int) -> TimeInterval {
        TimeInterval(clampedInterval(minutes) * 60)
    }

    public static func randomSeed() -> Int64 {
        Int64.random(in: 0...Int64.max)
    }

    /// SplitMix64: stable across launches and platforms for a given seed.
    private struct SeededGenerator: RandomNumberGenerator {
        private var state: UInt64

        init(seed: Int64) {
            state = UInt64(bitPattern: seed)
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    /// Deterministic Fisher-Yates shuffle: same seed, same order.
    public static func shuffled(_ files: [String], seed: Int64) -> [String] {
        guard files.count > 1 else { return files }
        var generator = SeededGenerator(seed: seed)
        var result = files
        for index in stride(from: result.count - 1, through: 1, by: -1) {
            let swap = Int.random(in: 0...index, using: &generator)
            if swap != index {
                result.swapAt(index, swap)
            }
        }
        return result
    }

    public static func orderedFiles(
        _ files: [String],
        mode: AutoWallpaperOrder,
        seed: Int64
    ) -> [String] {
        switch mode {
        case .sequential:
            return files
        case .shuffled, .shuffleEachCycle:
            return shuffled(files, seed: seed)
        }
    }

    /// Starts a rotation for a folder. When the current desktop picture is in
    /// the folder, the next tick advances from it instead of starting at 0.
    public static func freshState(
        directory: String,
        folder: [String],
        mode: AutoWallpaperOrder,
        seed: Int64,
        currentFile: String? = nil,
        now: Date,
        intervalMinutes: Int
    ) -> AutoWallpaperState {
        let files = orderedFiles(folder, mode: mode, seed: seed)
        let current = currentFile.flatMap { files.firstIndex(of: $0) } ?? -1
        return AutoWallpaperState(
            directory: directory,
            mode: mode,
            seed: seed,
            files: files,
            currentIndex: current,
            nextDue: now.addingTimeInterval(intervalSeconds(intervalMinutes))
        )
    }

    /// A manual wallpaper pick restarts the rotation: new seed, new order,
    /// current position at the picked file, and a fresh interval.
    public static func manualState(
        directory: String,
        folder: [String],
        mode: AutoWallpaperOrder,
        seed: Int64,
        manualFile: String,
        now: Date,
        intervalMinutes: Int
    ) -> AutoWallpaperState {
        let files = orderedFiles(folder, mode: mode, seed: seed)
        let current = files.firstIndex(of: manualFile) ?? -1
        return AutoWallpaperState(
            directory: directory,
            mode: mode,
            seed: seed,
            files: files,
            currentIndex: current,
            nextDue: now.addingTimeInterval(intervalSeconds(intervalMinutes))
        )
    }

    /// Detects a desktop picture changed outside Palette and returns the
    /// rotation state it should restart with, or nil when nothing changed.
    public static func externalDesktopState(
        desktopURL: URL?,
        directory: String,
        folder: [String],
        mode: AutoWallpaperOrder,
        state: AutoWallpaperState,
        lastIntendedPath: String?,
        newSeed: Int64,
        now: Date,
        intervalMinutes: Int
    ) -> AutoWallpaperState? {
        guard let desktop = desktopURL?.standardizedFileURL else { return nil }
        let desktopPath = desktop.path
        let directoryPath = URL(fileURLWithPath: directory).standardizedFileURL.path
        if desktop.deletingLastPathComponent().standardizedFileURL.path == directoryPath {
            let actualFile = desktop.lastPathComponent
            guard actualFile != state.currentFile else { return nil }
            return manualState(
                directory: directory,
                folder: folder,
                mode: mode,
                seed: newSeed,
                manualFile: actualFile,
                now: now,
                intervalMinutes: intervalMinutes
            )
        }
        let intendedPath = lastIntendedPath.map {
            URL(fileURLWithPath: $0).standardizedFileURL.path
        }
        if state.currentFile != nil || intendedPath != desktopPath {
            return freshState(
                directory: directory,
                folder: folder,
                mode: mode,
                seed: newSeed,
                currentFile: nil,
                now: now,
                intervalMinutes: intervalMinutes
            )
        }
        return nil
    }

    /// Keeps the existing order, drops deleted files, appends newly found
    /// files in folder order and advances when the current file disappeared.
    public static func reconciled(
        state: AutoWallpaperState,
        folder: [String]
    ) -> AutoWallpaperState {
        let folderSet = Set(folder)
        var next = state
        let kept = state.files.filter { folderSet.contains($0) }
        let keptSet = Set(kept)
        next.files = kept + folder.filter { !keptSet.contains($0) }

        guard !kept.isEmpty else {
            next.currentIndex = -1
            return next
        }
        if state.currentIndex < 0 {
            next.currentIndex = -1
        } else if state.files.indices.contains(state.currentIndex),
                  let keptIndex = kept.firstIndex(of: state.files[state.currentIndex]) {
            next.currentIndex = keptIndex
        } else if state.files.indices.contains(state.currentIndex) {
            // The current file was deleted: the entry that shifted into its
            // slot is the next one; past the end wraps around.
            next.currentIndex = state.currentIndex % kept.count
        } else {
            next.currentIndex = min(max(0, state.currentIndex), kept.count - 1)
        }
        return next
    }

    public static func isDue(_ state: AutoWallpaperState, now: Date) -> Bool {
        now >= state.nextDue
    }

    /// Advances exactly one position and moves the due time to now + interval,
    /// so waking after a missed interval only rotates once.
    public static func advanced(
        state: AutoWallpaperState,
        newSeed: Int64,
        now: Date,
        intervalMinutes: Int
    ) -> AutoWallpaperState {
        var next = state
        next.nextDue = now.addingTimeInterval(intervalSeconds(intervalMinutes))
        guard !next.files.isEmpty else {
            next.currentIndex = -1
            return next
        }
        let following = state.currentIndex + 1
        if state.currentIndex >= 0, following >= next.files.count {
            if next.mode == .shuffleEachCycle {
                next.seed = newSeed
                next.files = shuffled(next.files, seed: newSeed)
            }
            next.currentIndex = 0
        } else {
            next.currentIndex = max(0, following)
        }
        return next
    }
}
