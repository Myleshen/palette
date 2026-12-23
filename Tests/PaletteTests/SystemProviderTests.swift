import Foundation
import PaletteCore
import PalettePlatform
import XCTest
@testable import PaletteProviders

final class SystemProviderTests: XCTestCase {
    private let hardwarePorts = """
    Hardware Port: Ethernet Adapter (en3)
    Device: en3
    Ethernet Address: da:02:f2:f8:9e:41

    Hardware Port: Thunderbolt Bridge
    Device: bridge0
    Ethernet Address: 02:00:00:00:00:00

    Hardware Port: Wi-Fi
    Device: en0
    Ethernet Address: a0:9a:8e:54:49:fc
    """

    private func plistData(_ object: [String: Any]) -> Data {
        try! PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
    }

    private var listPlist: Data {
        plistData([
            "AllDisksAndPartitions": [
                [
                    "DeviceIdentifier": "disk0",
                    "Content": "GUID_partition_scheme",
                    "Partitions": [["DeviceIdentifier": "disk0s1", "Content": "Apple_APFS", "Size": 100]],
                ],
                [
                    "DeviceIdentifier": "disk2",
                    "Content": "Apple_APFS_Container",
                    "APFSPhysicalStores": [["DeviceIdentifier": "disk0s1"]],
                    "APFSVolumes": [["DeviceIdentifier": "disk2s1", "VolumeName": "Macintosh HD", "MountPoint": "/"]],
                ],
                [
                    "DeviceIdentifier": "disk4",
                    "Content": "GUID_partition_scheme",
                    "Partitions": [[
                        "DeviceIdentifier": "disk4s1",
                        "Content": "Apple_HFS",
                        "VolumeName": "My USB",
                        "MountPoint": "/Volumes/My USB",
                    ]],
                ],
                [
                    "DeviceIdentifier": "disk5",
                    "Content": "GUID_partition_scheme",
                    "Partitions": [["DeviceIdentifier": "disk5s1", "Content": "Apple_APFS"]],
                ],
                [
                    "DeviceIdentifier": "disk6",
                    "Content": "Apple_APFS_Container",
                    "APFSPhysicalStores": [["DeviceIdentifier": "disk5s1"]],
                    "APFSVolumes": [["DeviceIdentifier": "disk6s1", "VolumeName": "External SSD", "MountPoint": "/Volumes/External SSD"]],
                ],
                ["DeviceIdentifier": "disk7", "Content": "FDisk_partition_scheme"],
            ],
        ])
    }

    private func infoPlist(_ device: String) -> Data {
        let info: [String: [String: Any]] = [
            "disk0": ["Ejectable": false, "Internal": true, "MediaName": "APPLE SSD"],
            "disk4": ["Ejectable": true, "Internal": false, "MediaName": "USB Disk"],
            "disk5": ["Ejectable": true, "Internal": false, "MediaName": "External SSD"],
            "disk7": ["Ejectable": true, "Internal": false, "MediaName": "SD Card"],
        ]
        return plistData(info[device] ?? [:])
    }

    // MARK: - Pure command builders and parsers

    func testVolumeScriptsClampAndMoveByTen() {
        let up = SystemControls.volumeScript(delta: 10)
        XCTAssertTrue(up.contains("+ 10"))
        XCTAssertTrue(up.contains("if v > 100 then set v to 100"))
        XCTAssertTrue(up.contains("set volume output volume v"))
        let down = SystemControls.volumeScript(delta: -10)
        XCTAssertTrue(down.contains("- 10"))
        XCTAssertTrue(down.contains("if v < 0 then set v to 0"))
        XCTAssertEqual(SystemControls.muteScript, "set volume output muted true")
        XCTAssertEqual(SystemControls.unmuteScript, "set volume output muted false")
    }

