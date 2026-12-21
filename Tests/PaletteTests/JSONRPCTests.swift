import XCTest
import Foundation
import PaletteCore

final class JSONRPCTests: XCTestCase {
    private func frame(_ json: String) -> JSONRPCDecodedFrame {
        JSONRPCCodec.decode(Data(json.utf8))
    }

    @discardableResult
    private func assertFailure(
        _ result: JSONRPCDecodedFrame,
        code: JSONRPCErrorCode,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> JSONRPCError? {
        guard case .failure(let error, _) = result else {
            XCTFail("expected failure, got \(result)", file: file, line: line)
            return nil
        }
        XCTAssertEqual(error.code, code.rawValue, file: file, line: line)
        return error
    }

    func testErrorCodeTable() {
        XCTAssertEqual(JSONRPCErrorCode.parseError.rawValue, -32700)
        XCTAssertEqual(JSONRPCErrorCode.invalidRequest.rawValue, -32600)
        XCTAssertEqual(JSONRPCErrorCode.methodNotFound.rawValue, -32601)
        XCTAssertEqual(JSONRPCErrorCode.invalidParams.rawValue, -32602)
        XCTAssertEqual(JSONRPCErrorCode.internalError.rawValue, -32603)
        XCTAssertEqual(JSONRPCErrorCode.permissionDenied.rawValue, -32001)
        XCTAssertEqual(JSONRPCErrorCode.unsupportedCapability.rawValue, -32002)
        XCTAssertEqual(JSONRPCErrorCode.locked.rawValue, -32003)
        XCTAssertEqual(JSONRPCErrorCode.cancelled.rawValue, -32004)
        XCTAssertEqual(JSONRPCErrorCode.timeout.rawValue, -32005)
        XCTAssertEqual(JSONRPCErrorCode.notReady.rawValue, -32006)
        XCTAssertEqual(JSONRPCErrorCode.unsupportedProtocolVersion.rawValue, -32007)
        XCTAssertEqual(JSONRPCErrorCode.allCases.count, 12)
    }

    func testCompactEncodingEndsWithNewline() throws {
        let request = JSONRPCRequest(id: "h1", method: "search", params: .object(["query": .string("git")]))
        let data = try JSONRPCCodec.encode(request)
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.hasSuffix("\n"))
        XCTAssertEqual(text.filter { $0 == "\n" }.count, 1)
        XCTAssertFalse(text.contains(" :"))
        XCTAssertFalse(text.contains(": "))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["jsonrpc"] as? String, "2.0")
        XCTAssertEqual(object["id"] as? String, "h1")
        XCTAssertEqual(object["method"] as? String, "search")
    }

    func testRequestRoundTripPreservesIdType() throws {
        let stringRequest = JSONRPCRequest(id: "h7", method: "ping", params: .object(["x": .int(1)]))
        let stringData = try JSONRPCCodec.encode(stringRequest)
        XCTAssertTrue(String(data: stringData, encoding: .utf8)!.contains("\"id\":\"h7\""))
        guard case .message(.request(let decodedString)) = JSONRPCCodec.decode(stringData.dropLastData()) else {
            return XCTFail("expected request")
        }
        XCTAssertEqual(decodedString, stringRequest)
        XCTAssertEqual(decodedString.id, .string("h7"))

        let intRequest = JSONRPCRequest(id: 42, method: "ping")
        let intData = try JSONRPCCodec.encode(intRequest)
        XCTAssertTrue(String(data: intData, encoding: .utf8)!.contains("\"id\":42"))
        guard case .message(.request(let decodedInt)) = JSONRPCCodec.decode(intData.dropLastData()) else {
            return XCTFail("expected request")
        }
        XCTAssertEqual(decodedInt, intRequest)
        XCTAssertEqual(decodedInt.id, .int(42))
    }

    func testResponseIdEchoesRequestIdType() throws {
        let stringResponse = JSONRPCResponse(id: .string("h1"), result: .object(["ok": .bool(true)]))
        let stringData = try JSONRPCCodec.encode(stringResponse)
        let stringText = try XCTUnwrap(String(data: stringData, encoding: .utf8))
        XCTAssertTrue(stringText.contains("\"id\":\"h1\""))
        XCTAssertTrue(stringText.hasSuffix("\n"))

        let intResponse = JSONRPCResponse(id: 9, result: .null)
        let intText = try XCTUnwrap(String(data: try JSONRPCCodec.encode(intResponse), encoding: .utf8))
        XCTAssertTrue(intText.contains("\"id\":9"))
        XCTAssertTrue(intText.contains("\"result\":null"))

        guard case .message(.response(let decoded)) = frame(String(decoding: stringData.dropLast(), as: UTF8.self)) else {
            return XCTFail("expected response")
        }
        XCTAssertEqual(decoded.id, .string("h1"))
        XCTAssertEqual(decoded.result?["ok"]?.boolValue, true)
    }

    func testNotificationHasNoId() throws {
        let notification = JSONRPCNotification(method: "initialize", params: .object(["protocol": .int(1)]))
        let data = try JSONRPCCodec.encode(notification)
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(text.contains("\"id\""))
        guard case .message(.notification(let decoded)) = JSONRPCCodec.decode(data.dropLastData()) else {
            return XCTFail("expected notification")
        }
        XCTAssertEqual(decoded, notification)
    }

    func testNotificationWithNullIdIsRejected() {
        let result = frame("{\"jsonrpc\":\"2.0\",\"id\":null,\"method\":\"ping\"}")
        assertFailure(result, code: .invalidRequest)
    }

    func testRequestWithInvalidIdTypeIsRejected() {
        assertFailure(frame("{\"jsonrpc\":\"2.0\",\"id\":true,\"method\":\"ping\"}"), code: .invalidRequest)
        assertFailure(frame("{\"jsonrpc\":\"2.0\",\"id\":1.5,\"method\":\"ping\"}"), code: .invalidRequest)
        assertFailure(frame("{\"jsonrpc\":\"2.0\",\"id\":[1],\"method\":\"ping\"}"), code: .invalidRequest)
    }

    func testEmptyMethodIsRejected() {
        assertFailure(frame("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"\"}"), code: .invalidRequest)
        assertFailure(frame("{\"jsonrpc\":\"2.0\",\"method\":\"\"}"), code: .invalidRequest)
        assertFailure(frame("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":5}"), code: .invalidRequest)
    }

    func testMalformedJSONIsParseError() {
        assertFailure(frame("{not json"), code: .parseError)
        assertFailure(frame(""), code: .parseError)
        let invalidUTF8 = Data([0x7B, 0xFF, 0x7D])
        assertFailure(JSONRPCCodec.decode(invalidUTF8), code: .parseError)
    }

    func testBOMIsRejected() {
        let bom = Data([0xEF, 0xBB, 0xBF])
        let payload = Data("{\"jsonrpc\":\"2.0\",\"method\":\"ping\"}".utf8)
        let error = assertFailure(JSONRPCCodec.decode(bom + payload), code: .parseError)
        XCTAssertTrue(error?.message.lowercased().contains("bom") == true)
    }

    func testWrongVersionIsInvalidRequest() {
        assertFailure(frame("{\"jsonrpc\":\"1.0\",\"method\":\"ping\"}"), code: .invalidRequest)
        assertFailure(frame("{\"jsonrpc\":2.0,\"method\":\"ping\"}"), code: .invalidRequest)
        assertFailure(frame("{\"method\":\"ping\"}"), code: .invalidRequest)
    }

    func testBatchArraysAreRejected() {
        let batch = "[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}]"
        let error = assertFailure(frame(batch), code: .invalidRequest)
        XCTAssertTrue(error?.message.lowercased().contains("batch") == true)
        assertFailure(frame("[]"), code: .invalidRequest)
        assertFailure(frame("\"just a string\""), code: .invalidRequest)
    }

    func testResponseMustCarryExactlyOneOfResultOrError() {
        assertFailure(frame("{\"jsonrpc\":\"2.0\",\"id\":1}"), code: .invalidRequest)
        assertFailure(frame("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{},\"error\":{\"code\":-32603,\"message\":\"x\"}}"), code: .invalidRequest)
        assertFailure(frame("{\"jsonrpc\":\"2.0\",\"result\":{}}"), code: .invalidRequest)
        assertFailure(frame("{\"jsonrpc\":\"2.0\",\"method\":\"ping\",\"result\":{}}"), code: .invalidRequest)
    }

    func testResponseErrorShapeValidation() {
        assertFailure(frame("{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":\"boom\"}"), code: .invalidRequest)
        assertFailure(frame("{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"message\":\"boom\"}}"), code: .invalidRequest)
        assertFailure(frame("{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":\"-32603\",\"message\":\"boom\"}}"), code: .invalidRequest)
        assertFailure(frame("{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32603}}"), code: .invalidRequest)
        assertFailure(frame("{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32603,\"message\":5}}"), code: .invalidRequest)

        let result = frame("{\"jsonrpc\":\"2.0\",\"id\":\"h2\",\"error\":{\"code\":-32001,\"message\":\"denied\",\"data\":{\"permission\":\"notify\"}}}")
        guard case .message(.response(let response)) = result else { return XCTFail("expected response") }
        XCTAssertEqual(response.id, .string("h2"))
        XCTAssertNil(response.result)
        XCTAssertEqual(response.error?.code, -32001)
        XCTAssertEqual(response.error?.message, "denied")
        XCTAssertEqual(response.error?.data?["permission"]?.stringValue, "notify")
    }

    func testErrorEncodingOmitsNilDataAndSupportsNullId() throws {
        let error = JSONRPCError(code: .parseError, message: "Parse error")
        let encoded = JSONRPCCodec.encodeError(id: nil, error: error)
        let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertTrue(text.hasSuffix("\n"))
        XCTAssertTrue(text.contains("\"id\":null"))
        XCTAssertFalse(text.contains("\"data\""))
        XCTAssertFalse(text.contains("\"result\""))

        guard case .message(.response(let response)) = JSONRPCCodec.decode(encoded.dropLastData()) else {
            return XCTFail("expected response")
        }
        XCTAssertNil(response.id)
        XCTAssertEqual(response.error, error)

        let withData = JSONRPCError(code: .invalidParams, message: "bad", data: .object(["field": .string("query")]))
        let withDataText = try XCTUnwrap(String(data: JSONRPCCodec.encodeError(id: "h3", error: withData), encoding: .utf8))
        XCTAssertTrue(withDataText.contains("\"id\":\"h3\""))
        XCTAssertTrue(withDataText.contains("\"data\":{\"field\":\"query\"}"))

        let err = JSONRPCError(code: .methodNotFound, message: "nope")
        XCTAssertEqual(err.errorDescription, "nope")
        let json = try JSONEncoder().encode(err)
        let decoded = try JSONDecoder().decode(JSONRPCError.self, from: json)
        XCTAssertEqual(decoded, err)
        XCTAssertFalse(String(data: json, encoding: .utf8)!.contains("data"))
    }

    func testOversizedFrameIsRejected() {
        let prefix = "{\"jsonrpc\":\"2.0\",\"method\":\"ping\""
        let suffix = "}"
        let padding = String(repeating: " ", count: JSONRPCCodec.maxFrameBytes - prefix.utf8.count - suffix.utf8.count)
        let exact = Data((prefix + padding + suffix).utf8)
        XCTAssertEqual(exact.count, JSONRPCCodec.maxFrameBytes)
        guard case .message(.notification(let notification)) = JSONRPCCodec.decode(exact) else {
            return XCTFail("a frame at exactly 1 MiB must be accepted")
        }
        XCTAssertEqual(notification.method, "ping")

        let tooBig = Data((prefix + padding + " " + suffix).utf8)
        XCTAssertEqual(tooBig.count, JSONRPCCodec.maxFrameBytes + 1)
        let error = assertFailure(JSONRPCCodec.decode(tooBig), code: .invalidRequest)
        let message = error?.message.lowercased() ?? ""
        XCTAssertTrue(message.contains("frame"))
        XCTAssertTrue(message.contains("too large"))
    }

    func testStreamDecoderSplitsChunksAnywhere() throws {
        let request = JSONRPCRequest(id: "h1", method: "search", params: .object(["query": .string("héllo 👋")]))
        let encoded = try JSONRPCCodec.encode(request)
        let body = encoded.dropLastData()

        // Every split point (including mid-line and mid-multibyte UTF-8).
        for split in 0...body.count {
            let decoder = JSONRPCStreamDecoder()
            let first = decoder.append(body.prefix(split))
            let second = decoder.append(body.suffix(body.count - split) + Data([0x0A]))
            let frames = first + second + decoder.finish()
            XCTAssertEqual(frames.count, 1, "split at \(split)")
            guard case .message(.request(let decoded)) = frames.first else {
                XCTFail("expected request at split \(split)")
                continue
            }
            XCTAssertEqual(decoded, request)
        }

        // Byte-by-byte feed.
        let decoder = JSONRPCStreamDecoder()
        var frames: [JSONRPCDecodedFrame] = []
        for byte in encoded {
            frames.append(contentsOf: decoder.append(Data([byte])))
        }
        XCTAssertEqual(frames.count, 1)
        guard case .message(.request(let decoded)) = frames.first else { return XCTFail("expected request") }
        XCTAssertEqual(decoded, request)
    }

    func testStreamDecoderHandlesCRLF() throws {
        let encoded = try JSONRPCCodec.encode(JSONRPCNotification(method: "log"))
        let body = encoded.dropLastData()
        let decoder = JSONRPCStreamDecoder()
        var frames = decoder.append(body + Data([0x0D]))
        frames += decoder.append(Data([0x0A]))
        XCTAssertEqual(frames.count, 1)
        guard case .message(.notification(let decoded)) = frames.first else { return XCTFail("expected notification") }
        XCTAssertEqual(decoded.method, "log")
    }

    func testStreamDecoderMultipleFramesPerChunkAndMalformedMiddle() throws {
        let one = try JSONRPCCodec.encode(JSONRPCRequest(id: 1, method: "one"))
        let two = try JSONRPCCodec.encode(JSONRPCRequest(id: "2", method: "two"))
        let three = try JSONRPCCodec.encode(JSONRPCNotification(method: "three"))
        let chunk = one + two + three

        let decoder = JSONRPCStreamDecoder()
        let frames = decoder.append(chunk)
        XCTAssertEqual(frames.count, 3)
        guard case .message(.request(let first)) = frames[0],
              case .message(.request(let second)) = frames[1],
              case .message(.notification(let third)) = frames[2] else {
            return XCTFail("unexpected frames")
        }
        XCTAssertEqual(first.id, .int(1))
        XCTAssertEqual(second.id, .string("2"))
        XCTAssertEqual(third.method, "three")

        let mixed = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ok\"}\n{broken\n{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"still-ok\"}\n".utf8)
        let mixedFrames = JSONRPCStreamDecoder().append(mixed)
        XCTAssertEqual(mixedFrames.count, 3)
        guard case .message(.request(let before)) = mixedFrames[0] else { return XCTFail("expected first request") }
        XCTAssertEqual(before.id, .int(1))
        assertFailure(mixedFrames[1], code: .parseError)
        guard case .message(.request(let after)) = mixedFrames[2] else { return XCTFail("expected request after malformed line") }
        XCTAssertEqual(after.id, .int(2))
    }

    func testStreamDecoderRecoversAfterOversizedLine() throws {
        let oversized = Data(repeating: 0x20, count: JSONRPCCodec.maxFrameBytes + 10)
        let valid = try JSONRPCCodec.encode(JSONRPCRequest(id: "after", method: "ping"))

        // Oversized line, newline and next frame all in one chunk.
        let decoder = JSONRPCStreamDecoder()
        let frames = decoder.append(oversized + Data([0x0A]) + valid)
        XCTAssertEqual(frames.count, 2)
        let error = assertFailure(frames[0], code: .invalidRequest)
        XCTAssertTrue(error?.message.lowercased().contains("frame") == true)
        guard case .message(.request(let request)) = frames[1] else { return XCTFail("expected request after oversized line") }
        XCTAssertEqual(request.id, .string("after"))

        // Oversized line split across several chunks with no newline until later.
        let splitDecoder = JSONRPCStreamDecoder()
        var splitFrames = splitDecoder.append(oversized.prefix(1000))
        XCTAssertTrue(splitFrames.isEmpty)
        splitFrames += splitDecoder.append(oversized.dropFirst(1000))
        XCTAssertEqual(splitFrames.count, 1)
        assertFailure(splitFrames[0], code: .invalidRequest)
        splitFrames = splitDecoder.append(Data([0x0A]) + valid)
        XCTAssertEqual(splitFrames.count, 1)
        guard case .message(.request(let splitRequest)) = splitFrames[0] else { return XCTFail("expected request") }
        XCTAssertEqual(splitRequest.id, .string("after"))

        // Oversized line with CRLF terminator also resyncs.
        let crlfDecoder = JSONRPCStreamDecoder()
        let crlfFrames = crlfDecoder.append(oversized + Data([0x0D, 0x0A]) + valid)
        XCTAssertEqual(crlfFrames.count, 2)
        assertFailure(crlfFrames[0], code: .invalidRequest)
        XCTAssertEqual(crlfFrames[1].message, .request(JSONRPCRequest(id: "after", method: "ping")))
    }

    func testStreamDecoderFinishFlushesUnterminatedLine() throws {
        let encoded = try JSONRPCCodec.encode(JSONRPCNotification(method: "bye"))
        let decoder = JSONRPCStreamDecoder()
        XCTAssertTrue(decoder.append(encoded.dropLastData()).isEmpty)
        let frames = decoder.finish()
        XCTAssertEqual(frames.count, 1)
        guard case .message(.notification(let notification)) = frames.first else { return XCTFail("expected notification") }
        XCTAssertEqual(notification.method, "bye")
        XCTAssertTrue(decoder.finish().isEmpty)
    }

    func testJSONValueAccessorsAndRoundTrip() throws {
        let value = JSONValue.object([
            "s": .string("hello"),
            "i": .int(3),
            "d": .double(1.5),
            "b": .bool(true),
            "n": .null,
            "a": .array([.string("x"), .int(2)]),
        ])
        XCTAssertEqual(value["s"]?.stringValue, "hello")
        XCTAssertEqual(value["i"]?.intValue, 3)
        XCTAssertEqual(value["d"]?.doubleValue, 1.5)
        XCTAssertEqual(value["b"]?.boolValue, true)
        XCTAssertEqual(value["a"]?[0]?.stringValue, "x")
        XCTAssertEqual(value["missing"], nil)
        XCTAssertEqual(value["a"]?[99], nil)
        XCTAssertEqual(value.objectValue?.count, 6)
        XCTAssertEqual(value.arrayValue, nil)

        var mutable = JSONValue.object(["k": .int(1)])
        mutable["k"] = .int(2)
        mutable["new"] = .string("v")
        XCTAssertEqual(mutable["k"]?.intValue, 2)
        XCTAssertEqual(mutable["new"]?.stringValue, "v")
        mutable["new"] = nil
        XCTAssertNil(mutable["new"])

        var array = JSONValue.array([.int(1)])
        array[0] = .int(9)
        XCTAssertEqual(array[0]?.intValue, 9)

        let data = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: data), value)
        XCTAssertEqual(value["n"], .null)
    }
}

private extension Data {
    /// Drops the NDJSON trailing newline so a frame can be fed to `decode`.
    func dropLastData() -> Data {
        var copy = self
        if copy.last == 0x0A { copy.removeLast() }
        return copy
    }
}
