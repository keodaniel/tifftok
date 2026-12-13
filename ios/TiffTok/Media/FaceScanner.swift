import AVFoundation
import CoreGraphics
import Foundation
import TiffTokCore
import UIKit
import Vision

struct FaceScan: Sendable {
    var times: [Double]
    /// Per sampled frame, the face boxes `[x, y, w, h]` in display pixels.
    var framesBoxes: [[[Double]]]
}

/// Finds faces on ~40 frames spread over the video (the phone's version of `faces.sample_faces`).
enum FaceScanner {
    static func scan(
        asset: AVAsset, info: VideoInfo, count: Int = 40,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> FaceScan {
        let times = HostFinder.sampleTimes(duration: info.duration, count: count)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)

        var all: [[[Double]]] = []
        for (i, t) in times.enumerated() {
            try Task.checkCancellation()
            var boxes: [[Double]] = []
            let when = CMTime(seconds: t, preferredTimescale: 600)
            if let result = try? await generator.image(at: when) {
                boxes = faces(in: result.image, displayWidth: info.displayWidth, displayHeight: info.displayHeight)
            }
            all.append(boxes)
            progress(Double(i + 1) / Double(times.count))
        }
        return FaceScan(times: times, framesBoxes: all)
    }

    /// Vision face rectangles, converted from normalized bottom-left boxes to top-left display pixels.
    static func faces(in image: CGImage, displayWidth: Double, displayHeight: Double) -> [[Double]] {
        guard image.width > 0, image.height > 0 else { return [] }
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        let found = request.results ?? []
        return found.map { obs -> [Double] in
            let bb = obs.boundingBox
            let x = Double(bb.minX) * displayWidth
            let y = (1 - Double(bb.maxY)) * displayHeight
            return [x.rounded(), y.rounded(), (Double(bb.width) * displayWidth).rounded(), (Double(bb.height) * displayHeight).rounded()]
        }
    }

    /// A still frame from the phone's own video (what the speaker setup sheet shows).
    static func still(asset: AVAsset, at seconds: Double, maxWidth: CGFloat = 1280) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxWidth, height: maxWidth)
        let when = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        guard let result = try? await generator.image(at: when) else { return nil }
        return UIImage(cgImage: result.image)
    }

    /// The still at about a third of the video, loaded from Photos by id.
    static func still(localId: String, fraction: Double = 1.0 / 3.0) async -> UIImage? {
        guard (try? await VideoLoader.ensureAccess()) != nil,
              let asset = try? await VideoLoader.requestAsset(localId: localId),
              let duration = try? await asset.load(.duration).seconds, duration.isFinite
        else { return nil }
        return await still(asset: asset, at: duration * fraction)
    }
}
