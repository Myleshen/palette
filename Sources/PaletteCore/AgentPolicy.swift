import Foundation
import Darwin

// MARK: - Capabilities and decisions

public enum AgentCapability: String, CaseIterable, Codable, Hashable, Sendable {
    case snippetsRead = "snippets.read"
    case snippetsWrite = "snippets.write"
    case bookmarksRead = "bookmarks.read"
    case bookmarksWrite = "bookmarks.write"
    case webappsRead = "webapps.read"
    case webappsWrite = "webapps.write"
    case cronRead = "cron.read"
    case cronWrite = "cron.write"
    case cronRun = "cron.run"

    public var isReadOnly: Bool {
        rawValue.hasSuffix(".read")
    }

    public var summary: String {
        switch self {
        case .snippetsRead: return "Read snippets"
        case .snippetsWrite: return "Create, edit and delete snippets"
        case .bookmarksRead: return "Read bookmarks"
        case .bookmarksWrite: return "Add and remove bookmarks"
        case .webappsRead: return "Read web apps"
        case .webappsWrite: return "Add and remove web apps"
        case .cronRead: return "Read scheduled scripts"
        case .cronWrite: return "Create, edit and delete scheduled scripts"
        case .cronRun: return "Run scheduled scripts"
        }
    }
}

public struct AgentConsentRequest: Equatable, Sendable {
    public var capability: AgentCapability
    public var method: String
    public var clientName: String
    public var clientVersion: String
    public var summary: String

    public init(
        capability: AgentCapability,
        method: String,
        clientName: String,
        clientVersion: String,
        summary: String
    ) {
        self.capability = capability
        self.method = method
        self.clientName = clientName
        self.clientVersion = clientVersion
        self.summary = summary
    }
}

public enum AgentApprovalDecision: String, Sendable {
    case allowOnce
    case allowAlways
    case deny
    case denyAlways
}

public enum AgentAuthorizationDecision: String, Codable, Sendable {
    case read
    case granted
    case approvedOnce
    case approvedAlways
    case denied
    case deniedPersisted
}

public struct AgentAuthorization: Equatable, Sendable {
    public var capability: AgentCapability
    public var decision: AgentAuthorizationDecision
    public var isAllowed: Bool

    public init(capability: AgentCapability, decision: AgentAuthorizationDecision, isAllowed: Bool) {
        self.capability = capability
        self.decision = decision
        self.isAllowed = isAllowed
    }
}

// MARK: - Status and audit

public struct AgentAuditEntry: Codable, Equatable, Sendable {
    public var timestamp: String
    public var clientName: String
    public var clientVersion: String
    public var method: String
    public var capability: String?
    public var decision: String
    public var outcome: String
    public var target: String?
    public var error: String?

    public init(
        timestamp: String,
        clientName: String,
        clientVersion: String,
        method: String,
        capability: String? = nil,
        decision: String,
        outcome: String,
        target: String? = nil,
        error: String? = nil
    ) {
        self.timestamp = timestamp
        self.clientName = clientName
        self.clientVersion = clientVersion
        self.method = method
        self.capability = capability
        self.decision = decision
        self.outcome = outcome
        self.target = target
        self.error = error
    }
}

public struct AgentPolicyStatus: Equatable, Sendable {
    public var capability: AgentCapability
    public var readOnly: Bool
    public var status: String

    public init(capability: AgentCapability, readOnly: Bool, status: String) {
        self.capability = capability
        self.readOnly = readOnly
        self.status = status
    }
}

// MARK: - Policy store

public enum AgentPolicyError: Error, LocalizedError, Equatable {
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .io(let message): return message
        }
    }
}

public final class AgentPolicyStore: @unchecked Sendable {
    private struct PolicyFile: Codable {
        var allowed: [String]
        var denied: [String]
    }

    public var directoryURL: URL
    public var policyFileURL: URL
    public var auditFileURL: URL

    private let lock = NSLock()
    private let maxAuditBytes: Int64 = 1_048_576

    public convenience init() {
        self.init(directory: PalettePaths.resolve().stateDir)
    }

