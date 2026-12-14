import AVFoundation
import Photos
import SwiftUI
import UIKit

/// Small still frames for the episode cards: made once from the video on this phone, kept as a
/// JPEG in Caches keyed by episode id, and read off the main thread.
enum ThumbnailStore {
    private static let memory = NSCache<NSString, UIImage>()
    private static let side: CGFloat = 168

    private static var folder: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let url = base.appendingPathComponent("episode-thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func fileURL(_ episodeId: String) -> URL {
        let safe = episodeId.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return folder.appendingPathComponent("\(safe).jpg")
    }

    /// The video this phone holds for an episode (demo mode maps the demo episodes to the synthetic video).
    private static func videoAssetId(forEpisode id: String) -> String? {
        if let id = LocalStore.shared.assetId(forEpisode: id) { return id }
        if DemoMode.isOn && id == DemoStore.videoId { return SyntheticVideo.fileURLString }
        return nil
    }

    /// The cached or freshly made thumbnail; nil when the video isn't on this phone.
    static func thumbnail(episodeId: String) async -> UIImage? {
        let key = episodeId as NSString
        if let hit = memory.object(forKey: key) { return hit }
        guard let assetId = videoAssetId(forEpisode: episodeId) else { return nil }
        let url = fileURL(episodeId)
        let fromDisk: UIImage? = await Task.detached(priority: .utility) { () -> UIImage? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return UIImage(data: data)
        }.value
        if let fromDisk {
            memory.setObject(fromDisk, forKey: key)
            return fromDisk
        }
        guard let made = await makeStill(assetId: assetId) else { return nil }
        memory.setObject(made, forKey: key)
        await Task.detached(priority: .utility) { () -> Void in
            if let data = made.jpegData(compressionQuality: 0.7) { try? data.write(to: url, options: .atomic) }
        }.value
        return made
    }

    static func forget(episodeId: String) {
        memory.removeObject(forKey: episodeId as NSString)
        try? FileManager.default.removeItem(at: fileURL(episodeId))
    }

    private static func makeStill(assetId: String) async -> UIImage? {
        if assetId.hasPrefix("file://") {
            guard let asset = try? await VideoLoader.requestAsset(localId: assetId),
                  let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0
            else { return nil }
            return await FaceScanner.still(asset: asset, at: duration / 3.0, maxWidth: side * 2)
        }
        return await photosThumbnail(assetId)
    }

    /// Photos' own small image: quick, and never downloads from iCloud just for a card.
    private static func photosThumbnail(_ localId: String) async -> UIImage? {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { return nil }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localId], options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .fastFormat
        options.resizeMode = .fast
        let once = OnceFlag()
        let target = CGSize(width: side * 2, height: side * 2)
        return await withCheckedContinuation { (cont: CheckedContinuation<UIImage?, Never>) in
            PHImageManager.default().requestImage(for: asset, targetSize: target, contentMode: .aspectFill,
                                                  options: options) { image, _ in
                guard once.fire() else { return }
                cont.resume(returning: image)
            }
        }
    }
}

/// The square picture on an episode card: a real frame when the video is on this phone, the waveform otherwise.
struct EpisodeThumbnail: View {
    let episodeId: String
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.gradient)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                Image(systemName: "waveform").foregroundStyle(.white)
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
        .task(id: episodeId) {
            let found = await ThumbnailStore.thumbnail(episodeId: episodeId)
            withAnimation(.easeIn(duration: 0.2)) { image = found }
        }
    }
}
