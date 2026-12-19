import AVFoundation
import CoreGraphics
import Foundation
import Photos
import TiffTokCore

/// Friendly failures of the on-phone media work. Every case reads fine on the Home card.
enum MediaError: LocalizedError {
    case photosAccess
    case assetMissing
    case noAudio
    case noVideo
    case fileGone
    case readFailed(String)

    var errorDescription: String? {
        switch self {
        case .photosAccess:
            return "\(AppInfo.name) needs access to your videos. Allow it in Settings > \(AppInfo.name) > Photos, then try again."
        case .assetMissing:
            return "\(AppInfo.name) couldn't open that video. If it lives in iCloud, make sure you're online and try again."
        case .noAudio:
            return "This video has no sound, so there is nothing to upload."
        case .noVideo:
            return "This file doesn't look like a video."
        case .fileGone:
            return "The prepared audio is gone. Pick the video again."
        case .readFailed:
            return "\(AppInfo.name) couldn't read this video. Try again, or pick it again."
        }
    }
}

/// What the phone needs to know about the video track. Sizes are the display size (after the
/// track's preferred transform); `transform` maps natural buffer coordinates to display coordinates.
struct VideoInfo: Sendable {
    var duration: Double
    var naturalWidth: Double
    var naturalHeight: Double
    var displayWidth: Double
    var displayHeight: Double
    var fps: Double
    var transform: CGAffineTransform

    /// A display-space rectangle expressed in the natural (unrotated) buffer space.
    func naturalRect(fromDisplay r: CGRect) -> CGRect {
        r.applying(transform.inverted())
    }
}

/// Lets a callback-style API resume a continuation exactly once.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false

    func fire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if fired { return false }
        fired = true
        return true
    }
}

/// One Photos video request that can be cancelled from any thread and resumes its caller once.
final class PhotosVideoRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<AVAsset, Error>?
    private var requestId: PHImageRequestID?
    private var cancelled = false
    private var finished = false

    func start(_ cont: CheckedContinuation<AVAsset, Error>, request: (PhotosVideoRequest) -> PHImageRequestID) {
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
        if cancelNow { PHImageManager.default().cancelImageRequest(id) }
    }

    func finish(_ result: Result<AVAsset, Error>) {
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

    func cancel() {
        lock.lock()
        cancelled = true
        let id = requestId
        lock.unlock()
        if let id { PHImageManager.default().cancelImageRequest(id) }
        finish(.failure(CancellationError()))
    }
}

enum VideoLoader {
    static func ensureAccess() async throws {
        if DemoMode.isOn { return }  // no Photos prompt in demo mode
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard status == .authorized || status == .limited else { throw MediaError.photosAccess }
    }