    func testAppearanceScriptsAndBoolParsing() {
        XCTAssertEqual(
            SystemControls.darkModeScript(dark: true),
            "tell application \"System Events\" to tell appearance preferences to set dark mode to true"
        )
        XCTAssertEqual(
            SystemControls.darkModeScript(dark: false),
            "tell application \"System Events\" to tell appearance preferences to set dark mode to false"
        )
        XCTAssertTrue(SystemControls.toggleDarkModeScript.contains("set dark mode to not dark mode"))
        XCTAssertTrue(SystemControls.readDarkModeScript.hasSuffix("get dark mode"))
        XCTAssertEqual(SystemControls.parseBool("true\n"), true)
        XCTAssertEqual(SystemControls.parseBool(" FALSE "), false)
        XCTAssertEqual(SystemControls.parseBool("1"), true)
        XCTAssertNil(SystemControls.parseBool("maybe"))
        XCTAssertTrue(SystemControls.appearanceSettingsURL.hasPrefix("x-apple.systempreferences:"))
    }

    func testWiFiDeviceParserFindsTheWiFiPort() {
        XCTAssertEqual(SystemControls.parseWiFiDevice(fromHardwarePorts: hardwarePorts), "en0")
        XCTAssertNil(SystemControls.parseWiFiDevice(fromHardwarePorts: "Hardware Port: Ethernet\nDevice: en1\n"))
        XCTAssertNil(SystemControls.parseWiFiDevice(fromHardwarePorts: ""))
        // A malformed device name is rejected before it can reach argv.
        let bad = "Hardware Port: Wi-Fi\nDevice: en 0; rm -rf /\n"
        XCTAssertNil(SystemControls.parseWiFiDevice(fromHardwarePorts: bad))
        XCTAssertEqual(SystemControls.wifiPowerArgs(device: "en0", on: true), ["/usr/sbin/networksetup", "-setairportpower", "en0", "on"])
        XCTAssertEqual(SystemControls.wifiPowerArgs(device: "en0", on: false), ["/usr/sbin/networksetup", "-setairportpower", "en0", "off"])
    }

    func testEjectableVolumesParserSkipsInternalAndSynthesizedDisks() {
        let disks = SystemControls.candidateDisks(fromListPlist: listPlist)
        XCTAssertEqual(disks, ["disk0", "disk4", "disk5", "disk7"])

        var info: [String: Data] = [:]
        for device in disks { info[device] = infoPlist(device) }
        let volumes = SystemControls.ejectableVolumes(listPlist: listPlist, diskInfo: info)
        XCTAssertEqual(volumes, [
            EjectableVolume(device: "disk4", volumeID: "disk4s1", name: "My USB", media: "USB Disk"),
            EjectableVolume(device: "disk5", volumeID: "disk6s1", name: "External SSD", media: "External SSD"),
            EjectableVolume(device: "disk7", volumeID: "disk7", name: "SD Card", media: "SD Card"),
        ])
        XCTAssertFalse(volumes.contains { $0.name == "Macintosh HD" })
        XCTAssertTrue(SystemControls.ejectableVolumes(listPlist: Data("not a plist".utf8), diskInfo: [:]).isEmpty)
    }

    func testDiskIdentifierValidation() {
        XCTAssertTrue(SystemProvider.isDiskIdentifier("disk4"))
        XCTAssertTrue(SystemProvider.isDiskIdentifier("disk12"))
        XCTAssertFalse(SystemProvider.isDiskIdentifier("disk"))
        XCTAssertFalse(SystemProvider.isDiskIdentifier("disk4; rm"))
        XCTAssertFalse(SystemProvider.isDiskIdentifier("/dev/disk4"))
    }

    // MARK: - Search and actions

