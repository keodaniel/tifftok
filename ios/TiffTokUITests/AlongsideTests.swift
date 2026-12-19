import XCTest

/// Task 28: the full episode gets ready while the Clips tab shows, and switching tabs keeps both.
final class AlongsideTests: DemoUITestCase {
    @MainActor
    func testFullEpisodeGetsReadyWhileOnClips() {
        launch()
        openEpisode("demo-done")
        XCTAssertTrue(waitFor("clipEdit", timeout: 180), "the clip feed never appeared")
        // The full episode shows its own progress on the Clips tab while it builds, then the line goes.
        if waitFor("fullEpisodeStatus", timeout: 5) {
            shot("05c-clips-with-full-episode-status")
        }
        XCTAssertTrue(waitUntil(240) { !self.element("fullEpisodeStatus").exists },
                      "the full episode never got ready while the Clips tab showed")

        // It was built while the clips showed: no opening or building when its tab opens.
        app.buttons["Full episode"].tap()
        XCTAssertTrue(waitFor("exportEpisode", timeout: 15), "the Full episode tab didn't open")
        XCTAssertFalse(element("openingVideo").exists, "the full episode opened the video again")
        XCTAssertFalse(app.staticTexts["Building the preview"].exists, "the full episode preview wasn't ready")

        // Back on the clips, the feed is still open: no second open of the video either.
        app.buttons["Clips"].tap()
        XCTAssertTrue(waitFor("clipEdit", timeout: 15), "the clip feed didn't come back")
        XCTAssertFalse(element("openingVideo").exists, "the clips opened the video again")
    }
}
