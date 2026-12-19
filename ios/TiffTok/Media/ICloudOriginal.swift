import AVFoundation
import Foundation
import Photos
import TiffTokCore

/// Gets a Photos video that lives only in iCloud by downloading its file directly (task 27).
///
/// `PHImageManager.requestAVAsset` with network access hands back a playable video, and for an
/// iCloud-only original it was much slower than Photos' own download of the same original.
/// `PHAssetResourceManager` is Apple's API for an asset's underlying file: it streams the original
/// bytes to us, the copy is ours (so the clip editor and exports open it at once afterwards), and
/// the log gets a real speed in MB/s to compare with Photos.
enum ICloudOriginal {
    private static var folder: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let url = base.appendingPathComponent("icloud-originals", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The file this phone already downloaded for this version of the video, if any.
    static func cached(_ asset: PHAsset) -> URL? {
        let stem = OriginalCache.baseName(localId: asset.localIdentifier, modified: asset.modificationDate)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        guard let hit = files.first(where: {
            $0.deletingPathExtension().lastPathComponent == stem && $0.pathExtension != "part"
        }) else { return nil }
        // Touch it so pruning keeps the video in use.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: hit.path)
        return hit
    }

    /// The file that holds the current version of the video: the edited render when the video was
    /// edited in Photos (what `requestAVAsset` returns by default), otherwise the original. Nil for
    /// a slow-motion video, which Photos assembles itself; those keep the old path.
    static func resource(for asset: PHAsset) -> PHAssetResource? {
        if asset.mediaSubtypes.contains(.videoHighFrameRate) { return nil }
        let resources = PHAssetResource.assetResources(for: asset)
        return resources.first(where: { $0.type == .fullSizeVideo })
            ?? resources.first(where: { $0.type == .video })
    }

    /// Downloads the resource from iCloud into the cache and returns the file. `progress` (0...1,
    /// any thread) comes from Photos while it downloads. Cancelling the task cancels the download.
    static func download(
        _ asset: PHAsset, resource: PHAssetResource, progress: (@Sendable (Double) -> Void)?
    ) async throws -> URL {
        let stem = OriginalCache.baseName(localId: asset.localIdentifier, modified: asset.modificationDate)
        let ext = (resource.originalFilename as NSString).pathExtension
        let fileExt = ext.isEmpty ? "mov" : ext.lowercased()
        let target = folder.appendingPathComponent(stem).appendingPathExtension(fileExt)
        // Task 28: a name of its own per download, kept safe from pruning until it finishes, so
        // another video's download (or the one Try again replaced) can't delete it mid-way.
        let part = folder.appendingPathComponent(OriginalCache.partName(base: stem, ext: fileExt, download: UUID()))
        let inFlight = InFlight.shared.add(part.lastPathComponent)
        defer { InFlight.shared.remove(part.lastPathComponent) }
        prune(protecting: inFlight)

        let fm = FileManager.default
        try? fm.removeItem(at: part)
        guard fm.createFile(atPath: part.path, contents: nil) else { throw MediaError.readFailed("cache file") }
        let handle = try FileHandle(forWritingTo: part)

        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        if let progress {
            options.progressHandler = { value in progress(min(1, max(0, value))) }
        }
        let started = Date()
        let request = ResourceDownload(handle: handle)
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    request.start(cont) { request in
                        PHAssetResourceManager.default().requestData(
                            for: resource, options: options,
                            dataReceivedHandler: { data in request.write(data) },
                            completionHandler: { error in request.complete(error) })
                    }
                }
            } onCancel: {
                request.cancel()
            }
        } catch {
            try? handle.close()
            try? fm.removeItem(at: part)
            throw error
        }
        try handle.close()
        try? fm.removeItem(at: target)
        try fm.moveItem(at: part, to: target)
        let seconds = Date().timeIntervalSince(started)
        AppLog.info(.media, "iCloud download: \(StepLog.megabytes(request.bytes)) in \(StepLog.format(seconds)) "
            + "(\(OriginalCache.rate(bytes: request.bytes, seconds: seconds)))")
        return target
    }

    /// Deletes older downloads so only the newest few originals stay on the phone.
    private static func prune(protecting: Set<String>) {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let files: [(name: String, modified: Date)] = urls.map { url in
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return (url.lastPathComponent, date)
        }
        for name in OriginalCache.toRemove(files, protecting: protecting) {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}

/// The unfinished downloads in progress right now, which pruning must leave alone.
private final class InFlight: @unchecked Sendable {
    static let shared = InFlight()
    private let lock = NSLock()
    private var names: Set<String> = []

    /// Adds `name` and returns every download in progress, this one included.
    func add(_ name: String) -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        names.insert(name)
        return names
    }

    func remove(_ name: String) {
        lock.lock()
        names.remove(name)
        lock.unlock()
    }
}

/// One `PHAssetResourceManager` data request: writes the bytes to a file, can be cancelled from
/// any thread, and resumes its caller once.
private final class ResourceDownload: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private var continuation: CheckedContinuation<Void, Error>?
    private var requestId: PHAssetResourceDataRequestID?
    private var cancelled = false
    private var finished = false
    private var writeError: Error?
    private(set) var bytes = 0

    init(handle: FileHandle) { self.handle = handle }

    func start(_ cont: CheckedContinuation<Void, Error>, request: (ResourceDownload) -> PHAssetResourceDataRequestID) {
        lock.lock()
        if cancelled {
            finished = true
            lock.unlock()
            cont.resume(throwing: CancellationError())
            return
        }
        continuation = cont
        lock.unlock()
        let id = request(self)
        lock.lock()
        let cancelNow = cancelled
        if !cancelNow { requestId = id }
        lock.unlock()
        if cancelNow { PHAssetResourceManager.default().cancelDataRequest(id) }
    }

    func write(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, writeError == nil else { return }
        do {
            try handle.write(contentsOf: data)
            bytes += data.count
        } catch {
            // Usually a full phone. Stop the download; `complete` reports it.
            writeError = error
            if let id = requestId { PHAssetResourceManager.default().cancelDataRequest(id) }
        }
    }

    func complete(_ error: Error?) {
        lock.lock()
        let failure: Error? = writeError.map { MediaError.readFailed("writing the download: \($0)") }
            ?? (cancelled ? CancellationError() : error)
        lock.unlock()
        finish(failure.map { .failure($0) } ?? .success(()))
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let id = requestId
        lock.unlock()
        if let id { PHAssetResourceManager.default().cancelDataRequest(id) }
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<Void, Error>) {
        lock.lock()
        guard !finished, let cont = continuation else {
            lock.unlock()
            return
        }
        finished = true
        continuation = nil
        lock.unlock()
        cont.resume(with: result)
    }
}