    public init(directory: URL) {
        let directoryURL = directory
        self.directoryURL = directoryURL
        self.policyFileURL = directoryURL.appendingPathComponent("agent-policy.json")
        self.auditFileURL = directoryURL.appendingPathComponent("agent-audit.jsonl")
        try? prepareDirectoryUnlocked()
    }

    // MARK: Policy

    public func allow(_ capability: AgentCapability) throws {
        lock.lock()
        defer { lock.unlock() }
        var policy = loadPolicyUnlocked()
        policy.allowed.insert(capability)
        policy.denied.remove(capability)
        try persistPolicyUnlocked(allowed: policy.allowed, denied: policy.denied)
    }

    public func deny(_ capability: AgentCapability) throws {
        lock.lock()
        defer { lock.unlock() }
        var policy = loadPolicyUnlocked()
        policy.denied.insert(capability)
        policy.allowed.remove(capability)
        try persistPolicyUnlocked(allowed: policy.allowed, denied: policy.denied)
    }

    public func revoke(_ capability: AgentCapability) throws {
        lock.lock()
        defer { lock.unlock() }
        var policy = loadPolicyUnlocked()
        policy.allowed.remove(capability)
        policy.denied.remove(capability)
        try persistPolicyUnlocked(allowed: policy.allowed, denied: policy.denied)
    }

    public func policySnapshot() -> (allowed: Set<AgentCapability>, denied: Set<AgentCapability>) {
        lock.lock()
        defer { lock.unlock() }
        return loadPolicyUnlocked()
    }

    public func status() -> [AgentPolicyStatus] {
        let snapshot = policySnapshot()
        return AgentCapability.allCases.map { capability in
            let value: String
            if snapshot.denied.contains(capability) {
                value = "denied"
            } else if capability.isReadOnly {
                value = "read"
            } else if snapshot.allowed.contains(capability) {
                value = "allowed"
            } else {
                value = "ask"
            }
            return AgentPolicyStatus(capability: capability, readOnly: capability.isReadOnly, status: value)
        }
    }

    public func authorize(
        capability: AgentCapability,
        clientName: String,
        clientVersion: String,
        method: String,
        summary: String,
        approve: @Sendable (AgentConsentRequest) async -> AgentApprovalDecision
    ) async -> AgentAuthorization {
        if Task.isCancelled {
            return AgentAuthorization(capability: capability, decision: .denied, isAllowed: false)
        }
        let snapshot = policySnapshot()
        if snapshot.denied.contains(capability) {
            return AgentAuthorization(capability: capability, decision: .deniedPersisted, isAllowed: false)
        }
        if capability.isReadOnly {
            return AgentAuthorization(capability: capability, decision: .read, isAllowed: true)
        }
        if snapshot.allowed.contains(capability) {
            return AgentAuthorization(capability: capability, decision: .granted, isAllowed: true)
        }

        let request = AgentConsentRequest(
            capability: capability,
            method: method,
            clientName: clientName,
            clientVersion: clientVersion,
            summary: summary
        )
        let decision = await approve(request)
        // A disconnected client must never persist a late "always" choice or
        // proceed with a mutation after its request was cancelled.
        if Task.isCancelled {
            return AgentAuthorization(capability: capability, decision: .denied, isAllowed: false)
        }
        switch decision {
        case .allowOnce:
            return AgentAuthorization(capability: capability, decision: .approvedOnce, isAllowed: true)
        case .allowAlways:
            do {
                try allow(capability)
                return AgentAuthorization(capability: capability, decision: .approvedAlways, isAllowed: true)
            } catch {
                return AgentAuthorization(capability: capability, decision: .denied, isAllowed: false)
            }
        case .deny:
            return AgentAuthorization(capability: capability, decision: .denied, isAllowed: false)
        case .denyAlways:
            do {
                try deny(capability)
                return AgentAuthorization(capability: capability, decision: .deniedPersisted, isAllowed: false)
            } catch {
                return AgentAuthorization(capability: capability, decision: .denied, isAllowed: false)
            }
        }
    }

    // MARK: Audit

