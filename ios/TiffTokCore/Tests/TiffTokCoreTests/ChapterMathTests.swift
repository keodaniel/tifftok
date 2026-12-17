import XCTest
@testable import TiffTokCore

final class ChapterMathTests: XCTestCase {
    func testChaptersMoveWithACutBeforeThem() {
        // Recording 0-100 kept whole; then 10-20 is cut.
        let old: [[Double]] = [[0, 100]]
        let new: [[Double]] = [[0, 10], [20, 100]]
        XCTAssertEqual(ChapterMath.move([0, 30, 60], from: old, to: new), [0, 20, 50])
    }

    func testFirstChapterStaysAtZeroWhenTheStartIsTrimmed() {
        let old: [[Double]] = [[0, 100]]
        let new: [[Double]] = [[25, 100]]
        XCTAssertEqual(ChapterMath.move([0, 40], from: old, to: new), [0, 15])
    }

    func testPuttingACutBackMovesChaptersLater() {
        let old: [[Double]] = [[0, 10], [20, 100]]
        let new: [[Double]] = [[0, 100]]
        XCTAssertEqual(ChapterMath.move([0, 20, 50], from: old, to: new), [0, 30, 60])
    }

    func testSpanOfAMiddleChapterIsInRecordingTime() {
        // 5 s already cut at 10-15: edited 30 is source 35, edited 60 is source 65.
        let keep: [[Double]] = [[0, 10], [15, 100]]
        let span = ChapterMath.span([0, 30, 60], index: 1, keep: keep, recordingEnd: 101)
        XCTAssertEqual(span?.start, 35)
        XCTAssertEqual(span?.end, 65)
    }

    func testFirstChapterSpanStartsAtTheTopOfTheRecording() {
        let keep: [[Double]] = [[3, 100]]
        let span = ChapterMath.span([0, 20], index: 0, keep: keep, recordingEnd: 101)
        XCTAssertEqual(span?.start, 0)
        XCTAssertEqual(span?.end, 23)
    }

    func testLastChapterRunsToTheEndOfTheRecording() {
        let keep: [[Double]] = [[0, 100]]
        let span = ChapterMath.span([0, 20, 80], index: 2, keep: keep, recordingEnd: 101)
        XCTAssertEqual(span?.start, 80)
        XCTAssertEqual(span?.end, 101)
    }

    func testUnreadableTimeHasNoSpan() {
        XCTAssertNil(ChapterMath.span([0, nil], index: 1, keep: [[0, 100]], recordingEnd: 101))
    }

    func testCuttingAChapterRemovesExactlyItsStretch() {
        let keep: [[Double]] = [[0, 100]]
        let span = ChapterMath.span([0, 30, 60], index: 1, keep: keep, recordingEnd: 101)!
        let after = EditDecisions().cutting(start: span.start, end: span.end, suggested: [], newId: "mtest000001")
            .keep(base: keep, suggested: [])
        XCTAssertEqual(after, [[0, 30], [60, 100]])
        XCTAssertEqual(EditMath.duration(after), 70, accuracy: 1e-9)
    }

    func testCutChapterLabelComesBackWhenItsStretchIsKeptAgain() {
        // Chapter 2 covers recording 40-100 and was cut: nothing of it is kept, so no label.
        let cut: [[Double]] = [[0, 40], [100, 200]]
        XCTAssertNil(ChapterMath.returnTime(start: 40, end: 100, keep: cut))
        // One word put back (50-50.4): still no label.
        XCTAssertNil(ChapterMath.returnTime(start: 40, end: 100, keep: [[0, 40], [50, 50.4], [100, 200]]))
        // Undo or "Put back all": the label is back at its own time.
        XCTAssertEqual(ChapterMath.returnTime(start: 40, end: 100, keep: [[0, 200]]), 40)
        // Put back from a word at 70 to the end of the chapter: the label comes back at that word.
        XCTAssertEqual(ChapterMath.returnTime(start: 40, end: 100, keep: [[0, 40], [70, 200]]), 40)
        XCTAssertEqual(ChapterMath.returnTime(start: 40, end: 100, keep: [[0, 30], [70, 200]]), 30)
    }
}

