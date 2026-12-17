import CoreGraphics
import CoreImage
import TiffTokCore
import XCTest
@testable import TiffTok

/// Task 25: the caption line and the hook title sit in the middle of the 1080 px frame,
/// not in the middle of the uneven Reels safe zone.
final class CaptionCentringTests: XCTestCase {
    private let frameWidth = 1080.0

    /// Left and right edges of the drawn pixels (alpha above a small threshold).
    private func inkBounds(_ image: CIImage) throws -> (minX: Int, maxX: Int) {
        let extent = image.extent.integral
        let cg = try XCTUnwrap(CIContext().createCGImage(image, from: extent))
        let width = cg.width
        let height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        var minX = width
        var maxX = -1
        for y in 0..<height {
            for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 24 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
            }
        }
        XCTAssertGreaterThan(maxX, minX, "nothing was drawn")
        // Shift by the image's own left edge so positions are in frame pixels.
        let offset = Int(extent.minX)
        return (minX + offset, maxX + offset)
    }

    private func assertCentred(_ image: CIImage?, _ name: String) throws {
        let (minX, maxX) = try inkBounds(try XCTUnwrap(image, "\(name) did not render"))
        let middle = Double(minX + maxX) / 2
        XCTAssertEqual(middle, frameWidth / 2, accuracy: 8, "\(name) middle is \(middle)")
        // Stays clear of the right-hand Reels buttons (17% of the width).
        XCTAssertLessThanOrEqual(Double(maxX), frameWidth * 0.83, "\(name) runs under the right-hand buttons")
    }

    func testCaptionLineIsCentredOnTheFrame() throws {
        let renderer = CaptionRenderer(style: .standard)
        let words = ["this", "is", "a", "caption", "line"].enumerated().map { i, text in
            Word(start: Double(i), end: Double(i) + 0.5, text: text)
        }
        try assertCentred(renderer.lineImage(words: words, lineIndex: 0, highlight: -1), "caption line")
    }

    func testLongCaptionLineStaysCentredAndInside() throws {
        let renderer = CaptionRenderer(style: .standard)
        let words = "the longest caption line anybody could ever possibly say out loud".split(separator: " ")
            .enumerated().map { i, text in Word(start: Double(i), end: Double(i) + 0.5, text: String(text)) }
        try assertCentred(renderer.lineImage(words: words, lineIndex: 1, highlight: 2), "long caption line")
    }

    func testHookTitleIsCentredOnTheFrame() throws {
        let renderer = CaptionRenderer(style: .standard)
        try assertCentred(renderer.hookImage(text: "Why we stopped counting macros"), "hook title")
    }
}
