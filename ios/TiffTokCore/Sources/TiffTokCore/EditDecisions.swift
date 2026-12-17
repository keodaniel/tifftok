import Foundation

/// A cut the user made by selecting words (stored on the server as `edit_added`).
public struct ManualCut: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var start: Double
    public var end: Double

    public init(id: String, start: Double, end: Double) {
        self.id = id; self.start = start; self.end = end
    }

    /// A fresh id the server accepts (`m` + 10 lowercase letters and digits).
    public static func newId() -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return "m" + String((0..<10).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }
}

/// How the editor draws a token.
public enum TokenMark: Equatable, Sendable {
    /// Plain text.
    case kept
    /// Will be removed: struck through.
    case cut
    /// The AI suggested cutting it and the user put it back.
    case restored
}

/// The user's decisions on the full-episode edit: suggested cuts put back, and cuts of their own.
/// Pure value; every change returns a new value, so undo is a stack of these.
public struct EditDecisions: Equatable, Sendable {
    public var restored: Set<String>
    public var added: [ManualCut]

    public init(restored: Set<String> = [], added: [ManualCut] = []) {
        self.restored = restored
        self.added = added.sorted { $0.start < $1.start }
    }

    public func isActive(_ cut: Cut) -> Bool { !restored.contains(cut.id) }

    /// Cut source range [start, end]: suggested cuts overlapping it are cut again, and whatever they
    /// don't cover becomes a manual cut (merged with manual cuts it touches).
    public func cutting(start: Double, end: Double, suggested: [Cut], newId: String = ManualCut.newId()) -> EditDecisions {
        guard end > start else { return self }
        var next = self
        for c in suggested where c.start < end && c.end > start {
            next.restored.remove(c.id)
        }
        let active: [[Double]] = suggested.filter { next.isActive($0) }.map { [$0.start, $0.end] }
            + next.added.map { [$0.start, $0.end] }
        let uncovered = EditDecisions.subtract([[start, end]], active)
        if EditMath.duration(uncovered) < 0.05 { return next }
        // Merge with manual cuts that overlap or touch the new one.
        var lo = start, hi = end
        var keepIds: [String] = []
        next.added.removeAll { m in
            if m.start <= hi + 1e-6 && m.end >= lo - 1e-6 {
                lo = min(lo, m.start); hi = max(hi, m.end); keepIds.append(m.id)
                return true
            }
            return false
        }
        next.added.append(ManualCut(id: keepIds.first ?? newId, start: lo, end: hi))
        next.added.sort { $0.start < $1.start }
        return next
    }

    /// Put back source range [start, end]: suggested cuts overlapping it are restored, and manual cuts
    /// lose that range (a manual cut split in two keeps its id on the first piece).
    public func restoring(start: Double, end: Double, suggested: [Cut], newId: String = ManualCut.newId()) -> EditDecisions {
        guard end > start else { return self }
        var next = self
        for c in suggested where c.start < end && c.end > start {
            next.restored.insert(c.id)
        }
        return next.restoringManual(start: start, end: end, newId: newId)
    }

    /// The manual cut that covers source time `t`, if any.
    public func manualCut(at t: Double) -> ManualCut? {
        added.first { $0.start <= t + 1e-6 && t < $0.end }
    }

    /// Put back source range [start, end] from manual cuts only: the AI's suggested cuts inside it (pauses,
    /// fillers) stay as they are. Used to put back a long stretch, such as a cut chapter, from one selected
    /// word without also putting back every pause the AI took out of it.
    public func restoringManual(start: Double, end: Double, newId: String = ManualCut.newId()) -> EditDecisions {
        guard end > start else { return self }
        var next = self
        var out: [ManualCut] = []
        var usedNew = false
        for m in next.added {
            if m.end <= start || m.start >= end { out.append(m); continue }
            var first = true
            if m.start < start - 0.05 {
                out.append(ManualCut(id: m.id, start: m.start, end: start)); first = false
            }
            if m.end > end + 0.05 {
                let id = first ? m.id : (usedNew ? ManualCut.newId() : newId)
                if !first { usedNew = true }
                out.append(ManualCut(id: id, start: end, end: m.end))
            }
        }
        next.added = out.sorted { $0.start < $1.start }
        return next
    }

