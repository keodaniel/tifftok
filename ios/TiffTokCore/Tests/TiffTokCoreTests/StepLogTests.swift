import XCTest
@testable import TiffTokCore

final class StepLogTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000)

    func testBeginFinishesTheRunningStep() {
        var log = StepLog()
        log.begin("icloud", "Downloading from iCloud", at: t0)
        log.begin("audio", "Preparing audio", at: t0.addingTimeInterval(72))
        XCTAssertEqual(log.steps.map(\.outcome), [.done, .running])
        XCTAssertEqual(log.steps[0].duration(now: t0.addingTimeInterval(500)), 72)
        XCTAssertEqual(log.current?.id, "audio")
    }

    func testNoteAndFailLandOnTheRunningStep() {
        var log = StepLog()
        log.begin("audio", "Preparing audio", at: t0)
        log.note("12.4 MB")
        log.begin("upload", "Uploading", at: t0.addingTimeInterval(10))
        log.note("Part 2 of 3")
        log.fail("No connection", at: t0.addingTimeInterval(20))
        XCTAssertEqual(log.steps[0].detail, "12.4 MB")
        XCTAssertEqual(log.steps[1].outcome, .failed)
        XCTAssertEqual(log.steps[1].detail, "No connection")
        XCTAssertNil(log.current)
    }

    func testRetryReplacesTheStep() {
        var log = StepLog()
        log.begin("upload", "Uploading", at: t0)
        log.fail("No connection", at: t0.addingTimeInterval(5))
        log.begin("upload", "Uploading", at: t0.addingTimeInterval(60))
        XCTAssertEqual(log.steps.count, 1)
        XCTAssertEqual(log.steps[0].outcome, .running)
        XCTAssertNil(log.steps[0].detail)
    }

    func testFinishAndFormat() {
        var log = StepLog()
        log.begin("a", "A", at: t0)
        log.finish(at: t0.addingTimeInterval(65))
        XCTAssertEqual(log.steps[0].outcome, .done)
        XCTAssertEqual(StepLog.format(0), "0s")
        XCTAssertEqual(StepLog.format(42.9), "42s")
        XCTAssertEqual(StepLog.format(65), "1m 05s")
        XCTAssertEqual(StepLog.format(3720), "1h 02m")
        XCTAssertEqual(StepLog.megabytes(12_400_000), "12.4 MB")
    }
}
