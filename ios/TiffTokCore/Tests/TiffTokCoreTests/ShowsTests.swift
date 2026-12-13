import XCTest
@testable import TiffTokCore

final class ShowsModelTests: XCTestCase {
    private let json = """
    {"shows": [{"id": "s1", "name": "Pod", "hosts": [{"name": "Ana", "seat": "right"}, {"name": "Ben", "seat": null}],
      "brand": {"caption_font": "Inter", "caption_color": "ffeeaa", "caption_highlight": "00ff00", "caption_uppercase": false,
                "hook_title": false, "hook_font": "Inter", "hook_color": "ffffff", "hook_box": "112233", "end_text": "Bye"},
      "ai": {"model": "x"}, "clips": {"count": 5, "min_len": 20, "max_len": 60, "layout": "split"},
      "created_at": "2026-01-01", "extra": [1, 2]}], "default_id": "s1"}
    """

    func testDecodeAndHostNames() throws {
        let list = try JSONDecoder().decode(ShowList.self, from: Data(json.utf8))
        XCTAssertEqual(list.defaultId, "s1")
        let show = try XCTUnwrap(list.show(id: nil))
        XCTAssertEqual(show.id, "s1")
        XCTAssertEqual(show.hostNames, HostNames(left: "Host 1", right: "Ana"))
        XCTAssertEqual(list.show(id: "zzz")?.id, "s1")
        XCTAssertEqual(show.brand?.captionHighlight, "00ff00")
    }

    func testBrandStyle() throws {
        let list = try JSONDecoder().decode(ShowList.self, from: Data(json.utf8))
        let style = CaptionStyle(brand: list.shows[0].brand)
        XCTAssertEqual(style.fontName, "Inter")
        XCTAssertEqual(style.textHex, "#FFEEAA")
        XCTAssertEqual(style.highlightHex, "#00FF00")
        XCTAssertEqual(style.hookBoxHex, "#112233")
        XCTAssertFalse(style.uppercase)
        XCTAssertEqual(style.hookSeconds, 0)
        XCTAssertEqual(style.fontSize, CaptionStyle.standard.fontSize)
    }

    func testNilBrandKeepsDefaults() {
        XCTAssertEqual(CaptionStyle(brand: nil), CaptionStyle.standard)
        XCTAssertEqual(CaptionStyle(brand: ShowBrand()), CaptionStyle.standard)
    }

    func testSeatsBothSides() {
        let s = Show(id: "a", name: "A", hosts: [ShowHost(name: "L", seat: "left"), ShowHost(name: "R", seat: "right")])
        XCTAssertEqual(s.hostNames, HostNames(left: "L", right: "R"))
    }
}
