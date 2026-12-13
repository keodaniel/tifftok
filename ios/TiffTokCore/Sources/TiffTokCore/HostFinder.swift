import Foundation

/// Port of the pure host-finding rules in `pipeline/podclip/faces.py`
/// (`host_anchors`, `host_faces`, `host_boxes`, `face_of`) and the setup decision in `cli.cmd_setup`.
/// Boxes are `[x, y, w, h]` in display pixels; no Vision or CoreGraphics types here.
public enum HostFinder {
    /// Mouth and loudness samples per second.
    public static let rate = 5
    /// Hosts' face centres are at least this share of the frame width apart.
    public static let minApart = 0.2
    /// Face centres within this share of the width are the same host.
    public static let window = 0.06
    /// Each host must be seen in at least this share of the sampled frames.
    public static let minSeen = 0.5

    public struct Anchors: Equatable, Sendable {
        public var left: Double
        public var right: Double
        public init(left: Double, right: Double) { self.left = left; self.right = right }
    }

    public struct HostFace: Equatable, Sendable {
        public var face: [Double]?
        public var seen: Double
        public init(face: [Double]?, seen: Double) { self.face = face; self.seen = seen }
    }

    public struct Faces: Equatable, Sendable {
        public var left: HostFace
        public var right: HostFace
    }

    public struct Boxes: Equatable, Sendable {
        public var left: [Int]
        public var right: [Int]
    }

    // MARK: helpers

    static func cx(_ f: [Double]) -> Double {
        guard f.count >= 4 else { return 0 }
        return f[0] + f[2] / 2
    }

