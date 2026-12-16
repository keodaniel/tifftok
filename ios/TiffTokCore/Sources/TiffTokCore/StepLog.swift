import Foundation

/// The steps of one job on the phone, such as preparing and uploading an episode (task 25, fix F).
/// The upload card shows them in an expandable list: what ran, how long each took, where it stopped.
public struct StepLog: Equatable, Sendable {
    public enum Outcome: String, Equatable, Sendable { case running, done, failed }

    public struct Step: Equatable, Sendable, Identifiable {
        public let id: String
        public var title: String
        public var started: Date
        public var ended: Date?
        public var outcome: Outcome
        public var detail: String?

        public func duration(now: Date) -> TimeInterval {
            max(0, (ended ?? now).timeIntervalSince(started))
        }
    }

    public private(set) var steps: [Step] = []

    public init() {}

    public var current: Step? { steps.last(where: { $0.outcome == .running }) }

    /// Starts a step; a step still running is marked done first. Starting a step id again
    /// (a retry) replaces the earlier entry with that id.
    public mutating func begin(_ id: String, _ title: String, at time: Date = Date()) {
        finishRunning(at: time)
        steps.removeAll { $0.id == id }
        steps.append(Step(id: id, title: title, started: time, ended: nil, outcome: .running, detail: nil))
    }

    /// A short fact about the running step: "12.4 MB", "Part 2 of 3".
    public mutating func note(_ detail: String) {
        guard let i = steps.lastIndex(where: { $0.outcome == .running }) else { return }
        steps[i].detail = detail
    }

    /// Marks the running step done.
    public mutating func finish(at time: Date = Date()) {
        finishRunning(at: time)
    }

    /// Marks the running step failed with a reason.
    public mutating func fail(_ reason: String, at time: Date = Date()) {
        guard let i = steps.lastIndex(where: { $0.outcome == .running }) else { return }
        steps[i].outcome = .failed
        steps[i].ended = time
        steps[i].detail = reason
    }

    public mutating func reset() { steps = [] }

    private mutating func finishRunning(at time: Date) {
        for i in steps.indices where steps[i].outcome == .running {
            steps[i].outcome = .done
            steps[i].ended = time
        }
    }

    /// "0s", "42s", "1m 05s", "1h 02m".
    public static func format(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds).rounded(.down))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return String(format: "%dm %02ds", s / 60, s % 60) }
        return String(format: "%dh %02dm", s / 3600, (s % 3600) / 60)
    }

    /// "12.4 MB" (decimal megabytes, like Files and Photos).
    public static func megabytes(_ bytes: Int) -> String {
        String(format: "%.1f MB", Double(bytes) / 1_000_000)
    }
}
