import Foundation

// Port of captions.srt, _srt_split and _srt_ts (pipeline/podclip/captions.py), task 07 / task 16.

public enum Srt {
    public static let chars = 42      // per line
    public static let maxDuration: Double = 6.0

    /// "HH:MM:SS,mmm"; half-way milliseconds round to even like Python's round().
    static func timestamp(_ t: Double) -> String {
        let scaled: Double = max(0.0, t) * 1000.0
        let ms: Int = Int(scaled.rounded(.toNearestOrEven))
        let h: Int = ms / 3_600_000
        let m: Int = (ms / 60_000) % 60
        let s: Int = (ms / 1000) % 60
        let r: Int = ms % 1000
        return pad(h, 2) + ":" + pad(m, 2) + ":" + pad(s, 2) + "," + pad(r, 3)
    }

    static func pad(_ n: Int, _ width: Int) -> String {
        let t: String = String(n)
        return t.count >= width ? t : String(repeating: "0", count: width - t.count) + t
    }

    /// `text` as 1 or 2 lines of at most `width` chars (balanced), or nil if it does not fit.
    static func split(_ text: String, width: Int = Srt.chars) -> [String]? {
        if text.unicodeScalars.count <= width { return [text] }
        let ws: [String] = text.components(separatedBy: " ")
        var best: (Int, [String])? = nil
        if ws.count > 1 {
            for i in 1..<ws.count {
                let a: String = ws[0..<i].joined(separator: " ")
                let b: String = ws[i...].joined(separator: " ")
                let la: Int = a.unicodeScalars.count
                let lb: Int = b.unicodeScalars.count
                if la <= width && lb <= width {
                    let diff: Int = abs(la - lb)
                    if best == nil || diff < best!.0 { best = (diff, [a, b]) }
                }
            }
        }
        return best?.1
    }

    static func endsSentence(_ text: String) -> Bool {
        guard CaptionLines.endsLine(text), let last = text.unicodeScalars.last else { return false }
        return last == "." || last == "?" || last == "!" || last == "\u{2026}"
    }

    /// SubRip in edited time. Words inside cut ranges and `hidden` fillers (kept in sound only) are dropped.
    public static func make(words: [Word], keep: [[Double]], hidden: [HiddenCut]) -> String {
        let tl = EpisodeTimeline(keep: keep)
        var kept: [Word] = []
        for w in words {
            let mid: Double = (w.start + w.end) / 2.0
            let text: String = w.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if tl.pieceIndex(mid) == nil || text.isEmpty { continue }
            var isHidden = false
            for h in hidden {
                let lo: Double = h.start - 0.05
                let hi: Double = h.end + 0.05
                if lo <= mid && mid <= hi { isHidden = true; break }
            }
            if isHidden { continue }
            let s: Double = tl.toEdited(w.start)
            let e: Double = max(tl.toEdited(w.end), s)
            kept.append(Word(start: s, end: e, text: text, speaker: w.speaker))
        }

        var cues: [[Word]] = []
        var cur: [Word] = []
        for w in kept {
            if let last = cur.last, let first = cur.first {
                let joined: String = cur.map { $0.text }.joined(separator: " ") + " " + w.text
                let gap: Double = w.start - last.end
                let span: Double = w.end - first.start
                if split(joined) == nil || gap > 0.8 || w.speaker != last.speaker || span > maxDuration {
                    cues.append(cur)
                    cur = []
                }
            }
            cur.append(w)
            if endsSentence(w.text) {
                cues.append(cur)
                cur = []
            }
        }
        if !cur.isEmpty { cues.append(cur) }

        var out: [String] = []
        for (i, c) in cues.enumerated() {
            let first: Word = c[0]
            var end: Double = c[c.count - 1].end + 0.2
            if i + 1 < cues.count { end = min(end, cues[i + 1][0].start) }
            end = max(end, first.start + 0.3)
            let joined: String = c.map { $0.text }.joined(separator: " ")
            let text: String = (split(joined) ?? [joined]).joined(separator: "\n")
            out.append("\(i + 1)\n\(timestamp(first.start)) --> \(timestamp(end))\n\(text)\n")
        }
        return out.joined(separator: "\n")
    }
}
