import AVFoundation
import SwiftUI
import TiffTokCore
import UIKit

/// One Reel to save: everything needed to render it, frozen when the batch starts.
struct ReelJob: Equatable {
    var clipId: String
    var title: String
    var settings: ClipSettings
    var caption: String
    var fingerprint: String
}

/// Saves kept Reels to Photos one at a time, and keeps going when the app is left (task 23).
@MainActor
final class ReelExportQueue: ObservableObject {
    enum Phase: Equatable {
        case idle
        case running
        /// iOS stopped it in the background; it carries on when the app is opened.
        case waiting
        case finished(saved: Int)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var jobs: [ReelJob] = []
    /// Index into `jobs` of the Reel being saved.
    @Published private(set) var index = 0
    /// Progress of the current Reel, 0...1.
    @Published private(set) var progress: Double = 0
    /// The clip being saved right now (its card shows the progress).
    @Published private(set) var currentId: String?

    let episodeId: String
    let albumName: String
    private let build: (ClipSettings) async throws -> BuiltClip
    private var worker: Task<Void, Never>?
    private var saved = 0
    private var pausedByIOS = false
    private var activeObserver: NSObjectProtocol?

    init(episodeId: String, albumName: String, build: @escaping (ClipSettings) async throws -> BuiltClip) {
        self.episodeId = episodeId
        self.albumName = albumName
        self.build = build
        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumeIfWaiting() }
        }
    }

    deinit {
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    }

    var isBusy: Bool { phase == .running }
    var total: Int { jobs.count }
    /// 0...1 over the whole batch.
    var overall: Double {
        guard !jobs.isEmpty else { return 0 }
        return (Double(index) + progress) / Double(jobs.count)
    }

    /// Saves these Reels in order. Ignored while a batch runs.
    func start(_ jobs: [ReelJob]) {
        guard phase != .running, !jobs.isEmpty else { return }
        self.jobs = jobs
        index = 0
        saved = 0
        run()
    }

    /// Saves one Reel now (the post sheet, when the Reel isn't saved yet). Waits for a running batch.
    func saveOne(_ job: ReelJob) async throws -> SavedReel {
        while phase == .running {
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        if let done = ReelStore.shared.reel(job.clipId), done.fingerprint == job.fingerprint,
           ReelStore.shared.fileURL(for: job.clipId) != nil {
            return done
        }
        phase = .running
        jobs = [job]
        index = 0
        currentId = job.clipId
        defer {
            currentId = nil
            if phase == .running { phase = .idle }
        }
        return try await process(job)
    }

    func cancel() {
        worker?.cancel()
    }

    /// Clears a finished or failed banner.
    func dismiss() {
        if phase != .running { phase = .idle }
    }

    private func resumeIfWaiting() {
        guard phase == .waiting else { return }
        run()
    }

    private func run() {
        phase = .running
        pausedByIOS = false
        let runner = BackgroundExport.shared
        runner.onExpire = { [weak self] in
            guard let self else { return }
            self.pausedByIOS = true
            self.worker?.cancel()
        }
        let remaining = jobs.count - index
        runner.begin(total: jobs.count,
                     title: remaining == 1 ? "Saving 1 Reel" : "Saving \(remaining) Reels")
        worker = Task { [weak self] in
            await self?.loop()
        }
    }

    private func loop() async {
        let runner = BackgroundExport.shared
        while index < jobs.count {
            let job = jobs[index]
            currentId = job.clipId
            progress = 0
            runner.update(done: index, fraction: 0, subtitle: job.title)
            do {
                _ = try await process(job)
                saved += 1
                index += 1
            } catch {
                currentId = nil
                let inBackground = UIApplication.shared.applicationState != .active
                if pausedByIOS || (inBackground && !(error is PhotoAlbumError)) {
                    // Not her problem: iOS took the time back. Carry on when she opens the app.
                    phase = .waiting
                    runner.paused(remaining: jobs.count - index, episodeId: episodeId)
                    return
                }
                if Task.isCancelled || error is CancellationError || (error as? ClipExportError) == .cancelled {
                    phase = saved > 0 ? .finished(saved: saved) : .idle
                    runner.end(success: false, saved: saved, episodeId: episodeId, albumName: albumName)
                    return
                }
                phase = .failed("\(job.title.isEmpty ? "A Reel" : "\u{201C}\(job.title)\u{201D}") didn't save. \(friendlyMessage(for: error))")
                runner.end(success: false, saved: saved, episodeId: episodeId, albumName: albumName)
                return
            }
        }
        currentId = nil
        phase = .finished(saved: saved)
        runner.end(success: true, saved: saved, episodeId: episodeId, albumName: albumName)
    }

    /// Render, keep a copy for posting, save video and cover to the show's album, remember it.
    private func process(_ job: ReelJob) async throws -> SavedReel {
        var settings = job.settings
        if DemoMode.isOn {
            // The simulator renders at about 0.02x real time (a 10 s Reel takes 8 minutes in CI), so demo
            // mode saves only the first 2 seconds. The flow is the same; only the file is shorter.
            settings.end = min(settings.end, settings.start + 2)
        }
        let built = try await build(settings)
        try Task.checkCancellation()
        let at = index
        let tmp = try await ClipExporter.export(built, name: job.title) { [weak self] p in
            guard let self else { return }
            self.progress = p
            BackgroundExport.shared.update(done: at, fraction: p, subtitle: job.title)
        }
        let store = ReelStore.shared
        let name = "\(job.clipId)-\(job.fingerprint).mp4"
        let file = store.filesDirectory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: file)
        do {
            try FileManager.default.moveItem(at: tmp, to: file)
        } catch {
            throw ClipExportError.failed("Couldn't keep the exported Reel. Make sure there's free space on your phone.")
        }

        let duration = built.duration
        // The hook title is up for the first 2-3 s: one second in shows it with the picture settled.
        let coverTime = min(1.0, max(0, duration / 2))
        let cover = await PhotoAlbum.frame(of: file, at: coverTime)
        var videoId: String?
        var coverId: String?
        if !DemoMode.isOn {
            let ids = try await PhotoAlbum.save(video: file, cover: cover, album: albumName)
            videoId = ids.video
            coverId = ids.cover
        }
        let reel = SavedReel(
            clipId: job.clipId, episodeId: episodeId, fingerprint: job.fingerprint,
            videoAssetId: videoId, coverAssetId: coverId, fileName: name,
            coverTime: coverTime, duration: duration, savedAt: Date())
        store.save(reel)
        return store.reel(job.clipId) ?? reel
    }
}

extension ClipExportError: Equatable {
    static func == (lhs: ClipExportError, rhs: ClipExportError) -> Bool {
        switch (lhs, rhs) {
        case (.cancelled, .cancelled): return true
        case (.failed(let a), .failed(let b)): return a == b
        default: return false
        }
    }
}
