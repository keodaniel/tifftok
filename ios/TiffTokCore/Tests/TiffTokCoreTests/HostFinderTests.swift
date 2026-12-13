import XCTest
@testable import TiffTokCore

/// Mirrors pipeline/tests/test_faces.py (host_anchors, host_faces, host_boxes).
final class HostFinderTests: XCTestCase {
    let W = 1920.0

    func face(_ cx: Double, y: Double = 300, w: Double = 200, h: Double = 250) -> [Double] {
        [cx - Double(Int(w) / 2), y, w, h]
    }

    func testAnchorsTwoClusters() throws {
        let frames = (0..<20).map { i in [face(500 + Double(i)), face(1400 - Double(i))] }
        let a = try XCTUnwrap(HostFinder.hostAnchors(framesBoxes: frames, width: W))
        XCTAssertLessThan(abs(a.left - 510), 15)
        XCTAssertLessThan(abs(a.right - 1390), 15)
    }

    func testAnchorsOneClusterIsNil() {
        let one = (0..<20).map { i in [face(900 + Double(i))] }
        XCTAssertNil(HostFinder.hostAnchors(framesBoxes: one, width: W))
        XCTAssertNil(HostFinder.hostAnchors(framesBoxes: [], width: W))
        XCTAssertNil(HostFinder.hostAnchors(framesBoxes: [[], []], width: W))
    }

    func testAnchorsTooCloseIsNil() {
        let frames = (0..<20).map { _ in [face(800), face(1000)] }  // 200 px < 0.2 * W
        XCTAssertNil(HostFinder.hostAnchors(framesBoxes: frames, width: W))
    }

    func testAnchorsIgnoreNoise() throws {
        var frames = (0..<20).map { _ in [face(500), face(1400)] }
        frames[3].append(face(1000))
        frames[11].append(face(150))
        let a = try XCTUnwrap(HostFinder.hostAnchors(framesBoxes: frames, width: W))
        XCTAssertLessThan(abs(a.left - 500), 5)
        XCTAssertLessThan(abs(a.right - 1400), 5)
        // a single stray detection is not a second host
        let stray = (0..<20).map { _ in [face(500)] } + [[face(1400)]]
        XCTAssertNil(HostFinder.hostAnchors(framesBoxes: stray, width: W))
    }

    func testHostFacesSeen() {
        let frames = (0..<6).map { _ in [face(500), face(1400)] } + (0..<4).map { _ in [face(500)] }
        let f = HostFinder.hostFaces(anchors: .init(left: 500, right: 1400), framesBoxes: frames, width: W)
        XCTAssertEqual(f.left.seen, 1.0)
        XCTAssertEqual(f.right.seen, 0.6, accuracy: 1e-9)
        XCTAssertEqual(f.left.face, face(500))
    }

    func testBoxesNineSixteenAndClamped() {
        let fw = 3840.0, fh = 2160.0
        let b = HostFinder.hostBoxes(anchors: .init(left: 260, right: 3750),
                                     leftFace: [100, 600, 320, 380], rightFace: [3600, 640, 300, 360],
                                     frameWidth: fw, frameHeight: fh)
        for box in [b.left, b.right] {
            let (x, y, w, h) = (box[0], box[1], box[2], box[3])
            XCTAssertGreaterThanOrEqual(x, 0)
            XCTAssertGreaterThanOrEqual(y, 0)
            XCTAssertLessThanOrEqual(Double(x + w), fw)
            XCTAssertLessThanOrEqual(Double(y + h), fh)
            XCTAssertLessThan(abs(Double(w) / Double(h) - 9.0 / 16.0), 0.01)
            XCTAssertLessThanOrEqual(Double(h), 0.8 * fh)
            XCTAssertGreaterThanOrEqual(Double(h), 0.5 * fh)
            XCTAssertEqual(x % 2, 0); XCTAssertEqual(y % 2, 0); XCTAssertEqual(w % 2, 0); XCTAssertEqual(h % 2, 0)
        }
        XCTAssertEqual(b.left[0], 0)
        XCTAssertLessThanOrEqual(Double(b.right[0] + b.right[2]), 3840)
    }

