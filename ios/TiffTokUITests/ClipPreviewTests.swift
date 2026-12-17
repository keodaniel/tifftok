import XCTest

/// Task 25, fix G: the clip preview pauses, scrubs, toggles sound, and waits paused after an edit.
final class ClipPreviewTests: DemoUITestCase {
    @MainActor
    func testEditorPreviewControls() {
        launch()
        openEpisode("demo-done")
        XCTAssertTrue(waitFor("clipEdit", timeout: 180), "the clip feed never appeared")
        waitForSpinnersToStop()
        element("clipEdit").tap()
        XCTAssertTrue(waitFor("clipEditorSave", timeout: 30), "the clip editor never opened")

        // The feed card under the editor sheet has the same controls, so look only in the editor's preview.
        let editorPreview = app.otherElements["clipEditorPreview"]
        let play = editorPreview.buttons["clipPreviewPlay"]
        XCTAssertTrue(play.waitForExistence(timeout: 60), "the preview controls never appeared")
        // The first preview plays by itself.
        XCTAssertTrue(waitUntil(10) { play.label == "Pause" }, "the first preview didn't play")
        play.tap()
        XCTAssertTrue(waitUntil(5) { play.label == "Play" }, "the preview didn't pause")

        let sound = editorPreview.buttons["clipPreviewSound"]
        XCTAssertEqual(sound.label, "Turn sound on")
        sound.tap()
        XCTAssertTrue(waitUntil(5) { sound.label == "Turn sound off" }, "sound didn't turn on")
        sound.tap()

        let scrub = editorPreview.sliders["clipPreviewScrub"]
        XCTAssertTrue(scrub.exists, "no scrub bar")
        scrub.adjust(toNormalizedSliderPosition: 0.5)
        XCTAssertEqual(play.label, "Play", "scrubbing while paused started playback")
        pause(1)
        shot("28-clip-preview-paused")

        // Play, then change the title: the rebuilt preview waits paused at the start.
        play.tap()
        XCTAssertTrue(waitUntil(5) { play.label == "Pause" }, "the preview didn't play again")
        let hook = element("clipHookField")
        XCTAssertTrue(hook.waitForExistence(timeout: 10), "no title field")
        hook.tap()
        hook.typeText(" now")
        XCTAssertTrue(waitUntil(30) { play.label == "Play" }, "the preview kept playing after an edit")
        shot("29-clip-preview-after-edit")
    }
}
