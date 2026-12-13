import AVFoundation
import CoreImage
import CoreVideo
import TiffTokCore

// Landscape (1920x1080) rendering of the full episode: the keep ranges are stitched into one
// composition and each planned shot crops the source. No captions are burned in.

/// One shot in composition time (seconds from the start of the edited episode).
struct EpisodeShotSpec {
    var start: Double
    var end: Double
    /// "wide", "close_left" or "close_right".
    var framing: String
    /// Source display pixels, top-left origin; nil means the whole frame.
    var crop: CGRect?
}

/// Everything the compositor needs to draw any frame of the episode.
final class EpisodeRenderSpec: @unchecked Sendable {
    let shots: [EpisodeShotSpec]
    let displaySize: CGSize
    /// Maps a natural (buffer) Core Image image, y up, to display orientation with origin at zero.
    let toDisplay: CGAffineTransform

    init(shots: [EpisodeShotSpec], naturalSize: CGSize, transform: CGAffineTransform) {
        self.shots = shots
        let flipNatural = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: naturalSize.height)
        let rect = CGRect(origin: .zero, size: naturalSize).applying(transform)
        let flipDisplay = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -rect.minX, ty: rect.maxY)
        self.toDisplay = flipNatural.concatenating(transform).concatenating(flipDisplay)
        self.displaySize = CGSize(width: abs(rect.width), height: abs(rect.height))
    }

    func shot(at t: Double) -> EpisodeShotSpec? {
        if let hit = shots.first(where: { $0.start <= t && t < $0.end }) { return hit }
        return t < (shots.first?.start ?? 0) ? shots.first : shots.last
    }
}

final class EpisodeInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = false
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let spec: EpisodeRenderSpec

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, spec: EpisodeRenderSpec) {
        self.timeRange = timeRange
        self.requiredSourceTrackIDs = [NSNumber(value: trackID)]
        self.spec = spec
        super.init()
    }
}

enum EpisodeFrameDrawer {
    static let out = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    static func draw(source: CIImage, spec: EpisodeRenderSpec, at t: Double) -> CIImage {
        let display = source.transformed(by: spec.toDisplay)
        let size = spec.displaySize
        let black = CIImage(color: CIColor.black).cropped(to: out)
        if let shot = spec.shot(at: t), shot.framing != "wide", let crop = shot.crop,
           let close = fill(display: display, size: size, box: crop) {
            return close.composited(over: black)
        }
        return fit(display: display, size: size).composited(over: black)
    }

    /// Scales the box (display pixels, top-left) to cover the output, centred on the box.
    private static func fill(display: CIImage, size: CGSize, box: CGRect) -> CIImage? {
        guard box.width > 1, box.height > 1 else { return nil }
        let flippedY: CGFloat = size.height - box.origin.y - box.height
        let ciBox = CGRect(x: box.origin.x, y: flippedY, width: box.width, height: box.height)
            .intersection(display.extent)
        guard !ciBox.isNull, ciBox.width > 1, ciBox.height > 1 else { return nil }
        let sx: CGFloat = out.width / ciBox.width
        let sy: CGFloat = out.height / ciBox.height
        let scale: CGFloat = max(sx, sy)
        let move = CGAffineTransform(translationX: -ciBox.midX, y: -ciBox.midY)
        let zoom = CGAffineTransform(scaleX: scale, y: scale)
        let place = CGAffineTransform(translationX: out.midX, y: out.midY)
        let t = move.concatenating(zoom).concatenating(place)
        return display.transformed(by: t).cropped(to: out)
    }

    /// The whole frame scaled to fit 1920x1080, centred.
    private static func fit(display: CIImage, size: CGSize) -> CIImage {
        let w: CGFloat = max(size.width, 1)
        let h: CGFloat = max(size.height, 1)
        let sx: CGFloat = out.width / w
        let sy: CGFloat = out.height / h
        let scale: CGFloat = min(sx, sy)
        let x: CGFloat = (out.width - w * scale) / 2
        let y: CGFloat = (out.height - h * scale) / 2
        let t = CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(translationX: x, y: y))
        return display.transformed(by: t).cropped(to: out)
    }
}

/// Custom compositor: one source video track in, 1920x1080 frames out.
final class EpisodeCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let queue = DispatchQueue(label: "tifftok.episode.compositor")
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace: CGColorSpace? = CGColorSpace(name: CGColorSpace.itur_709)

    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
    }

    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async { [self] in
            guard let instruction = request.videoCompositionInstruction as? EpisodeInstruction,
                  let trackID = request.sourceTrackIDs.first?.int32Value,
                  let sourceBuffer = request.sourceFrame(byTrackID: trackID)
            else {
                request.finish(with: NSError(domain: "TiffTok.EpisodeCompositor", code: 1,
                                             userInfo: [NSLocalizedDescriptionKey: "A video frame was missing."]))
                return
            }
            guard let target = request.renderContext.newPixelBuffer() else {
                request.finish(with: NSError(domain: "TiffTok.EpisodeCompositor", code: 2,
                                             userInfo: [NSLocalizedDescriptionKey: "No output buffer."]))
                return
            }
            let t = request.compositionTime.seconds
            let source = CIImage(cvPixelBuffer: sourceBuffer)
            let frame = EpisodeFrameDrawer.draw(source: source, spec: instruction.spec, at: t)
            context.render(frame, to: target, bounds: EpisodeFrameDrawer.out, colorSpace: colorSpace)
            request.finish(withComposedVideoFrame: target)
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        queue.sync {}
    }
}

