import CryptoKit
import Foundation
import PaletteCore
import Security
import SQLite3

private nonisolated(unsafe) let pluginSQLiteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// What the user answered when a plugin asked for a permission.
/// `allowOnce` lives only for this process; `allow` and `deny` are persisted
/// per (plugin id, version, permission).
public enum PermissionDecision: String, Equatable, Sendable, Codable {
    case allow
    case allowOnce = "allow_once"
    case deny
}

public struct PluginPermissionRecord: Equatable, Sendable {
    public var pluginID: String
    public var version: String
    public var permission: String
    public var decision: PermissionDecision

    public init(pluginID: String, version: String, permission: String, decision: PermissionDecision) {
        self.pluginID = pluginID
        self.version = version
        self.permission = permission
        self.decision = decision
    }
}

/// Grants and plugin-owned secrets at `$XDG_STATE_HOME/palette/plugins.db`.
/// The database and its WAL side files are always user-private (0600).
public actor PluginStore {
    private static let encryptedPrefix = "enc:v1:"

    private var database: OpaquePointer?
    private let filePath: String
    private let secretKeyPath: String
    private var sessionGrants: Set<String> = []

    public init(path: String) throws {
        self.filePath = path
        self.secretKeyPath = path + ".key"
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: path).deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var handle: OpaquePointer?
        guard sqlite3_open(path, &handle) == SQLITE_OK else {
            if let handle { sqlite3_close(handle) }
            throw ProviderError.failed("Could not open the plugin database")
        }
        database = handle
        try Self.execute("PRAGMA journal_mode=WAL;", on: handle)
        try Self.execute("PRAGMA synchronous=NORMAL;", on: handle)
        try Self.execute("PRAGMA busy_timeout=3000;", on: handle)
        try Self.execute("PRAGMA secure_delete=ON;", on: handle)
        try Self.execute("""
        CREATE TABLE IF NOT EXISTS permissions (
            plugin_id TEXT NOT NULL,
            version TEXT NOT NULL,
            permission TEXT NOT NULL,
            decision TEXT NOT NULL,
            PRIMARY KEY (plugin_id, version, permission)
        );
        """, on: handle)
        try Self.execute("""
        CREATE TABLE IF NOT EXISTS secrets (
            plugin_id TEXT NOT NULL,
            key TEXT NOT NULL,
            value TEXT NOT NULL,
            PRIMARY KEY (plugin_id, key)
        );
        """, on: handle)
        Self.secureFiles(path: path)
    }

    deinit {
        if let database {
            sqlite3_close(database)
        }
    }

    // MARK: - Permissions

    public func decision(pluginID: String, version: String, permission: String) throws -> PermissionDecision? {
        let key = sessionKey(pluginID, version, permission)
        if sessionGrants.contains(key) { return .allowOnce }
        let sql = "SELECT decision FROM permissions WHERE plugin_id = ? AND version = ? AND permission = ? LIMIT 1;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw ProviderError.failed(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, pluginID)
        bind(statement, 2, version)
        bind(statement, 3, permission)
        guard sqlite3_step(statement) == SQLITE_ROW,
              let raw = sqlite3_column_text(statement, 0).map({ String(cString: $0) }) else {
            return nil
        }
        return PermissionDecision(rawValue: raw)
    }

    public func setDecision(
        _ decision: PermissionDecision,
        pluginID: String,
        version: String,
        permission: String
    ) throws {
        let key = sessionKey(pluginID, version, permission)
        switch decision {
        case .allowOnce:
            sessionGrants.insert(key)
            try deletePermissionRow(pluginID: pluginID, version: version, permission: permission)
        case .allow, .deny:
            sessionGrants.remove(key)
            let sql = """
            INSERT INTO permissions (plugin_id, version, permission, decision)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(plugin_id, version, permission) DO UPDATE SET decision = excluded.decision;
            """
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
                throw ProviderError.failed(String(cString: sqlite3_errmsg(database)))
            }
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, pluginID)
            bind(statement, 2, version)
            bind(statement, 3, permission)
            bind(statement, 4, decision.rawValue)
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw ProviderError.failed(String(cString: sqlite3_errmsg(database)))
            }
            Self.secureFiles(path: filePath)
        }
    }

    public func isGranted(pluginID: String, version: String, permission: String) throws -> Bool {
        switch try decision(pluginID: pluginID, version: version, permission: permission) {
        case .allow, .allowOnce: return true
        case .deny, .none: return false
        }
    }

    public func decisions(pluginID: String, version: String) throws -> [String: PermissionDecision] {
        var result: [String: PermissionDecision] = [:]
        let sql = "SELECT permission, decision FROM permissions WHERE plugin_id = ? AND version = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw ProviderError.failed(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, pluginID)
        bind(statement, 2, version)
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let permission = sqlite3_column_text(statement, 0).map({ String(cString: $0) }),
                  let raw = sqlite3_column_text(statement, 1).map({ String(cString: $0) }),
                  let decision = PermissionDecision(rawValue: raw) else { continue }
            result[permission] = decision
        }
        let prefix = "\(pluginID)\u{1f}\(version)\u{1f}"
        for key in sessionGrants where key.hasPrefix(prefix) {
            let permission = String(key.dropFirst(prefix.count))
            result[permission] = .allowOnce
        }
        return result
    }

    private func deletePermissionRow(pluginID: String, version: String, permission: String) throws {
        let sql = "DELETE FROM permissions WHERE plugin_id = ? AND version = ? AND permission = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw ProviderError.failed(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, pluginID)
        bind(statement, 2, version)
        bind(statement, 3, permission)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw ProviderError.failed(String(cString: sqlite3_errmsg(database)))
        }
    }

    /// Forgets every stored answer for one plugin version, so the next call
    /// asks for consent again. Session grants are cleared with the persisted ones.
    public func clearDecisions(pluginID: String, version: String) throws {
        let sql = "DELETE FROM permissions WHERE plugin_id = ? AND version = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw ProviderError.failed(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, pluginID)
        bind(statement, 2, version)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw ProviderError.failed(String(cString: sqlite3_errmsg(database)))
        }
        let prefix = "\(pluginID)\u{1f}\(version)\u{1f}"
        sessionGrants = sessionGrants.filter { !$0.hasPrefix(prefix) }
    }

    private func sessionKey(_ pluginID: String, _ version: String, _ permission: String) -> String {
        "\(pluginID)\u{1f}\(version)\u{1f}\(permission)"
    }

    // MARK: - Secrets

    public func secret(pluginID: String, key: String) throws -> String? {
        let sql = "SELECT value FROM secrets WHERE plugin_id = ? AND key = ? LIMIT 1;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw ProviderError.failed(String(cString: sqlite3_errmsg(database)))
        }
        bind(statement, 1, pluginID)
        bind(statement, 2, key)
        let stored: String? = sqlite3_step(statement) == SQLITE_ROW
            ? sqlite3_column_text(statement, 0).map({ String(cString: $0) })
            : nil
        sqlite3_finalize(statement)
        guard let stored else { return nil }
        if stored.hasPrefix(Self.encryptedPrefix) {
            return try decryptSecret(stored)
        }
        // Legacy plaintext row: return the value and seal it in place.
        try? migrateLegacySecret(stored, pluginID: pluginID, key: key)
        return stored
    }

    public func setSecret(_ value: String, pluginID: String, key: String) throws {
        let encrypted = try encryptSecret(value)
        try writeSecretValue(encrypted, pluginID: pluginID, key: key)
        Self.secureFiles(path: filePath)
    }

    private func writeSecretValue(_ stored: String, pluginID: String, key: String) throws {
        let sql = """
        INSERT INTO secrets (plugin_id, key, value) VALUES (?, ?, ?)
        ON CONFLICT(plugin_id, key) DO UPDATE SET value = excluded.value;
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw ProviderError.failed(String(cString: sqlite3_errmsg(database)))
        }
        bind(statement, 1, pluginID)
        bind(statement, 2, key)
        bind(statement, 3, stored)
        let step = sqlite3_step(statement)
        sqlite3_finalize(statement)
        guard step == SQLITE_DONE else {
            throw ProviderError.failed(String(cString: sqlite3_errmsg(database)))
        }
        // Flush WAL frames so an overwritten plaintext secret does not linger
        // beside the encrypted row.
        try? Self.execute("PRAGMA wal_checkpoint(TRUNCATE);", on: database)
    }

    private func migrateLegacySecret(_ value: String, pluginID: String, key: String) throws {
        let encrypted = try encryptSecret(value)
        try writeSecretValue(encrypted, pluginID: pluginID, key: key)
        Self.secureFiles(path: filePath)
    }

    private func secretKey(create: Bool) throws -> Data? {
        let manager = FileManager.default
        if manager.fileExists(atPath: secretKeyPath) {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: secretKeyPath)),
                  data.count == 32 else {
                throw ProviderError.failed("The plugin secret key is unreadable")
            }
            Self.secureFiles(path: filePath)
            return data
        }
        guard create else { return nil }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ProviderError.failed("Could not create the plugin secret key")
        }
        let data = Data(bytes)
        do {
            try manager.createDirectory(
                at: URL(fileURLWithPath: secretKeyPath).deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: URL(fileURLWithPath: secretKeyPath), options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: secretKeyPath)
        } catch {
            throw ProviderError.failed("Could not store the plugin secret key: \(error.localizedDescription)")
        }
        return data
    }

    private func encryptSecret(_ value: String) throws -> String {
        guard let keyData = try secretKey(create: true) else {
            throw ProviderError.failed("Could not load the plugin secret key")
        }
        let key = SymmetricKey(data: keyData)
        guard let combined = try? AES.GCM.seal(Data(value.utf8), using: key).combined else {
            throw ProviderError.failed("Could not encrypt the plugin secret")
        }
        return Self.encryptedPrefix + combined.base64EncodedString()
    }

    private func decryptSecret(_ stored: String) throws -> String {
        guard let keyData = try secretKey(create: false) else {
            throw ProviderError.failed("The plugin secret key is missing")
        }
        let encoded = String(stored.dropFirst(Self.encryptedPrefix.count))
        guard let combined = Data(base64Encoded: encoded),
              let box = try? AES.GCM.SealedBox(combined: combined),
              let clear = try? AES.GCM.open(box, using: SymmetricKey(data: keyData)),
              let value = String(data: clear, encoding: .utf8) else {
            throw ProviderError.failed("Could not decrypt the plugin secret")
        }
        return value
    }

    public func deleteSecret(pluginID: String, key: String) throws {
        let sql = "DELETE FROM secrets WHERE plugin_id = ? AND key = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw ProviderError.failed(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, pluginID)
        bind(statement, 2, key)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw ProviderError.failed(String(cString: sqlite3_errmsg(database)))
        }
        Self.secureFiles(path: filePath)
    }

    // MARK: - Test and debug helpers

    public func allPermissionRecords() throws -> [PluginPermissionRecord] {
        var records: [PluginPermissionRecord] = []
        let sql = "SELECT plugin_id, version, permission, decision FROM permissions ORDER BY plugin_id, version, permission;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw ProviderError.failed(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let pluginID = sqlite3_column_text(statement, 0).map({ String(cString: $0) }),
                  let version = sqlite3_column_text(statement, 1).map({ String(cString: $0) }),
                  let permission = sqlite3_column_text(statement, 2).map({ String(cString: $0) }),
                  let raw = sqlite3_column_text(statement, 3).map({ String(cString: $0) }),
                  let decision = PermissionDecision(rawValue: raw) else { continue }
            records.append(PluginPermissionRecord(
                pluginID: pluginID, version: version, permission: permission, decision: decision
            ))
        }
        return records
    }

    public func allSecrets(pluginID: String) throws -> [String: String] {
        var rows: [(key: String, stored: String)] = []
        let sql = "SELECT key, value FROM secrets WHERE plugin_id = ? ORDER BY key;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw ProviderError.failed(String(cString: sqlite3_errmsg(database)))
        }
        bind(statement, 1, pluginID)
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let key = sqlite3_column_text(statement, 0).map({ String(cString: $0) }),
                  let value = sqlite3_column_text(statement, 1).map({ String(cString: $0) }) else { continue }
            rows.append((key: key, stored: value))
        }
        sqlite3_finalize(statement)
        var result: [String: String] = [:]
        for row in rows {
            if row.stored.hasPrefix(Self.encryptedPrefix) {
                result[row.key] = try decryptSecret(row.stored)
            } else {
                result[row.key] = row.stored
                try? migrateLegacySecret(row.stored, pluginID: pluginID, key: row.key)
            }
        }
        return result
    }

    public func sessionGrantCount() -> Int {
        sessionGrants.count
    }

    // MARK: - SQLite helpers

    private func bind(_ statement: OpaquePointer?, _ index: Int32, _ value: String) {
        sqlite3_bind_text(statement, index, value, -1, pluginSQLiteTransient)
    }

    private static func execute(_ sql: String, on database: OpaquePointer?) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(database, sql, nil, nil, &errorMessage) == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? "plugin database error"
            if let errorMessage { sqlite3_free(errorMessage) }
            throw ProviderError.failed(message)
        }
    }

    private static func secureFiles(path: String) {
        for candidate in [path, path + "-wal", path + "-shm", path + ".key"] {
            guard FileManager.default.fileExists(atPath: candidate) else { continue }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: candidate)
        }
    }
}
