import Foundation

// Port of pipeline/podclip/episode.py `plan` (task 07, task 16). The golden tests
// (ios/tools/make_golden.py -> golden_episode.json) compare it with the Python.

/// One shot on the edited timeline. `srcStart`/`srcEnd` is the matching range of the original file.
public struct EpisodeShot: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var srcStart: Double
    public var srcEnd: Double
    /// `wide` (whole frame) or `close_<side>` (a 16:9 punch-in on that host's face).
    public var framing: String
    /// [x, y, w, h] in source pixels.
    public var crop: [Int]

    public init(start: Double, end: Double, srcStart: Double, srcEnd: Double, framing: String, crop: [Int]) {
        self.start = start; self.end = end; self.srcStart = srcStart; self.srcEnd = srcEnd
        self.framing = framing; self.crop = crop
    }

    enum CodingKeys: String, CodingKey {
        case start, end, framing, crop
        case srcStart = "src_start"
        case srcEnd = "src_end"
    }
}

/// Source <-> edited time for a list of keep ranges (port of edit.Timeline).
struct EpisodeTimeline {
    let keep: [[Double]]
    let starts: [Double]
    let offsets: [Double]
    let duration: Double

    init(keep input: [[Double]]) {
        let k: [[Double]] = EditMath.normalise(input)
        keep = k
        starts = k.map { $0[0] }
        var offs: [Double] = []
        var t = 0.0
        for r in k {
            offs.append(t)
            t += r[1] - r[0]
        }
        offsets = offs
        duration = t
    }

