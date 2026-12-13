import XCTest
@testable import TiffTokCore

private struct ShotCase: Decodable {
    var name: String
    var layout: String
    var start: Double
    var end: Double
    var voices: [String: String]
    var words: [Word]
    var expected: [Shot]
}

private struct ShotGolden: Decodable { var cases: [ShotCase] }

private struct CaptionCase: Decodable {
    var name: String
    var start: Double
    var end: Double
    var words: [Word]
    var clipWords: [Word]
    var overrides: [String: String]
    var expectedLines: [[Word]]
    var expectedOverridden: [Word]
    var expectedOverriddenLines: [[Word]]
    var maxWords: Int
    var maxChars: Int

    enum CodingKeys: String, CodingKey {
        case name, start, end, words, overrides
        case clipWords = "clip_words"
        case expectedLines = "expected_lines"
        case expectedOverridden = "expected_overridden"
        case expectedOverriddenLines = "expected_overridden_lines"
        case maxWords = "max_words"
        case maxChars = "max_chars"
    }
}

private struct CaptionGolden: Decodable { var cases: [CaptionCase] }

private func fixture<T: Decodable>(_ name: String, as type: T.Type) throws -> T {
    let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
}

private func r3(_ x: Double) -> Double {
    let scaled: Double = x * 1000.0
    return scaled.rounded() / 1000.0
}

private func assertShots(_ got: [Shot], _ want: [Shot], _ name: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(got.count, want.count, "\(name): shot count \(got) vs \(want)", file: file, line: line)
    guard got.count == want.count else { return }
    for (g, w) in zip(got, want) {
        XCTAssertEqual(r3(g.start), r3(w.start), accuracy: 1e-6, "\(name) start", file: file, line: line)
        XCTAssertEqual(r3(g.end), r3(w.end), accuracy: 1e-6, "\(name) end", file: file, line: line)
        XCTAssertEqual(g.layout, w.layout, "\(name) layout", file: file, line: line)
        XCTAssertEqual(g.speakers, w.speakers, "\(name) speakers", file: file, line: line)
    }
}

private func assertWords(_ got: [Word], _ want: [Word], _ name: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(got.count, want.count, "\(name): word count", file: file, line: line)
    guard got.count == want.count else { return }
    for (g, w) in zip(got, want) {
        XCTAssertEqual(g.text, w.text, name, file: file, line: line)
        XCTAssertEqual(g.speaker, w.speaker, name, file: file, line: line)
        XCTAssertEqual(g.start, w.start, accuracy: 1e-6, name, file: file, line: line)
        XCTAssertEqual(g.end, w.end, accuracy: 1e-6, name, file: file, line: line)
    }
}

final class GoldenShotTests: XCTestCase {
    func testPlannerMatchesPython() throws {
        let golden = try fixture("golden_shots", as: ShotGolden.self)
        XCTAssertGreaterThanOrEqual(golden.cases.count, 24)
        for c in golden.cases {
            let got = ShotPlanner.shots(for: c.words, start: c.start, end: c.end, layout: c.layout, voices: c.voices)
            assertShots(got, c.expected, c.name)
        }
    }

    func testNamedMapsLabels() {
        let words = [
            Word(start: 0, end: 1, text: "a", speaker: "SPEAKER_00"),
            Word(start: 1, end: 2, text: "b", speaker: "SPEAKER_01"),
            Word(start: 2, end: 3, text: "c", speaker: "SPEAKER_09"),
            Word(start: 3, end: 4, text: "d", speaker: nil),
        ]
        let out = ShotPlanner.named(words, voices: ["SPEAKER_00": "left", "SPEAKER_01": "right"])
        XCTAssertEqual(out.map { $0.speaker }, ["left", "right", "SPEAKER_09", nil])
        XCTAssertEqual(out.map { $0.text }, ["a", "b", "c", "d"])
    }

    func testShotAt() {
        let a = Shot(start: 0, end: 2, layout: "single", speakers: ["left"])
        let b = Shot(start: 2, end: 5, layout: "dual", speakers: ["left", "right"])
        XCTAssertEqual(ShotPlanner.shot(at: 1.0, in: [a, b]), a)
        XCTAssertEqual(ShotPlanner.shot(at: 2.0, in: [a, b]), b)
        XCTAssertEqual(ShotPlanner.shot(at: 9.0, in: [a, b]), b)
        XCTAssertNil(ShotPlanner.shot(at: 1.0, in: []))
    }
}