    /// Toggle one suggested cut (a tap on a pause).
    public func toggling(_ cutId: String) -> EditDecisions {
        var next = self
        if next.restored.contains(cutId) { next.restored.remove(cutId) } else { next.restored.insert(cutId) }
        return next
    }

    /// Keep ranges for preview and export. `base` is the server's keep list (which already leaves out
    /// every suggested cut, restored or not, except ones flagged restored there); restored cuts are
    /// added back and manual cuts taken out.
    public func keep(base: [[Double]], suggested: [Cut]) -> [[Double]] {
        var trimmed = base
        for c in suggested { trimmed = Self.subtract(trimmed, [[c.start, c.end]]) }
        var all = trimmed
        for c in suggested where restored.contains(c.id) { all.append([c.start, c.end]) }
        let joined = EditMath.normalise(all)
        return EditMath.normalise(Self.subtract(joined, added.map { [$0.start, $0.end] }))
    }

    /// Ranges minus other ranges.
    public static func subtract(_ ranges: [[Double]], _ holes: [[Double]]) -> [[Double]] {
        var out = ranges
        for h in holes where h.count >= 2 {
            var next: [[Double]] = []
            for r in out {
                if r[1] <= h[0] || r[0] >= h[1] { next.append(r); continue }
                if r[0] < h[0] { next.append([r[0], h[0]]) }
                if r[1] > h[1] { next.append([h[1], r[1]]) }
            }
            out = next
        }
        return out
    }
}

/// Answers "is this moment cut?" quickly for thousands of tokens.
public struct CutIndex: Sendable {
    private let active: [[Double]]
    private let restored: [[Double]]
    private let activeIds: Set<String>
    private let restoredIds: Set<String>

    /// Full episode: suggested cuts plus the user's decisions.
    public init(suggested: [Cut], decisions: EditDecisions) {
        var a: [[Double]] = []
        var r: [[Double]] = []
        var ai = Set<String>(), ri = Set<String>()
        for c in suggested {
            if decisions.isActive(c) { a.append([c.start, c.end]); ai.insert(c.id) } else { r.append([c.start, c.end]); ri.insert(c.id) }
        }
        a += decisions.added.map { [$0.start, $0.end] }
        active = EditMath.normalise(a)
        restored = EditMath.normalise(r)
        activeIds = ai
        restoredIds = ri
    }

    /// Any list of ranges that are cut and ranges that were cut but are kept (script tangents).
    public init(cut: [[Double]], kept: [[Double]]) {
        active = EditMath.normalise(cut)
        restored = EditMath.normalise(kept)
        activeIds = []
        restoredIds = []
    }

    private static func contains(_ ranges: [[Double]], _ t: Double) -> Bool {
        var lo = 0, hi = ranges.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if ranges[mid][0] <= t { lo = mid + 1 } else { hi = mid }
        }
        let i = lo - 1
        return i >= 0 && t < ranges[i][1]
    }

    public func mark(_ token: EditorToken) -> TokenMark {
        if let id = token.cutId {
            if activeIds.contains(id) { return .cut }
            if restoredIds.contains(id) { return .restored }
        }
        if Self.contains(active, token.mid) { return .cut }
        if Self.contains(restored, token.mid) { return .restored }
        return .kept
    }
}

/// Undo and redo for any value.
public struct EditHistory<State: Equatable>: Sendable where State: Sendable {
    public private(set) var past: [State] = []
    public private(set) var future: [State] = []
    public let limit: Int

    public init(limit: Int = 200) { self.limit = limit }

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    /// Call before applying a change, with the state before it.
    public mutating func record(_ before: State) {
        past.append(before)
        if past.count > limit { past.removeFirst(past.count - limit) }
        future.removeAll()
    }

    /// The state to go back to; `current` becomes redoable.
    public mutating func undo(from current: State) -> State? {
        guard let prev = past.popLast() else { return nil }
        future.append(current)
        return prev
    }

    public mutating func redo(from current: State) -> State? {
        guard let next = future.popLast() else { return nil }
        past.append(current)
        return next
    }

    public mutating func clear() {
        past.removeAll()
        future.removeAll()
    }
}
