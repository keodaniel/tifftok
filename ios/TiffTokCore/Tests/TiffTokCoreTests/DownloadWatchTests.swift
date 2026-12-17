import XCTest
@testable import TiffTokCore

final class DownloadWatchTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000)

    func testNoProgressStallsAfterTheLimit() {
        let w = DownloadWatch(stallAfter: 30, start: t0)
        XCTAssertFalse(w.isStalled(at: t0.addingTimeInterval(29)))
        XCTAssertTrue(w.isStalled(at: t0.addingTimeInterval(30)))
        XCTAssertNil(w.percent)
    }

    func testProgressResetsTheClock() {
        var w = DownloadWatch(stallAfter: 30, start: t0)
        XCTAssertTrue(w.report(0.25, at: t0.addingTimeInterval(20)))
        XCTAssertFalse(w.isStalled(at: t0.addingTimeInterval(45)))
        XCTAssertTrue(w.isStalled(at: t0.addingTimeInterval(50)))
        XCTAssertEqual(w.percent, 25)
    }

    func testRepeatedOrBackwardProgressDoesNotCount() {
        var w = DownloadWatch(stallAfter: 30, start: t0)
        w.report(0.5, at: t0.addingTimeInterval(1))
        XCTAssertFalse(w.report(0.5, at: t0.addingTimeInterval(20)))
        XCTAssertFalse(w.report(0.4, at: t0.addingTimeInterval(25)))
        XCTAssertTrue(w.isStalled(at: t0.addingTimeInterval(31)))
        XCTAssertEqual(w.percent, 50)
    }

    func testValuesAreClamped() {
        var w = DownloadWatch(start: t0)
        w.report(1.7, at: t0)
        XCTAssertEqual(w.percent, 100)
        var v = DownloadWatch(start: t0)
        v.report(-1, at: t0)
        XCTAssertEqual(v.percent, 0)
    }
}
