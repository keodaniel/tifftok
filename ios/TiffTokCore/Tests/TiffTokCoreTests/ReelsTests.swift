import XCTest
@testable import TiffTokCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class ReelsTests: XCTestCase {
    // MARK: Export plan

    private func reel(_ id: String, _ decision: String?, _ fp: String) -> ReelCandidate {
        ReelCandidate(id: id, decision: decision, fingerprint: fp)
    }

    func testPendingIsKeptAndNewOrEdited() {
        let reels = [
            reel("a", "approved", "1"),   // never saved
            reel("b", "approved", "2"),   // saved, unchanged
            reel("c", "approved", "3b"),  // saved, edited since
            reel("d", "rejected", "4"),   // skipped
            reel("e", nil, "5"),          // undecided
        ]
        let saved = ["b": "2", "c": "3", "d": "x"]
        XCTAssertEqual(ReelExportPlan.pending(reels, saved: saved), ["a", "c"])
        XCTAssertEqual(ReelExportPlan.upToDate(reels, saved: saved), ["b"])
    }

    func testPendingKeepsFeedOrder() {
        let reels = [reel("z", "approved", "1"), reel("a", "approved", "1"), reel("m", "approved", "1")]
        XCTAssertEqual(ReelExportPlan.pending(reels, saved: [:]), ["z", "a", "m"])
    }

    func testFingerprintIsStableAndSensitive() {
        let base = ReelExportPlan.fingerprint(start: 10, end: 40, layout: "split", hook: "Hi",
                                              overrides: ["2": "x", "1": "y"], caption: "c")
        let same = ReelExportPlan.fingerprint(start: 10, end: 40, layout: "split", hook: "Hi",
                                              overrides: ["1": "y", "2": "x"], caption: "c")
        XCTAssertEqual(base, same)
        XCTAssertNotEqual(base, ReelExportPlan.fingerprint(start: 10, end: 41, layout: "split", hook: "Hi",
                                                           overrides: ["1": "y", "2": "x"], caption: "c"))
        XCTAssertNotEqual(base, ReelExportPlan.fingerprint(start: 10, end: 40, layout: "wide", hook: "Hi",
                                                           overrides: ["1": "y", "2": "x"], caption: "c"))
        XCTAssertNotEqual(base, ReelExportPlan.fingerprint(start: 10, end: 40, layout: "split", hook: "Hi",
                                                           overrides: ["1": "y", "2": "z"], caption: "c"))
        XCTAssertNotEqual(base, ReelExportPlan.fingerprint(start: 10, end: 40, layout: "split", hook: "Hi",
                                                           overrides: ["1": "y", "2": "x"], caption: "d"))
        XCTAssertNotEqual(base, ReelExportPlan.fingerprint(start: 10, end: 40, layout: "split", hook: "Hi",
                                                           overrides: ["1": "y", "2": "x"], caption: "c", style: "b"))
    }

    // MARK: Post route

    func testReelsComposerWhenEverythingFits() {
        let r = ReelPostRoute.decide(duration: 45, fileBytes: 20_000_000, metaAppId: "123",
                                     canOpenReels: true, canOpenInstagram: true)
        XCTAssertEqual(r, .instagramReels)
    }

    func testLibraryWithoutAppId() {
        XCTAssertEqual(ReelPostRoute.decide(duration: 45, fileBytes: 20_000_000, metaAppId: nil,
                                            canOpenReels: true, canOpenInstagram: true), .instagramLibrary)
        XCTAssertEqual(ReelPostRoute.decide(duration: 45, fileBytes: 20_000_000, metaAppId: "  ",
                                            canOpenReels: true, canOpenInstagram: true), .instagramLibrary)
    }

    func testLibraryWhenTooLongTooShortOrTooBig() {
        XCTAssertEqual(ReelPostRoute.decide(duration: 75, fileBytes: 20_000_000, metaAppId: "1",
                                            canOpenReels: true, canOpenInstagram: true), .instagramLibrary)
        XCTAssertEqual(ReelPostRoute.decide(duration: 2, fileBytes: 1_000_000, metaAppId: "1",
                                            canOpenReels: true, canOpenInstagram: true), .instagramLibrary)
        XCTAssertEqual(ReelPostRoute.decide(duration: 50, fileBytes: 60 * 1024 * 1024, metaAppId: "1",
                                            canOpenReels: true, canOpenInstagram: true), .instagramLibrary)
        XCTAssertEqual(ReelPostRoute.decide(duration: 60, fileBytes: 1, metaAppId: "1",
                                            canOpenReels: true, canOpenInstagram: true), .instagramReels)
    }

    func testShareSheetWithoutInstagram() {
        XCTAssertEqual(ReelPostRoute.decide(duration: 45, fileBytes: 1_000, metaAppId: "1",
                                            canOpenReels: false, canOpenInstagram: false), .shareSheet)
    }

    func testExplanationsMentionWhatHappens() {
        XCTAssertTrue(ReelPostRoute.explanation(.instagramLibrary, duration: 80).contains("60 seconds"))
        XCTAssertFalse(ReelPostRoute.explanation(.instagramLibrary, duration: 40).contains("60 seconds"))
        XCTAssertTrue(ReelPostRoute.explanation(.shareSheet, duration: 40).contains("share sheet"))
    }

    // MARK: Safe zone

    func testSafeRect() {
        let r = ReelsSafeZone.safeRect(width: 1080, height: 1920)
        XCTAssertEqual(r.x, 64.8, accuracy: 0.001)
        XCTAssertEqual(r.y, 249.6, accuracy: 0.001)
        XCTAssertEqual(r.width, 1080 * 0.77, accuracy: 0.001)
        XCTAssertEqual(r.height, 1920 * 0.65, accuracy: 0.001)
    }

    func testIsSafe() {
        XCTAssertTrue(ReelsSafeZone.isSafe(x: 0.1, y: 0.2, width: 0.5, height: 0.3))
        XCTAssertTrue(ReelsSafeZone.isSafe(x: 0.06, y: 0.13, width: 0.77, height: 0.65))
        XCTAssertFalse(ReelsSafeZone.isSafe(x: 0.1, y: 0.7, width: 0.5, height: 0.2))   // under the caption
        XCTAssertFalse(ReelsSafeZone.isSafe(x: 0.5, y: 0.3, width: 0.45, height: 0.1))  // under the buttons
        XCTAssertFalse(ReelsSafeZone.isSafe(x: 0.1, y: 0.05, width: 0.5, height: 0.1))  // under the header
    }

    // MARK: Posted

    func testClipDecodesPostedAt() throws {
        let json = #"{"id":"c1","start_s":1,"end_s":2,"title":"t","posted_at":"2026-12-14T10:00:00Z"}"#
        let clip = try JSONDecoder().decode(Clip.self, from: Data(json.utf8))
        XCTAssertEqual(clip.postedAt, "2026-12-14T10:00:00Z")
        let none = try JSONDecoder().decode(Clip.self, from: Data(#"{"id":"c1","start":1,"end":2}"#.utf8))
        XCTAssertNil(none.postedAt)
    }

    func testMarkPostedSendsPostAndDelete() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecordingURLProtocol.self]
        let client = APIClient(baseURL: URL(string: "https://example.com")!, session: URLSession(configuration: config)) { [:] }
        RecordingURLProtocol.status = 200
        RecordingURLProtocol.body = Data("{}".utf8)

        try await client.markPosted(clipId: "c9", postedAt: "2026-12-14T10:00:00Z")
        XCTAssertEqual(RecordingURLProtocol.lastMethod, "POST")
        XCTAssertEqual(RecordingURLProtocol.lastPath, "/api/clips/c9/posted")
        let body = try JSONSerialization.jsonObject(with: RecordingURLProtocol.lastBody) as? [String: String]
        XCTAssertEqual(body?["posted_at"], "2026-12-14T10:00:00Z")

        try await client.markPosted(clipId: "c9", postedAt: nil)
        XCTAssertEqual(RecordingURLProtocol.lastMethod, "DELETE")
        XCTAssertEqual(RecordingURLProtocol.lastPath, "/api/clips/c9/posted")
    }
}
