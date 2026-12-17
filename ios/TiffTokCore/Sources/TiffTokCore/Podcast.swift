import Foundation

/// Loudness maths shared by the clips and the podcast export.
public enum LoudnessMath {
    /// Loudness the podcast export aims for when the show has no target.
    public static let podcastDefaultLufs: Double = -16
    public static let truePeakCeilingDb: Double = -1.5

    /// Fixed gain (dB) that brings the recording to `target` LUFS without pushing the true peak past
    /// the ceiling; nil when the recording was not measured.
    public static func gainDb(integratedLufs: Double?, truePeakDb: Double?, target: Double) -> Double? {
        guard let lufs = integratedLufs, let peak = truePeakDb else { return nil }
        let toTarget: Double = target - lufs
        let peakRoom: Double = truePeakCeilingDb - peak
        return min(toTarget, peakRoom)
    }
}

public struct ChapterMark: Equatable, Sendable {
    public var start: Double
    public var title: String

    public init(start: Double, title: String) { self.start = start; self.title = title }
}

public enum PodcastChapters {
    /// Chapter marks on the edited timeline: untitled ones dropped, in time order, clamped inside
    /// the episode, marks closer than half a second to the one before dropped, the first one at 0.
    public static func marks(_ chapters: [Chapter], total: Double) -> [ChapterMark] {
        let titled: [Chapter] = chapters.filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }
        let sorted: [Chapter] = titled.sorted { $0.at < $1.at }
        let limit: Double = max(0, total - 0.1)
        var out: [ChapterMark] = []
        for c in sorted {
            let t: Double = min(max(0, c.at), limit)
            if let last = out.last, t - last.start < 0.5 { continue }
            out.append(ChapterMark(start: t, title: c.title.trimmingCharacters(in: .whitespaces)))
        }
        if !out.isEmpty { out[0].start = 0 }
        return out
    }
}

public enum PodcastNotes {
    /// "m:ss", or "h:mm:ss" from an hour on.
    public static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        let h = s / 3600
        let m = (s % 3600) / 60
        let r = s % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, r) }
        return String(format: "%d:%02d", m, r)
    }

    /// Show notes for a podcast host: title, a blank line, the summary, a blank line, one line per chapter.
    public static func make(title: String, summary: String, chapters: [ChapterMark]) -> String {
        var blocks: [String] = []
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { blocks.append(t) }
        let s = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.isEmpty { blocks.append(s) }
        if !chapters.isEmpty {
            blocks.append(chapters.map { "\(clock($0.start)) \($0.title)" }.joined(separator: "\n"))
        }
        return blocks.joined(separator: "\n\n")
    }
}

public enum EditTimeText {
    /// "You've spent 34 min on this episode" once the total reaches a minute; nil before that.
    public static func line(seconds: Double) -> String? {
        guard seconds >= 60 else { return nil }
        let minutes: Int = Int((seconds / 60).rounded())
        if minutes < 60 { return "You've spent \(minutes) min on this episode" }
        let h = minutes / 60
        let m = minutes % 60
        return m == 0 ? "You've spent \(h) h on this episode" : "You've spent \(h) h \(m) min on this episode"
    }
}
