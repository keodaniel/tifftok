import XCTest

/// Task 24: the one transcript editor on the full episode, the script and the clip editor.
/// Lookups here name the element type: a whole-app `.any` search walks the huge transcript text view
/// on every query, which is what made these tests run past CI's time limit.
final class EditorTests: DemoUITestCase {
    @MainActor private var transcript: XCUIElement { app.textViews["transcriptText"] }
    @MainActor private var selectionNote: XCUIElement { app.staticTexts["selectionNote"] }
    @MainActor private func editorButton(_ id: String) -> XCUIElement { app.buttons[id] }

    /// Long-presses points in the transcript until a word is selected and the action bar shows.
    @MainActor
    private func selectAWord(_ text: XCUIElement, tries: Int = 5) -> Bool {
        let all: [CGVector] = [
            CGVector(dx: 0.35, dy: 0.12), CGVector(dx: 0.5, dy: 0.2), CGVector(dx: 0.3, dy: 0.3),
            CGVector(dx: 0.6, dy: 0.4), CGVector(dx: 0.4, dy: 0.5),
        ]
        for p in all.prefix(tries) {
            text.coordinate(withNormalizedOffset: p).press(forDuration: 1.1)
            if selectionNote.waitForExistence(timeout: 3) { return true }
        }
        return false
    }

    @MainActor
    func testFullEpisodeEditor() {
        launch(noAutoplay: true)
        openEpisode("demo-done")
        XCTAssertTrue(waitFor("clipEdit", timeout: 180), "the clip feed never appeared")
        let tab = app.buttons["Full episode"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "tab missing")
        tab.tap()
        XCTAssertTrue(waitFor("openTranscriptEditor", timeout: 60), "no way into the editor")
        waitForSpinnersToStop()
        pause(1)
        shot("20-full-episode-transcript-card")
        tapScrolling("openTranscriptEditor")

        XCTAssertTrue(transcript.waitForExistence(timeout: 30), "the editor never opened")
        let totals = app.staticTexts["editorTotals"]
        XCTAssertTrue(totals.waitForExistence(timeout: 10))
        pause(2)
        shot("21-editor")

        let text = transcript
        XCTAssertTrue(selectAWord(text), "selecting a word never showed the action bar")
        pause(1)
        shot("22-editor-selection")

        // A single word is often under a second, which the m:ss total can't show, so check undo instead.
        let undo = editorButton("editorUndo")
        XCTAssertFalse(undo.isEnabled, "nothing to undo before the first change")
        let cut = editorButton("editorAction-cut")
        let change = cut.exists ? cut : editorButton("editorAction-restore")
        XCTAssertTrue(change.exists, "neither Cut nor Put back offered")
        change.tap()
        XCTAssertTrue(waitUntil(10) { undo.isEnabled }, "the change can't be undone")
        XCTAssertTrue(selectionNote.waitForNonExistence(timeout: 5), "the selection bar stayed after the change")
        pause(1)
        shot("23-editor-after-cut")
        undo.tap()
        XCTAssertTrue(waitUntil(10) { !undo.isEnabled }, "undo didn't go back to the start")
        XCTAssertTrue(editorButton("editorRedo").isEnabled, "nothing to redo after undo")
        editorButton("editorDone").tap()
    }

    @MainActor
    func testScriptEditor() {
        launch(noAutoplay: true)
        openEpisode("demo-review")
        XCTAssertTrue(waitFor("scriptBanner", timeout: 30), "the script banner is missing")
        element("scriptBanner").tap()
        XCTAssertTrue(waitFor("scriptApprove", timeout: 30), "the script review never loaded")
        tapScrolling("openScriptEditor")
        XCTAssertTrue(transcript.waitForExistence(timeout: 30), "the editor never opened")
        pause(2)
        shot("24-script-editor")
        if selectAWord(transcript) {
            pause(1)
            shot("25-script-editor-selection")
        }
        editorButton("editorDone").tap()
    }

    @MainActor
    func testClipEditorWords() {
        launch(noAutoplay: true)
        openEpisode("demo-done")
        XCTAssertTrue(waitFor("clipEdit", timeout: 180), "the clip feed never appeared")
        waitForSpinnersToStop()
        element("clipEdit").tap()
        XCTAssertTrue(waitFor("clipEditorSave", timeout: 30), "the clip editor never opened")
        let text = transcript
        var tries = 0
        while !text.isHittable && tries < 4 {
            app.swipeUp()
            tries += 1
        }
        pause(1)
        shot("26-clip-editor-words")
        // A tap selects a word here (no long press), and one word inside the clip offers Edit caption.
        XCTAssertTrue(tapAWord(text), "tapping a word never showed the action bar")
        pause(1)
        shot("27-clip-editor-selection")
        let caption = editorButton("editorAction-fix")
        if caption.exists {
            caption.tap()
            XCTAssertTrue(app.alerts["Caption for this word"].waitForExistence(timeout: 5), "Edit caption didn't open")
            shot("28-clip-editor-edit-caption")
            app.alerts.buttons["Cancel"].tap()
        }
    }

    /// Taps points in the transcript until the action bar shows (the clip editor selects a word on a tap).
    @MainActor
    private func tapAWord(_ text: XCUIElement) -> Bool {
        let points: [CGVector] = [
            CGVector(dx: 0.35, dy: 0.25), CGVector(dx: 0.5, dy: 0.4), CGVector(dx: 0.3, dy: 0.55), CGVector(dx: 0.6, dy: 0.7),
        ]
        for p in points {
            text.coordinate(withNormalizedOffset: p).tap()
            if selectionNote.waitForExistence(timeout: 3) { return true }
        }
        return false
    }
}
