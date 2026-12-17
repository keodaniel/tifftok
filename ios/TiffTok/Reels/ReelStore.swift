import Foundation

/// What the phone remembers about a Reel it saved: where it is, and whether it was posted.
struct SavedReel: Codable, Equatable {
    var clipId: String
    var episodeId: String
    /// `ReelExportPlan.fingerprint` of the clip when this file was made.
    var fingerprint: String
    /// The video in Photos (nil in demo mode, or when Photos refused).
    var videoAssetId: String?
    /// The cover image in Photos.
    var coverAssetId: String?
    /// File name of the kept copy in Caches/reels (the post flow uses it; iOS may clear it).
    var fileName: String?
    /// Seconds into the Reel where the cover was taken.
    var coverTime: Double
    var duration: Double
    var savedAt: Date
}

/// Small JSON file in Application Support, beside LocalStore's: clip id -> SavedReel.
final class ReelStore: @unchecked Sendable {
    static let shared = ReelStore()

    private let lock = NSLock()
    private struct Snapshot: Codable {
        var reels: [String: SavedReel] = [:]
        /// clip id -> when it was marked as posted on this phone (also sent to the server).
        var posted: [String: Date] = [:]
    }

    private var snapshot = Snapshot()
    private var reels: [String: SavedReel] {
        get { snapshot.reels }
        set { snapshot.reels = newValue }
    }
    private let storeURL: URL

    /// Where the exported files are kept for posting. Caches, so iOS can reclaim the space.
    let filesDirectory: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("TiffTok", isDirectory: true)
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        filesDirectory = caches.appendingPathComponent("reels", isDirectory: true)
        storeURL = dir.appendingPathComponent("reels.json")
        if DemoMode.resetStore {
            try? FileManager.default.removeItem(at: storeURL)
            try? FileManager.default.removeItem(at: filesDirectory)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: filesDirectory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: storeURL),
           let loaded = try? JSONDecoder().decode(Snapshot.self, from: data) {
            snapshot = loaded
        }
    }

    func reel(_ clipId: String) -> SavedReel? {
        lock.lock(); defer { lock.unlock() }
        return reels[clipId]
    }

    /// clip id -> fingerprint of the saved file, for one episode.
    func fingerprints(episodeId: String) -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        var out: [String: String] = [:]
        for (id, r) in reels where r.episodeId == episodeId { out[id] = r.fingerprint }
        return out
    }

    /// The kept copy of the video, when iOS hasn't cleared it.
    func fileURL(for clipId: String) -> URL? {
        guard let name = reel(clipId)?.fileName else { return nil }
        let url = filesDirectory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func save(_ reel: SavedReel) {
        lock.lock(); defer { lock.unlock() }
        if let old = reels[reel.clipId]?.fileName, old != reel.fileName {
            try? FileManager.default.removeItem(at: filesDirectory.appendingPathComponent(old))
        }
        reels[reel.clipId] = reel
        persistLocked()
    }

    func postedAt(_ clipId: String) -> Date? {
        lock.lock(); defer { lock.unlock() }
        return snapshot.posted[clipId]
    }

    func setPosted(_ clipId: String, at date: Date?) {
        lock.lock(); defer { lock.unlock() }
        snapshot.posted[clipId] = date
        persistLocked()
    }

    private func persistLocked() {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }
}
