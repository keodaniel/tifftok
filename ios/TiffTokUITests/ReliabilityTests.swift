import XCTest

/// Faults: the app must show a readable message, recover when the fault is gone, and never sit
/// silent for long. Faults come from the environment (`PODCLIP_DEMO_FAULT`), so "clearing" one means relaunching.
final class ReliabilityTests: DemoUITestCase {
    @MainActor
    func testOffline() {
        launch(fault: "offline")
        XCTAssertTrue(waitFor("homeError", timeout: 10), "no message while offline")
        let text = element("homeError").label
        XCTAssertFalse(text.isEmpty)
        XCTAssertFalse(text.contains("NSURLErrorDomain"), "raw error shown: \(text)")
        shot("R1-offline")

        // Pull to refresh while still offline: the message stays and nothing crashes.
        pullToRefresh()
        pause(2)
        XCTAssertTrue(element("homeError").exists)
        XCTAssertEqual(app.state, .runningForeground)

        // The connection comes back (relaunch without the fault).
        app.terminate()
        launch()
        XCTAssertTrue(waitFor("episode.demo-done", timeout: 60), "the list did not come back")
        XCTAssertFalse(element("homeError").exists)
        shot("R2-recovered")
    }

    @MainActor
    func testServerError() {
        launch(fault: "server500")
        XCTAssertTrue(waitFor("homeError", timeout: 10), "no message after a server error")
        let text = element("homeError").label
        XCTAssertTrue(text.contains("moment"), "unexpected message: \(text)")
        // A failed load is an error state with a way forward, not the "no episodes" screen.
        XCTAssertTrue(waitFor("homeRetry", timeout: 5), "no Try again button")
        XCTAssertTrue(app.staticTexts["Couldn't load your episodes"].exists)
        XCTAssertFalse(app.staticTexts["No episodes yet"].exists, "the empty state is misleading after an error")
        shot("R12-home-error-state")
        shot("R3-server-500")
        pullToRefresh()
        pause(2)
        XCTAssertTrue(element("homeError").exists)
        element("homeRetry").tap()
        pause(1)
        XCTAssertTrue(waitFor("homeError", timeout: 10))
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Every request takes 3 s. Something must be on screen within 10 s.
    @MainActor
    func testSlowServer() {
        let start = Date()
        launch(fault: "slow")
        // Placeholder cards show at once, not a blank screen.
        let skeleton = waitFor("homeSkeleton", timeout: 5)
        shot("R13-home-skeleton")
        XCTAssertTrue(skeleton, "no placeholder cards while the list loads")
        pause(1)
        shot("R4-slow-first-second")
        let sawSomething = waitUntil(10) {
            self.element("episode.demo-done").exists || self.element("homeError").exists
                || self.element("homeSkeleton").exists
        }
        let seconds = Date().timeIntervalSince(start)
        perf("slow_server_first_content", seconds)
        shot("R5-slow-after-wait")
        XCTAssertTrue(sawSomething, "nothing but an empty screen for 10 s with a slow server")
        XCTAssertTrue(waitFor("episode.demo-done", timeout: 40), "the list never arrived")
    }

    /// An audio episode the OptiPlex has not finished yet: the bundle answers 404.
    @MainActor
    func testBundleNotReady() {
        launch()
        openEpisode("demo-review")
        XCTAssertTrue(waitFor("scriptBanner", timeout: 30))
        XCTAssertTrue(waitForText("Approve the script and your clips get made", timeout: 30), "no friendly message for a bundle that isn't ready")
        XCTAssertFalse(app.staticTexts["Your clips are on the way"].exists)
        XCTAssertFalse(element("episodeError").exists, "a not-ready bundle should not show an error")
        shot("R6-bundle-not-ready")
        app.buttons["Full episode"].tap()
        XCTAssertTrue(waitForText("Approve the script first", timeout: 15))
        shot("R7-bundle-not-ready-full")
    }

    /// Processing and failed episodes show their state, not a blank screen.
    @MainActor
    func testProcessingAndFailedEpisodes() {
        launch()
        openEpisode("demo-processing")
        XCTAssertTrue(waitFor("episodeMenu", timeout: 30))
        XCTAssertTrue(waitForText("Transcribing…", timeout: 30), "the episode doesn't say what it is doing")
        XCTAssertFalse(app.staticTexts["Waiting_Review"].exists)
        shot("R8-processing")
        goBack()
        openEpisode("demo-failed")
        XCTAssertTrue(waitFor("episodeMenu", timeout: 30))
        XCTAssertTrue(waitFor("failedRetry", timeout: 15), "a failed episode has no Try again button")
        XCTAssertTrue(element("failedDelete").exists)
        XCTAssertFalse(app.staticTexts["Your clips are on the way"].exists)
        pause(1)
        shot("R9-failed")
        shot("R14-failed-episode")
        element("failedRetry").tap()
        XCTAssertTrue(waitForText("Start over?", timeout: 10), "no confirmation before starting over")
        dialogButton("Cancel")?.tap()
    }

    /// Uploading parts fails (server 500): a friendly message and Try again. Relaunching without the
    /// fault finishes the same upload.
    @MainActor
    func testInterruptedUpload() {
        launch(fault: "uploadfail")
        XCTAssertTrue(waitFor("episode.demo-done", timeout: 90))
        XCTAssertTrue(waitUntil(180) { self.element("newEpisode").isEnabled }, "demo video never got ready")
        element("newEpisode").tap()
        XCTAssertTrue(waitFor("uploadProgress", timeout: 30), "no progress while uploading")
        XCTAssertTrue(waitFor("uploadFailed", timeout: 600), "the failed upload was never reported")
        XCTAssertTrue(element("uploadRetry").exists)
        shot("R10-upload-failed")

        // Relaunch without the fault and without wiping the saved upload: it resumes by itself.
        app.terminate()
        launch(fault: nil, reset: false)
        XCTAssertTrue(waitFor("uploadDone", timeout: 240), "the interrupted upload did not finish after relaunch")
        shot("R11-upload-resumed")
        XCTAssertTrue(waitFor("episode.demo-new-1", timeout: 60), "the resumed episode is not in the list")
    }
}