    func testSearchFindsNewCommandsAndEjectableVolumes() async throws {
        let recorder = UtilityCommandRecorder()
        let provider = await makeProvider(recorder: recorder) { args in
            if args.contains("list") { return utilityResult(stdout: String(decoding: self.listPlist, as: UTF8.self)) }
            if args.contains("info") { return utilityResult(stdout: String(decoding: self.infoPlist(args.last ?? ""), as: UTF8.self)) }
            return utilityResult()
        }

        let all = try await provider.search(SearchRequest(text: "", isBound: true))
        XCTAssertTrue(all.contains { $0.title == "Volume Up" })
        XCTAssertTrue(all.contains { $0.title == "Toggle Dark Mode" })
        XCTAssertTrue(all.contains { $0.title == "Wi-Fi Off" })
        XCTAssertTrue(all.contains { $0.title == "Log Out…" } && all.first { $0.title == "Log Out…" }?.group == "Power")
        XCTAssertTrue(all.contains { $0.title == "Eject My USB" })
        XCTAssertTrue(all.contains { $0.title == "Eject External SSD" })
        XCTAssertFalse(all.contains { $0.title == "Eject Macintosh HD" })

        let dark = try await provider.search(SearchRequest(text: "dark mode", isBound: true))
        XCTAssertEqual(dark.first?.title, "Dark Mode")
        XCTAssertTrue(dark.contains { $0.title == "Toggle Dark Mode" })

        let eject = try await provider.search(SearchRequest(text: "eject", isBound: true))
        XCTAssertTrue(eject.contains { $0.id == "eject:disk4:disk4s1" })
        let volume = try XCTUnwrap(eject.first { $0.id == "eject:disk4:disk4s1" })
        XCTAssertEqual(volume.actions.first?.id, "eject")
        XCTAssertEqual(volume.actions.first?.value.object?["device"], "disk4")
        XCTAssertEqual(volume.actions.first?.value.object?["name"], "My USB")
    }

    func testDiskutilFailureStillReturnsStaticCommands() async throws {
        let provider = await makeProvider(recorder: UtilityCommandRecorder { _ in
            throw ProviderError.failed("diskutil unavailable")
        }) { _ in throw ProviderError.failed("diskutil unavailable") }
        let items = try await provider.search(SearchRequest(text: "volume", isBound: true))
        XCTAssertEqual(items.map(\.title), ["Volume Up", "Volume Down"])
    }

    func testVolumeActionReportsSuccessAndErrors() async throws {
        let recorder = UtilityCommandRecorder()
        let bridge = UtilityBridge()
        let provider = await makeProvider(recorder: recorder, bridge: bridge) { _ in utilityResult() }
        let item = PaletteItem(id: "volumeUp", title: "Volume Up", providerID: "system")
        try await provider.activate(item, action: PaletteAction(id: "volumeUp", title: "Volume Up", kind: .custom, value: .text("volumeUp")))
        var messages = await bridge.notifications()
        XCTAssertEqual(messages, ["Volume up"])
        var calls = await recorder.recorded()
        XCTAssertEqual(calls.last?.first, "/usr/bin/osascript")
        XCTAssertTrue(calls.last?[2].contains("+ 10") == true)

        await recorder.setHandler { _ in utilityResult(1, stderr: "execution error: boom\n") }
        try await provider.activate(item, action: PaletteAction(id: "mute", title: "Mute", kind: .custom, value: .text("mute")))
        messages = await bridge.notifications()
        XCTAssertEqual(messages.last, "Could not mute: execution error: boom")
        calls = await recorder.recorded()
        XCTAssertEqual(calls.last?[2], SystemControls.muteScript)
    }

