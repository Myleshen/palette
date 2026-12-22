import XCTest
import AppKit
import Foundation
@testable import PaletteCore
@testable import PalettePlatform
@testable import PaletteProviders
@testable import PaletteApp

final class AskAuditTests: XCTestCase {
    // MARK: - URL safety / SSRF

    func testSafeURLBlocksReservedIPv4Ranges() {
        for host in [
            "100.64.0.1", "100.127.255.254",
            "192.0.0.1", "192.0.2.1", "192.88.99.1",
            "198.18.0.1", "198.19.255.254",
            "198.51.100.1", "203.0.113.1",
            "240.0.0.1", "255.255.255.255",
        ] {
            XCTAssertEqual(SafeURL.isPublicLiteralHost(host), false, host)
        }
        for host in [
            "100.63.255.255", "100.128.0.1",
            "198.20.0.1", "198.51.101.1", "203.0.114.1",
        ] {
            XCTAssertEqual(SafeURL.isPublicLiteralHost(host), true, host)
        }
    }

    func testSafeURLBlocksReservedIPv6Ranges() {
        for host in [
            "[64:ff9b::1]", "[64:ff9b:1::1]", "[100::1]",
            "[2001:db8::1]", "[2002::1]", "[2001:10::1]", "[2001:20::1]",
            "[2001::1]", "[fec0::1]", "[3fff::1]", "[::ffff:0:0:1]",
        ] {
            XCTAssertEqual(SafeURL.isPublicLiteralHost(host), false, host)
        }
        for host in ["[2606:4700:4700::1111]", "[2001:4860:4860::8888]"] {
            XCTAssertEqual(SafeURL.isPublicLiteralHost(host), true, host)
        }
    }

    func testSyntaxCheckIsNonBlockingAndDoesNotResolveDNS() async {
        let unresolved = URL(string: "https://palette-audit.invalid/x.png")!
        XCTAssertTrue(SafeURL.isSyntacticallySafeRemoteHTTPS(unresolved))
        let resolved = await SafeURL.isSafeRemoteHTTPSAsync(unresolved)
        XCTAssertFalse(resolved)

        let privateLiteral = URL(string: "https://100.64.0.1/x.png")!
        XCTAssertFalse(SafeURL.isSyntacticallySafeRemoteHTTPS(privateLiteral))
        let publicLiteral = URL(string: "https://1.1.1.1/x.png")!
        XCTAssertTrue(SafeURL.isSyntacticallySafeRemoteHTTPS(publicLiteral))
        let isPublic = await SafeURL.isSafeRemoteHTTPSAsync(publicLiteral)
        XCTAssertTrue(isPublic)

        for raw in [
            "http://example.com/x",
            "https://localhost/x",
            "https://127.1/x",
            "https://[::1]/x",
            "file:///etc/passwd",
        ] {
            let url = URL(string: raw)!
            XCTAssertFalse(SafeURL.isSyntacticallySafeRemoteHTTPS(url), raw)
            let allowed = await SafeURL.isSafeRemoteHTTPSAsync(url)
            XCTAssertFalse(allowed, raw)
        }
    }

    func testAsyncCheckHandlesCancellation() async {
        let url = URL(string: "https://palette-audit.invalid/x.png")!
        let task = Task { await SafeURL.isSafeRemoteHTTPSAsync(url) }
        task.cancel()
        let allowed = await task.value
        XCTAssertFalse(allowed)
    }

