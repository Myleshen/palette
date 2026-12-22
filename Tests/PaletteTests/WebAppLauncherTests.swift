import XCTest
@testable import PalettePlatform

final class WebAppLauncherTests: XCTestCase {
    func testLaunchUsesBrowserNormalProfile() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/app"))

        let arguments = WebAppLauncher.arguments(url: url)

        XCTAssertEqual(arguments.filter { $0 == "--force-renderer-accessibility" }.count, 1)
        XCTAssertTrue(arguments.contains("--app=https://example.com/app"))
        XCTAssertFalse(arguments.contains { $0.hasPrefix("--user-data-dir=") })
    }
}
