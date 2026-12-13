import Foundation

// Port of pipeline/podclip/shots.py (Rules defaults from config.py). Keep in step with the Python;
// the golden tests (ios/tools/make_golden.py) compare the two.

public struct PlannerRules: Equatable, Sendable {
    public var minShot: Double = 1.5
    public var backchannelMax: Double = 0.8
    public var backchannelWords: Int = 2
    public var lead: Double = 0.2
    public var turnGap: Double = 0.6
    public var dualWindow: Double = 5.0
    public var dualSwitches: Int = 3
    public var dualMin: Double = 3.0

    public init() {}
}

public enum ShotPlanner {
    struct Turn {
        var speaker: String
        var start: Double
        var end: Double
        var words: Int
    }

    struct PShot {
        var start: Double
        var end: Double
        var layout: String
        var speakers: [String]
        var dur: Double { end - start }

        func sameView(_ o: PShot) -> Bool { layout == o.layout && speakers == o.speakers }
    }

    struct Region {
        var start: Double
        var end: Double
        var speakers: [String]
    }

    /// Python round(x, 3): round half to even on the scaled value.
    static func round3(_ x: Double) -> Double {
        let scaled: Double = x * 1000.0
        let r: Double = scaled.rounded(.toNearestOrEven)
        return r / 1000.0
    }

    public static func named(_ words: [Word], voices: [String: String]) -> [Word] {
        words.map { w in
            guard let label = w.speaker, let side = voices[label] else { return w }
            var out = w
            out.speaker = side
            return out
        }
    }

    static func turns(_ words: [Word], _ cs: Double, _ ce: Double, _ gap: Double) -> [Turn] {
        var out: [Turn] = []
        for w in words {
            guard let spk = w.speaker else { continue }
            if w.end <= cs || w.start >= ce { continue }
            let s: Double = max(w.start, cs)
            let e: Double = min(w.end, ce)
            if let last = out.last, last.speaker == spk, s - last.end <= gap {
                out[out.count - 1].end = max(last.end, e)
                out[out.count - 1].words += 1
            } else {
                out.append(Turn(speaker: spk, start: s, end: e, words: 1))
            }
        }
        return out
    }

    static func dropBackchannels(_ ts: [Turn], _ r: PlannerRules) -> [Turn] {
        var real: [Turn] = ts.filter { t in
            let d: Double = t.end - t.start
            return !(d < r.backchannelMax && t.words <= r.backchannelWords)
        }
        if real.isEmpty { real = ts }
        var merged: [Turn] = []
        for t in real {
            if let last = merged.last, last.speaker == t.speaker {
                merged[merged.count - 1].end = t.end
                merged[merged.count - 1].words += t.words
            } else {
                merged.append(t)
            }
        }
        return merged
    }

    static func dualRegions(_ ts: [Turn], _ r: PlannerRules, _ cs: Double, _ ce: Double) -> [Region] {
        var changes: [Int] = []
        if ts.count > 1 {
            for i in 1..<ts.count where ts[i].speaker != ts[i - 1].speaker { changes.append(i) }
        }
        var spans: [(Double, Double)] = []
        for (a, i) in changes.enumerated() {
            var window: [Int] = []
            for j in changes[a...] {
                let dt: Double = ts[j].start - ts[i].start
                if dt <= r.dualWindow { window.append(j) }
            }
            if window.count >= r.dualSwitches {
                let last = ts[window[window.count - 1]]
                let s: Double = max(cs, ts[i].start - r.lead)
                let cap: Double = last.start + r.minShot
                let e: Double = min(ce, min(last.end, cap))
                if let prev = spans.last, s <= prev.1 {
                    spans[spans.count - 1].1 = max(prev.1, e)
                } else {
                    spans.append((s, e))
                }
            }
        }
        var out: [Region] = []
        for span in spans {
            var s: Double = span.0
            var e: Double = span.1
            if e - s < r.dualMin {
                let pad: Double = (r.dualMin - (e - s)) / 2.0
                s = max(cs, s - pad)
                e = min(ce, e + pad)
            }
            var order: [String] = []
            var talk: [String: Double] = [:]
            for t in ts {
                if talk[t.speaker] == nil { order.append(t.speaker); talk[t.speaker] = 0.0 }
                let hi: Double = min(t.end, e)
                let lo: Double = max(t.start, s)
                talk[t.speaker, default: 0.0] += max(0.0, hi - lo)
            }
            // stable sort by descending talk time, ties in first-appearance order
            let ranked: [String] = order.enumerated().sorted { x, y in
                let tx: Double = talk[x.element] ?? 0.0
                let ty: Double = talk[y.element] ?? 0.0
                if tx != ty { return tx > ty }
                return x.offset < y.offset
            }.map { $0.element }
            var top: [String] = Array(ranked.prefix(2))
            if top.count == 2 {
                func firstStart(_ k: String) -> Double { ts.first(where: { $0.speaker == k })?.start ?? 0.0 }
                let fa: Double = firstStart(top[0])
                let fb: Double = firstStart(top[1])
                if fb < fa { top = [top[1], top[0]] }
                out.append(Region(start: s, end: e, speakers: top))
            }
        }
        return out
    }

