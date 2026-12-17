import Foundation

/// GET /api/me: `{"role": "editor" | "reviewer", "read_only": bool}`.
public struct Me: Codable, Equatable, Sendable {
    public var role: String
    public var readOnly: Bool

    public init(role: String, readOnly: Bool) { self.role = role; self.readOnly = readOnly }

    enum CodingKeys: String, CodingKey {
        case role
        case readOnly = "read_only"
    }
}

/// The screens whose active time is measured. Raw values are what the Worker accepts.
public enum EditScreen: String, CaseIterable, Sendable {
    case script
    case clips
    case clipEditor = "clip_editor"
    case fullEpisode = "full_episode"
    case export
    case setup
}

/// Counts active seconds: time passes only while running and the user touched the screen in the
/// last `idleLimit` seconds. Pure (the caller passes the clock) so it can be tested.
public struct ActiveTimeCounter: Equatable, Sendable {
    public var idleLimit: Double
    private var lastTick: Double?
    private var lastTouch: Double = 0
    public private(set) var pending: Double = 0

    public init(idleLimit: Double = 60) { self.idleLimit = idleLimit }

    public var isRunning: Bool { lastTick != nil }

    /// Starts (or resumes) counting; the start counts as a touch.
    public mutating func begin(now: Double) {
        if lastTick != nil { account(now: now) }
        lastTick = now
        lastTouch = now
    }

    /// The user touched the screen.
    public mutating func touch(now: Double) {
        guard lastTick != nil else { return }
        account(now: now)
        lastTouch = now
    }

    /// Adds the active time since the last call.
    public mutating func account(now: Double) {
        guard let last = lastTick else { return }
        let end: Double = min(now, lastTouch + idleLimit)
        if end > last { pending += end - last }
        lastTick = now
    }

    /// Stops counting (screen gone, app in the background).
    public mutating func pause(now: Double) {
        account(now: now)
        lastTick = nil
    }

    /// What `pending` would be at `now`, without changing anything.
    public func peek(now: Double) -> Double {
        guard let last = lastTick else { return pending }
        let end: Double = min(now, lastTouch + idleLimit)
        return end > last ? pending + (end - last) : pending
    }

    /// Hands over the pending seconds and starts again from zero.
    public mutating func take() -> Double {
        let out = pending
        pending = 0
        return out
    }

    /// Puts seconds back after a failed upload.
    public mutating func giveBack(_ seconds: Double) { pending += seconds }
}
