import XCTest
@testable import TiffTokCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Answers every request with a canned result so the transport mapping can be tested.
final class StubURLProtocol: URLProtocol {
    static var failure: URLError.Code?
    static var status = 200
    static var body = Data("{}".utf8)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let code = StubURLProtocol.failure {
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        }
        let url = request.url ?? URL(string: "https://example.com")!
        let resp = HTTPURLResponse(url: url, statusCode: StubURLProtocol.status, httpVersion: nil,
                                   headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: StubURLProtocol.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class APIErrorTests: XCTestCase {
    private func client() -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return APIClient(baseURL: URL(string: "https://example.com")!, session: URLSession(configuration: config)) { [:] }
    }

    override func tearDown() {
        StubURLProtocol.failure = nil
        StubURLProtocol.status = 200
        StubURLProtocol.body = Data("{}".utf8)
    }

    private func failure(_ code: URLError.Code) async -> APIError? {
        StubURLProtocol.failure = code
        do {
            _ = try await client().listEpisodes()
            return nil
        } catch {
            return error as? APIError
        }
    }

    func testOfflineCodes() async {
        for code in [URLError.Code.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff] {
            let e = await failure(code)
            XCTAssertEqual(e, .offline, "\(code)")
        }
    }

    func testTimeoutAndUnreachable() async {
        let t = await failure(.timedOut)
        XCTAssertEqual(t, .timedOut)
        for code in [URLError.Code.cannotFindHost, .cannotConnectToHost] {
            let e = await failure(code)
            XCTAssertEqual(e, .unreachable, "\(code)")
        }
    }

    func testUnknownTransportErrorIsFriendly() async {
        let e = await failure(.badServerResponse)
        XCTAssertEqual(e, .unreachable)
    }

    func testMessagesHaveNoCodes() {
        for e in [APIError.offline, .timedOut, .unreachable, .badResponse, .signedOut] {
            let text = e.errorDescription ?? ""
            XCTAssertFalse(text.isEmpty)
            XCTAssertFalse(text.contains("NSURLErrorDomain"))
            XCTAssertFalse(text.contains("-1009"))
        }
        XCTAssertEqual(APIError.offline.errorDescription, "You're offline. Check your connection and try again.")
    }

    func testFriendlyMessageForRawErrors() {
        let raw = URLError(.notConnectedToInternet)
        XCTAssertEqual(friendlyMessage(for: raw), "You're offline. Check your connection and try again.")
        let other = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: nil)
        XCTAssertEqual(friendlyMessage(for: other), "Something went wrong. Try again.")
    }

    func testServerErrorKeepsItsMessage() async {
        StubURLProtocol.status = 500
        StubURLProtocol.body = Data("{\"error\":\"Server is having a moment\"}".utf8)
        do {
            _ = try await client().listEpisodes()
            XCTFail("should throw")
        } catch {
            XCTAssertEqual(error as? APIError, .server(status: 500, message: "Server is having a moment"))
        }
    }
}
