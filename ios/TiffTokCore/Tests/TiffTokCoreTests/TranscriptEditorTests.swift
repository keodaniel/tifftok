import XCTest
@testable import TiffTokCore

final class TranscriptDocumentTests: XCTestCase {
    /// Two turns: A says four words, a pause, B answers.
    let words: [Word] = [
        Word(start: 0.0, end: 0.4, text: "So", speaker: "S0"),
        Word(start: 0.5, end: 0.8, text: "um", speaker: "S0"),
        Word(start: 0.9, end: 1.3, text: "we", speaker: "S0"),
        Word(start: 1.4, end: 2.0, text: "planned.", speaker: "S0"),
        Word(start: 3.2, end: 3.6, text: "Did", speaker: "S1"),
        Word(start: 3.7, end: 4.0, text: "you?", speaker: "S1"),
        Word(start: 4.1, end: 4.2, text: " ", speaker: "S1"),
        Word(start: 4.3, end: 4.8, text: "Planning", speaker: "S1"),
    ]
    let pause = Cut(id: "p1", start: 2.1, end: 3.1, kind: "pause", text: nil, restored: nil)

    func names(_ s: String?) -> String? { s == "S0" ? "Wes" : (s == "S1" ? "Tiff" : nil) }

    func testLayout() {
        let doc = TranscriptDocument(words: words, pauses: [pause], speakerName: names)
        XCTAssertEqual(doc.text, "WES\nSo um we planned. 1.0s\n\nTIFF\nDid you? Planning")
        XCTAssertEqual(doc.paragraphs.count, 2)
        XCTAssertEqual(doc.tokens.count, 8)
        XCTAssertEqual(doc.tokens[4].kind, .pause)
        XCTAssertEqual(doc.tokens[4].cutId, "p1")
        XCTAssertEqual(doc.tokens[7].wordIndex, 7, "blank words are skipped but indexes stay global")
        XCTAssertEqual(doc.paragraphs[1].tokens, 5..<8)
        let ns = doc.text as NSString
        for t in doc.tokens {
            XCTAssertEqual(ns.substring(with: NSRange(location: t.location, length: t.length)), t.text)
        }
        XCTAssertEqual(ns.substring(with: NSRange(location: doc.paragraphs[1].headerLocation, length: doc.paragraphs[1].headerLength)), "TIFF")
    }

    func testNoNamesNoHeaders() {
        let doc = TranscriptDocument(words: words)
        XCTAssertEqual(doc.text, "So um we planned.\n\nDid you? Planning")
    }

    func testWindow() {
        let doc = TranscriptDocument(words: words, pauses: [pause], window: 3.0...4.0)
        XCTAssertEqual(doc.tokens.map(\.text), ["Did", "you?"])
        XCTAssertEqual(doc.tokens[0].wordIndex, 4)
    }

    func testPlayhead() {
        let doc = TranscriptDocument(words: words, pauses: [pause])
        XCTAssertEqual(doc.tokenAt(time: -1), 0)
        XCTAssertEqual(doc.tokenAt(time: 0.6), 1)
        XCTAssertEqual(doc.tokenAt(time: 2.5), 3, "during a pause the last word stays lit")
        XCTAssertEqual(doc.tokenAt(time: 99), 7)
    }

    func testCharacterMapping() {
        let doc = TranscriptDocument(words: words, pauses: [pause], speakerName: names)
        XCTAssertNil(doc.token(atCharacter: 1), "header")
        let we = doc.tokens[2]
        XCTAssertEqual(doc.token(atCharacter: we.location), 2)
        XCTAssertEqual(doc.token(atCharacter: we.location + we.length), 2, "trailing space")
        let range = doc.tokens(inCharacters: we.location + 1, length: doc.tokens[5].location - we.location)
        XCTAssertEqual(range, 2...5)
        let (loc, len) = doc.characterRange(1...2)
        XCTAssertEqual((doc.text as NSString).substring(with: NSRange(location: loc, length: len)), "um we")
        XCTAssertNil(doc.tokens(inCharacters: 0, length: 3), "only the header")
        XCTAssertEqual(doc.timeRange(1...4)?.start, 0.5)
        XCTAssertEqual(doc.timeRange(1...4)?.end, 3.1)
        XCTAssertEqual(doc.plainText(1...5), "um we planned. Did")
    }

    func testSearch() {
        let doc = TranscriptDocument(words: words, pauses: [pause])
        XCTAssertEqual(doc.search("PLANNED"), [3...3])
        XCTAssertEqual(doc.search("plan"), [3...3, 7...7])
        XCTAssertEqual(doc.search("did you"), [5...6])
        XCTAssertEqual(doc.search("  "), [])
    }
}

final class EditDecisionsTests: XCTestCase {
    let filler = Cut(id: "f1", start: 0.5, end: 0.8, kind: "filler", text: "um", restored: nil)
    let pause = Cut(id: "p1", start: 2.1, end: 3.1, kind: "pause", text: nil, restored: nil)
    var suggested: [Cut] { [filler, pause] }

    func testCutPlainWordsAddsManualCut() {
        let d = EditDecisions().cutting(start: 0.9, end: 2.0, suggested: suggested, newId: "mnew1")
        XCTAssertEqual(d.added, [ManualCut(id: "mnew1", start: 0.9, end: 2.0)])
        XCTAssertTrue(d.restored.isEmpty)
    }

