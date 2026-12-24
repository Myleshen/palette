import Darwin
import Foundation
import PaletteCore

/// Framing for Firefox/LibreWolf native messaging: a 4-byte little-endian
/// length followed by a UTF-8 JSON payload.
public enum LibreWolfNativeProtocol {
    public static let maxMessageBytes = 1 << 20

    public static func frame(_ payload: Data) -> Data {
        var length = UInt32(payload.count).littleEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(payload)
        return frame
    }

    /// Splits length-prefixed JSON messages across arbitrary chunks and returns
    /// each message's string `type`. Returns nil on a malformed or oversized
    /// length, which ends the host.
    public struct Reader {
        private var buffer = Data()
        public init() {}

        public mutating func append(_ chunk: Data) -> [String]? {
            buffer.append(chunk)
            var types: [String] = []
            while buffer.count >= 4 {
                let start = buffer.startIndex
                let length = Int(buffer[start])
                    | Int(buffer[start + 1]) << 8
                    | Int(buffer[start + 2]) << 16
                    | Int(buffer[start + 3]) << 24
                guard length > 0, length <= LibreWolfNativeProtocol.maxMessageBytes else { return nil }
                guard buffer.count >= 4 + length else { break }
                let payloadStart = start + 4
                let payload = Data(buffer[payloadStart..<(payloadStart + length)])
                buffer.removeSubrange(start..<(payloadStart + length))
                guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
                      let type = object["type"] as? String else { continue }
                types.append(type)
            }
            return types
        }
    }
}

/// Native messaging host for the Palette Theme LibreWolf extension. LibreWolf
/// launches Palette as `Palette --librewolf-native-host`; this mode has no UI
/// and only streams `~/.config/palette/theme/librewolf.json` to the extension
/// whenever the palette changes on disk.
public enum LibreWolfNativeHost {
    public static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        let paths = PalettePaths.resolve()
        let themeURL = paths.themeDir.appendingPathComponent(ThemingTarget.librewolf.fileName)
        let output = FileHandle.standardOutput
        let queue = DispatchQueue(label: "dev.palette.librewolf-host")
        var lastSent: Data?

        // Always called on `queue`: lastSent and stdout writes stay serialized.
        func send(force: Bool) {
            guard let data = try? Data(contentsOf: themeURL),
                  !data.isEmpty,
                  (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
                return
            }
            if !force, data == lastSent { return }
            do {
                try output.write(contentsOf: LibreWolfNativeProtocol.frame(data))
                lastSent = data
            } catch {
                exit(0)
            }
        }

        // Send the current palette as soon as the extension connects.
        queue.sync { send(force: true) }

        // The browser closes stdin when the extension disconnects; without a
        // reader the host would keep polling forever.
        Thread.detachNewThread {
            var reader = LibreWolfNativeProtocol.Reader()
            while true {
                let data = FileHandle.standardInput.availableData
                if data.isEmpty { exit(0) }
                guard let types = reader.append(data) else { exit(0) }
                if types.contains("getTheme") {
                    queue.async { send(force: true) }
                }
            }
        }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(300))
        timer.setEventHandler {
            send(force: false)
        }
        timer.resume()
        dispatchMain()
    }
}
