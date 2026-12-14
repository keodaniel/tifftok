import XCTest

/// Drives every screen once in demo mode and keeps a screenshot of each (named `NN-screen-name`).
final class WalkthroughTests: DemoUITestCase {
    @MainActor
    func testHome() {
        launch()
        XCTAssertTrue(waitFor("episode.demo-done", timeout: 90), "the episode list never appeared")
        XCTAssertTrue(element("episode.demo-review").exists)
        XCTAssertTrue(element("newEpisode").exists)
        pause(1)
        shot("01-home")
    }

    @MainActor
    func testEpisodeClipsTab() {
        launch()
        openEpisode("demo-video")
        XCTAssertTrue(waitForText("The turning point", timeout: 30), "the clip cards never appeared")
        pause(1)
        shot("02-episode-clips")
    }

    @MainActor
    func testClipFeedAndEditor() {
        launch()
        openEpisode("demo-done")
        XCTAssertTrue(waitFor("clipEdit", timeout: 180), "the clip feed never appeared")
        waitForSpinnersToStop()
        pause(2)
        shot("03-clip-feed")

        element("clipKeep").tap()
        pause(1)

        element("clipEdit").tap()
        XCTAssertTrue(waitFor("clipEditorSave", timeout: 30), "the clip editor never opened")
        waitForSpinnersToStop()
        pause(2)
        shot("04-clip-editor")

        // Change the layout and save: the change goes to the server and the editor closes.
        let wide = app.buttons["Wide"]
        XCTAssertTrue(wide.waitForExistence(timeout: 10), "layout picker missing")
        wide.tap()
        XCTAssertTrue(waitUntil(10) { self.element("clipEditorSave").isEnabled }, "Save never turned on")
        element("clipEditorSave").tap()
        XCTAssertTrue(waitUntil(30) { !self.element("clipEditorSave").exists }, "the editor did not close after saving")
        // The card must get its preview back (a still frame and a spinner show while it rebuilds).
        pause(1)
        waitForPreviewsReady()
        XCTAssertFalse(app.staticTexts["Building preview"].exists, "the preview never came back after saving")
        pause(1)
        shot("04b-clip-feed-after-save")
    }

    @MainActor
    func testHomeLargeText() {
        launch(largeText: true)
        XCTAssertTrue(waitFor("episode.demo-done", timeout: 90), "the episode list never appeared")
        pause(1)
        shot("18-home-large-text")
    }

    @MainActor
    func testEpisodeLargeText() {
        launch(largeText: true)
        openEpisode("demo-review")
        XCTAssertTrue(waitFor("scriptBanner", timeout: 30), "the script banner is missing")
        pause(1)
        shot("19-episode-large-text")
    }

    @MainActor
    func testFullEpisodeTab() {
        launch()
        openEpisode("demo-done")
        XCTAssertTrue(waitFor("clipEdit", timeout: 180), "the clip feed never appeared")
        let tab = app.buttons["Full episode"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "tab missing")
        tab.tap()
        XCTAssertTrue(waitFor("exportEpisode", timeout: 240), "the full-episode preview never finished building")
        waitForSpinnersToStop()
        pause(2)
        shot("05-full-episode")
        app.swipeUp()
        pause(1)
        shot("05b-full-episode-transcript")
    }

