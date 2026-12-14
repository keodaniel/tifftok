import AVFoundation
import CoreImage
import CoreVideo
import TiffTokCore

enum ClipLayoutKind {
    case single, dual, wide

    init(_ raw: String?) {
        switch raw {
        case "dual": self = .dual
        case "wide": self = .wide
        default: self = .single
        }
    }
}

/// One shot in composition time (seconds from the start of the clip).
struct ShotSpec {
    var start: Double
    var end: Double
    var kind: ClipLayoutKind
    /// "left" / "right". Single uses the first; dual puts the first on top.
    var speakers: [String]
}

/// One caption line in composition time.
struct CaptionLineSpec {
    var words: [Word]
    var start: Double { words.first?.start ?? 0 }
    var end: Double { words.last?.end ?? 0 }
}

/// Everything the compositor needs to draw any frame. Immutable after init, except the renderer's cache.
final class ClipRenderSpec: @unchecked Sendable {
    let shots: [ShotSpec]
    let lines: [CaptionLineSpec]
    let hook: String
    let hookSeconds: Double
    /// Host crop boxes in display pixels (top-left origin).
    let leftBox: CGRect?
    let rightBox: CGRect?
    let displaySize: CGSize
    /// Maps a natural (buffer) Core Image image, y up, to display orientation with origin at zero.
    let toDisplay: CGAffineTransform
    let renderer: CaptionRenderer

    init(shots: [ShotSpec], lines: [CaptionLineSpec], hook: String, hookSeconds: Double,
         leftBox: CGRect?, rightBox: CGRect?, naturalSize: CGSize, transform: CGAffineTransform,
         renderer: CaptionRenderer) {
        self.shots = shots
        self.lines = lines
        self.hook = hook
        self.hookSeconds = hookSeconds
        self.leftBox = leftBox
        self.rightBox = rightBox
        self.renderer = renderer
        // Natural CI (y up) -> natural top-left -> display top-left -> display CI (y up).
        let flipNatural = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: naturalSize.height)
        let rect = CGRect(origin: .zero, size: naturalSize).applying(transform)
        let flipDisplay = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -rect.minX, ty: rect.maxY)
        self.toDisplay = flipNatural.concatenating(transform).concatenating(flipDisplay)
        self.displaySize = CGSize(width: abs(rect.width), height: abs(rect.height))
    }

    func shot(at t: Double) -> ShotSpec? {
        if let hit = shots.first(where: { $0.start <= t && t < $0.end }) { return hit }
        return t < (shots.first?.start ?? 0) ? shots.first : shots.last
    }

    func box(for speaker: String?) -> CGRect? {
        if speaker == "right" { return rightBox ?? leftBox }
        return leftBox ?? rightBox
    }

    /// The caption line showing at time `t` and the highlighted word index, or nil in a pause.
    func captionLine(at t: Double) -> (index: Int, highlight: Int)? {
        var found: Int?
        for (i, line) in lines.enumerated() where line.start <= t + 0.02 {
            found = i
        }
        guard let idx = found else { return nil }
        let line = lines[idx]
        if t > line.end + 0.35 { return nil }
        var highlight = -1
        for (i, w) in line.words.enumerated() where w.start <= t + 0.02 {
            highlight = i
        }
        return (idx, highlight)
    }
}

/// Instruction that spans the whole clip and carries the render spec.
final class ClipInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = false
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let spec: ClipRenderSpec

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, spec: ClipRenderSpec) {
        self.timeRange = timeRange
        self.requiredSourceTrackIDs = [NSNumber(value: trackID)]
        self.spec = spec
        super.init()
    }
}

/// Pure Core Image drawing of one output frame, shared by preview and export.
enum ClipFrameDrawer {
    static let out = CGRect(x: 0, y: 0, width: 1080, height: 1920)

    static func draw(source: CIImage, spec: ClipRenderSpec, at t: Double) -> CIImage {
        let display = source.transformed(by: spec.toDisplay)
        let size = spec.displaySize
        var frame = baseFrame(display: display, size: size, spec: spec, at: t)
        if let line = spec.captionLine(at: t), line.index < spec.lines.count {
            let words = spec.lines[line.index].words
            if let image = spec.renderer.lineImage(words: words, lineIndex: line.index, highlight: line.highlight) {
                frame = image.composited(over: frame)
            }
        }
        if t < spec.hookSeconds, let hook = spec.renderer.hookImage(text: spec.hook) {
            frame = hook.composited(over: frame)
        }
        return frame.cropped(to: out)
    }

    private static func baseFrame(display: CIImage, size: CGSize, spec: ClipRenderSpec, at t: Double) -> CIImage {
        let black = CIImage(color: CIColor.black).cropped(to: out)
        guard let shot = spec.shot(at: t) else { return wide(display: display, size: size).composited(over: black) }
        switch shot.kind {
        case .wide:
            return wide(display: display, size: size).composited(over: black)
        case .dual:
            let first = shot.speakers.first ?? "left"
            let second = shot.speakers.count > 1 ? shot.speakers[1] : (first == "left" ? "right" : "left")
            let topRect = CGRect(x: 0, y: 960, width: 1080, height: 960)
            let bottomRect = CGRect(x: 0, y: 0, width: 1080, height: 960)
            guard let top = fill(display: display, size: size, box: spec.box(for: first), into: topRect),
                  let bottom = fill(display: display, size: size, box: spec.box(for: second), into: bottomRect)
            else { return wide(display: display, size: size).composited(over: black) }
            return top.composited(over: bottom.composited(over: black))
        case .single:
            guard let one = fill(display: display, size: size, box: spec.box(for: shot.speakers.first), into: out)
            else { return wide(display: display, size: size).composited(over: black) }
            return one.composited(over: black)
        }
    }