    static func singleShots(_ ts: [Turn], _ r: PlannerRules, _ cs: Double, _ ce: Double) -> [PShot] {
        var shots: [PShot] = [PShot(start: cs, end: ce, layout: "single", speakers: [ts[0].speaker])]
        for t in ts.dropFirst() {
            let want: Double = t.start - r.lead
            let cut: Double = max(shots[shots.count - 1].start, want)
            shots[shots.count - 1].end = cut
            shots.append(PShot(start: cut, end: ce, layout: "single", speakers: [t.speaker]))
        }
        return shots
    }

    static func overlay(_ input: [PShot], _ regions: [Region]) -> [PShot] {
        var shots = input
        for reg in regions {
            var out: [PShot] = []
            for sh in shots {
                if sh.end <= reg.start || sh.start >= reg.end {
                    out.append(sh)
                    continue
                }
                if sh.start < reg.start {
                    out.append(PShot(start: sh.start, end: reg.start, layout: sh.layout, speakers: sh.speakers))
                }
                if sh.end > reg.end {
                    out.append(PShot(start: reg.end, end: sh.end, layout: sh.layout, speakers: sh.speakers))
                }
            }
            out.append(PShot(start: reg.start, end: reg.end, layout: "dual", speakers: reg.speakers))
            // stable sort by start
            shots = out.enumerated().sorted { x, y in
                if x.element.start != y.element.start { return x.element.start < y.element.start }
                return x.offset < y.offset
            }.map { $0.element }
        }
        return shots
    }

    static func mergeSame(_ shots: [PShot]) -> [PShot] {
        var out: [PShot] = []
        for sh in shots {
            if let last = out.last, last.sameView(sh) {
                out[out.count - 1].end = sh.end
            } else {
                out.append(sh)
            }
        }
        return out
    }

    static func enforceMin(_ input: [PShot], _ minShot: Double) -> [PShot] {
        var shots = mergeSame(input)
        while shots.count > 1 {
            var i = 0
            var best: Double = shots[0].dur
            for k in 1..<shots.count {
                let d: Double = shots[k].dur
                if d < best { best = d; i = k }
            }
            if shots[i].dur >= minShot { break }
            if i == 0 {
                shots[1].start = shots[0].start
            } else {
                shots[i - 1].end = shots[i].end
            }
            shots.remove(at: i)
            shots = mergeSame(shots)
        }
        return shots
    }

    static func plain(_ s: PShot) -> Shot {
        Shot(start: s.start, end: s.end, layout: s.layout, speakers: s.speakers)
    }

    public static func plan(words: [Word], start: Double, end: Double, rules: PlannerRules = PlannerRules(), defaultSpeaker: String) -> [Shot] {
        var ts = turns(words, start, end, rules.turnGap)
        if ts.isEmpty {
            return [Shot(start: start, end: end, layout: "single", speakers: [defaultSpeaker])]
        }
        ts = dropBackchannels(ts, rules)
        var shots = singleShots(ts, rules, start, end)
        shots = overlay(shots, dualRegions(ts, rules, start, end))
        shots = enforceMin(shots, rules.minShot)
        return shots.map { s in
            Shot(start: round3(s.start), end: round3(s.end), layout: s.layout, speakers: s.speakers)
        }
    }

    public static func applyLayout(_ shots: [Shot], layout: String, start: Double, end: Double, speakers: [String]) -> [Shot] {
        if layout == "wide" {
            return [Shot(start: start, end: end, layout: "wide", speakers: [])]
        }
        if layout != "split" { return shots }
        if speakers.count < 2 {
            let own: [String] = Array(speakers.prefix(1))
            let fallback: [String] = Array((shots.first?.speakers ?? []).prefix(1))
            return [Shot(start: start, end: end, layout: "single", speakers: own.isEmpty ? fallback : own)]
        }
        var weight: [String: Double] = [:]
        for s in speakers { weight[s] = 0.0 }
        var first: [String: Double] = [:]
        for sh in shots {
            let dur: Double = sh.end - sh.start
            for s in sh.speakers ?? [] where weight[s] != nil {
                weight[s, default: 0.0] += dur
                if first[s] == nil { first[s] = sh.start }
            }
        }
        func idx(_ s: String) -> Int { speakers.firstIndex(of: s) ?? 0 }
        let byWeight: [String] = speakers.sorted { a, b in
            let wa: Double = weight[a] ?? 0.0
            let wb: Double = weight[b] ?? 0.0
            if wa != wb { return wa > wb }
            return idx(a) < idx(b)
        }
        var ranked: [String] = Array(byWeight.prefix(2))
        ranked.sort { a, b in
            let fa: Double = first[a] ?? Double.infinity
            let fb: Double = first[b] ?? Double.infinity
            if fa != fb { return fa < fb }
            return idx(a) < idx(b)
        }
        return [Shot(start: start, end: end, layout: "dual", speakers: ranked)]
    }

    public static func shots(for words: [Word], start: Double, end: Double, layout: String, voices: [String: String], rules: PlannerRules = PlannerRules()) -> [Shot] {
        let named = ShotPlanner.named(words, voices: voices)
        let planned = plan(words: named, start: start, end: end, rules: rules, defaultSpeaker: "left")
        return applyLayout(planned, layout: layout, start: start, end: end, speakers: ["left", "right"])
    }

    public static func shot(at t: Double, in shots: [Shot]) -> Shot? {
        for s in shots where t >= s.start && t < s.end { return s }
        return shots.last
    }
}
