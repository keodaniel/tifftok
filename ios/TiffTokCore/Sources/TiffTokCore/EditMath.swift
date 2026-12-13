import Foundation

/// Port of the time maths in pipeline/podclip/edit.py. `keep` is source time, sorted and non-overlapping.
public enum EditMath {
    /// Sort, drop empty ranges and merge overlapping or touching ones.
    public static func normalise(_ keep: [[Double]]) -> [[Double]] {
        let ranges = keep.compactMap { r -> (Double, Double)? in
            r.count >= 2 ? (r[0], r[1]) : nil
        }.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
        var out: [[Double]] = []
        for (s, e) in ranges {
            if e <= s { continue }
            if let last = out.last, s <= last[1] + 1e-6 {
                out[out.count - 1][1] = max(last[1], e)
            } else {
                out.append([s, e])
            }
        }
        return out
    }

    public static func duration(_ keep: [[Double]]) -> Double {
        keep.reduce(0) { $0 + ($1[1] - $1[0]) }
    }

    /// Index of the first element greater than `x` (Python's bisect_right).
    private static func bisectRight(_ a: [Double], _ x: Double) -> Int {
        var lo = 0, hi = a.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if x < a[mid] { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    /// Edited time of source time `t`. A time inside a cut maps to the join.
    public static func sourceToEdited(_ t: Double, keep: [[Double]]) -> Double {
        let k = normalise(keep)
        let starts = k.map { $0[0] }
        let i = bisectRight(starts, t) - 1
        if i < 0 { return 0 }
        var offset = 0.0
        for j in 0..<i { offset += k[j][1] - k[j][0] }
        return offset + min(t, k[i][1]) - k[i][0]
    }

    /// Source time of edited time `t` (a time on a join maps to the start of the later piece).
    public static func editedToSource(_ t: Double, keep: [[Double]]) -> Double {
        let k = normalise(keep)
        if k.isEmpty { return 0 }
        var offsets: [Double] = []
        var acc = 0.0
        for r in k { offsets.append(acc); acc += r[1] - r[0] }
        let i = max(0, bisectRight(offsets, t) - 1)
        return min(k[i][1], k[i][0] + t - offsets[i])
    }

    /// Seconds of source range [start, end] that survive the edit.
    public static func kept(_ start: Double, _ end: Double, keep: [[Double]]) -> Double {
        normalise(keep).reduce(0) { $0 + max(0, min($1[1], end) - max($1[0], start)) }
    }

    /// Keep ranges plus the ranges of restored cuts (the user un-struck them), normalised.
    public static func applyingRestored(keep: [[Double]], cuts: [Cut], restored: Set<String> = []) -> [[Double]] {
        var all = keep
        for c in cuts where c.restored == true || restored.contains(c.id) {
            all.append([c.start, c.end])
        }
        return normalise(all)
    }
}