    /// Scales the box (display pixels, top-left) to cover `rect`, centred on the box.
    private static func fill(display: CIImage, size: CGSize, box: CGRect?, into rect: CGRect) -> CIImage? {
        guard let box, box.width > 1, box.height > 1 else { return nil }
        let flippedY: CGFloat = size.height - box.origin.y - box.height
        let ciBox = CGRect(x: box.origin.x, y: flippedY, width: box.width, height: box.height)
            .intersection(display.extent)
        guard !ciBox.isNull, ciBox.width > 1, ciBox.height > 1 else { return nil }
        let sx: CGFloat = rect.width / ciBox.width
        let sy: CGFloat = rect.height / ciBox.height
        let scale: CGFloat = max(sx, sy)
        let move = CGAffineTransform(translationX: -ciBox.midX, y: -ciBox.midY)
        let zoom = CGAffineTransform(scaleX: scale, y: scale)
        let place = CGAffineTransform(translationX: rect.midX, y: rect.midY)
        let t = move.concatenating(zoom).concatenating(place)
        return display.transformed(by: t).cropped(to: rect)
    }

    /// Full frame at 1080 wide, centred, over a blurred aspect-fill copy of itself.
    private static func wide(display: CIImage, size: CGSize) -> CIImage {
        let w: CGFloat = max(size.width, 1)
        let h: CGFloat = max(size.height, 1)
        let fillScale: CGFloat = max(out.width / w, out.height / h)
        let bgMove = CGAffineTransform(translationX: -w / 2, y: -h / 2)
        let bgZoom = CGAffineTransform(scaleX: fillScale, y: fillScale)
        let bgPlace = CGAffineTransform(translationX: out.midX, y: out.midY)
        let bgT = bgMove.concatenating(bgZoom).concatenating(bgPlace)
        // Blur a quarter-size copy (sigma 10 there equals sigma 40 here), then scale it back up:
        // the same soft background for a sixteenth of the pixels.
        let down: CGFloat = 0.25
        let smallOut = CGRect(x: 0, y: 0, width: out.width * down, height: out.height * down)
        let smallT = bgT.concatenating(CGAffineTransform(scaleX: down, y: down))
        let blurredSmall = display.clampedToExtent()
            .transformed(by: smallT)
            .applyingGaussianBlur(sigma: 10)
            .cropped(to: smallOut)
        let background = blurredSmall
            .transformed(by: CGAffineTransform(scaleX: 1 / down, y: 1 / down))
            .cropped(to: out)
        let fitScale: CGFloat = out.width / w
        let fgHeight: CGFloat = h * fitScale
        let fgY: CGFloat = (out.height - fgHeight) / 2
        let fgT = CGAffineTransform(scaleX: fitScale, y: fitScale)
            .concatenating(CGAffineTransform(translationX: 0, y: fgY))
        let foreground = display.transformed(by: fgT)
        return foreground.composited(over: background).cropped(to: out)
    }
}

/// Switches the speed tests flip to find where export time goes. Production never changes them.
enum RenderTuning {
    /// Render with an explicit Rec. 709 output colour space (false: let Core Image pick).
    static var outputColorSpace = true
    /// Skip all drawing and pass the source frame through (scaled into the output).
    static var sourceOnly = false
    /// Ask AVFoundation for BGRA source frames (false: the decoder's native 4:2:0).
    static var bgraSource = true
    /// Core Image on the CPU instead of the GPU (read when a compositor is created).
    static var softwareRenderer = false
}

/// Custom compositor: one source video track in, 1080x1920 frames out.
final class ClipCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let queue = DispatchQueue(label: "tifftok.clip.compositor")
    private let context = CIContext(options: [
        .cacheIntermediates: false,
        .useSoftwareRenderer: RenderTuning.softwareRenderer,
    ])
    private let colorSpace: CGColorSpace? = CGColorSpace(name: CGColorSpace.itur_709)

    var sourcePixelBufferAttributes: [String: any Sendable]? {
        let format: OSType = RenderTuning.bgraSource
            ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        return [kCVPixelBufferPixelFormatTypeKey as String: Int(format)]
    }

    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async { [self] in
            guard let instruction = request.videoCompositionInstruction as? ClipInstruction,
                  let trackID = request.sourceTrackIDs.first?.int32Value,
                  let sourceBuffer = request.sourceFrame(byTrackID: trackID)
            else {
                request.finish(with: NSError(domain: "TiffTok.ClipCompositor", code: 1,
                                             userInfo: [NSLocalizedDescriptionKey: "A video frame was missing."]))
                return
            }
            guard let target = request.renderContext.newPixelBuffer() else {
                request.finish(with: NSError(domain: "TiffTok.ClipCompositor", code: 2,
                                             userInfo: [NSLocalizedDescriptionKey: "No output buffer."]))
                return
            }
            let t = request.compositionTime.seconds
            let source = CIImage(cvPixelBuffer: sourceBuffer)
            let frame: CIImage = RenderTuning.sourceOnly
                ? source.cropped(to: ClipFrameDrawer.out)
                : ClipFrameDrawer.draw(source: source, spec: instruction.spec, at: t)
            let space: CGColorSpace? = RenderTuning.outputColorSpace ? colorSpace : nil
            context.render(frame, to: target, bounds: ClipFrameDrawer.out, colorSpace: space)
            request.finish(withComposedVideoFrame: target)
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        queue.sync {}
    }
}