final class GoldenCaptionTests: XCTestCase {
    func testLinesAndOverridesMatchPython() throws {
        let golden = try fixture("golden_captions", as: CaptionGolden.self)
        XCTAssertGreaterThanOrEqual(golden.cases.count, 10)
        for c in golden.cases {
            let clip = CaptionLines.clipWords(c.words, start: c.start, end: c.end)
            assertWords(clip, c.clipWords, "\(c.name) clipWords")

            let lines = CaptionLines.lines(clip, maxWords: c.maxWords, maxChars: c.maxChars)
            XCTAssertEqual(lines.count, c.expectedLines.count, "\(c.name) line count")
            for (g, w) in zip(lines, c.expectedLines) { assertWords(g, w, "\(c.name) line") }

            let ov = CaptionLines.applyOverrides(clip, c.overrides)
            assertWords(ov, c.expectedOverridden, "\(c.name) overridden")

            let ovLines = CaptionLines.lines(ov)
            XCTAssertEqual(ovLines.count, c.expectedOverriddenLines.count, "\(c.name) overridden line count")
            for (g, w) in zip(ovLines, c.expectedOverriddenLines) { assertWords(g, w, "\(c.name) overridden line") }
        }
    }

    func testDefaultsAreFourWordsEighteenChars() {
        let words = (0..<6).map { Word(start: Double($0), end: Double($0) + 0.5, text: "ab", speaker: "left") }
        XCTAssertEqual(CaptionLines.lines(words).map { $0.count }, [4, 2])
    }

    func testClosingQuoteAfterPunctuationBreaks() {
        let w = [Word(start: 0, end: 1, text: "\"Yes!\"", speaker: "left"), Word(start: 1, end: 2, text: "no", speaker: "left")]
        XCTAssertEqual(CaptionLines.lines(w).map { $0.count }, [1, 1])
    }
}

final class ClipTrimTests: XCTestCase {
    private let words: [Word] = (0..<200).map { Word(start: Double($0), end: Double($0) + 0.8, text: "w\($0)", speaker: "left") }

    func testStartAt() throws {
        let r = try XCTUnwrap(ClipTrim.startAt(10, words: words, currentEnd: 40.0))
        XCTAssertEqual(r.start, 10.0, accuracy: 1e-9)
        XCTAssertEqual(r.end, 40.0, accuracy: 1e-9)
        XCTAssertNil(ClipTrim.startAt(38, words: words, currentEnd: 40.0))      // 2 s: too short
        XCTAssertNotNil(ClipTrim.startAt(35, words: words, currentEnd: 40.0))   // exactly 5 s
        XCTAssertNil(ClipTrim.startAt(10, words: words, currentEnd: 140.0))     // 130 s: too long
        XCTAssertNotNil(ClipTrim.startAt(20, words: words, currentEnd: 140.0))  // exactly 120 s
        XCTAssertNil(ClipTrim.startAt(-1, words: words, currentEnd: 40.0))
        XCTAssertNil(ClipTrim.startAt(500, words: words, currentEnd: 40.0))
    }

    func testEndAt() throws {
        let r = try XCTUnwrap(ClipTrim.endAt(30, words: words, currentStart: 10.0))
        XCTAssertEqual(r.start, 10.0, accuracy: 1e-9)
        XCTAssertEqual(r.end, 30.8, accuracy: 1e-9)
        XCTAssertNil(ClipTrim.endAt(11, words: words, currentStart: 10.0))
        XCTAssertNil(ClipTrim.endAt(150, words: words, currentStart: 10.0))
        XCTAssertNil(ClipTrim.endAt(500, words: words, currentStart: 10.0))
    }

    func testLimits() {
        XCTAssertEqual(ClipTrim.minLength, 5.0)
        XCTAssertEqual(ClipTrim.maxLength, 120.0)
    }

    func testStyleDefaults() {
        let s = CaptionStyle.standard
        XCTAssertEqual(s.fontName, "Anton")
        XCTAssertEqual(s.fontSize, 112)
        XCTAssertEqual(s.highlightHex, "#9B1FF2")
        XCTAssertTrue(s.uppercase)
    }
}
