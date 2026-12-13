import Foundation

// Port of captions.lines / apply_overrides (pipeline/podclip/captions.py).

public enum CaptionLines {
    static let breakScalars: Set<Unicode.Scalar> = [".", "?", "!", ",", ";", ":", "\u{2026}"]
    static let closerScalars: Set<Unicode.Scalar> = ["'", "\"", ")", "]"]

    /// Python _BREAK: a break mark followed only by closing quotes/brackets at the end.
    static func endsLine(_ text: String) -> Bool {
        var scalars = Array(text.unicodeScalars)
        while let last = scalars.last, closerScalars.contains(last) { scalars.removeLast() }
        guard let last = scalars.last else { return false }
        return breakScalars.contains(last)
    }

    public static func lines(_ words: [Word], maxWords: Int = 4, maxChars: Int = 18, maxGap: Double = 0.8) -> [[Word]] {
        var out: [[Word]] = []
        var cur: [Word] = []
        for w in words {
            if let last = cur.last {
                var chars = 0
                for x in cur { chars += x.text.unicodeScalars.count + 1 }
                chars += w.text.unicodeScalars.count
                let gap: Double = w.start - last.end
                if cur.count >= maxWords || chars > maxChars || gap > maxGap || w.speaker != last.speaker {
                    out.append(cur)
                    cur = []
                }
            }
            cur.append(w)
            if endsLine(w.text) {
                out.append(cur)
                cur = []
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// Word i takes overrides[String(i)] as its text; empty (after trimming) drops it.
    public static func applyOverrides(_ words: [Word], _ overrides: [String: String]) -> [Word] {
        if overrides.isEmpty { return words }
        var out: [Word] = []
        for (i, w) in words.enumerated() {
            guard let t = overrides[String(i)] else {
                out.append(w)
                continue
            }
            let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                var nw = w
                nw.text = trimmed
                out.append(nw)
            }
        }
        return out
    }

    public static func clipWords(_ words: [Word], start: Double, end: Double) -> [Word] {
        words.filter { $0.end > start && $0.start < end }
    }
}
