import XCTest
@testable import TiffTokCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Records the last request and answers with a canned status and body.
final class RecordingURLProtocol: URLProtocol {
    static var status = 200
    static var contentType = "application/json"
    static var body = Data("{}".utf8)
    static var lastMethod: String?
    static var lastPath: String?
    static var lastBody = Data()
    static var lastHeaders: [String: String] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        RecordingURLProtocol.lastMethod = request.httpMethod
        RecordingURLProtocol.lastPath = request.url?.path
        RecordingURLProtocol.lastHeaders = request.allHTTPHeaderFields ?? [:]
        RecordingURLProtocol.lastBody = Self.readBody(request)
        let url = request.url ?? URL(string: "https://example.com")!
        let resp = HTTPURLResponse(url: url, statusCode: RecordingURLProtocol.status, httpVersion: nil,
                                   headerFields: ["Content-Type": RecordingURLProtocol.contentType])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: RecordingURLProtocol.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readBody(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            out.append(buffer, count: n)
        }
        return out
    }
}

final class AccountTests: XCTestCase {
    private func client(headers: [String: String] = [:]) -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecordingURLProtocol.self]
        return APIClient(baseURL: URL(string: "https://example.com")!, session: URLSession(configuration: config)) { headers }
    }

    override func setUp() {
        RecordingURLProtocol.status = 200
        RecordingURLProtocol.contentType = "application/json"
        RecordingURLProtocol.body = Data("{}".utf8)
        RecordingURLProtocol.lastMethod = nil
        RecordingURLProtocol.lastPath = nil
        RecordingURLProtocol.lastBody = Data()
    }

    func testMeReviewer() async throws {
        RecordingURLProtocol.body = Data(#"{"role":"reviewer","read_only":true}"#.utf8)
        let me = try await client().me()
        XCTAssertEqual(me, Me(role: "reviewer", readOnly: true))
        XCTAssertEqual(RecordingURLProtocol.lastMethod, "GET")
        XCTAssertEqual(RecordingURLProtocol.lastPath, "/api/me")
    }

    func testMeEditor() async throws {
        RecordingURLProtocol.body = Data(#"{"role":"editor","read_only":false}"#.utf8)
        let me = try await client().me()
        XCTAssertFalse(me.readOnly)
        XCTAssertEqual(me.role, "editor")
    }

    func testMeOnOlderServerIsEditor() async throws {
        RecordingURLProtocol.status = 404
        RecordingURLProtocol.body = Data(#"{"error":"Not found"}"#.utf8)
        let me = try await client().me()
        XCTAssertEqual(me, Me(role: "editor", readOnly: false))
    }

    func testAccessHeadersAreSent() async throws {
        RecordingURLProtocol.body = Data(#"{"role":"reviewer","read_only":true}"#.utf8)
        _ = try await client(headers: ["CF-Access-Client-Id": "abc.access", "CF-Access-Client-Secret": "s3cret"]).me()
        XCTAssertEqual(RecordingURLProtocol.lastHeaders["CF-Access-Client-Id"], "abc.access")
        XCTAssertEqual(RecordingURLProtocol.lastHeaders["CF-Access-Client-Secret"], "s3cret")
    }

    func testAddEditTime() async throws {
        try await client().addEditTime("ep1", screen: .clipEditor, seconds: 42)
        XCTAssertEqual(RecordingURLProtocol.lastMethod, "POST")
        XCTAssertEqual(RecordingURLProtocol.lastPath, "/api/episodes/ep1/edit-time")
        let object = try JSONSerialization.jsonObject(with: RecordingURLProtocol.lastBody) as? [String: Any]
        XCTAssertEqual(object?["screen"] as? String, "clip_editor")
        XCTAssertEqual(object?["seconds"] as? Double, 42)
    }

    func testEveryScreenNameMatchesTheWorker() {
        let names = Set(EditScreen.allCases.map { $0.rawValue })
        XCTAssertEqual(names, ["script", "clips", "clip_editor", "full_episode", "export", "setup"])
    }

    func testSetCapcutMinutes() async throws {
        try await client().setCapcutMinutes("ep1", minutes: 90)
        XCTAssertEqual(RecordingURLProtocol.lastMethod, "PATCH")
        XCTAssertEqual(RecordingURLProtocol.lastPath, "/api/episodes/ep1")
        let object = try JSONSerialization.jsonObject(with: RecordingURLProtocol.lastBody) as? [String: Any]
        XCTAssertEqual(object?["capcut_minutes"] as? Int, 90)
    }

    func testReviewerWriteRefusalIsAMessageNotASignOut() async {
        RecordingURLProtocol.status = 403
        RecordingURLProtocol.body = Data(#"{"error":"This demo account can't change anything."}"#.utf8)
        do {
            try await client().setCapcutMinutes("ep1", minutes: 5)
            XCTFail("expected an error")
        } catch let error as APIError {
            XCTAssertEqual(error, .server(status: 403, message: "This demo account can't change anything."))
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testAccessForbiddenPageStillSignsOut() async {
        RecordingURLProtocol.status = 403
        RecordingURLProtocol.contentType = "text/html"
        RecordingURLProtocol.body = Data("<html>Forbidden</html>".utf8)
        do {
            _ = try await client().listEpisodes()
            XCTFail("expected an error")
        } catch let error as APIError {
            XCTAssertEqual(error, .signedOut)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testEpisodeDecodesEditTime() throws {
        let json = #"""
        {"episode": {"id": "e", "title": "T", "status": "ready",
          "edit_seconds": {"script": 600, "clips": 1200.5}, "capcut_minutes": 120}, "clips": []}
        """#
        let detail = try JSONDecoder().decode(EpisodeDetail.self, from: Data(json.utf8))
        XCTAssertEqual(detail.episode.capcutMinutes, 120)
        XCTAssertEqual(detail.episode.totalEditSeconds, 1800.5, accuracy: 0.001)
    }

    func testEpisodeWithoutEditTime() throws {
        let json = #"{"episode": {"id": "e", "title": "T", "status": "ready", "edit_seconds": null, "capcut_minutes": null}, "clips": []}"#
        let detail = try JSONDecoder().decode(EpisodeDetail.self, from: Data(json.utf8))
        XCTAssertNil(detail.episode.editSeconds)
        XCTAssertNil(detail.episode.capcutMinutes)
        XCTAssertEqual(detail.episode.totalEditSeconds, 0)
    }

    // MARK: Active time

    func testCounterCountsOnlyAfterTouchesWithinTheLimit() {
        var c = ActiveTimeCounter(idleLimit: 60)
        c.begin(now: 0)
        c.touch(now: 30)
        XCTAssertEqual(c.peek(now: 30), 30, accuracy: 0.001)
        // Idle for 5 minutes: only 60 s after the last touch count.
        c.account(now: 330)
        XCTAssertEqual(c.pending, 90, accuracy: 0.001)
        c.touch(now: 340)
        c.pause(now: 350)
        XCTAssertEqual(c.pending, 100, accuracy: 0.001)
        XCTAssertFalse(c.isRunning)
        c.account(now: 1000)
        XCTAssertEqual(c.pending, 100, accuracy: 0.001)
    }

    func testCounterTakeAndGiveBack() {
        var c = ActiveTimeCounter()
        c.begin(now: 10)
        c.touch(now: 40)
        let taken = c.take()
        XCTAssertEqual(taken, 30, accuracy: 0.001)
        XCTAssertEqual(c.pending, 0)
        c.giveBack(taken)
        XCTAssertEqual(c.pending, 30, accuracy: 0.001)
    }

    func testCounterIgnoresTouchesWhenStopped() {
        var c = ActiveTimeCounter()
        c.touch(now: 5)
        c.account(now: 50)
        XCTAssertEqual(c.pending, 0)
    }

    // MARK: Podcast helpers

    func testGainRespectsTruePeak() {
        // 3.2 dB would reach -16, but the peak only has 1.6 dB of room.
        let g = LoudnessMath.gainDb(integratedLufs: -19.2, truePeakDb: -3.1, target: -16)
        XCTAssertEqual(g ?? 0, 1.6, accuracy: 0.001)
        let quiet = LoudnessMath.gainDb(integratedLufs: -30, truePeakDb: -20, target: -16)
        XCTAssertEqual(quiet ?? 0, 14, accuracy: 0.001)
        XCTAssertNil(LoudnessMath.gainDb(integratedLufs: nil, truePeakDb: -3, target: -16))
    }

    func testChapterMarks() {
        let chapters = [
            Chapter(at: 200, title: "Later"), Chapter(at: 5, title: "Intro"),
            Chapter(at: 5.2, title: "Too close"), Chapter(at: 90, title: " "), Chapter(at: 9999, title: "Past the end"),
        ]
        let marks = PodcastChapters.marks(chapters, total: 300)
        XCTAssertEqual(marks.map { $0.title }, ["Intro", "Later", "Past the end"])
        XCTAssertEqual(marks[0].start, 0)
        XCTAssertEqual(marks[1].start, 200)
        XCTAssertLessThan(marks[2].start, 300)
    }

    func testShowNotes() {
        let marks = [ChapterMark(start: 0, title: "Intro"), ChapterMark(start: 3725, title: "Story")]
        let text = PodcastNotes.make(title: " My episode ", summary: "About things.", chapters: marks)
        XCTAssertEqual(text, "My episode\n\nAbout things.\n\n0:00 Intro\n1:02:05 Story")
        XCTAssertEqual(PodcastNotes.make(title: "", summary: "", chapters: []), "")
    }

    func testTimeSpentLine() {
        XCTAssertNil(EditTimeText.line(seconds: 59))
        XCTAssertEqual(EditTimeText.line(seconds: 60), "You've spent 1 min on this episode")
        XCTAssertEqual(EditTimeText.line(seconds: 2040), "You've spent 34 min on this episode")
        XCTAssertEqual(EditTimeText.line(seconds: 3600), "You've spent 1 h on this episode")
        XCTAssertEqual(EditTimeText.line(seconds: 3900), "You've spent 1 h 5 min on this episode")
    }

    func testShowLoudnessTarget() throws {
        let json = #"{"shows": [{"id": "s", "name": "N", "hosts": [], "loudness_target": -18}], "default_id": "s"}"#
        let list = try JSONDecoder().decode(ShowList.self, from: Data(json.utf8))
        XCTAssertEqual(list.shows[0].loudnessTarget, -18)
        let none = #"{"shows": [{"id": "s", "name": "N", "hosts": [{"name": "A", "seat": null}], "brand": {"caption_font": "Anton"}}], "default_id": null}"#
        let list2 = try JSONDecoder().decode(ShowList.self, from: Data(none.utf8))
        XCTAssertNil(list2.shows[0].loudnessTarget)
    }
}
