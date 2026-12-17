import Foundation

/// Chapters on the full episode are edited-episode times. These keep them on the same words when the edit
/// changes, and turn a chapter into the stretch of the recording it covers (so it can be cut).
public enum ChapterMath {
    /// Chapter times after the keep ranges change from `old` to `new`: each one stays on the same moment of the
    /// recording. A chapter at 0 stays at 0; one whose moment was cut lands where the cut is.
    public static func move(_ times: [Double], from old: [[Double]], to new: [[Double]]) -> [Double] {
        times.enumerated().map { i, at in
            if i == 0 && at < 0.5 { return 0 }
            return EditMath.sourceToEdited(EditMath.editedToSource(at, keep: old), keep: new)
        }
    }

    /// The recording range (source seconds) chapter `index` covers: from its time to the next later chapter's,
    /// or to `recordingEnd` for the last one. The first chapter starts at 0, so cutting it also cuts the lead-in.
    /// `times` holds nil for a chapter whose time can't be read.
    public static func span(_ times: [Double?], index: Int, keep: [[Double]],
                            recordingEnd: Double) -> (start: Double, end: Double)? {
        guard times.indices.contains(index), let at = times[index] else { return nil }
        let start: Double = index == 0 ? 0 : EditMath.editedToSource(at, keep: keep)
        var end: Double = recordingEnd
        if let next = times[(index + 1)...].compactMap({ $0 }).first(where: { $0 > at }) {
            end = EditMath.editedToSource(next, keep: keep)
        }
        return end > start ? (start, end) : nil
    }

    /// Where a chapter label that was taken out with its stretch comes back, in edited time, or nil while
    /// too little of that stretch is kept. `start`/`end` are the stretch in recording (source) time. The
    /// label returns at the first kept moment of the stretch once at least `minKept` seconds of it (or half
    /// of a shorter one) are kept again: after an undo, a "Put back all", or a put back from a word that
    /// leaves a real part of the chapter. A single word put back doesn't bring the label back.
    public static func returnTime(start: Double, end: Double, keep: [[Double]], minKept: Double = 10) -> Double? {
        guard end > start else { return nil }
        let k = EditMath.normalise(keep)
        guard let first = k.first(where: { $0[1] > start && $0[0] < end }) else { return nil }
        let kept: Double = EditMath.kept(start, end, keep: k)
        guard kept >= min(minKept, (end - start) / 2) else { return nil }
        return EditMath.sourceToEdited(max(first[0], start), keep: k)
    }
}
