import XCTest
@testable import TiffTokCore

private struct EpisodeCase: Decodable {
    var name: String
    var keep: [[Double]]
    var words: [Word]
    var setup: Setup?
    var frameW: Int
    var frameH: Int
    var expected: [EpisodeShot]
    var warning: String?

    enum CodingKeys: String, CodingKey {
        case name, keep, words, setup, expected, warning
        case frameW = "frame_w"
        case frameH = "frame_h"
    }
}

private struct EpisodeGolden: Decodable { var cases: [EpisodeCase] }

private struct SrtCase: Decodable {
    var name: String
    var keep: [[Double]]
    var hidden: [HiddenCut]
    var words: [Word]
    var expected: String
}

private struct SrtGolden: Decodable { var cases: [SrtCase] }

private func loadGolden<T: Decodable>(_ name: String, as type: T.Type) throws -> T {
    let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
}

final class EpisodeGoldenTests: XCTestCase {
    func testPlanMatchesPython() throws {
        let golden = try loadGolden("golden_episode", as: EpisodeGolden.self)
        XCTAssertGreaterThanOrEqual(golden.cases.count, 10)
        for c in golden.cases {
            let got = EpisodePlanner.plan(keep: c.keep, words: c.words, setup: c.setup,
                                          frameWidth: c.frameW, frameHeight: c.frameH)
            XCTAssertEqual(got.count, c.expected.count, "\(c.name): shot count")
            guard got.count == c.expected.count else { continue }
            for (g, w) in zip(got, c.expected) {
                XCTAssertEqual(g.start, w.start, accuracy: 1e-6, "\(c.name) start")
                XCTAssertEqual(g.end, w.end, accuracy: 1e-6, "\(c.name) end")
                XCTAssertEqual(g.srcStart, w.srcStart, accuracy: 1e-6, "\(c.name) srcStart")
                XCTAssertEqual(g.srcEnd, w.srcEnd, accuracy: 1e-6, "\(c.name) srcEnd")
                XCTAssertEqual(g.framing, w.framing, "\(c.name) framing")
                XCTAssertEqual(g.crop, w.crop, "\(c.name) crop")
            }
            let warn = EpisodePlanner.warning(frameWidth: c.frameW, frameHeight: c.frameH)
            XCTAssertEqual(warn, c.warning, "\(c.name) warning")
        }
    }

    func testPunchAndCrop() {
        XCTAssertEqual(EpisodePlanner.punch(frameWidth: 3840), 2.0)
        XCTAssertEqual(EpisodePlanner.punch(frameWidth: 1920), 1.3)
        let crop = EpisodePlanner.closeCrop(face: [100, 100, 200, 200], frameWidth: 3840, frameHeight: 2160)
        XCTAssertEqual(crop, [0, 0, 1920, 1080])
    }

    func testNoSetupIsOneWideShot() {
        let shots = EpisodePlanner.plan(keep: [[0, 10]], words: [], setup: nil, frameWidth: 1920, frameHeight: 1080)
        XCTAssertEqual(shots.count, 1)
        XCTAssertEqual(shots[0].framing, "wide")
        XCTAssertEqual(shots[0].crop, [0, 0, 1920, 1080])
    }

    func testSrtMatchesPython() throws {
        let golden = try loadGolden("golden_srt", as: SrtGolden.self)
        XCTAssertGreaterThanOrEqual(golden.cases.count, 4)
        for c in golden.cases {
            XCTAssertEqual(Srt.make(words: c.words, keep: c.keep, hidden: c.hidden), c.expected, c.name)
        }
    }

    func testSrtTimestamp() {
        XCTAssertEqual(Srt.timestamp(3725.5), "01:02:05,500")
        XCTAssertEqual(Srt.timestamp(-1), "00:00:00,000")
    }
}