    /// Python bisect_right.
    static func bisectRight(_ a: [Double], _ x: Double) -> Int {
        var lo = 0
        var hi = a.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if x < a[mid] { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    func toEdited(_ t: Double) -> Double {
        let i = EpisodeTimeline.bisectRight(starts, t) - 1
        if i < 0 { return 0 }
        let s: Double = keep[i][0]
        let e: Double = keep[i][1]
        let inside: Double = min(t, e) - s
        return offsets[i] + inside
    }

    func toSource(_ t: Double) -> Double {
        if keep.isEmpty { return 0 }
        let i = max(0, EpisodeTimeline.bisectRight(offsets, t) - 1)
        let s: Double = keep[i][0]
        let e: Double = keep[i][1]
        let pos: Double = s + t - offsets[i]
        return min(e, pos)
    }

    func pieceIndex(_ t: Double) -> Int? {
        let i = EpisodeTimeline.bisectRight(starts, t) - 1
        if i >= 0 && t <= keep[i][1] { return i }
        return nil
    }
}

public enum EpisodePlanner {
    public static let outWidth = 1920
    public static let outHeight = 1080
    /// After a speaker change stay wide this long before closing in.
    public static let hold: Double = 1.5
    /// A close-up never lasts longer than this.
    public static let maxClose: Double = 20.0
    static let unknown = "?"

    /// Punch-in factor: 2x from 4K (never upscaled); 1.3x otherwise.
    public static func punch(frameWidth: Int) -> Double {
        let half: Double = Double(frameWidth) / 2.0
        return half >= Double(outWidth) ? 2.0 : 1.3
    }

    /// A message when close-ups have to be upscaled (source narrower than 1920 px after the punch-in).
    public static func warning(frameWidth: Int, frameHeight: Int) -> String? {
        let p: Double = punch(frameWidth: frameWidth)
        let narrowed: Double = Double(frameWidth) / p
        if narrowed < Double(outWidth - 1) {
            let pText: String = p == p.rounded() ? String(Int(p)) : String(p)
            return "Source is \(frameWidth)x\(frameHeight): close-ups are a \(pText)x punch-in scaled up to "
                + "\(outWidth)x\(outHeight), so they look softer. Shoot in 4K for sharp close-ups."
        }
        return nil
    }

    /// Python `int(v) // 2 * 2`.
    static func even(_ v: Double) -> Int {
        let n: Int = Int(v)
        let half: Int = Int((Double(n) / 2.0).rounded(.down))
        return half * 2
    }

    /// 16:9 crop `frameWidth / punch` wide centred on the face centre, kept inside the frame.
    static func closeCrop(face: [Double], frameWidth: Int, frameHeight: Int) -> [Int] {
        let fw: Double = Double(frameWidth)
        let fh: Double = Double(frameHeight)
        var cw: Int = even(fw / punch(frameWidth: frameWidth))
        var ch: Int = even(Double(cw) * 9.0 / 16.0)
        if Double(ch) > fh {
            ch = even(fh)
            cw = even(Double(ch) * 16.0 / 9.0)
        }
        let cx: Double = face[0] + face[2] / 2.0
        let cy: Double = face[1] + face[3] / 2.0
        let cwd: Double = Double(cw)
        let chd: Double = Double(ch)
        let x: Double = min(max(0.0, cx - cwd / 2.0), fw - cwd)
        let y: Double = min(max(0.0, cy - chd / 2.0), fh - chd)
        return [even(x), even(y), cw, ch]
    }

    /// The host's face box, or a guess inside its crop box when no face was found (faces.face_of).
    static func faceOf(_ host: HostSetup) -> [Double]? {
        if let f = host.face, f.count >= 4 { return f }
        guard let b = host.box, b.count >= 4 else { return nil }
        let x: Double = b[0] + b[2] * 0.3
        let y: Double = b[1] + b[3] * 0.1
        let w: Double = b[2] * 0.4
        let h: Double = b[3] * 0.3
        return [x, y, w, h]
    }

    /// Sides ("left"/"right") that have usable geometry, with their face boxes.
    static func hostFaces(_ setup: Setup?) -> [String: [Double]] {
        var out: [String: [Double]] = [:]
        if let h = setup?.hosts {
            if let l = h.left, let f = faceOf(l) { out["left"] = f }
            if let r = h.right, let f = faceOf(r) { out["right"] = f }
        }
        return out
    }

    static func sideOf(_ label: String?, voices: [String: String], hosts: [String: [Double]]) -> String {
        guard let label else { return unknown }
        let side: String = voices[label] ?? label
        return hosts[side] != nil ? side : unknown
    }

    static func editedWords(_ tl: EpisodeTimeline, _ words: [Word], voices: [String: String], hosts: [String: [Double]]) -> [Word] {
        var out: [Word] = []
        for w in words {
            let mid: Double = (w.start + w.end) / 2.0
            if tl.pieceIndex(mid) == nil { continue }
            let s: Double = tl.toEdited(w.start)
            let e: Double = tl.toEdited(w.end)
            out.append(Word(start: s, end: max(e, s), text: w.text, speaker: sideOf(w.speaker, voices: voices, hosts: hosts)))
        }
        return out
    }

    // MARK: event queue (Python heapq on (t, prio, ref, kind))

    private struct Event {
        var t: Double
        var prio: Int
        var ref: Int
        var kind: String

        func before(_ o: Event) -> Bool {
            if t != o.t { return t < o.t }
            if prio != o.prio { return prio < o.prio }
            if ref != o.ref { return ref < o.ref }
            return kind < o.kind
        }
    }

    private struct EventHeap {
        var items: [Event] = []
        var isEmpty: Bool { items.isEmpty }

        mutating func push(_ e: Event) {
            items.append(e)
            var i = items.count - 1
            while i > 0 {
                let parent = (i - 1) / 2
                if items[i].before(items[parent]) {
                    items.swapAt(i, parent)
                    i = parent
                } else {
                    break
                }
            }
        }

        mutating func pop() -> Event {
            let top = items[0]
            let last = items.removeLast()
            if !items.isEmpty {
                items[0] = last
                var i = 0
                let n = items.count
                while true {
                    let l = 2 * i + 1
                    let r = l + 1
                    var m = i
                    if l < n && items[l].before(items[m]) { m = l }
                    if r < n && items[r].before(items[m]) { m = r }
                    if m == i { break }
                    items.swapAt(i, m)
                    i = m
                }
            }
            return top
        }
    }

    private struct Run {
        var start: Double
        var end: Double
        var framing: String
    }

    static func round3(_ x: Double) -> Double { ShotPlanner.round3(x) }

    /// Shots on the edited timeline. Without `setup` (or without hosts) everything is wide.
    public static func plan(keep: [[Double]], words: [Word], setup: Setup?, frameWidth: Int, frameHeight: Int,
                            rules: PlannerRules = PlannerRules()) -> [EpisodeShot] {
        let tl = EpisodeTimeline(keep: keep)
        let dur: Double = tl.duration
        if dur <= 0 { return [] }
        let minShot: Double = rules.minShot
        let holdT: Double = max(hold, minShot)
        let joins: [Double] = Array(tl.offsets.dropFirst())
        let hostFace: [String: [Double]] = hostFaces(setup)
        let voices: [String: String] = setup?.voices ?? [:]
        var runs: [Run] = []

        var turns: [ShotPlanner.Turn] = []
        if !hostFace.isEmpty {
            let ws = editedWords(tl, words, voices: voices, hosts: hostFace)
            turns = ShotPlanner.turns(ws, 0.0, dur, rules.turnGap)
            if !turns.isEmpty { turns = ShotPlanner.dropBackchannels(turns, rules) }
        }

        if turns.isEmpty {
            runs = [Run(start: 0.0, end: dur, framing: "wide")]
        } else {
            // when each turn takes over: a join between the old and new speaker's words, else `lead` before the first word
            var starts: [Double] = [0.0]
            for k in 1..<max(1, turns.count) {
                let prev = turns[k - 1]
                let t = turns[k]
                var at: Double? = nil
                for j in joins where prev.end <= j && j <= t.start {
                    at = j
                    break
                }
                if let at {
                    starts.append(at)
                } else {
                    let want: Double = t.start - rules.lead
                    let floorT: Double = starts[starts.count - 1] + 1e-3
                    starts.append(max(want, floorT))
                }
            }
            var ends: [Double] = Array(starts.dropFirst())
            ends.append(dur)

            var heap = EventHeap()
            for (i, s) in starts.enumerated() {
                heap.push(Event(t: s, prio: 0, ref: i, kind: "turn"))
            }
            var changeTimes = Set<Double>()
            for s in starts.dropFirst() { changeTimes.insert(s) }
            for j in joins where !changeTimes.contains(j) {
                heap.push(Event(t: j, prio: 1, ref: -1, kind: "join"))
            }

            var cur = "wide"
            var since = 0.0
            var runId = 0
            var turn = 0

            func hostFraming(_ i: Int) -> String? {
                let spk: String = turns[i].speaker
                return spk == unknown ? nil : "close_" + spk
            }

            func switchTo(_ t: Double, _ f: String) {
                if f == cur || t <= since { return }
                runs.append(Run(start: since, end: t, framing: cur))
                cur = f
                since = t
                runId += 1
                if f != "wide" {
                    heap.push(Event(t: t + maxClose, prio: 3, ref: runId, kind: "max"))
                }
            }

            while !heap.isEmpty {
                let ev = heap.pop()
                let t: Double = ev.t
                if t >= dur - 1e-6 { continue }
                switch ev.kind {
                case "turn":
                    turn = ev.ref
                    if turn != 0 {
                        if t - since >= minShot || cur == "wide" {
                            switchTo(t, "wide")
                        } else {
                            // the close-up just started: let it finish its minimum, then go wide
                            heap.push(Event(t: since + minShot, prio: 0, ref: ev.ref, kind: "turn"))
                            continue
                        }
                    }
                    // close in once the hold has passed, if the turn lasts long enough afterwards
                    let remaining: Double = ends[turn] - (t + holdT)
                    if remaining >= minShot && hostFraming(turn) != nil {
                        heap.push(Event(t: t + holdT, prio: 2, ref: turn, kind: "hold"))
                    }
                case "hold":
                    if ev.ref == turn && cur == "wide", let f = hostFraming(turn) {
                        switchTo(t, f)
                    }
                case "max":
                    if ev.ref == runId && cur != "wide" { switchTo(t, "wide") }
                default: // a jump cut inside one speaker's turn: change the framing to hide it
                    if t - since < minShot { continue }
                    if cur != "wide" {
                        switchTo(t, "wide")
                    } else if let f = hostFraming(turn), t - starts[turn] >= holdT, ends[turn] - t >= minShot {
                        switchTo(t, f)
                    }
                }
            }
            runs.append(Run(start: since, end: dur, framing: cur))
        }

        var faceCrop: [String: [Int]] = [:]
        for (side, f) in hostFace {
            faceCrop[side] = closeCrop(face: f, frameWidth: frameWidth, frameHeight: frameHeight)
        }
        let full: [Int] = [0, 0, frameWidth, frameHeight]
        var out: [EpisodeShot] = []
        for run in runs {
            var crop: [Int] = full
            if run.framing != "wide" {
                let side = String(run.framing.dropFirst("close_".count))
                crop = faceCrop[side] ?? full
            }
            var cuts: [Double] = [run.start]
            for j in joins where run.start < j && j < run.end { cuts.append(j) }
            cuts.append(run.end)
            for k in 1..<cuts.count {
                let a: Double = cuts[k - 1]
                let b: Double = cuts[k]
                if b - a <= 1e-6 { continue }
                let srcA: Double = tl.toSource(a)
                let srcB: Double = srcA + (b - a)
                out.append(EpisodeShot(start: round3(a), end: round3(b), srcStart: round3(srcA), srcEnd: round3(srcB),
                                       framing: run.framing, crop: crop))
            }
        }
        return out
    }
}
