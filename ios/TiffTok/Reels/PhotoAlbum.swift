import AVFoundation
import Photos
import UIKit

enum PhotoAlbumError: LocalizedError {
    case noAccess
    case failed

    var errorDescription: String? {
        switch self {
        case .noAccess:
            return "\(AppInfo.name) can't save to Photos. Turn on Photos access in Settings, then try again."
        case .failed:
            return "Couldn't save to Photos. Make sure there's free space on your phone, then try again."
        }
    }
}

/// Collects the Photos ids made inside a change block.
private final class IdBox: @unchecked Sendable {
    var first: String?
    var second: String?
}

/// Saves Reels and their covers into an album named after the show.
enum PhotoAlbum {
    static func ensureAccess() async throws {
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard status == .authorized || status == .limited else { throw PhotoAlbumError.noAccess }
    }

    /// Saves the video (and the cover image, when given) into the album. Returns their Photos ids.
    static func save(video: URL, cover: UIImage?, album name: String) async throws -> (video: String, cover: String?) {
        try await ensureAccess()
        let album = try await findOrCreateAlbum(named: name)
        let ids = IdBox()
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let req = PHAssetCreationRequest.forAsset()
                req.addResource(with: .video, fileURL: video, options: nil)
                var placeholders: [PHObjectPlaceholder] = []
                if let p = req.placeholderForCreatedAsset {
                    ids.first = p.localIdentifier
                    placeholders.append(p)
                }
                if let cover, let data = cover.jpegData(compressionQuality: 0.92) {
                    let img = PHAssetCreationRequest.forAsset()
                    img.addResource(with: .photo, data: data, options: nil)
                    if let p = img.placeholderForCreatedAsset {
                        ids.second = p.localIdentifier
                        placeholders.append(p)
                    }
                }
                if let album, let change = PHAssetCollectionChangeRequest(for: album) {
                    change.addAssets(placeholders as NSArray)
                }
            }
        } catch {
            throw PhotoAlbumError.failed
        }
        guard let videoId = ids.first else { throw PhotoAlbumError.failed }
        return (videoId, ids.second)
    }

    /// Saves one image (a new cover) into the album.
    static func save(image: UIImage, album name: String) async throws -> String {
        try await ensureAccess()
        let album = try await findOrCreateAlbum(named: name)
        let ids = IdBox()
        do {
            try await PHPhotoLibrary.shared().performChanges {
                guard let data = image.jpegData(compressionQuality: 0.92) else { return }
                let req = PHAssetCreationRequest.forAsset()
                req.addResource(with: .photo, data: data, options: nil)
                if let p = req.placeholderForCreatedAsset {
                    ids.first = p.localIdentifier
                    if let album, let change = PHAssetCollectionChangeRequest(for: album) {
                        change.addAssets([p] as NSArray)
                    }
                }
            }
        } catch {
            throw PhotoAlbumError.failed
        }
        guard let id = ids.first else { throw PhotoAlbumError.failed }
        return id
    }

    /// The show's album. With limited Photos access an album can't always be made: then nil, and
    /// the Reel still lands in Recents.
    private static func findOrCreateAlbum(named name: String) async throws -> PHAssetCollection? {
        let title = name.isEmpty ? AppInfo.name : name
        if let found = find(title) { return found }
        let ids = IdBox()
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                ids.first = req.placeholderForCreatedAssetCollection.localIdentifier
            }
        } catch {
            return nil
        }
        guard let placeholderId = ids.first else { return find(title) }
        return PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [placeholderId], options: nil).firstObject
    }

    private static func find(_ title: String) -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", title)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject
    }

    /// A frame of the exported Reel, full size, for the cover.
    static func frame(of video: URL, at seconds: Double, maxWidth: CGFloat = 1080) async -> UIImage? {
        let asset = AVURLAsset(url: video)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxWidth, height: maxWidth * 16 / 9)
        gen.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30)
        gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        guard let result = try? await gen.image(at: time) else { return nil }
        return UIImage(cgImage: result.image)
    }
}
