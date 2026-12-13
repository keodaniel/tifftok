import Foundation

/// Which stretches of the episode to measure mouth movement in.
public enum MouthWindows {
    public struct Window: Equatable, Sendable {
        public var start: Double
        public var end: Double
        public init(start: Double, end: Double) { self.start = start; self.end = end }
        public var length: Double { end - start }
    }

    /// About `count` windows of `length` seconds spread evenly over the episode (never overlapping,
    /// never past the end). Short episodes get fewer windows; under one window long, one window.
    public static func pick(duration: Double, count: Int = 30, length: Double = 8) -> [Window] {
        guard duration > 0, count > 0, length > 0 else { return [] }
        if duration <= length { return [Window(start: 0, end: duration)] }
        let n = min(count, max(1, Int(duration / length)))
        if n == 1 { return [Window(start: max(0, (duration - length) / 2), end: min(duration, (duration + length) / 2))] }
        // Evenly spaced starts; spacing is at least `length` because n <= duration / length.
        let usable = duration - length
        return (0..<n).map { i in
            let s = usable * Double(i) / Double(n - 1)
            return Window(start: s, end: s + length)
        }
    }

    /// Sample times inside a window at `rate` per second, starting with its first sample.
    public static func sampleTimes(_ w: Window, rate: Int = HostFinder.rate) -> [Double] {
        let n = Int(w.length * Double(rate))
        return (0...max(0, n)).map { w.start + Double($0) / Double(rate) }.filter { $0 <= w.end }
    }

    /// Mean absolute difference between two equal-length grey buffers (0-255), like `faces.sample_mouth`.
    public static func energy(_ a: [UInt8], _ b: [UInt8]) -> Double {
        let n = min(a.count, b.count)
        if n == 0 { return 0 }
        var total = 0
        for i in 0..<n { total += abs(Int(a[i]) - Int(b[i])) }
        return Double(total) / Double(n)
    }
}
