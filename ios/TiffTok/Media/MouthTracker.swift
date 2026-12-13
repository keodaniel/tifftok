import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import TiffTokCore

/// Mouth movement per host at 5 samples/s inside about 30 windows of 8 s (the phone's version of
/// `faces.sample_mouth`): mean absolute grey difference between consecutive samples in the lower
/// third of each host's face box, on 0-255 grey levels.
enum MouthTracker {
    static func measure(
        asset: AVAsset, info: VideoInfo, leftFace: [Double], rightFace: [Double],
        windows: [MouthWindows.Window], progress: @escaping @Sendable (Double) -> Void
    ) async throws -> MouthTrack {
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else { throw MediaError.noVideo }
        let left = lowerThird(leftFace, info)
        let right = lowerThird(rightFace, info)

        let samples = try await Task.detached(priority: .userInitiated) { () -> [MouthSample] in
            var out: [MouthSample] = []
            for (i, w) in windows.enumerated() {
                try Task.checkCancellation()
                // One bad window (decoder hiccup) must not sink the whole track.
                if let part = try? measureWindow(asset: asset, track: track, info: info, left: left, right: right, window: w) {
                    out.append(contentsOf: part)
                }
                progress(Double(i + 1) / Double(windows.count))
            }
            return out
        }.value
        return MouthTrack(rate: HostFinder.rate, samples: samples)
    }

    /// Lower third of a face box (display pixels), as a rectangle in the natural buffer space.
    private static func lowerThird(_ face: [Double], _ info: VideoInfo) -> CGRect {
        guard face.count >= 4 else { return .zero }
        let r = CGRect(x: face[0], y: face[1] + 2 * face[3] / 3, width: face[2], height: face[3] / 3)
        return info.naturalRect(fromDisplay: r)
    }

    private static func measureWindow(
        asset: AVAsset, track: AVAssetTrack, info: VideoInfo,
        left: CGRect, right: CGRect, window: MouthWindows.Window
    ) throws -> [MouthSample] {
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange),
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MediaError.readFailed("cannot add output") }
        reader.add(output)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: window.start, preferredTimescale: 600),
            duration: CMTime(seconds: window.length, preferredTimescale: 600))
        guard reader.startReading() else { throw MediaError.readFailed(reader.error?.localizedDescription ?? "reader") }

        let rate = Double(HostFinder.rate)
        var k = 0
        var prevLeft: [UInt8] = []
        var prevRight: [UInt8] = []
        var out: [MouthSample] = []

        while let sample = output.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            let target = window.start + Double(k) / rate
            if pts < target - 0.001 { continue }
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let l = grey(buffer, region: left, info: info)
            let r = grey(buffer, region: right, info: info)
            if k > 0, !prevLeft.isEmpty, prevLeft.count == l.count, prevRight.count == r.count {
                out.append(MouthSample(
                    t: (target * 100).rounded() / 100,
                    left: MouthWindows.energy(l, prevLeft),
                    right: MouthWindows.energy(r, prevRight)))
            }
            prevLeft = l
            prevRight = r
            k += 1
            while window.start + Double(k) / rate <= pts { k += 1 }
        }
        reader.cancelReading()
        return out
    }

    /// The Y (luma) plane inside `region` (natural buffer coordinates), subsampled to about 48 x 16 values.
    private static func grey(_ buffer: CVPixelBuffer, region: CGRect, info: VideoInfo) -> [UInt8] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferIsPlanar(buffer), let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return [] }
        let bw = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let bh = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        guard bw > 0, bh > 0, info.naturalWidth > 0, info.naturalHeight > 0, !region.isEmpty else { return [] }
        let sx = Double(bw) / info.naturalWidth
        let sy = Double(bh) / info.naturalHeight
        let x0 = max(0, Int(Double(region.minX) * sx))
        let x1 = min(bw, Int(Double(region.maxX) * sx))
        let y0 = max(0, Int(Double(region.minY) * sy))
        let y1 = min(bh, Int(Double(region.maxY) * sy))
        guard x1 - x0 > 1, y1 - y0 > 1 else { return [] }
        let stepX = max(1, (x1 - x0) / 48)
        let stepY = max(1, (y1 - y0) / 16)
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        var values: [UInt8] = []
        values.reserveCapacity(((x1 - x0) / stepX + 1) * ((y1 - y0) / stepY + 1))
        var y = y0
        while y < y1 {
            var x = x0
            while x < x1 {
                values.append(pixels[y * stride + x])
                x += stepX
            }
            y += stepY
        }
        return values
    }
}
