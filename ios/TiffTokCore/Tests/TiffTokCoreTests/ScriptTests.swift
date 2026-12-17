import XCTest
@testable import TiffTokCore

final class ScriptDecodingTests: XCTestCase {
    func readScriptFixture() throws -> ScriptInfo {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "script", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(ScriptInfo.self, from: Data(contentsOf: url))
    }

    func testDecodesScript() throws {
        let info = try readScriptFixture()
        XCTAssertEqual(info.status, "proposed")
        let script = try XCTUnwrap(info.script)
        XCTAssertEqual(script.title, "Why we stopped planning")
        XCTAssertEqual(script.alternatives.count, 2)
        XCTAssertEqual(script.chapters.count, 2)
        XCTAssertEqual(script.chapters[1].at, 95.5)
        XCTAssertEqual(script.tangents.count, 2)
        XCTAssertTrue(script.tangents[0].isCut)
        XCTAssertFalse(script.tangents[1].isCut)
        XCTAssertEqual(script.reels[0].score, 88)
        XCTAssertNil(script.reels[1].score)
        XCTAssertEqual(script.reels[0].duration, 45.5, accuracy: 1e-9)
        XCTAssertTrue(script.reels[0].isMake)
        XCTAssertFalse(script.reels[1].isMake)
    }

    func testLenientDecoding() throws {
        let json = #"{"status":"writing","script":null}"#
        let info = try JSONDecoder().decode(ScriptInfo.self, from: Data(json.utf8))
        XCTAssertEqual(info.status, "writing")
        XCTAssertNil(info.script)
        let sparse = #"{"status":"proposed","script":{"tangents":[{"id":"t1"}],"reels":[]}}"#
        let s = try JSONDecoder().decode(ScriptInfo.self, from: Data(sparse.utf8))
        XCTAssertEqual(s.script?.tangents.first?.decision, "cut")
        XCTAssertEqual(s.script?.title, "")
    }

    func testDecodesTangentFlagsAndEdges() throws {
        let json = #"""
        {"status":"proposed","script":{"title":"T","tangents":[
          {"id":"t0","start":0,"end":42,"topic":"Wes's shoelace","edge":"start","flag":"pre_show","ask":false,"decision":"cut"},
          {"id":"t1","start":300,"end":330,"topic":"Lunch","flag":"side_chat","ask":true,"decision":"cut"},
          {"id":"t2","start":500,"end":520,"topic":"Gym ad","flag":"plug","ask":true,"unsure":true,"decision":"keep"},
          {"id":"t3","start":900,"end":930}],"reels":[]}}
        """#
        let t = try XCTUnwrap(try JSONDecoder().decode(ScriptInfo.self, from: Data(json.utf8)).script).tangents
        XCTAssertEqual(t[0].edge, "start")
        XCTAssertFalse(t[0].ask)
        XCTAssertEqual(t[0].label, "Before the show starts: Wes's shoelace")
        XCTAssertNil(t[0].flagText)
        XCTAssertTrue(t[1].ask)
        XCTAssertEqual(t[1].flagText, "Side chat")
        XCTAssertEqual(t[1].label, "Lunch")
        XCTAssertTrue(t[2].unsure)
        XCTAssertFalse(t[2].isCut)
        XCTAssertNil(t[3].flag)
        XCTAssertFalse(t[3].ask)
        XCTAssertNil(t[3].edge)
    }

    func testSettingDecision() throws {
        let script = try XCTUnwrap(try readScriptFixture().script)
        let changed = script.setting("t1", to: "keep").setting("r2", to: "make")
        XCTAssertEqual(changed.decision(of: "t1"), "keep")
        XCTAssertEqual(changed.decision(of: "r2"), "make")
        XCTAssertEqual(script.decision(of: "t1"), "cut")
    }

    func testParagraphsAndTangents() throws {
        let words = [
            Word(start: 9.0, end: 9.5, text: "Hi", speaker: "A"),
            Word(start: 9.5, end: 10.0, text: "there.", speaker: "A"),
            Word(start: 12.0, end: 12.5, text: "Coffee", speaker: "B"),
            Word(start: 12.5, end: 13.0, text: "time", speaker: "B"),
        ]
        let paras = ScriptText.paragraphs(from: words)
        XCTAssertEqual(paras.count, 2)
        XCTAssertEqual(paras[0].text, "Hi there.")
        let script = try XCTUnwrap(try readScriptFixture().script)
        XCTAssertNil(ScriptText.tangent(for: paras[0], in: script.tangents))
        XCTAssertEqual(ScriptText.tangent(for: paras[1], in: script.tangents)?.id, "t1")
    }
}
