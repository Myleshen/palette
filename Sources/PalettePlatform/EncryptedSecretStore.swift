import CryptoKit
import Foundation
import PaletteCore
import Security

/// Sealed values in a user-only config file, with a random 32-byte key kept in
/// the support directory. The pairing is obfuscation, not confidentiality:
/// anyone who can read both files can decrypt them. Keeping the key outside
/// the config directory stops a synced or backed-up config from carrying the
/// pair together. Nothing here logs values or exposes them to the Settings UI.
final class EncryptedSecretStore: @unchecked Sendable {
    private let queue: DispatchQueue
    private let valuesFileName: String
    private let keyFileName: String
    private let legacyKeyFileName: String?
    private let source: String
    private let displayName: String
    private var corruptDetected = false

    init(
        queueLabel: String,
        valuesFileName: String,
        keyFileName: String,
        legacyKeyFileName: String? = nil,
        source: String,
        displayName: String
    ) {
        self.queue = DispatchQueue(label: queueLabel)
        self.valuesFileName = valuesFileName
        self.keyFileName = keyFileName
        self.legacyKeyFileName = legacyKeyFileName
        self.source = source
        self.displayName = displayName
    }

    private var configDirectory: URL {
        PalettePaths.resolve().configDir
    }

    /// `PALETTE_SUPPORT_DIR` lets tests and debug builds keep their own copy.
    private var supportDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["PALETTE_SUPPORT_DIR"],
           !override.isEmpty {
            return URL(fileURLWithPath: PathExpansion.expand(override), isDirectory: true)
        }
        return URL(fileURLWithPath: PalettePaths.resolve().home, isDirectory: true)
            .appendingPathComponent("Library/Application Support/Palette", isDirectory: true)
    }

    private var valuesURL: URL {
        configDirectory.appendingPathComponent(valuesFileName)
    }

    private var keyURL: URL {
        supportDirectory.appendingPathComponent(keyFileName)
    }

    private var legacyKeyURL: URL? {
        legacyKeyFileName.map { configDirectory.appendingPathComponent($0) }
    }

    func resetCorruptStateForTesting() {
        queue.sync { corruptDetected = false }
    }

    func hasStoredValue(for account: String) -> Bool {
        value(for: account) != nil
    }

    func value(for account: String) -> String? {
        queue.sync {
            guard case .values(let values) = loadUnlocked() else { return nil }
            return values[account]
        }
    }

    @discardableResult
    func save(_ value: String, for account: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return queue.sync {
            guard !corruptDetected else {
                Log.shared.warn("\(displayName) save refused: an unreadable secret file was found earlier", source: source)
                return false
            }
            var values: [String: String]
            switch loadUnlocked() {
            case .empty:
                values = [:]
            case .values(let loaded):
                values = loaded
            case .corrupt:
                return false
            }
            values[account] = trimmed
            return writeUnlocked(values)
        }
    }

    func delete(account: String) {
        queue.sync {
            guard !corruptDetected else {
                Log.shared.warn("\(displayName) delete refused: an unreadable secret file was found earlier", source: source)
                return
            }
            guard case .values(var values) = loadUnlocked() else { return }
            values.removeValue(forKey: account)
            _ = writeUnlocked(values)
        }
    }

    private enum Loaded {
        case empty
        case values([String: String])
        case corrupt
    }

    private func loadUnlocked() -> Loaded {
        migrateLegacyKeyIfNeeded()
        let manager = FileManager.default
        let keyExists = manager.fileExists(atPath: keyURL.path)
        let legacyExists = legacyKeyURL.map { manager.fileExists(atPath: $0.path) } ?? false
        let valuesExist = manager.fileExists(atPath: valuesURL.path)

        var keyData: Data?
        var keyReadFailed = false
        if keyExists {
            if let data = try? Data(contentsOf: keyURL) {
                keyData = data
            } else {
                keyReadFailed = true
            }
        } else if legacyExists, let legacyKeyURL {
            if let data = try? Data(contentsOf: legacyKeyURL) {
                keyData = data
            } else {
                keyReadFailed = true
            }
        }
        if keyReadFailed {
            return corrupt(reason: "the key file could not be read")
        }
        guard let keyData else {
            return valuesExist ? corrupt(reason: "the key file is missing") : .empty
        }
        guard keyData.count == 32 else {
            return corrupt(reason: "the key file has the wrong size")
        }
        guard valuesExist else { return .empty }
        guard let sealed = try? Data(contentsOf: valuesURL) else {
            return corrupt(reason: "the saved values could not be read")
        }
        guard let box = try? AES.GCM.SealedBox(combined: sealed),
              let clear = try? AES.GCM.open(box, using: SymmetricKey(data: keyData)),
              let values = try? JSONDecoder().decode([String: String].self, from: clear) else {
            return corrupt(reason: "the saved values could not be decrypted")
        }
        return .values(values)
    }

    /// Preserves whatever is unreadable beside the original and turns writes off.
    private func corrupt(reason: String) -> Loaded {
        let stamp = String(Int(Date().timeIntervalSince1970))
        preserve(keyURL, stamp: stamp)
        if let legacyKeyURL { preserve(legacyKeyURL, stamp: stamp) }
        preserve(valuesURL, stamp: stamp)
        corruptDetected = true
        Log.shared.warn(
            "\(displayName) are unreadable (\(reason)); the files were kept as *.corrupt-\(stamp) and writes are disabled until restart",
            source: source
        )
        return .corrupt
    }

    private func preserve(_ url: URL, stamp: String) {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return }
        let backup = url.deletingLastPathComponent()
            .appendingPathComponent("\(url.lastPathComponent).corrupt-\(stamp)")
        do {
            try manager.moveItem(at: url, to: backup)
            Log.shared.warn("Kept the unreadable \(displayName) file as \(backup.lastPathComponent)", source: source)
        } catch {
            Log.shared.warn("Could not preserve \(url.lastPathComponent): \(error.localizedDescription)", source: source)
        }
    }

    /// Moves a legacy key out of the config directory once. A failure leaves
    /// the old file readable, so existing users keep their values.
    private func migrateLegacyKeyIfNeeded() {
        guard let legacyKeyURL else { return }
        let manager = FileManager.default
        guard !manager.fileExists(atPath: keyURL.path),
              manager.fileExists(atPath: legacyKeyURL.path) else { return }
        do {
            try manager.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: supportDirectory.path)
            try manager.moveItem(at: legacyKeyURL, to: keyURL)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
        } catch {
            Log.shared.warn("Could not move the \(displayName) key file: \(error.localizedDescription)", source: source)
        }
    }

    @discardableResult
    private func writeUnlocked(_ values: [String: String]) -> Bool {
        do {
            let manager = FileManager.default
            try manager.createDirectory(at: configDirectory, withIntermediateDirectories: true)
            try manager.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: configDirectory.path)
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: supportDirectory.path)
            let keyData: Data
            if let existing = try? Data(contentsOf: keyURL), existing.count == 32 {
                keyData = existing
            } else {
                var bytes = [UInt8](repeating: 0, count: 32)
                guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
                    Log.shared.warn("Could not create the \(displayName) key file", source: source)
                    return false
                }
                keyData = Data(bytes)
                try keyData.write(to: keyURL, options: .atomic)
            }
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
            let clear = try JSONEncoder().encode(values)
            guard let sealed = try AES.GCM.seal(clear, using: SymmetricKey(data: keyData)).combined else {
                Log.shared.warn("Could not seal the \(displayName) file", source: source)
                return false
            }
            try sealed.write(to: valuesURL, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: valuesURL.path)
            return true
        } catch {
            Log.shared.warn("Could not save the \(displayName) file: \(error.localizedDescription)", source: source)
            return false
        }
    }
}
