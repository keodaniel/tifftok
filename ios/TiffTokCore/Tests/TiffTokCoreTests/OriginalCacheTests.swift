import Foundation
import XCTest
@testable import TiffTokCore

final class OriginalCacheTests: XCTestCase {
    func testBaseNameIsStableAndChangesWithAnEdit() {
        let id = "4F2A-1B/L0/001"
        let date = Date(timeIntervalSince1970: 1_765_000_000)
        let a = OriginalCache.baseName(localId: id, modified: date)
        XCTAssertEqual(a, OriginalCache.baseName(localId: id, modified: date))
        XCTAssertTrue(a.hasPrefix("original-"))
        XCTAssertEqual(a.count, "original-".count + 16)
        XCTAssertNotEqual(a, OriginalCache.baseName(localId: id, modified: date.addingTimeInterval(5)))
        XCTAssertNotEqual(a, OriginalCache.baseName(localId: "other", modified: date))
        XCTAssertFalse(a.contains("/"))
    }

    func testFnvKnownValue() {
        // FNV-1a 64 of "a" is af63dc4c8601ec8c.
        XCTAssertEqual(OriginalCache.fnv1a("a"), "af63dc4c8601ec8c")
    }

    func testKeepsNewestTwoAndDropsUnfinished() {
        let t = Date(timeIntervalSince1970: 1000)
        let files: [(name: String, modified: Date)] = [
            ("a.mov", t), ("b.mov", t.addingTimeInterval(10)), ("c.mov", t.addingTimeInterval(20)),
            ("d.mov.part", t.addingTimeInterval(30)),
        ]
        XCTAssertEqual(OriginalCache.toRemove(files), ["a.mov", "d.mov.part"])
    }

    func testProtectedFileCountsTowardKeep() {
        let t = Date(timeIntervalSince1970: 1000)
        let files: [(name: String, modified: Date)] = [
            ("a.mov", t), ("b.mov", t.addingTimeInterval(10)), ("c.mov", t.addingTimeInterval(20)),
            ("new.mov.part", t.addingTimeInterval(30)),
        ]
        XCTAssertEqual(OriginalCache.toRemove(files, protecting: "new.mov.part"), ["a.mov", "b.mov"])
    }

    func testEveryDownloadInProgressIsKept() {
        // Task 28: a second video's download must not delete the first one's unfinished file.
        let t = Date(timeIntervalSince1970: 1000)
        let files: [(name: String, modified: Date)] = [
            ("a.mov", t), ("b.mov", t.addingTimeInterval(10)),
            ("one.mov.1111aaaa.part", t.addingTimeInterval(20)),
            ("two.mov.2222bbbb.part", t.addingTimeInterval(30)),
            ("stale.mov.3333cccc.part", t.addingTimeInterval(5)),
        ]
        let protecting: Set<String> = ["one.mov.1111aaaa.part", "two.mov.2222bbbb.part"]
        XCTAssertEqual(OriginalCache.toRemove(files, protecting: protecting),
                       ["a.mov", "b.mov", "stale.mov.3333cccc.part"])
        XCTAssertEqual(OriginalCache.toRemove(files, protecting: ["one.mov.1111aaaa.part"]),
                       ["a.mov", "stale.mov.3333cccc.part", "two.mov.2222bbbb.part"])
    }

    func testPartNamesDifferPerDownloadAndAreNeverTakenForTheVideo() {
        let a = OriginalCache.partName(base: "original-1", ext: "mov", download: UUID())
        let b = OriginalCache.partName(base: "original-1", ext: "mov", download: UUID())
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(a.hasPrefix("original-1.mov."))
        XCTAssertEqual((a as NSString).pathExtension, "part")
    }

    func testRate() {
        XCTAssertEqual(OriginalCache.rate(bytes: 142_000_000, seconds: 10), "14.2 MB/s")
        XCTAssertEqual(OriginalCache.rate(bytes: 5, seconds: 0), "-")
    }
}
