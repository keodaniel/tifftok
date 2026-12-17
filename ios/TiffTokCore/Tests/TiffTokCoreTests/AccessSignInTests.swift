import XCTest
@testable import TiffTokCore

final class AccessSignInTests: XCTestCase {
    let base = URL(string: "https://clips.example.com")!

    func testStateIsLongAndURLSafe() {
        let a = AccessSignIn.makeState(), b = AccessSignIn.makeState()
        XCTAssertEqual(a.count, 32)
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(a.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
    }

    func testStartURL() {
        let url = AccessSignIn.startURL(base: base, state: "abcdefghijklmnop")
        XCTAssertEqual(url.absoluteString, "https://clips.example.com/api/auth/app?state=abcdefghijklmnop")
    }

    func testTokenFromCallback() {
        let url = URL(string: "tifftok://signed-in?token=aaa.bbb.ccc&state=s123456789abcdefg")!
        XCTAssertEqual(AccessSignIn.token(from: url, expectedState: "s123456789abcdefg"), "aaa.bbb.ccc")
    }

    func testRejectsOtherAnswers() {
        let good = "s123456789abcdefg"
        for s in [
            "tifftok://signed-in?token=aaa.bbb.ccc&state=other",          // someone else's sign-in
            "tifftok://signed-in?token=aaa.bbb.ccc",                      // no state
            "tifftok://elsewhere?token=aaa.bbb.ccc&state=\(good)",        // wrong host
            "https://signed-in?token=aaa.bbb.ccc&state=\(good)",          // wrong scheme
            "tifftok://signed-in?token=notajwt&state=\(good)",            // not a JWT
            "tifftok://signed-in?state=\(good)",                          // no token
        ] {
            XCTAssertNil(AccessSignIn.token(from: URL(string: s)!, expectedState: good), s)
        }
        XCTAssertNil(AccessSignIn.token(from: URL(string: "tifftok://signed-in?token=a.b.c&state=")!, expectedState: ""))
    }
}