    func testBoxesCentredOnAnchorWithHeadroom() {
        let b = HostFinder.hostBoxes(anchors: .init(left: 900, right: 2900),
                                     leftFace: [800, 700, 200, 250], rightFace: nil,
                                     frameWidth: 3840, frameHeight: 2160)
        let (x, y, w) = (b.left[0], b.left[1], b.left[2])
        XCTAssertLessThanOrEqual(abs(Double(x + w / 2) - 900), 2)
        XCTAssertLessThan(y, 700)  // headroom above the face
        XCTAssertEqual(b.right[3], Int(0.8 * 2160) / 2 * 2)  // no face: default height
    }

    func testFaceOfGuessesInsideBox() {
        XCTAssertEqual(HostFinder.faceOf(box: [10, 20, 100, 200], face: [1, 2, 3, 4]), [1, 2, 3, 4])
        let g = HostFinder.faceOf(box: [10, 20, 100, 200], face: nil)
        XCTAssertEqual(g, [40, 40, 40, 60])
    }

    func testBuildSetupFoundAndDefault() {
        let frames = (0..<20).map { _ in [face(500), face(1400)] }
        let r = HostFinder.buildSetup(framesBoxes: frames, frameWidth: 1920, frameHeight: 1080)
        XCTAssertTrue(r.found)
        XCTAssertEqual(r.setup.frame, [1920, 1080])
        XCTAssertEqual(r.setup.hosts?.left?.seen, 1.0)
        XCTAssertNotNil(r.setup.hosts?.right?.face)

        let none = HostFinder.buildSetup(framesBoxes: [[], []], frameWidth: 1000, frameHeight: 500)
        XCTAssertFalse(none.found)
        XCTAssertEqual(none.setup.hosts?.left?.box, [50, 50, 400, 400])
        XCTAssertEqual(none.setup.hosts?.right?.box, [550, 50, 400, 400])
        XCTAssertNil(none.setup.hosts?.left?.face)
    }

    func testSampleTimes() {
        let t = HostFinder.sampleTimes(duration: 100, count: 40)
        XCTAssertEqual(t.count, 40)
        XCTAssertEqual(t.first ?? 0, 5, accuracy: 1e-9)
        XCTAssertEqual(t.last ?? 0, 95, accuracy: 1e-9)
    }
}

final class MouthWindowsTests: XCTestCase {
    func testPicksThirtyWindowsInsideEpisode() {
        let w = MouthWindows.pick(duration: 3600)
        XCTAssertEqual(w.count, 30)
        for (i, x) in w.enumerated() {
            XCTAssertGreaterThanOrEqual(x.start, 0)
            XCTAssertLessThanOrEqual(x.end, 3600)
            XCTAssertEqual(x.length, 8, accuracy: 1e-9)
            if i > 0 { XCTAssertGreaterThanOrEqual(x.start, w[i - 1].end - 1e-9) }
        }
    }

    func testShortEpisodes() {
        XCTAssertEqual(MouthWindows.pick(duration: 5), [MouthWindows.Window(start: 0, end: 5)])
        XCTAssertEqual(MouthWindows.pick(duration: 0), [])
        let w = MouthWindows.pick(duration: 40)
        XCTAssertEqual(w.count, 5)
        XCTAssertLessThanOrEqual(w.last?.end ?? 99, 40)
        for i in 1..<w.count { XCTAssertGreaterThanOrEqual(w[i].start, w[i - 1].end - 1e-9) }
    }

    func testEnergy() {
        XCTAssertEqual(MouthWindows.energy([0, 10, 20], [0, 20, 10]), 20.0 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(MouthWindows.energy([], []), 0)
    }
}