enum EpisodeComposition {
    /// Keep pieces shorter than this are dropped so the join ramps never overlap.
    static let minPiece: Double = 0.1
    static let rampSeconds: Double = 0.03
    private static let scale: CMTimeScale = 60000

    /// The keep ranges the composition really uses (source seconds).
    static func usable(_ keep: [[Double]], sourceDuration: Double) -> [[Double]] {
        var out: [[Double]] = []
        for r in EditMath.normalise(keep) {
            let s: Double = max(0, r[0])
            let e: Double = min(sourceDuration, r[1])
            if e - s >= minPiece { out.append([s, e]) }
        }
        return out
    }

    private static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: scale)
    }

    /// Stitches `keep` (source seconds) into one composition, plans the shots and sets up the
    /// 1920x1080 video composition and the audio mix (loudness gain, short ramps at every join).
    static func build(asset: AVAsset, info: VideoInfo, bundle: EditBundle, keep rawKeep: [[Double]]) async throws -> BuiltClip {
        let keep = usable(rawKeep, sourceDuration: info.duration)
        guard !keep.isEmpty else { throw ClipCompositionError.insertFailed }
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let sourceVideo = videoTracks.first else { throw ClipCompositionError.noVideoTrack }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw ClipCompositionError.insertFailed }
        var audioTrack: AVMutableCompositionTrack?
        if audioTracks.first != nil {
            audioTrack = composition.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        }

        var cursor = CMTime.zero
        var joins: [Double] = []
        for (i, r) in keep.enumerated() {
            let range = CMTimeRange(start: time(r[0]), duration: time(r[1] - r[0]))
            do {
                try videoTrack.insertTimeRange(range, of: sourceVideo, at: cursor)
            } catch {
                throw ClipCompositionError.insertFailed
            }
            if let audioTrack, let sourceAudio = audioTracks.first {
                try? audioTrack.insertTimeRange(range, of: sourceAudio, at: cursor)
            }
            if i > 0 { joins.append(cursor.seconds) }
            cursor = CMTimeAdd(cursor, range.duration)
        }
        let total: Double = cursor.seconds

        var audioMix: AVMutableAudioMix?
        if let audioTrack {
            let db = ClipComposition.gainDb(
                integratedLufs: bundle.loudness?.integratedLufs, truePeakDb: bundle.loudness?.truePeakDb)
            if db != nil || !joins.isEmpty {
                let linear: Float = Float(pow(10.0, (db ?? 0) / 20.0))
                let params = AVMutableAudioMixInputParameters(track: audioTrack)
                params.setVolume(linear, at: .zero)
                for t in joins {
                    let down = CMTimeRange(start: time(t - rampSeconds), duration: time(rampSeconds))
                    let up = CMTimeRange(start: time(t), duration: time(rampSeconds))
                    params.setVolumeRamp(fromStartVolume: linear, toEndVolume: 0, timeRange: down)
                    params.setVolumeRamp(fromStartVolume: 0, toEndVolume: linear, timeRange: up)
                }
                let mix = AVMutableAudioMix()
                mix.inputParameters = [params]
                audioMix = mix
            }
        }

        // Shots are planned on the edited timeline from the same keep ranges.
        let frameW = Int(info.displayWidth.rounded())
        let frameH = Int(info.displayHeight.rounded())
        let planned = EpisodePlanner.plan(
            keep: keep, words: bundle.transcript, setup: bundle.setup, frameWidth: frameW, frameHeight: frameH)
        var shots: [EpisodeShotSpec] = []
        for s in planned {
            var crop: CGRect?
            if s.crop.count >= 4 {
                crop = CGRect(x: Double(s.crop[0]), y: Double(s.crop[1]),
                              width: Double(s.crop[2]), height: Double(s.crop[3]))
            }
            shots.append(EpisodeShotSpec(start: s.start, end: s.end, framing: s.framing, crop: crop))
        }

        let spec = EpisodeRenderSpec(
            shots: shots, naturalSize: CGSize(width: info.naturalWidth, height: info.naturalHeight),
            transform: info.transform)
        let instruction = EpisodeInstruction(
            timeRange: CMTimeRange(start: .zero, duration: cursor), trackID: videoTrack.trackID, spec: spec)
        let video = AVMutableVideoComposition()
        video.customVideoCompositorClass = EpisodeCompositor.self
        video.renderSize = CGSize(width: 1920, height: 1080)
        video.frameDuration = CMTime(value: 1, timescale: 30)
        video.instructions = [instruction]
        video.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        video.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        video.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        return BuiltClip(composition: composition, videoComposition: video, audioMix: audioMix, duration: total)
    }
}