    @MainActor
    func testScriptReview() {
        launch()
        openEpisode("demo-review")
        XCTAssertTrue(waitFor("scriptBanner", timeout: 30), "the script banner is missing")
        pause(1)
        shot("06-episode-needs-review")

        element("scriptBanner").tap()
        XCTAssertTrue(waitFor("scriptApprove", timeout: 30), "the script review never loaded")
        pause(1)
        shot("07-script-review")
        app.swipeUp()
        pause(1)
        shot("07b-script-review-transcript")

        element("scriptFeedback").tap()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10), "feedback box missing")
        editor.tap()
        editor.typeText("Cut the intro")
        shot("08-script-feedback")
        app.buttons["Send"].tap()

        // The AI "revises" for a few seconds, then the script comes back for review.
        XCTAssertTrue(waitForText("The AI is revising…", timeout: 20), "no sign that the AI is revising")
        shot("09-script-revising")
        XCTAssertTrue(waitFor("scriptApprove", timeout: 60), "the revised script never came back")
        shot("09b-script-revised")

        element("scriptApprove").tap()
        XCTAssertTrue(waitForText("Approve this script?"), "the approve confirmation never showed")
        shot("10-script-approve-dialog")
        guard let confirm = dialogButton("Approve") else { return XCTFail("no Approve button in the dialog") }
        confirm.tap()
        XCTAssertTrue(waitUntil(30) { !self.element("scriptApprove").exists }, "the review screen did not close after approving")
        pause(1)
        shot("11-after-approve")
    }

    @MainActor
    func testEpisodeMenuAndRename() {
        launch()
        openEpisode("demo-processing")
        XCTAssertTrue(waitFor("episodeMenu", timeout: 30))
        pause(1)
        element("episodeMenu").tap()
        XCTAssertTrue(app.buttons["Rename"].waitForExistence(timeout: 10))
        shot("12-episode-menu")
        app.buttons["Rename"].tap()

        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "rename box missing")
        let field = alert.textFields.firstMatch
        field.tap()
        let current = (field.value as? String) ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        field.typeText("Renamed by the UI test")
        shot("13-rename")
        alert.buttons["Save"].tap()
        XCTAssertTrue(waitForText("Renamed by the UI test", timeout: 20), "the new title never showed")
        goBack()
        XCTAssertTrue(waitForText("Renamed by the UI test", timeout: 20), "Home does not show the new title")
    }

    @MainActor
    func testDeleteEpisode() {
        launch()
        openEpisode("demo-failed")
        chooseFromEpisodeMenu("Delete")
        XCTAssertTrue(waitForText("Delete this episode?"), "delete confirmation missing")
        shot("14-delete-dialog")
        guard let confirm = dialogButton("Delete") else { return XCTFail("no Delete button in the dialog") }
        confirm.tap()
        XCTAssertTrue(waitFor("newEpisode", timeout: 20), "did not return to Home after deleting")
        XCTAssertTrue(waitUntil(20) { !self.element("episode.demo-failed").exists }, "the deleted episode is still listed")
    }

    @MainActor
    func testSpeakerSetupSheet() {
        launch()
        openEpisode("demo-done")
        XCTAssertTrue(waitFor("clipEdit", timeout: 180), "the clip feed never appeared")
        chooseFromEpisodeMenu("Check speakers")
        XCTAssertTrue(waitFor("setupConfirm", timeout: 30), "the speaker sheet never opened")
        XCTAssertTrue(waitUntil(30) { self.element("setupConfirm").isEnabled }, "the speaker setup never loaded")
        pause(3)
        shot("15-speaker-setup")
        element("setupSwap").tap()
        pause(1)
        shot("15b-speaker-setup-swapped")
        element("setupConfirm").tap()
        XCTAssertTrue(waitUntil(20) { !self.element("setupConfirm").exists }, "the sheet did not close")
    }

    @MainActor
    func testNewUploadWithProgress() {
        launch()
        XCTAssertTrue(waitFor("episode.demo-done", timeout: 90))
        XCTAssertTrue(waitUntil(180) { self.element("newEpisode").isEnabled }, "demo video never got ready")
        element("newEpisode").tap()
        XCTAssertTrue(waitFor("uploadProgress", timeout: 30), "no progress card while uploading")
        shot("16-upload-progress")
        XCTAssertTrue(waitFor("uploadDone", timeout: 600), "the upload never finished")
        shot("17-upload-done")
        XCTAssertTrue(waitFor("episode.demo-new-1", timeout: 60), "the new episode is not in the list")
    }

    // MARK: Task 19: podcast export, edit time, review account

    @MainActor
    func testPodcastExportAndCapcutQuestion() {
        launch()
        openEpisode("demo-done")
        XCTAssertTrue(waitFor("clipEdit", timeout: 180), "the clip feed never appeared")
        let tab = app.buttons["Full episode"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "tab missing")
        tab.tap()
        XCTAssertTrue(waitFor("exportPodcast", timeout: 240), "the podcast export button never appeared")
        XCTAssertTrue(waitFor("exportEpisode", timeout: 240), "the full-episode preview never finished building")
        waitForSpinnersToStop()
        pause(2)
        shot("20-podcast-export")

        tapScrolling("exportPodcast")
        XCTAssertTrue(waitFor("exportPodcastDone", timeout: 180), "the podcast export never finished")
        pause(2)
        shot("21-podcast-export-done")

        // Close the share sheet; the one question about the old way of working comes next.
        let close = app.buttons["Close"]
        if close.waitForExistence(timeout: 10) {
            close.tap()
        } else {
            app.swipeDown(velocity: .fast)
        }
        XCTAssertTrue(waitFor("capcutQuestion", timeout: 30), "the question about the old way never showed")
        pause(1)
        shot("23-capcut-question")
        let field = element("capcutMinutes")
        field.tap()
        field.typeText("90")
        element("capcutSave").tap()
        XCTAssertTrue(waitUntil(20) { !self.element("capcutQuestion").exists }, "the question did not close")
    }

    @MainActor
    func testEditTimeLine() {
        launch()
        openEpisode("demo-done")
        XCTAssertTrue(waitFor("timeSpent", timeout: 30), "the time line never appeared")
        pause(1)
        shot("22-edit-time")
    }

    @MainActor
    func testReviewCodeSignIn() {
        launch(signedOut: true)
        XCTAssertTrue(waitFor("reviewCodeLink", timeout: 30), "the sign-in screen never appeared")
        pause(1)
        shot("24-review-sign-in")
        element("reviewCodeLink").tap()
        XCTAssertTrue(waitFor("reviewCodeId", timeout: 10), "the review code sheet never opened")
        element("reviewCodeId").tap()
        element("reviewCodeId").typeText("review-id.access")
        element("reviewCodeSecret").tap()
        element("reviewCodeSecret").typeText("review-secret")
        shot("24b-review-code-sheet")
        element("reviewCodeSubmit").tap()
        XCTAssertTrue(waitFor("readOnlyPill", timeout: 60), "Home never showed the read-only pill")
        XCTAssertTrue(waitFor("episode.demo-done", timeout: 60), "the sample episode is missing")
    }

    @MainActor
    func testReviewerHome() {
        launch(role: "reviewer")
        XCTAssertTrue(waitFor("readOnlyPill", timeout: 90), "the read-only pill never appeared")
        XCTAssertTrue(waitFor("episode.demo-done", timeout: 60), "the sample episode is missing")
        XCTAssertFalse(element("episode.demo-review").exists, "the reviewer should only see the sample episode")
        pause(1)
        shot("25-reviewer-home")
        element("newEpisode").tap()
        XCTAssertTrue(waitForText("This demo account can't change anything.", timeout: 10), "the read-only explanation never showed")
        pause(1)
        shot("25b-reviewer-explanation")
    }
}