    /// Median like Python's `statistics.median` (mean of the two middle values when even).
    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted()
        let n = s.count
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
    }

    /// Python's `round` (half to even) as a Double.
    static func pyRound(_ v: Double) -> Double { v.rounded(.toNearestOrEven) }

    // MARK: pure decisions

    /// The two most common horizontal face centres, or nil.
    public static func hostAnchors(framesBoxes: [[[Double]]], width: Double) -> Anchors? {
        let n = framesBoxes.count
        let pts = framesBoxes.flatMap { $0 }.filter { $0.count >= 4 }.map { cx($0) }.sorted()
        if n == 0 || pts.isEmpty { return nil }
        let need = max(2, Int((0.15 * Double(n)).rounded(.up)))
        let win = window * width

        func densest(_ cands: [Double]) -> (Double, Int)? {
            var best: (Double, Int)?
            for c in cands {
                let near = cands.filter { abs($0 - c) <= win }
                if best == nil || near.count > (best?.1 ?? 0) {
                    best = (median(near), near.count)
                }
            }
            return best
        }

        guard let first = densest(pts), first.1 >= need else { return nil }
        let rest = pts.filter { abs($0 - first.0) >= minApart * width }
        guard !rest.isEmpty, let second = densest(rest), second.1 >= need else { return nil }
        let a = min(first.0, second.0)
        let b = max(first.0, second.0)
        return Anchors(left: a, right: b)
    }

    /// Per side the median face box near its anchor and `seen`, the share of frames with that face.
    public static func hostFaces(anchors: Anchors, framesBoxes: [[[Double]]], width: Double) -> Faces {
        func one(_ anchor: Double) -> HostFace {
            var near: [[Double]] = []
            for fs in framesBoxes {
                let hit = fs.filter { $0.count >= 4 && abs(cx($0) - anchor) <= 2 * window * width }
                if let best = hit.min(by: { abs(cx($0) - anchor) < abs(cx($1) - anchor) }) {
                    near.append(best)
                }
            }
            var face: [Double]?
            if !near.isEmpty {
                face = (0..<4).map { i in pyRound(median(near.map { $0[i] })) }
            }
            let seen = framesBoxes.isEmpty ? 0.0 : Double(near.count) / Double(framesBoxes.count)
            return HostFace(face: face, seen: seen)
        }
        return Faces(left: one(anchors.left), right: one(anchors.right))
    }

    /// Crop box per host: centred on the anchor, 9:16, tall enough for head, shoulders and headroom.
    public static func hostBoxes(anchors: Anchors, leftFace: [Double]?, rightFace: [Double]?,
                                 frameWidth fw: Double, frameHeight fh: Double) -> Boxes {
        func one(_ anchor: Double, _ face: [Double]?) -> [Int] {
            var h = 0.8 * fh
            if let face, face.count >= 4 { h = min(0.8 * fh, max(0.5 * fh, 4.5 * face[3])) }
            let w = min(h * 9 / 16, fw)
            var cy = 0.4 * fh
            if let face, face.count >= 4 { cy = face[1] + face[3] / 2 }
            let x = min(max(0.0, anchor - w / 2), fw - w)
            let y = min(max(0.0, cy - 0.35 * h), fh - h)
            func even(_ v: Double) -> Int { Int(v) / 2 * 2 }
            return [even(x), even(y), even(w), even(h)]
        }
        return Boxes(left: one(anchors.left, leftFace), right: one(anchors.right, rightFace))
    }

    /// The host's face box, or a guess inside its crop box when no face was found.
    public static func faceOf(box: [Double], face: [Double]?) -> [Double] {
        if let face, face.count >= 4 { return face }
        guard box.count >= 4 else { return [0, 0, 0, 0] }
        let x: Double = box[0] + box[2] * 0.3
        let y: Double = box[1] + box[3] * 0.1
        let w: Double = box[2] * 0.4
        let h: Double = box[3] * 0.3
        return [x, y, w, h]
    }

    /// Seat boxes used when Vision cannot find both hosts (fractions 0.05,0.1,0.4,0.8 and 0.55,0.1,0.4,0.8).
    public static func defaultBoxes(frameWidth fw: Double, frameHeight fh: Double) -> Boxes {
        func px(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> [Int] {
            func r(_ v: Double) -> Int { Int(v.rounded()) }
            let left: Int = r(x * fw)
            let top: Int = r(y * fh)
            let width: Int = r(w * fw)
            let height: Int = r(h * fh)
            return [left, top, width, height]
        }
        return Boxes(left: px(0.05, 0.1, 0.4, 0.8), right: px(0.55, 0.1, 0.4, 0.8))
    }

    /// The `setup` sent with a new episode. `found` is true when both hosts were seen in at least half the frames.
    public struct Result: Equatable, Sendable {
        public var setup: Setup
        public var found: Bool
    }

    public static func buildSetup(framesBoxes: [[[Double]]], frameWidth fw: Double, frameHeight fh: Double) -> Result {
        func asDoubles(_ b: [Int]) -> [Double] { b.map { Double($0) } }
        if let anchors = hostAnchors(framesBoxes: framesBoxes, width: fw) {
            let fs = hostFaces(anchors: anchors, framesBoxes: framesBoxes, width: fw)
            if fs.left.seen >= minSeen && fs.right.seen >= minSeen {
                let boxes = hostBoxes(anchors: anchors, leftFace: fs.left.face, rightFace: fs.right.face,
                                      frameWidth: fw, frameHeight: fh)
                let hosts = Hosts(
                    left: HostSetup(box: asDoubles(boxes.left), face: fs.left.face, seen: (fs.left.seen * 1000).rounded() / 1000),
                    right: HostSetup(box: asDoubles(boxes.right), face: fs.right.face, seen: (fs.right.seen * 1000).rounded() / 1000))
                return Result(setup: Setup(frame: [fw, fh], hosts: hosts), found: true)
            }
        }
        let d = defaultBoxes(frameWidth: fw, frameHeight: fh)
        let hosts = Hosts(left: HostSetup(box: asDoubles(d.left), face: nil, seen: 0),
                          right: HostSetup(box: asDoubles(d.right), face: nil, seen: 0))
        return Result(setup: Setup(frame: [fw, fh], hosts: hosts), found: false)
    }

    /// Times (seconds) of the frames to scan: `count` points from 5% to 95% of the duration.
    public static func sampleTimes(duration: Double, count: Int = 40) -> [Double] {
        let n = max(2, count)
        let last = Double(n - 1)
        var out: [Double] = []
        for i in 0..<n {
            let share: Double = 0.05 + 0.9 * Double(i) / last
            let t: Double = duration * share
            out.append((t * 100).rounded() / 100)
        }
        return out
    }

    /// The sampled time at which both hosts' faces were found, nearest the middle, else nil.
    public static func bothSeenAt(times: [Double], framesBoxes: [[[Double]]], anchors: Anchors, width: Double) -> Double? {
        var ok: [Double] = []
        for (i, t) in times.enumerated() where i < framesBoxes.count {
            let fs = framesBoxes[i]
            let both = [anchors.left, anchors.right].allSatisfy { a in
                fs.contains { $0.count >= 4 && abs(cx($0) - a) <= 2 * window * width }
            }
            if both { ok.append(t) }
        }
        guard let first = times.first, let last = times.last else { return nil }
        let mid = (first + last) / 2
        return ok.min(by: { abs($0 - mid) < abs($1 - mid) })
    }
}
