import XCTest
@testable import TiffTokCore

final class FullEpisodeActivityTests: XCTestCase {
    func testEveryLineSaysItIsTheFullEpisode() {
        let all: [FullEpisodeActivity] = [
            .opening, .downloading(percent: nil), .downloading(percent: 40), .stalled, .building,
            .exporting(percent: 30), .exportingAudio(percent: 5), .readyToShare, .failed, .ready,
        ]
        for activity in all {
            XCTAssertTrue(activity.text.hasPrefix("Full episode: "), activity.text)
            XCTAssertFalse(activity.text.contains("  "))
        }
    }

    func testDownloadShowsPercentWhenKnown() {
        XCTAssertEqual(FullEpisodeActivity.downloading(percent: 40).text, "Full episode: downloading from iCloud 40%")
        XCTAssertEqual(FullEpisodeActivity.downloading(percent: nil).text, "Full episode: downloading from iCloud")
        XCTAssertEqual(FullEpisodeActivity.downloading(percent: 40).fraction, 0.4)
        XCTAssertNil(FullEpisodeActivity.downloading(percent: nil).fraction)
    }

    func testExportFractionIsClamped() {
        XCTAssertEqual(FullEpisodeActivity.exporting(percent: 130).fraction, 1)
        XCTAssertEqual(FullEpisodeActivity.exportingAudio(percent: -3).fraction, 0)
    }

    func testBusyAndShown() {
        XCTAssertTrue(FullEpisodeActivity.building.isBusy)
        XCTAssertTrue(FullEpisodeActivity.opening.isBusy)
        XCTAssertFalse(FullEpisodeActivity.stalled.isBusy)
        XCTAssertTrue(FullEpisodeActivity.stalled.isShown)
        XCTAssertTrue(FullEpisodeActivity.failed.isShown)
        XCTAssertFalse(FullEpisodeActivity.ready.isShown)
        XCTAssertFalse(FullEpisodeActivity.ready.isBusy)
    }
}
