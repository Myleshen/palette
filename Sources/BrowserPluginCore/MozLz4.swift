import Foundation

public enum MozLz4Error: Error, LocalizedError, Equatable, Sendable {
    case truncated(String)
    case malformed(String)
    case tooLarge(Int)

    public var errorDescription: String? {
        switch self {
        case .truncated(let message):
            return "Truncated session file: \(message)"
        case .malformed(let message):
            return "Malformed session file: \(message)"
        case .tooLarge(let size):
            return "Session file is too large to decode (\(size) bytes)"
        }
    }
}

/// Decoder for Mozilla's `mozLz4` container: an 8-byte `mozLz40\0` magic,
/// a little-endian UInt32 uncompressed size, then one raw LZ4 block. Plain
/// uncompressed JSON is returned unchanged as a fallback.
public enum MozLz4 {
    public static let magic: [UInt8] = Array("mozLz40\0".utf8)
    public static let headerSize = 12
    public static let maxDecompressedSize = 64 * 1024 * 1024

    public static func decode(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        if isPlainJSON(bytes) { return data }
        guard bytes.count >= headerSize else {
            throw MozLz4Error.truncated("header needs \(headerSize) bytes, found \(bytes.count)")
        }
        guard Array(bytes[0..<8]) == magic else {
            throw MozLz4Error.malformed("unexpected file header")
        }
        let size = Int(bytes[8])
            | (Int(bytes[9]) << 8)
            | (Int(bytes[10]) << 16)
            | (Int(bytes[11]) << 24)
        guard size <= maxDecompressedSize else {
            throw MozLz4Error.tooLarge(size)
        }
        return try decodeBlock(bytes, start: headerSize, expectedSize: size)
    }

    private static func isPlainJSON(_ bytes: [UInt8]) -> Bool {
        var index = 0
        // Skip an optional UTF-8 BOM.
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            index = 3
        }
        while index < bytes.count {
            switch bytes[index] {
            case 0x20, 0x09, 0x0A, 0x0D:
                index += 1
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                return true
            default:
                return false
            }
        }
        return false
    }

    private static func decodeBlock(_ bytes: [UInt8], start: Int, expectedSize: Int) throws -> Data {
        var output: [UInt8] = []
        output.reserveCapacity(expectedSize)
        var index = start

        while index < bytes.count {
            let token = bytes[index]
            index += 1

            var literalLength = Int(token >> 4)
            if literalLength == 15 {
                while true {
                    guard index < bytes.count else {
                        throw MozLz4Error.truncated("literal length")
                    }
                    let extra = Int(bytes[index])
                    index += 1
                    literalLength += extra
                    if literalLength > maxDecompressedSize {
                        throw MozLz4Error.tooLarge(literalLength)
                    }
                    if extra != 255 { break }
                }
            }
            guard output.count + literalLength <= expectedSize else {
                throw MozLz4Error.malformed("literal run exceeds declared size")
            }
            guard literalLength <= bytes.count - index else {
                throw MozLz4Error.truncated("literal bytes")
            }
            if literalLength > 0 {
                output.append(contentsOf: bytes[index..<(index + literalLength)])
                index += literalLength
            }

            if index == bytes.count { break }

            guard bytes.count - index >= 2 else {
                throw MozLz4Error.truncated("match offset")
            }
            let offset = Int(bytes[index]) | (Int(bytes[index + 1]) << 8)
            index += 2
            guard offset > 0, offset <= output.count else {
                throw MozLz4Error.malformed("invalid match offset \(offset)")
            }

            var matchLength = Int(token & 0x0F)
            if matchLength == 15 {
                while true {
                    guard index < bytes.count else {
                        throw MozLz4Error.truncated("match length")
                    }
                    let extra = Int(bytes[index])
                    index += 1
                    matchLength += extra
                    if matchLength > maxDecompressedSize {
                        throw MozLz4Error.tooLarge(matchLength)
                    }
                    if extra != 255 { break }
                }
            }
            matchLength += 4
            guard output.count + matchLength <= expectedSize else {
                throw MozLz4Error.malformed("match exceeds declared size")
            }
            for _ in 0..<matchLength {
                output.append(output[output.count - offset])
            }
        }

        guard output.count == expectedSize else {
            throw MozLz4Error.malformed(
                "decoded \(output.count) bytes, header declared \(expectedSize)"
            )
        }
        return Data(output)
    }
}