    func testToggleDarkModeReadsTheNewState() async throws {
        let recorder = UtilityCommandRecorder()
        let bridge = UtilityBridge()
        let provider = await makeProvider(recorder: recorder, bridge: bridge) { args in
            if args.last == SystemControls.readDarkModeScript { return utilityResult(stdout: "true\n") }
            return utilityResult()
        }
        let item = PaletteItem(id: "toggleDarkMode", title: "Toggle Dark Mode", providerID: "system")
        try await provider.activate(item, action: PaletteAction(id: "toggleDarkMode", title: "Toggle Dark Mode", kind: .custom, value: .text("toggleDarkMode")))
        let messages = await bridge.notifications()
        XCTAssertEqual(messages, ["Dark mode on"])
        let calls = await recorder.recorded()
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls[0][2], SystemControls.toggleDarkModeScript)
        XCTAssertEqual(calls[1][2], SystemControls.readDarkModeScript)
    }

    func testWiFiOnFindsTheDeviceAndPowersIt() async throws {
        let recorder = UtilityCommandRecorder()
        let bridge = UtilityBridge()
        let provider = await makeProvider(recorder: recorder, bridge: bridge) { args in
            if args.contains("-listallhardwareports") { return utilityResult(stdout: self.hardwarePorts) }
            return utilityResult()
        }
        let item = PaletteItem(id: "wifiOn", title: "Wi-Fi On", providerID: "system")
        try await provider.activate(item, action: PaletteAction(id: "wifiOn", title: "Wi-Fi On", kind: .custom, value: .text("wifiOn")))
        let calls = await recorder.recorded()
        XCTAssertEqual(calls.last, ["/usr/sbin/networksetup", "-setairportpower", "en0", "on"])
        let messages = await bridge.notifications()
        XCTAssertEqual(messages, ["Wi-Fi on"])
    }

    func testMissingWiFiHardwareIsReported() async throws {
        let bridge = UtilityBridge()
        let provider = await makeProvider(recorder: UtilityCommandRecorder(), bridge: bridge) { _ in
            utilityResult(stdout: "Hardware Port: Ethernet\nDevice: en1\n")
        }
        let item = PaletteItem(id: "wifiOff", title: "Wi-Fi Off", providerID: "system")
        try await provider.activate(item, action: PaletteAction(id: "wifiOff", title: "Wi-Fi Off", kind: .custom, value: .text("wifiOff")))
        let messages = await bridge.notifications()
        XCTAssertEqual(messages, ["No Wi-Fi hardware found"])
    }

    func testLogOutAsksForConfirmationFirst() async throws {
        let recorder = UtilityCommandRecorder()
        let bridge = UtilityBridge(confirmAnswer: nil)
        let provider = await makeProvider(recorder: recorder, bridge: bridge) { _ in utilityResult() }
        let item = PaletteItem(id: "logOut", title: "Log Out…", providerID: "system")
        let action = PaletteAction(id: "logOut", title: "Log Out…", kind: .custom, value: .text("logOut"))

        try await provider.activate(item, action: action)
        var calls = await recorder.recorded()
        XCTAssertTrue(calls.isEmpty)
        var prompts = await bridge.promptTitles()
        XCTAssertEqual(prompts.count, 1)
        XCTAssertTrue(prompts[0].contains("Log Out of macOS?"))

        await bridge.setConfirmAnswer("true")
        try await provider.activate(item, action: action)
        calls = await recorder.recorded()
        XCTAssertEqual(calls.last, ["/usr/bin/osascript", "-e", "tell application \"System Events\" to log out"])
        let messages = await bridge.notifications()
        XCTAssertEqual(messages.last, "Logging out")
        prompts = await bridge.promptTitles()
        XCTAssertEqual(prompts.count, 2)
    }

    func testEjectConfirmsValidatesAndReports() async throws {
        let recorder = UtilityCommandRecorder()
        let bridge = UtilityBridge(confirmAnswer: nil)
        let provider = await makeProvider(recorder: recorder, bridge: bridge) { _ in utilityResult() }
        let item = PaletteItem(id: "eject:disk4:disk4s1", title: "Eject My USB", providerID: "system")
        let action = PaletteAction(id: "eject", title: "Eject My USB", kind: .custom, value: .object(["device": "disk4", "name": "My USB"]))

        try await provider.activate(item, action: action)
        var calls = await recorder.recorded()
        XCTAssertTrue(calls.isEmpty)

        await bridge.setConfirmAnswer("true")
        try await provider.activate(item, action: action)
        calls = await recorder.recorded()
        XCTAssertEqual(calls.last, ["/usr/sbin/diskutil", "eject", "/dev/disk4"])
        var messages = await bridge.notifications()
        XCTAssertEqual(messages.last, "Ejected My USB")

        let bad = PaletteAction(id: "eject", title: "Eject", kind: .custom, value: .object(["device": "../disk4", "name": "bad"]))
        try await provider.activate(item, action: bad)
        messages = await bridge.notifications()
        XCTAssertEqual(messages.last, "Eject failed: invalid disk identifier")
        let prompts = await bridge.promptTitles()
        XCTAssertEqual(prompts.count, 2, "invalid device is rejected before the confirmation prompt")
    }

    // MARK: - Helpers

    private func makeProvider(
        recorder: UtilityCommandRecorder,
        bridge: UtilityBridge = UtilityBridge(),
        handler: @escaping @Sendable ([String]) async throws -> ProcessResult
    ) async -> SystemProvider {
        await recorder.setHandler(handler)
        let launcher = await MainActor.run { LauncherService() }
        return SystemProvider(
            launcher: launcher,
            bridge: bridge,
            run: { args, _, _ in try await recorder.run(args) }
        )
    }
}