    public func appendAudit(
        clientName: String,
        clientVersion: String,
        method: String,
        capability: AgentCapability?,
        decision: String,
        outcome: String,
        target: String? = nil,
        error: String? = nil
    ) {
        let entry = AgentAuditEntry(
            timestamp: Self.timestamp(),
            clientName: clientName,
            clientVersion: clientVersion,
            method: method,
            capability: capability?.rawValue,
            decision: decision,
            outcome: outcome,
            target: target,
            error: error
        )
        recordAudit(entry)
    }

    public func recordAudit(_ entry: AgentAuditEntry) {
        guard let data = Self.encodedLine(entry) else { return }
        lock.lock()
        defer { lock.unlock() }
        appendAuditLineUnlocked(data)
    }

    public func auditEntries(limit: Int? = nil) -> [AgentAuditEntry] {
        if let limit, limit <= 0 { return [] }
        lock.lock()
        let data = try? Data(contentsOf: auditFileURL)
        lock.unlock()
        guard let data else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        let decoder = JSONDecoder()
        var entries: [AgentAuditEntry] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty,
                  let lineData = line.data(using: .utf8),
                  let entry = try? decoder.decode(AgentAuditEntry.self, from: lineData) else {
                continue
            }
            entries.append(entry)
        }
        if let limit {
            return Array(entries.suffix(limit))
        }
        return entries
    }

    // MARK: Private helpers

    private func prepareDirectoryUnlocked() throws {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        let exists = manager.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory)
        if !exists {
            try manager.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } else if !isDirectory.boolValue {
            throw AgentPolicyError.io("\(directoryURL.path) is not a directory")
        }
        _ = chmod(directoryURL.path, 0o700)
    }

    private func loadPolicyUnlocked() -> (allowed: Set<AgentCapability>, denied: Set<AgentCapability>) {
        guard let data = try? Data(contentsOf: policyFileURL),
              let file = try? JSONDecoder().decode(PolicyFile.self, from: data) else {
            return ([], [])
        }
        let allowed = Set(file.allowed.compactMap(AgentCapability.init(rawValue:)))
        let denied = Set(file.denied.compactMap(AgentCapability.init(rawValue:)))
        return (allowed, denied)
    }

    private func persistPolicyUnlocked(
        allowed: Set<AgentCapability>,
        denied: Set<AgentCapability>
    ) throws {
        try prepareDirectoryUnlocked()
        let file = PolicyFile(
            allowed: allowed.map(\.rawValue).sorted(),
            denied: denied.map(\.rawValue).sorted()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(file)
        let tempURL = directoryURL.appendingPathComponent(".agent-policy-\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw AgentPolicyError.io("Could not create temporary policy file")
        }
        _ = chmod(tempURL.path, 0o600)
        guard rename(tempURL.path, policyFileURL.path) == 0 else {
            let code = errno
            unlink(tempURL.path)
            throw AgentPolicyError.io("Could not replace policy file: \(String(cString: strerror(code)))")
        }
        _ = chmod(policyFileURL.path, 0o600)
    }

    private func appendAuditLineUnlocked(_ lineData: Data) {
        guard (try? prepareDirectoryUnlocked()) != nil else { return }
        let currentPath = auditFileURL.path
        var info = stat()
        if stat(currentPath, &info) == 0, info.st_size > 0 {
            let projected = Int64(info.st_size) + Int64(lineData.count)
            if projected > maxAuditBytes {
                let rotatedURL = directoryURL.appendingPathComponent("agent-audit.jsonl.1")
                guard rename(currentPath, rotatedURL.path) == 0 else { return }
                _ = chmod(rotatedURL.path, 0o600)
            }
        }
        if !FileManager.default.fileExists(atPath: currentPath) {
            guard FileManager.default.createFile(
                atPath: currentPath,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            ) else {
                return
            }
        }
        do {
            let handle = try FileHandle(forWritingTo: auditFileURL)
            defer { try? handle.close() }
            _ = try handle.seekToEnd()
            try handle.write(contentsOf: lineData)
            _ = chmod(currentPath, 0o600)
        } catch {
            return
        }
    }

    private static func encodedLine(_ entry: AgentAuditEntry) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var data = try? encoder.encode(entry) else { return nil }
        data.append(0x0A)
        return data
    }

    private static func timestamp(_ date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }
}
