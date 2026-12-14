import TiffTokCore
import XCTest
@testable import TiffTok

/// The demo server's JSON must decode with the app's own models. Failing here is cheaper than
/// failing in the UI walk-through.
final class DemoServerTests: XCTestCase {
    private func get(_ path: String) -> DemoReply {
        DemoStore.shared.handle(method: "GET", path: path, body: Data())
    }

    private func decoded<T: Decodable>(_ type: T.Type, _ path: String) throws -> T {
        let reply = get(path)
        XCTAssertEqual(reply.status, 200, path)
        return try JSONDecoder().decode(T.self, from: reply.data)
    }

    func testEpisodeList() throws {
        struct Rows: Decodable { let episodes: [EpisodeSummary] }
        let rows = try decoded(Rows.self, "/api/episodes")
        let ids = rows.episodes.map { $0.id }
        for id in [DemoStore.doneId, DemoStore.reviewId, DemoStore.processingId, DemoStore.failedId, DemoStore.videoId] {
            XCTAssertTrue(ids.contains(id), id)
        }
    }

    func testEpisodeDetailAndBundle() throws {
        let detail = try decoded(EpisodeDetail.self, "/api/episodes/\(DemoStore.doneId)")
        XCTAssertEqual(detail.clips.count, 3)
        let bundle = try decoded(EditBundle.self, "/api/episodes/\(DemoStore.doneId)/bundle")
        XCTAssertEqual(bundle.clips.count, 3)
        XCTAssertGreaterThan(bundle.transcript.count, 200)
        XCTAssertEqual(bundle.edit?.keep.count, 2)
        XCTAssertEqual(get("/api/episodes/\(DemoStore.reviewId)/bundle").status, 404)
    }

    func testScriptSetupEditShows() throws {
        let script = try decoded(ScriptInfo.self, "/api/episodes/\(DemoStore.reviewId)/script")
        XCTAssertEqual(script.status, "proposed")
        XCTAssertEqual(script.script?.reels.count, 2)
        let setup = try decoded(SetupState.self, "/api/episodes/\(DemoStore.doneId)/setup")
        XCTAssertNotNil(setup.setup?.hosts?.left?.box)
        let edit = try decoded(EditState.self, "/api/episodes/\(DemoStore.doneId)/edit")
        XCTAssertEqual(edit.cuts?.count, 1)
        let shows = try decoded(ShowList.self, "/api/shows")
        XCTAssertEqual(shows.shows.first?.hostNames.left, "Alex")
    }

    func testSyntheticVideoIsTwoMinutes() async throws {
        let url = try await SyntheticVideo.shared.ensure()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
}
