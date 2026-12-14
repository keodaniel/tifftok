import XCTest
@testable import TiffTokCore

final class BundleDecodingTests: XCTestCase {
    func loadBundle() throws -> EditBundle {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "bundle", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(EditBundle.self, from: Data(contentsOf: url))
    }

    func testBundleFields() throws {
        let b = try loadBundle()
        XCTAssertEqual(b.version, 1)
        XCTAssertEqual(b.episode.id, "ep1")
        XCTAssertEqual(b.transcript.count, 3)
        XCTAssertEqual(b.transcript[0], Word(start: 0.0, end: 0.31, text: "So", speaker: "SPEAKER_00"))
        XCTAssertNil(b.transcript[2].speaker)
        XCTAssertEqual(b.setup?.frame, [3840, 2160])
        XCTAssertEqual(b.setup?.hosts?.left?.box, [100, 200, 900, 900])
        XCTAssertEqual(b.setup?.voices?["SPEAKER_01"], "right")
        XCTAssertEqual(b.setup?.voiceConfidence ?? 0, 0.73, accuracy: 1e-9)
        XCTAssertEqual(b.clips[0].start, 10.0)
        XCTAssertEqual(b.clips[0].duration, 45.5, accuracy: 1e-9)
        XCTAssertEqual(b.clips[0].score, 87)
        XCTAssertEqual(b.clips[0].shots?.first?.speakers, ["left"])
        XCTAssertEqual(b.edit?.keep, [[0, 20], [30, 110]])
        XCTAssertEqual(b.edit?.cuts.first?.id, "c1a2b3c4")
        XCTAssertEqual(b.edit?.sourceDuration, 120)
        XCTAssertEqual(b.meta?.chapters?.count, 2)
        XCTAssertEqual(b.loudness?.integratedLufs, -19.2)
    }

    func testApiClipUsesStartS() throws {
        let json = #"{"id":"c1","key":"clip01","start_s":1.5,"end_s":40,"title":"T","hook":null,"score":null,"subtitle_overrides":{"3":"x"}}"#
        let clip = try JSONDecoder().decode(Clip.self, from: Data(json.utf8))
        XCTAssertEqual(clip.start, 1.5)
        XCTAssertEqual(clip.end, 40)
        XCTAssertNil(clip.hook)
        XCTAssertEqual(clip.subtitleOverrides?["3"], "x")
    }

    func testEpisodeSummary() throws {
        let json = #"{"episodes":[{"id":"e","title":"A","status":"ready","stage":null,"error":null,"created_at":"2026-01-01T00:00:00Z","clip_count":7}]}"#
        struct R: Decodable { let episodes: [EpisodeSummary] }
        let r = try JSONDecoder().decode(R.self, from: Data(json.utf8))
        XCTAssertEqual(r.episodes[0].clipCount, 7)
        XCTAssertNil(r.episodes[0].stage)
        XCTAssertFalse(r.episodes[0].sourceMissing)
    }

    func testSourceMissingDecodesWithAndWithout() throws {
        let base = #""id":"e","title":"A","status":"ready""#
        let old = try JSONDecoder().decode(Episode.self, from: Data("{\(base)}".utf8))
        XCTAssertFalse(old.sourceMissing)
        let gone = try JSONDecoder().decode(Episode.self, from: Data("{\(base),\"source_missing\":true}".utf8))
        XCTAssertTrue(gone.sourceMissing)
        let row = try JSONDecoder().decode(EpisodeSummary.self, from: Data("{\(base),\"source_missing\":true}".utf8))
        XCTAssertTrue(row.sourceMissing)
        let rowOld = try JSONDecoder().decode(EpisodeSummary.self, from: Data("{\(base)}".utf8))
        XCTAssertFalse(rowOld.sourceMissing)
    }
}

final class EditMathTests: XCTestCase {
    let keep: [[Double]] = [[0, 10], [20, 30], [40, 45]]

    func testNormaliseMergesSortsAndDropsEmpty() {
        XCTAssertEqual(EditMath.normalise([[5, 8], [0, 5], [7, 9], [12, 12], [11, 10]]), [[0, 9]])
        XCTAssertEqual(EditMath.normalise([[20, 30], [0, 10]]), [[0, 10], [20, 30]])
    }

    func testDuration() {
        XCTAssertEqual(EditMath.duration(keep), 25, accuracy: 1e-9)
    }

    func testSourceToEdited() {
        XCTAssertEqual(EditMath.sourceToEdited(5, keep: keep), 5, accuracy: 1e-9)
        XCTAssertEqual(EditMath.sourceToEdited(25, keep: keep), 15, accuracy: 1e-9)
        XCTAssertEqual(EditMath.sourceToEdited(15, keep: keep), 10, accuracy: 1e-9) // inside a cut: the join
        XCTAssertEqual(EditMath.sourceToEdited(44, keep: keep), 24, accuracy: 1e-9)
        XCTAssertEqual(EditMath.sourceToEdited(100, keep: keep), 25, accuracy: 1e-9)
    }

    func testEditedToSource() {
        XCTAssertEqual(EditMath.editedToSource(5, keep: keep), 5, accuracy: 1e-9)
        XCTAssertEqual(EditMath.editedToSource(10, keep: keep), 20, accuracy: 1e-9) // a join maps to the later piece
        XCTAssertEqual(EditMath.editedToSource(15, keep: keep), 25, accuracy: 1e-9)
        XCTAssertEqual(EditMath.editedToSource(99, keep: keep), 45, accuracy: 1e-9)
        XCTAssertEqual(EditMath.editedToSource(3, keep: []), 0)
    }

    func testRoundTripInsideKeptRanges() {
        for t in stride(from: 0.5, to: 10, by: 1.5) {
            XCTAssertEqual(EditMath.editedToSource(EditMath.sourceToEdited(t, keep: keep), keep: keep), t, accuracy: 1e-9)
        }
    }

    func testKeptAndRestored() {
        XCTAssertEqual(EditMath.kept(5, 25, keep: keep), 10, accuracy: 1e-9)
        let cut = Cut(id: "cabc", start: 10, end: 20, kind: "pause", text: nil, restored: nil)
        let k = EditMath.applyingRestored(keep: keep, cuts: [cut], restored: ["cabc"])
        XCTAssertEqual(k, [[0, 30], [40, 45]])
        XCTAssertEqual(EditMath.applyingRestored(keep: keep, cuts: [cut]), EditMath.normalise(keep))
    }
}
