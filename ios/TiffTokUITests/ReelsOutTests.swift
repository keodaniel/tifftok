import XCTest

/// Task 23: save kept Reels in one go, the post sheet, mark as posted, the Instagram view.
final class ReelsOutTests: DemoUITestCase {
    @MainActor
    func testSaveAllPostAndMarkPosted() {
        launch()
        openEpisode("demo-done")
        XCTAssertTrue(waitFor("clipEdit", timeout: 180), "the clip feed never appeared")
        waitForSpinnersToStop()

        // Keep the first Reel: the bar offers to save it.
        element("clipKeep").tap()
        XCTAssertTrue(waitFor("reelsSaveAll", timeout: 20), "Save all never appeared after keeping a Reel")
        waitForPreviewsReady()
        pause(1)
        shot("30-reels-save-bar")

        // Instagram view on the card.
        element("reelsOverlayToggle").tap()
        pause(1)
        shot("31-instagram-view")
        element("reelsOverlayToggle").tap()

        element("reelsSaveAll").tap()
        XCTAssertTrue(waitUntil(240) {
            let status = self.element("reelsSaveStatus")
            return status.exists && status.label.contains("saved to Photos")
        }, "the batch save never finished")
        shot("32-reels-saved")

        // Post sheet: ready at once, since the Reel is saved.
        element("clipPost").tap()
        XCTAssertTrue(waitFor("postToInstagram", timeout: 60), "the post sheet never opened")
        XCTAssertTrue(waitUntil(120) { self.element("postShare").isEnabled }, "the saved Reel never loaded")
        pause(2)
        shot("33-post-sheet")

        element("postMarkPosted").tap()
        XCTAssertTrue(waitUntil(10) { self.element("postMarkPosted").label.contains("Posted") },
                      "Mark as posted didn't stick")
        shot("34-marked-posted")
        element("postSheetDone").tap()
        XCTAssertTrue(waitFor("clipPostedBadge", timeout: 20), "the card never showed Posted")
        shot("35-card-posted")
    }

    @MainActor
    func testReviewerCannotMarkPosted() {
        launch(role: "reviewer")
        openEpisode("demo-done")
        XCTAssertTrue(waitFor("clipPost", timeout: 180), "the clip feed never appeared")
        element("clipPost").tap()
        XCTAssertTrue(waitFor("postMarkPosted", timeout: 60), "the post sheet never opened")
        XCTAssertTrue(waitUntil(120) { self.element("postShare").isEnabled }, "the Reel never got ready")
        element("postMarkPosted").tap()
        XCTAssertTrue(waitFor("toast", timeout: 10), "the read-only explanation never showed")
        XCTAssertFalse(element("postMarkPosted").label.contains("Posted"), "the demo account changed something")
    }
}
