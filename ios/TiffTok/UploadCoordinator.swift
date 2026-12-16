import AVFoundation
import Foundation
import SwiftUI
import TiffTokCore
import UIKit

/// Turns a picked video into an audio-only episode and uploads it:
/// extract audio, find the hosts, measure mouths, create the episode, send mouth track and parts.
@MainActor
final class UploadCoordinator: ObservableObject {
    enum State: Equatable {
        case idle
        case opening
        case downloading(Double)
        case preparingAudio(Double)
        case findingHosts(Double)
        case measuring(Double)
        case uploading(Double)
        case done(String)
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .opening, .downloading, .preparingAudio, .findingHosts, .measuring, .uploading: return true
            default: return false
            }
        }
    }

    enum Stage: Sendable { case download, audio, hosts, measuring, uploading }

    @Published private(set) var state: State = .idle
    /// What ran and how long each step took, for the expandable list on the upload card (task 25).
    @Published private(set) var steps = StepLog()

    private weak var auth: AuthStore?
    private var lastAssetId: String?
    private var task: Task<Void, Never>?
    private var background: UIBackgroundTaskIdentifier = .invalid
    private let store = LocalStore.shared

    /// Called when Home appears: hands over sign-in and picks up an upload left unfinished.
    func attach(_ auth: AuthStore) {
        self.auth = auth
        if task == nil, state == .idle, store.pending != nil { resume() }
    }

    func start(assetId: String) {
        guard !state.isBusy else { return }
        lastAssetId = assetId
        launch { [self] in try await runNew(assetId: assetId) }
    }

    func retry() {
        guard !state.isBusy else { return }
        if store.pending != nil {
            resume()
        } else if let id = lastAssetId {
            start(assetId: id)
        } else {
            state = .idle
        }
    }

    func fail(_ message: String) {
        AppLog.error(.upload, "Couldn't start: \(message)")
        state = .failed(message)
    }
    func dismiss() { if !state.isBusy { state = .idle } }

    private func resume() {
        guard let pending = store.pending, !state.isBusy else { return }
        launch(initial: .uploading(0)) { [self] in
            let api = try client()
            try await finishUpload(pending, api: api)
            return pending.episodeId
        }
    }

    // MARK: running

    private func launch(initial: State = .opening, _ work: @escaping () async throws -> String) {
        beginBackground()
        // The phone steps pause soon after TiffTok leaves the screen, so keep the screen on meanwhile.
        UIApplication.shared.isIdleTimerDisabled = true
        steps.reset()
        state = initial
        let started = Date()
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let id = try await work()
                self.closeStep()
                self.steps.finish()
                AppLog.info(.upload, "Uploaded in \(StepLog.format(Date().timeIntervalSince(started)))")
                self.state = .done(id)
            } catch {
                let message = self.friendly(error)
                if let current = self.steps.current {
                    AppLog.error(.upload, "\(current.title): failed after "
                        + "\(StepLog.format(current.duration(now: Date()))): \(Self.describe(error))")
                } else {
                    AppLog.error(.upload, "Failed: \(Self.describe(error))")
                }
                self.steps.fail(message)
                self.state = .failed(message)
            }
            self.task = nil
            self.endBackground()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    /// Starts a step in the list and the log; the step before it is logged as done.
    private func step(_ id: String, _ title: String) {
        closeStep()
        steps.begin(id, title)
        AppLog.info(.upload, "\(title): started")
    }

    private func closeStep() {
        guard let current = steps.current else { return }
        let detail = current.detail.map { " (\($0))" } ?? ""
        AppLog.info(.upload, "\(current.title): done in \(StepLog.format(current.duration(now: Date())))\(detail)")
    }

    /// The error's own words for the log (the card shows the friendly message).
    nonisolated private static func describe(_ error: Error) -> String {
        String(String(describing: error).prefix(300))
    }

    private func client() throws -> APIClient {
        guard let auth else { throw APIError.signedOut }
        return auth.makeClient()
    }

    private func runNew(assetId: String) async throws -> String {
        let api = try client()
        step("open", "Opening the video")
        try await VideoLoader.ensureAccess()
        let asset = try await VideoLoader.requestAsset(localId: assetId, progress: sink(.download))
        let info = try await VideoLoader.info(asset)
        AppLog.info(.media, "Video: \(StepLog.format(info.duration)), "
            + "\(Int(info.displayWidth))x\(Int(info.displayHeight)), \(Int(info.fps.rounded())) fps")

        let dir = store.uploadsDirectory
        let stem = UUID().uuidString
        let audioName = "\(stem).m4a"
        let mouthName = "\(stem).mouth.json"
        let audioURL = dir.appendingPathComponent(audioName)

        state = .preparingAudio(0)
        step("audio", "Preparing audio")
        try await AudioExtractor.extract(from: asset, to: audioURL, duration: info.duration, progress: sink(.audio))
        let audioBytes = (try? FileManager.default.attributesOfItem(atPath: audioURL.path)[.size] as? Int) ?? 0
        steps.note(StepLog.megabytes(audioBytes))

        state = .findingHosts(0)
        step("hosts", "Finding the hosts")
        let scan = try await FaceScanner.scan(asset: asset, info: info, progress: sink(.hosts))
        let built = HostFinder.buildSetup(
            framesBoxes: scan.framesBoxes, frameWidth: info.displayWidth, frameHeight: info.displayHeight)
        let hosts = built.setup.hosts
        let leftFace = HostFinder.faceOf(box: hosts?.left?.box ?? [], face: hosts?.left?.face)
        let rightFace = HostFinder.faceOf(box: hosts?.right?.box ?? [], face: hosts?.right?.face)
        let found = [hosts?.left, hosts?.right].compactMap { $0 }.count
        steps.note(found == 1 ? "1 host found" : "\(found) hosts found")

        state = .measuring(0)
        step("measuring", "Listening for who talks when")
        let track = try await MouthTracker.measure(
            asset: asset, info: info, leftFace: leftFace, rightFace: rightFace,
            windows: MouthWindows.pick(duration: info.duration), progress: sink(.measuring))
        try JSONEncoder().encode(track).write(to: dir.appendingPathComponent(mouthName), options: .atomic)

        let size = (try? FileManager.default.attributesOfItem(atPath: audioURL.path)[.size] as? Int) ?? 0
        guard size > 0 else { throw MediaError.noAudio }

        step("create", "Creating the episode")
        let created = try await api.createEpisode(
            fileName: "\(title(for: assetId)).m4a", sizeBytes: size, title: title(for: assetId),
            source: "audio",
            asset: AssetInfo(localId: assetId, duration: info.duration,
                             width: info.displayWidth, height: info.displayHeight, fps: info.fps),
            setup: built.setup)

        let pending = PendingUpload(
            episodeId: created.id, assetId: assetId, audioFile: audioName, mouthFile: mouthName,
            partSize: created.partSize, partCount: created.partCount, mouthSent: false)
        AppLog.info(.api, "Episode created: \(created.partCount) part(s) of \(StepLog.megabytes(created.partSize))")
        store.savePending(pending)
        store.setAsset(assetId, forEpisode: created.id)
        try await finishUpload(pending, api: api)
        return created.id
    }

    private func finishUpload(_ pending: PendingUpload, api: APIClient) async throws {
        state = .uploading(0)
        step("upload", "Uploading")
        var current = pending
        let dir = store.uploadsDirectory
        let audioURL = dir.appendingPathComponent(current.audioFile)
        let mouthURL = dir.appendingPathComponent(current.mouthFile)
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            store.clearPending()
            throw MediaError.fileGone
        }

        if !current.mouthSent {
            let data = try Data(contentsOf: mouthURL)
            let track = try JSONDecoder().decode(MouthTrack.self, from: data)
            let id = current.episodeId
            try await retrying { try await api.putMouth(id, track) }
            current.mouthSent = true
            store.savePending(current)
        }

        let id = current.episodeId
        let have = Set(try await api.uploadedParts(id))
        let total = max(1, current.partCount)
        let partSize = current.partSize
        var sent = have.filter { $0 >= 1 && $0 <= total }.count
        if sent > 0 { AppLog.info(.upload, "Resuming: \(sent) of \(total) parts already on the server") }
        steps.note("Part \(min(sent + 1, total)) of \(total)")
        state = .uploading(Double(sent) / Double(total))
        for n in 1...total where !have.contains(n) {
            try Task.checkCancellation()
            let data = try await Task.detached(priority: .userInitiated) {
                try Self.readPart(audioURL, number: n, partSize: partSize)
            }.value
            steps.note("Part \(n) of \(total)")
            let partStart = Date()
            try await retrying { try await api.uploadPart(id, n: n, data: data) }
            AppLog.info(.api, "Part \(n) of \(total) sent (\(StepLog.megabytes(data.count))) "
                + "in \(StepLog.format(Date().timeIntervalSince(partStart)))")
            sent += 1
            state = .uploading(Double(sent) / Double(total))
        }
        steps.note("\(total) of \(total) parts")
        try await retrying { try await api.complete(id) }
        AppLog.info(.api, "Upload complete")

        store.setAsset(current.assetId, forEpisode: id)
        store.clearPending()
        try? FileManager.default.removeItem(at: audioURL)
        try? FileManager.default.removeItem(at: mouthURL)
    }

    nonisolated private static func readPart(_ url: URL, number: Int, partSize: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64((number - 1) * partSize))
        return try handle.read(upToCount: partSize) ?? Data()
    }

    /// Three tries with a short pause; sign-in problems and client errors are not retried.
    @discardableResult
    private func retrying<T>(_ op: @escaping () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try await op()
            } catch {
                attempt += 1
                if attempt >= 3 || isFinal(error) { throw error }
                AppLog.error(.api, "Try \(attempt) failed, trying again: \(Self.describe(error))")
                try await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000)
            }
        }
    }

    private func isFinal(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let api = error as? APIError {
            switch api {
            case .signedOut, .badResponse: return true
            case .server(let status, _): return status >= 400 && status < 500
            case .offline, .timedOut, .unreachable: return false   // network trouble: retry
            }
        }
        return false
    }

    // MARK: progress and messages

    private func sink(_ stage: Stage) -> @Sendable (Double) -> Void {
        { [weak self] p in
            Task { @MainActor in self?.update(stage, p) }
        }
    }

    private func update(_ stage: Stage, _ p: Double) {
        guard state.isBusy else { return }
        switch stage {
        case .download:
            // iCloud only reports progress while it downloads; a late report after the video opened is dropped.
            switch state {
            case .opening:
                step("icloud", "Downloading from iCloud")
            case .downloading:
                break
            default:
                return
            }
            steps.note("\(Int((p * 100).rounded()))%")
            state = .downloading(p)
        case .audio: state = .preparingAudio(p)
        case .hosts: state = .findingHosts(p)
        case .measuring: state = .measuring(p)
        case .uploading: state = .uploading(p)
        }
    }

    private func title(for assetId: String) -> String {
        let date = VideoLoader.creationDate(localId: assetId) ?? Date()
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        return "Episode \(f.string(from: date))"
    }

    private func friendly(_ error: Error) -> String {
        auth?.handle(error)
        if error is CancellationError { return "Stopped. Tap Try again to continue." }
        if let media = error as? MediaError { return media.localizedDescription }
        if let api = error as? APIError { return friendlyMessage(for: api) }
        if error is URLError { return friendlyMessage(for: error) }
        return "Something went wrong. Tap Try again."
    }

    private func beginBackground() {
        guard background == .invalid else { return }
        background = UIApplication.shared.beginBackgroundTask(withName: "TiffTokUpload") { [weak self] in
            AppLog.info(.upload, "iOS ended background time: the steps wait until \(AppInfo.name) is open again")
            Task { @MainActor in self?.endBackground() }
        }
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }
}
