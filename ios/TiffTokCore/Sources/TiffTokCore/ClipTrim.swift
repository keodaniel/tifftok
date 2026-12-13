import Foundation

/// Word snapping and length limits for trimming a clip by tapping words.
public enum ClipTrim {
    public static let minLength = 5.0
    public static let maxLength = 120.0

    static func valid(_ start: Double, _ end: Double) -> Bool {
        let len: Double = end - start
        return len >= minLength && len <= maxLength
    }

    public static func startAt(_ i: Int, words: [Word], currentEnd: Double) -> (start: Double, end: Double)? {
        guard words.indices.contains(i) else { return nil }
        let s: Double = words[i].start
        return valid(s, currentEnd) ? (s, currentEnd) : nil
    }

    public static func endAt(_ i: Int, words: [Word], currentStart: Double) -> (start: Double, end: Double)? {
        guard words.indices.contains(i) else { return nil }
        let e: Double = words[i].end
        return valid(currentStart, e) ? (currentStart, e) : nil
    }
}
