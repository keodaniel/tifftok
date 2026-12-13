import XCTest
@testable import TiffTokCore

final class ShowTests: XCTestCase {
    func testSettingsDecodeAndSwap() throws {
        let json = #"{"hosts": {"left": "Ana", "right": "Ben"}}"#.data(using: .utf8)!
        let s = try JSONDecoder().decode(ShowSettings.self, from: json)
        XCTAssertEqual(s.hosts, HostNames(left: "Ana", right: "Ben"))
        XCTAssertEqual(s.hosts.onScreen(swapped: false).left, "Ana")
        XCTAssertEqual(s.hosts.onScreen(swapped: true).left, "Ben")
        XCTAssertEqual(HostNames.placeholder.left, "Host 1")
    }

    func testNeedsCheck() {
        XCTAssertTrue(SetupStatus.needsCheck("needs_review"))
        XCTAssertTrue(SetupStatus.needsCheck("needs_tiff"))
        XCTAssertTrue(SetupStatus.needsCheck("proposed"))
        XCTAssertFalse(SetupStatus.needsCheck("confirmed"))
        XCTAssertFalse(SetupStatus.needsCheck(nil))
    }
}
