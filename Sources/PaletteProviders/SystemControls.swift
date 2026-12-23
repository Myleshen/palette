import Foundation

/// One mounted volume on an ejectable disk.
public struct EjectableVolume: Equatable, Sendable {
    /// Whole disk to eject, e.g. `disk4`.
    public var device: String
    /// Volume identifier, e.g. `disk4s1`.
    public var volumeID: String
    public var name: String
    public var media: String

    public init(device: String, volumeID: String, name: String, media: String) {
        self.device = device
        self.volumeID = volumeID
        self.name = name
        self.media = media
    }
}

/// Pure command builders and output parsers for `/sys`.
public enum SystemControls {
    public static let appearanceSettingsURL = "x-apple.systempreferences:com.apple.Appearance-Settings.extension"
    public static let osascript = "/usr/bin/osascript"
    public static let networksetup = "/usr/sbin/networksetup"
    public static let diskutil = "/usr/sbin/diskutil"
    public static let open = "/usr/bin/open"

    // MARK: - Volume

    public static func volumeScript(delta: Int) -> String {
        let amount = abs(delta)
        let op = delta >= 0 ? "+" : "-"
        return """
        set v to (output volume of (get volume settings)) \(op) \(amount)
        if v > 100 then set v to 100
        if v < 0 then set v to 0
        set volume output volume v
        """
    }

    public static let muteScript = "set volume output muted true"
    public static let unmuteScript = "set volume output muted false"

    // MARK: - Appearance

    public static func darkModeScript(dark: Bool) -> String {
        "tell application \"System Events\" to tell appearance preferences to set dark mode to \(dark ? "true" : "false")"
    }

    public static let toggleDarkModeScript =
        "tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode"

    public static let readDarkModeScript =
        "tell application \"System Events\" to tell appearance preferences to get dark mode"

    public static func parseBool(_ output: String) -> Bool? {
        switch output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "yes", "1": return true
        case "false", "no", "0": return false
        default: return nil
        }
    }

    // MARK: - Wi-Fi

    /// The device name (`en0`) of the Wi-Fi hardware port in
    /// `networksetup -listallhardwareports` output, or nil when there is none.
    public static func parseWiFiDevice(fromHardwarePorts output: String) -> String? {
        var port: String?
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                port = nil
                continue
            }
            if let value = value(in: line, after: "Hardware Port:") {
                port = value
            } else if let value = value(in: line, after: "Device:") {
                let device = value.trimmingCharacters(in: .whitespaces)
                if let port, isWiFiPort(port), isValidDeviceName(device) {
                    return device
                }
            }
        }
        return nil
    }

    public static func wifiPowerArgs(device: String, on: Bool) -> [String] {
        [networksetup, "-setairportpower", device, on ? "on" : "off"]
    }

    private static func isWiFiPort(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered == "wi-fi" || lowered == "wifi" || lowered == "airport" || lowered.contains("wi-fi")
    }

    /// Keeps a parsed device to the `en0` shape so it can be passed as one argv.
    private static func isValidDeviceName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 16 else { return false }
        return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    private static func value(in line: String, after marker: String) -> String? {
        guard let range = line.range(of: marker, options: [.caseInsensitive]) else { return nil }
        return line[range.upperBound...].trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Ejectable disks

    /// Whole-disk identifiers from `diskutil list -plist` that are physical
    /// disks rather than synthesized APFS containers.
    public static func candidateDisks(fromListPlist data: Data) -> [String] {
        guard let plist = parsePlist(data),
              let entries = plist["AllDisksAndPartitions"] as? [[String: Any]] else { return [] }
        return entries.compactMap { entry in
            guard entry["APFSPhysicalStores"] == nil,
                  let id = entry["DeviceIdentifier"] as? String, !id.isEmpty else { return nil }
            return id
        }
    }

    /// Volumes on the disks whose `diskutil info -plist` says they are
    /// ejectable and not internal. Partition and APFS volume names are
    /// collected so rows read "Eject My USB", not "Eject disk4".
    public static func ejectableVolumes(listPlist: Data, diskInfo: [String: Data]) -> [EjectableVolume] {
        guard let plist = parsePlist(listPlist),
              let entries = plist["AllDisksAndPartitions"] as? [[String: Any]] else { return [] }
        var volumes: [EjectableVolume] = []
        for disk in entries where disk["APFSPhysicalStores"] == nil {
            guard let id = disk["DeviceIdentifier"] as? String,
                  let infoData = diskInfo[id],
                  let info = parsePlist(infoData),
                  isEjectable(info) else { continue }
            let media = (info["MediaName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "External disk"
            var found: [(name: String, id: String)] = []
            let partitions = disk["Partitions"] as? [[String: Any]] ?? []
            for partition in partitions {
                let partitionID = partition["DeviceIdentifier"] as? String ?? id
                if let name = partition["VolumeName"] as? String, !name.isEmpty,
                   let mount = partition["MountPoint"] as? String, !mount.isEmpty {
                    found.append((name, partitionID))
                }
                if (partition["Content"] as? String) == "Apple_APFS",
                   let storageID = partition["DeviceIdentifier"] as? String {
                    for container in entries {
                        let stores = container["APFSPhysicalStores"] as? [[String: Any]] ?? []
                        guard stores.contains(where: { ($0["DeviceIdentifier"] as? String) == storageID }) else { continue }
                        for volume in container["APFSVolumes"] as? [[String: Any]] ?? [] {
                            if let name = volume["VolumeName"] as? String, !name.isEmpty,
                               let mount = volume["MountPoint"] as? String, !mount.isEmpty {
                                found.append((name, volume["DeviceIdentifier"] as? String ?? id))
                            }
                        }
                    }
                }
            }
            if found.isEmpty { found.append((media, id)) }
            for item in found {
                volumes.append(EjectableVolume(device: id, volumeID: item.id, name: item.name, media: media))
            }
        }
        return volumes
    }

    private static func isEjectable(_ info: [String: Any]) -> Bool {
        let ejectable = (info["Ejectable"] as? Bool) ?? false
        let internalDisk = (info["Internal"] as? Bool) ?? true
        return ejectable && !internalDisk
    }

    private static func parsePlist(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }
}