    func testRedirectGuardAsyncCallsCompletionOnce() async {
        let redirectGuard = SafeURL.RedirectGuard()
        let session = URLSession.shared
        let task = session.dataTask(with: URL(string: "https://example.com/")!)
        let response = HTTPURLResponse(
            url: URL(string: "https://example.com/")!,
            statusCode: 302,
            httpVersion: nil,
            headerFields: nil
        )!

        let decisions = AuditDecisionBox()
        let expectation = expectation(description: "redirect decided")
        redirectGuard.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: URL(string: "https://1.1.1.1/next")!)
        ) { decision in
            decisions.record(decision)
            expectation.fulfill()
        }
        await fulfillment(of: [expectation], timeout: 3)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(decisions.count, 1)
        XCTAssertEqual(decisions.value?.url, URL(string: "https://1.1.1.1/next"))

        let blocked = AuditDecisionBox()
        let blockedExpectation = self.expectation(description: "unresolvable redirect refused")
        redirectGuard.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: URL(string: "https://palette-audit.invalid/next")!)
        ) { decision in
            blocked.record(decision)
            blockedExpectation.fulfill()
        }
        await fulfillment(of: [blockedExpectation], timeout: 3)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(blocked.count, 1)
        XCTAssertNil(blocked.value)
    }

    // MARK: - Markdown

    func testAskMarkdownDepthCapStaysBounded() {
        XCTAssertEqual(AskMarkdown.maxInlineDepth, 16)
        let nestedEmphasis = String(repeating: "**~~`_", count: 40)
            + "deep"
            + String(repeating: "_`~~**", count: 40)
        XCTAssertFalse(AskMarkdown.spans(nestedEmphasis).isEmpty)

        let nestedLinks = String(repeating: "[", count: 100)
            + "label"
            + String(repeating: "](https://example.com)", count: 100)
        XCTAssertFalse(AskMarkdown.spans(nestedLinks).isEmpty)
        XCTAssertFalse(AskMarkdown.blocks(nestedLinks).isEmpty)

        let hostile = String(repeating: "*", count: 500) + String(repeating: "[", count: 500)
        XCTAssertFalse(AskMarkdown.spans(hostile).isEmpty)
        let safeImage = URL(string: "https://palette-audit.invalid/x.png")!
        // Syntax-only: an unresolvable public hostname is still accepted for
        // rendering; the image loader performs the DNS preflight.
        XCTAssertTrue(AskMarkdown.isSafeImageURL(safeImage))
    }

    // MARK: - SSE buffers

    func testAskStreamParserCapsTextAndMarksOverflow() throws {
        var parser = AskStreamParser()
        let chunk = String(repeating: "a", count: 100_000)
        for _ in 0..<30 {
            _ = parser.feed(#"data: {"choices":[{"delta":{"content":""# + chunk + #""}}]}"# + "\n")
        }
        XCTAssertTrue(parser.overflowed)
        XCTAssertLessThanOrEqual(parser.text.utf8.count, AskStreamParser.maxTextBytes)
        XCTAssertGreaterThan(parser.text.utf8.count, AskStreamParser.maxTextBytes - 100_000)
        let completion = try parser.completion(durationMs: 1)
        XCTAssertTrue(completion.answer.contains("truncated"))
        XCTAssertTrue(completion.answer.contains("response too long"))
    }

    func testAskStreamParserDropsOversizedLinesAndBuffers() {
        var parser = AskStreamParser()
        let hugeLine = "data: " + String(repeating: "x", count: AskStreamParser.maxLineBytes + 10_000)
        let dropped = parser.feed(hugeLine)
        XCTAssertTrue(dropped.isEmpty)
        XCTAssertTrue(parser.overflowed)
        XCTAssertTrue(parser.text.isEmpty)
        let recovered = parser.feed(#"data: {"choices":[{"delta":{"content":"ok"}}]}"# + "\n")
        XCTAssertEqual(recovered, ["ok"])

        var buffered = AskStreamParser()
        let chunk = String(repeating: "x", count: 100_000)
        for _ in 0..<25 { _ = buffered.feed(chunk) }
        XCTAssertTrue(buffered.overflowed)
        XCTAssertTrue(buffered.text.isEmpty)
    }

    // MARK: - HTML caps and linear scanner

    func testAskWebSearchCapsHTMLAndScansLinearly() {
        XCTAssertEqual(AskWebSearch.maxParsedHTMLBytes, 512_000)

        let afterCap = String(repeating: " ", count: AskWebSearch.maxParsedHTMLBytes + 10)
            + #"<a class="result__a" href="https://example.com/after">After</a>"#
        XCTAssertTrue(AskWebSearch.results(fromHTML: afterCap).isEmpty)

        let beforeCap = #"<a class="result__a" href="https://example.com/before">Before</a>"#
            + String(repeating: " ", count: AskWebSearch.maxParsedHTMLBytes)
        XCTAssertEqual(
            AskWebSearch.results(fromHTML: beforeCap).first?.url.absoluteString,
            "https://example.com/before"
        )

        let unclosed = "<script>" + String(repeating: "<script>", count: 100_000)
        let stripped = AskWebSearch.text(fromHTML: unclosed, limit: 50)
        XCTAssertLessThanOrEqual(stripped.count, 50)
        XCTAssertFalse(stripped.contains("<script>"))

        let titleHTML = "<title>" + String(repeating: "t", count: 100) + "</title>"
        XCTAssertEqual(AskWebSearch.title(fromHTML: titleHTML), String(repeating: "t", count: 100))
    }

    // MARK: - Image cache

    @MainActor
    func testAskImageCacheIsBoundedAndDownsamples() throws {
        let cache = AskImageCache.shared
        XCTAssertEqual(cache.cacheTotalCostLimit, AskImageCache.maxCacheBytes)
        XCTAssertEqual(cache.cacheCountLimit, AskImageCache.maxCacheCount)
        XCTAssertEqual(cache.failedCountLimit, AskImageCache.maxFailedCount)
        XCTAssertLessThanOrEqual(AskImageCache.maxCacheBytes, 32 * 1024 * 1024)
        XCTAssertLessThanOrEqual(AskImageCache.maxPixelSize, 1600)
        cache.clear()

        let wide = try XCTUnwrap(auditMakePNG(width: 2000, height: 500))
        let image = try XCTUnwrap(AskImageCache.thumbnail(from: wide))
        XCTAssertLessThanOrEqual(image.size.width, CGFloat(AskImageCache.maxPixelSize))
        XCTAssertLessThanOrEqual(image.size.height, CGFloat(AskImageCache.maxPixelSize))
        XCTAssertGreaterThan(image.size.width, 0)
        XCTAssertGreaterThan(image.size.height, 0)
        XCTAssertNil(AskImageCache.thumbnail(from: Data("not an image".utf8)))
    }

    // MARK: - AskClient preflight

    func testAskClientRejectsPrivateEndpointBeforeRequesting() async {
        let endpoint = AskEndpoint.opencodeGo
        let url = URL(string: "http://127.0.0.1:9/v1")!
        do {
            _ = try await AskClient.complete(
                endpoint: endpoint,
                model: "m",
                key: "k",
                messages: [AskMessage(role: .user, content: "hi")],
                maxTokens: 10,
                sessionID: "s",
                baseURL: url
            )
            XCTFail("a private endpoint must be rejected")
        } catch let error as AskClientError {
            guard case .malformed = error else {
                XCTFail("unexpected error \(error)")
                return
            }
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }
}

private final class AuditDecisionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var decisions: [URLRequest?] = []

    func record(_ request: URLRequest?) {
        lock.lock()
        decisions.append(request)
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return decisions.count
    }

    var value: URLRequest? {
        lock.lock()
        defer { lock.unlock() }
        return decisions.first ?? nil
    }
}

private func auditMakePNG(width: Int, height: Int) -> Data? {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: width,
        pixelsHigh: height,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }
    return bitmap.representation(using: .png, properties: [:])
}