    private static func phAsset(_ localId: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [localId], options: nil).firstObject
    }

    static func creationDate(localId: String) -> Date? {
        if localId.hasPrefix("file://") { return nil }
        return phAsset(localId)?.creationDate
    }

    /// An AVAsset passed between tasks. Assets are only read once open, so sharing one is safe.
    private struct SharedAsset: @unchecked Sendable {
        let asset: AVAsset
    }

    /// One open (and iCloud download) per video for the whole app (task 28). The Clips and Full
    /// episode tabs, the upload and the thumbnails all join the same one, and leaving a screen
    /// doesn't cancel it.
    private static let opens = SharedLoads<String, SharedAsset> { localId, progress in
        let asset = try await VideoLoader.loadAsset(localId: localId, progress: progress)
        return SharedAsset(asset: asset)
    }

    /// The video as an AVAsset. Downloads it from iCloud when needed; `progress` (0...1, any thread)
    /// is called only while iCloud is downloading, so a video already on the phone never reports any.
    /// A caller that asks while the same video is already opening waits on that open instead of
    /// starting a second download. Cancelling the caller ends only its own wait.
    static func requestAsset(
        localId: String, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> AVAsset {
        if opens.isRunning(localId) {
            AppLog.info(.media, "The original is already opening; waiting on that")
        }
        return try await opens.value(for: localId, progress: progress).asset
    }

    /// Try again: stops a stuck open of this video and starts it afresh for everyone waiting on it.
    static func restart(localId: String) {
        opens.restart(localId)
    }

    private static func loadAsset(
        localId: String, progress: (@Sendable (Double) -> Void)?
    ) async throws -> AVAsset {
        if localId.hasPrefix("file://") {
            // Demo mode (and tests): a local file stands in for a Photos asset.
            if localId == SyntheticVideo.fileURLString { _ = try await SyntheticVideo.shared.ensure() }
            guard let url = URL(string: localId), FileManager.default.fileExists(atPath: url.path) else {
                throw MediaError.assetMissing
            }
            return AVURLAsset(url: url)
        }
        guard let asset = phAsset(localId) else { throw MediaError.assetMissing }
        // Task 27: a copy this phone already downloaded, then the full original if Photos has it
        // on the phone, then a direct download of the file from iCloud. Photos' own request below
        // stays as the fallback (slow-motion videos, or a direct download that failed).
        if let file = ICloudOriginal.cached(asset) {
            AppLog.info(.media, "Using the original downloaded earlier")
            return AVURLAsset(url: file)
        }
        if let local = await localOriginal(asset) { return local }
        try Task.checkCancellation()
        if let resource = ICloudOriginal.resource(for: asset) {
            do {
                AppLog.info(.media, "The original is in iCloud; downloading it")
                let file = try await ICloudOriginal.download(asset, resource: resource, progress: progress)
                return AVURLAsset(url: file)
            } catch let error as CancellationError {
                throw error
            } catch {
                AppLog.error(.media, "Direct iCloud download failed, asking Photos instead: "
                    + String(String(describing: error).prefix(200)))
            }
        }
        return try await photosRequest(asset, progress: progress)
    }

    /// The full-quality video when Photos holds it on the phone; nil when it would need iCloud.
    /// A smaller copy kept by Optimize iPhone Storage doesn't count, because uploads and exports
    /// need the full picture.
    private static func localOriginal(_ asset: PHAsset) async -> AVAsset? {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .highQualityFormat
        let once = OnceFlag()
        let found: AVAsset? = await withCheckedContinuation { (cont: CheckedContinuation<AVAsset?, Never>) in
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
                guard once.fire() else { return }
                cont.resume(returning: avAsset)
            }
        }
        guard let found else { return nil }
        guard asset.pixelWidth > 0, asset.pixelHeight > 0,
              let track = try? await found.loadTracks(withMediaType: .video).first,
              let loaded = try? await track.load(.naturalSize, .preferredTransform)
        else { return found }
        let shown = CGRect(origin: .zero, size: loaded.0).applying(loaded.1)
        let long = max(abs(shown.width), abs(shown.height))
        let want = CGFloat(max(asset.pixelWidth, asset.pixelHeight))
        if long + 2 < want {
            AppLog.info(.media, "Photos has only a smaller copy on the phone (\(Int(long)) of \(Int(want)) px)")
            return nil
        }
        return found
    }

    /// Photos' own request, downloading from iCloud when needed (the path before task 27).
    private static func photosRequest(
        _ asset: PHAsset, progress: (@Sendable (Double) -> Void)?
    ) async throws -> AVAsset {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        if let progress {
            options.progressHandler = { value, _, _, _ in progress(min(1, max(0, value))) }
        }
        // Cancelling the calling task cancels the Photos request, so Try again starts afresh (fix H).
        let request = PhotosVideoRequest()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<AVAsset, Error>) in
                request.start(cont) { request in
                    PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                        if let avAsset {
                            request.finish(.success(avAsset))
                        } else if (info?[PHImageCancelledKey] as? Bool) == true {
                            request.finish(.failure(CancellationError()))
                        } else {
                            let error = info?[PHImageErrorKey] as? Error
                            let inCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false
                            AppLog.error(.media, "Photos returned no video (in iCloud: \(inCloud))"
                                + (error.map { ": \($0.localizedDescription)" } ?? ""))
                            request.finish(.failure(MediaError.assetMissing))
                        }
                    }
                }
            }
        } onCancel: {
            request.cancel()
        }
    }

    static func info(_ asset: AVAsset) async throws -> VideoInfo {
        let duration = try await asset.load(.duration).seconds
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else { throw MediaError.noVideo }
        let (size, transform, rate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        guard duration.isFinite, duration > 0, size.width > 0, size.height > 0 else { throw MediaError.noVideo }
        let display = CGRect(origin: .zero, size: size).applying(transform)
        let w = abs(display.width).rounded()
        let h = abs(display.height).rounded()
        return VideoInfo(
            duration: duration,
            naturalWidth: Double(size.width), naturalHeight: Double(size.height),
            displayWidth: w > 0 ? Double(w) : Double(size.width),
            displayHeight: h > 0 ? Double(h) : Double(size.height),
            fps: rate > 0 ? Double(rate) : 30,
            transform: transform)
    }
}