    func testCutRestoredFillerOnlyUnrestores() {
        let d = EditDecisions(restored: ["f1"]).cutting(start: 0.5, end: 0.8, suggested: suggested, newId: "mx")
        XCTAssertTrue(d.restored.isEmpty)
        XCTAssertTrue(d.added.isEmpty, "the filler cut covers the selection")
    }

    func testCutMergesTouchingManualCuts() {
        let d = EditDecisions(added: [ManualCut(id: "ma1", start: 5, end: 6)])
            .cutting(start: 6, end: 7, suggested: [], newId: "mb")
        XCTAssertEqual(d.added, [ManualCut(id: "ma1", start: 5, end: 7)])
    }

    func testRestoreSplitsManualCutAndRestoresSuggested() {
        let d = EditDecisions(added: [ManualCut(id: "ma1", start: 0, end: 10)])
            .restoring(start: 0.4, end: 1.0, suggested: suggested, newId: "mb2")
        XCTAssertEqual(d.restored, ["f1"])
        XCTAssertEqual(d.added, [ManualCut(id: "ma1", start: 0, end: 0.4), ManualCut(id: "mb2", start: 1.0, end: 10)])
        let whole = d.restoring(start: 0, end: 10, suggested: suggested)
        XCTAssertTrue(whole.added.isEmpty)
        XCTAssertEqual(whole.restored, ["f1", "p1"])
    }

    func testRestoreManualKeepsTheAIsPauses() {
        // A chapter cut over 0-10 covers the AI's filler (0.5-0.8) and pause (2.1-3.1).
        let chapter = EditDecisions().cutting(start: 0, end: 10, suggested: suggested, newId: "mch")
        XCTAssertEqual(chapter.added, [ManualCut(id: "mch", start: 0, end: 10)])
        let back = chapter.restoringManual(start: 0, end: 10)
        XCTAssertTrue(back.added.isEmpty, "the whole chapter is back")
        XCTAssertTrue(back.restored.isEmpty, "the AI's filler and pause are still cut")
        let keep = back.keep(base: [[0, 10]], suggested: suggested)
        XCTAssertEqual(keep, [[0, 0.5], [0.8, 2.1], [3.1, 10]])
    }

    func testRestoreManualFromAWordToTheEndOfTheCut() {
        let chapter = EditDecisions(added: [ManualCut(id: "mch", start: 20, end: 80)])
        XCTAssertEqual(chapter.manualCut(at: 45)?.id, "mch")
        XCTAssertNil(chapter.manualCut(at: 80))
        let fromWord = chapter.restoringManual(start: 45, end: 80)
        XCTAssertEqual(fromWord.added, [ManualCut(id: "mch", start: 20, end: 45)])
    }

    func testKeep() {
        // Server keep leaves out both suggested cuts.
        let base: [[Double]] = [[0, 0.5], [0.8, 2.1], [3.1, 5]]
        XCTAssertEqual(EditDecisions().keep(base: base, suggested: suggested), base)
        let restored = EditDecisions(restored: ["p1"]).keep(base: base, suggested: suggested)
        XCTAssertEqual(restored, [[0, 0.5], [0.8, 5]])
        let manual = EditDecisions(added: [ManualCut(id: "mq1", start: 4, end: 4.5)]).keep(base: base, suggested: suggested)
        XCTAssertEqual(manual, [[0, 0.5], [0.8, 2.1], [3.1, 4], [4.5, 5]])
    }

    func testCutIndexMarks() {
        let words: [Word] = [
            Word(start: 0.0, end: 0.4, text: "So"), Word(start: 0.5, end: 0.8, text: "um"),
            Word(start: 0.9, end: 1.3, text: "we"), Word(start: 3.2, end: 3.6, text: "go"),
        ]
        let doc = TranscriptDocument(words: words, pauses: [pause])
        let d = EditDecisions(restored: ["p1"], added: [ManualCut(id: "mz1", start: 0.9, end: 1.3)])
        let idx = CutIndex(suggested: suggested, decisions: d)
        XCTAssertEqual(doc.tokens.map { idx.mark($0) }, [.kept, .cut, .cut, .restored, .kept])
        let tangents = CutIndex(cut: [[0, 0.45]], kept: [[3, 4]])
        XCTAssertEqual(tangents.mark(doc.tokens[0]), .cut)
        XCTAssertEqual(tangents.mark(doc.tokens[4]), .restored)
    }

    func testHistory() {
        var h = EditHistory<Int>()
        var state = 0
        h.record(state); state = 1
        h.record(state); state = 2
        XCTAssertTrue(h.canUndo)
        state = h.undo(from: state)!
        XCTAssertEqual(state, 1)
        state = h.undo(from: state)!
        XCTAssertEqual(state, 0)
        XCTAssertNil(h.undo(from: state))
        state = h.redo(from: state)!
        XCTAssertEqual(state, 1)
        h.record(state); state = 5
        XCTAssertFalse(h.canRedo, "a new change clears redo")
    }

    func testManualIdShape() {
        let id = ManualCut.newId()
        XCTAssertTrue(id.range(of: "^m[a-z0-9]{4,20}$", options: .regularExpression) != nil)
    }
}
