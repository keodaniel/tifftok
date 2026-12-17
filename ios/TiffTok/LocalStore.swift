import Foundation

/// An upload that survives the app being closed: everything needed to finish it from the saved m4a.
struct PendingUpload: Codable, Equatable {
    var episodeId: String
    var assetId: String
    var audioFile: String
    var mouthFile: String
    var partSize: Int
    var partCount: Int
    var mouthSent: Bool
}

/// Small JSON file in Application Support: episode id -> Photos asset id, and the pending upload.
final class LocalStore: @unchecked Sendable {
    static let shared = LocalStore()

    private struct Snapshot: Codable {
        var assets: [String: String] = [:]
        var pending: PendingUpload?
        /// Episodes whose "how long would this have taken before" question was already shown.
        var capcutAsked: [String]?
    }

    private let lock = NSLock()
    private var snapshot = Snapshot()
    let directory: URL

    private var fileURL: URL { directory.appendingPathComponent("store.json") }

    /// Where prepared audio and mouth tracks wait for their upload.
    var uploadsDirectory: URL {
        let url = directory.appendingPathComponent("uploads", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        directory = base.appendingPathComponent("TiffTok", isDirectory: true)
        if DemoMode.resetStore { try? FileManager.default.removeItem(at: directory) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: fileURL),
           let loaded = try? JSONDecoder().decode(Snapshot.self, from: data) {
            snapshot = loaded
        }
    }

    var pending: PendingUpload? {
        lock.lock(); defer { lock.unlock() }
        return snapshot.pending
    }

    func assetId(forEpisode id: String) -> String? {
        // Demo mode: the seeded audio episodes play the synthetic video.
        if DemoMode.isOn && DemoStore.audioWithVideo.contains(id) { return SyntheticVideo.fileURLString }
        lock.lock(); defer { lock.unlock() }
        return snapshot.assets[id]
    }

    func setAsset(_ assetId: String, forEpisode id: String) {
        lock.lock(); defer { lock.unlock() }
        snapshot.assets[id] = assetId
        persistLocked()
    }

    /// Forgets the Photos asset for an episode that was deleted on the server.
    func removeEpisode(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        snapshot.assets[id] = nil
        persistLocked()
    }

    func capcutAsked(forEpisode id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return snapshot.capcutAsked?.contains(id) ?? false
    }

    func setCapcutAsked(forEpisode id: String) {
        lock.lock(); defer { lock.unlock() }
        var list: [String] = snapshot.capcutAsked ?? []
        if !list.contains(id) { list.append(id) }
        snapshot.capcutAsked = list
        persistLocked()
    }

    func savePending(_ pending: PendingUpload) {
        lock.lock(); defer { lock.unlock() }
        snapshot.pending = pending
        persistLocked()
    }

    func clearPending() {
        lock.lock(); defer { lock.unlock() }
        snapshot.pending = nil
        persistLocked()
    }

    private func persistLocked() {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
