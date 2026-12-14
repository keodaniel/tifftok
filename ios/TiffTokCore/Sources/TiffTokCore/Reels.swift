import Foundation

/// Decisions for getting kept Reels out of the app (task 23). Pure, so they are tested without a phone.

/// A Reel as the export queue sees it.
public struct ReelCandidate: Equatable, Sendable {
    public var id: String
    /// "approved", "rejected" or nil.
    public var decision: String?
    /// Changes whenever anything that shows in the exported video changes.
    public var fingerprint: String

    public init(id: String, decision: String?, fingerprint: String) {
        self.id = id
        self.decision = decision
        self.fingerprint = fingerprint
    }
}

public enum ReelExportPlan {
    /// The kept Reels that still need saving: never saved, or edited since they were saved.
    /// `saved` maps clip id to the fingerprint of the last saved file. Keeps the feed order.
    public static func pending(_ reels: [ReelCandidate], saved: [String: String]) -> [String] {
        reels.filter { $0.decision == "approved" && saved[$0.id] != $0.fingerprint }.map(\.id)
    }

    /// Kept Reels whose saved file matches what is on screen now.
    public static func upToDate(_ reels: [ReelCandidate], saved: [String: String]) -> [String] {
        reels.filter { $0.decision == "approved" && saved[$0.id] == $0.fingerprint }.map(\.id)
    }

    /// A stable fingerprint from the parts of a clip that change the exported file or its caption.
    public static func fingerprint(start: Double, end: Double, layout: String, hook: String,
                                   overrides: [String: String], caption: String, style: String = "") -> String {
        let words = overrides.keys.sorted().map { "\($0)=\(overrides[$0] ?? "")" }.joined(separator: "\u{1F}")
        let parts = [String(format: "%.3f", start), String(format: "%.3f", end), layout, hook, words, caption, style]
        // FNV-1a, 64 bit: short and the same on every launch (Swift's hashValue is not).
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in parts.joined(separator: "\u{1E}").utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}

/// How "Post to Instagram" gets the video there.
public enum ReelPostRoute: Equatable, Sendable {
    /// Meta's Sharing to Reels: Instagram's Reels composer opens with the video loaded.
    case instagramReels
    /// The video is in Photos: copy the caption and open Instagram on its library.
    case instagramLibrary
    /// No Instagram on this phone: the system share sheet.
    case shareSheet

    /// Sharing to Reels takes 3-60 s videos under 50 MB, and needs a Meta App ID.
    public static let maxSeconds: Double = 60
    public static let minSeconds: Double = 3
    public static let maxBytes: Int64 = 50 * 1024 * 1024

    public static func decide(duration: Double, fileBytes: Int64, metaAppId: String?,
                              canOpenReels: Bool, canOpenInstagram: Bool) -> ReelPostRoute {
        let hasAppId = !(metaAppId ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        if hasAppId, canOpenReels, duration >= minSeconds, duration <= maxSeconds, fileBytes > 0, fileBytes < maxBytes {
            return .instagramReels
        }
        if canOpenInstagram || canOpenReels { return .instagramLibrary }
        return .shareSheet
    }

    /// One line under the Post button that says what will happen.
    public static func explanation(_ route: ReelPostRoute, duration: Double) -> String {
        switch route {
        case .instagramReels:
            return "Opens Instagram with this Reel loaded. The caption is ready to paste."
        case .instagramLibrary:
            if duration > maxSeconds {
                return "Over 60 seconds, so Instagram opens on your library. The Reel is saved and the caption is copied."
            }
            return "Instagram opens on your library. The Reel is saved and the caption is copied."
        case .shareSheet:
            return "Instagram isn't on this phone, so this opens the share sheet."
        }
    }
}

/// Instagram's Reels screen covers parts of the video: keep captions and titles out of these bands.
/// Fractions of the 9:16 frame, the same numbers the render checks use.
public enum ReelsSafeZone {
    public static let top = 0.13
    public static let bottom = 0.22
    public static let left = 0.06
    public static let right = 0.17

    /// The safe rectangle in a frame of the given size: (x, y, width, height), y down.
    public static func safeRect(width: Double, height: Double) -> (x: Double, y: Double, width: Double, height: Double) {
        (width * left, height * top, width * (1 - left - right), height * (1 - top - bottom))
    }

    /// True when a rectangle (fractions of the frame, y down) sits fully inside the safe area.
    public static func isSafe(x: Double, y: Double, width: Double, height: Double) -> Bool {
        let eps = 1e-9
        return x >= left - eps && y >= top - eps
            && x + width <= 1 - right + eps && y + height <= 1 - bottom + eps
    }
}
