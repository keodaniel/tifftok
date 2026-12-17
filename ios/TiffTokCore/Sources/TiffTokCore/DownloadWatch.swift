import Foundation

/// Tells a download that is moving from one that has stopped (task 25, fix H).
/// Photos can sit on an iCloud download with no error and no progress, for example on cellular
/// data when Photos may only use Wi-Fi. The screen asks this whether to offer Try again.
public struct DownloadWatch: Equatable, Sendable {
    /// Seconds with no new progress before the download counts as stalled.
    public let stallAfter: TimeInterval
    public private(set) var fraction: Double?
    public private(set) var lastChange: Date

    public init(stallAfter: TimeInterval = 30, start: Date = Date()) {
        self.stallAfter = stallAfter
        self.lastChange = start
    }

    /// Records a progress report (0...1). Returns true when it moved the download forward.
    @discardableResult
    public mutating func report(_ value: Double, at time: Date = Date()) -> Bool {
        let v = min(1, max(0, value))
        if let fraction, v <= fraction { return false }
        fraction = v
        lastChange = time
        return true
    }

    public func isStalled(at time: Date = Date()) -> Bool {
        time.timeIntervalSince(lastChange) >= stallAfter
    }

    /// Whole percent for the screen, or nil before any progress came in.
    public var percent: Int? { fraction.map { Int(($0 * 100).rounded(.down)) } }
}
