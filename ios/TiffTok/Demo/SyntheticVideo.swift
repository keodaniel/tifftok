import AudioToolbox
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreText
import CoreVideo
import Foundation

/// A two-minute 1920x1080 30 fps H.264 + AAC test video for demo mode and the render-speed tests.
/// Two coloured "hosts" sit left and right; the one whose turn it is (every 7 s) is bright, has a moving mouth,
/// and the tone changes pitch (220 Hz left, 330 Hz right). A timecode runs along the bottom.
/// Written once to Caches; the actor makes sure two callers never write it at the same time.
actor SyntheticVideo {
    static let shared = SyntheticVideo()

    static let duration: Double = 120
    static let width: Int = 1920
    static let height: Int = 1080
    static let fps: Int = 30
    /// Seconds each host talks before the other takes over.
    static let turnSeconds: Double = 7

    /// Host boxes and faces in frame pixels, top-left origin. Demo setup and bundle use the same numbers.
    static let leftBox: [Double] = [120, 180, 720, 720]
    static let rightBox: [Double] = [1080, 180, 720, 720]
    static let leftFace: [Double] = [380, 260, 200, 200]
    static let rightFace: [Double] = [1340, 260, 200, 200]

    nonisolated static var fileURL: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("demo-source-v1.mp4")
    }

    /// The id the demo uses where the real app has a Photos asset id.
    nonisolated static var fileURLString: String { fileURL.absoluteString }

    private var running: Task<URL, Error>?

    /// The video's URL, writing the file first when it isn't there yet.
    func ensure() async throws -> URL {
        if let running { return try await running.value }
        let task = Task { try await Self.produce() }
        running = task
        do {
            return try await task.value
        } catch {
            running = nil
            throw error
        }
    }

    private static func produce() async throws -> URL {
        let url = fileURL
        if FileManager.default.fileExists(atPath: url.path) {
            let existing = AVURLAsset(url: url)
            if let d = try? await existing.load(.duration).seconds, d.isFinite, d >= duration - 1 { return url }
            try? FileManager.default.removeItem(at: url)
        }
        let temp = url.deletingLastPathComponent().appendingPathComponent("demo-source-writing.mp4")
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try write(to: temp)
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: temp, to: url)
        return url
    }

    // MARK: Writing

    private struct WriteError: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    static func isLeftSpeaking(at t: Double) -> Bool {
        Int(t / turnSeconds) % 2 == 0
    }

    private static func write(to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 6_000_000,
                AVVideoMaxKeyFrameIntervalKey: fps,
            ] as [String: Any],
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            ])

        let sampleRate: Double = 44_100
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
            mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var formatOut: CMAudioFormatDescription?
        let formatStatus = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &formatOut)
        guard formatStatus == noErr, let format = formatOut else { throw WriteError(text: "audio format") }
        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ]
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings, sourceFormatHint: format)
        audioInput.expectsMediaDataInRealTime = false

        guard writer.canAdd(videoInput), writer.canAdd(audioInput) else { throw WriteError(text: "cannot add inputs") }
        writer.add(videoInput)
        writer.add(audioInput)
        guard writer.startWriting() else { throw WriteError(text: writer.error?.localizedDescription ?? "start") }
        writer.startSession(atSourceTime: .zero)

        let totalFrames: Int = Int(duration) * fps
        let totalSamples: Int = Int(duration * sampleRate)
        let chunk: Int = 4_410
        var frame = 0
        var sampleIndex = 0
        var timecodeText = ""
        var timecodeLine: CTLine?

        while frame < totalFrames || sampleIndex < totalSamples {
            if writer.status == .failed { throw WriteError(text: writer.error?.localizedDescription ?? "writer failed") }
            let videoTime: Double = Double(frame) / Double(fps)
            let audioTime: Double = Double(sampleIndex) / sampleRate
            var worked = false

            let videoTurn: Bool = frame < totalFrames && (videoTime <= audioTime || sampleIndex >= totalSamples)
            if videoTurn && videoInput.isReadyForMoreMediaData {
                guard let pool = adaptor.pixelBufferPool else { throw WriteError(text: "no pixel pool") }
                var made: CVPixelBuffer?
                _ = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
                guard let buffer = made else { throw WriteError(text: "no pixel buffer") }
                let text = timecode(videoTime)
                if text != timecodeText {
                    timecodeText = text
                    timecodeLine = makeLine(text)
                }
                drawFrame(into: buffer, t: videoTime, line: timecodeLine)
                let pts = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))
                if !adaptor.append(buffer, withPresentationTime: pts) {
                    throw WriteError(text: writer.error?.localizedDescription ?? "append video")
                }
                frame += 1
                worked = true
            } else if sampleIndex < totalSamples && audioInput.isReadyForMoreMediaData {
                let count: Int = min(chunk, totalSamples - sampleIndex)
                var pcm = [Int16](repeating: 0, count: count)
                for i in 0..<count {
                    let t: Double = Double(sampleIndex + i) / sampleRate
                    let hz: Double = isLeftSpeaking(at: t) ? 220 : 330
                    let v: Double = sin(2 * Double.pi * hz * t) * 0.3
                    pcm[i] = Int16(v * 32_767)
                }
                guard let buffer = audioBuffer(pcm, startSample: sampleIndex, rate: sampleRate, format: format) else {
                    throw WriteError(text: "audio buffer")
                }
                if !audioInput.append(buffer) {
                    throw WriteError(text: writer.error?.localizedDescription ?? "append audio")
                }
                sampleIndex += count
                worked = true
            }
            if !worked { Thread.sleep(forTimeInterval: 0.002) }
        }

        videoInput.markAsFinished()
        audioInput.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else {
            throw WriteError(text: writer.error?.localizedDescription ?? "finish")
        }
    }

    private static func audioBuffer(_ pcm: [Int16], startSample: Int, rate: Double,
                                    format: CMAudioFormatDescription) -> CMSampleBuffer? {
        let byteCount: Int = pcm.count * MemoryLayout<Int16>.size
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard status == kCMBlockBufferNoErr, let block else { return nil }
        status = pcm.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount)
        }
        guard status == kCMBlockBufferNoErr else { return nil }
        var sample: CMSampleBuffer?
        let pts = CMTime(value: CMTimeValue(startSample), timescale: CMTimeScale(rate))
        status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: pcm.count, presentationTimeStamp: pts, packetDescriptions: nil,
            sampleBufferOut: &sample)
        guard status == noErr else { return nil }
        return sample
    }

    // MARK: Drawing

    private static func timecode(_ t: Double) -> String {
        let tenths: Int = Int((t * 10).rounded(.down))
        let minutes: Int = tenths / 600
        let seconds: Int = (tenths / 10) % 60
        let tenth: Int = tenths % 10
        return String(format: "%02d:%02d.%d", minutes, seconds, tenth)
    }

    private static func makeLine(_ text: String) -> CTLine {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 72, nil)
        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        let attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: white]
        let attributed = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attributes as CFDictionary)
        return CTLineCreateWithAttributedString(attributed!)
    }

    private static func drawFrame(into buffer: CVPixelBuffer, t: Double, line: CTLine?) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let bitmap: UInt32 = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: base, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmap)
        else { return }

        let left: Bool = isLeftSpeaking(at: t)
        ctx.setFillColor(CGColor(red: 0.08, green: 0.08, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // The boxes are symmetric top to bottom (180 px margin), so bottom-left and top-left agree.
        let leftLevel: CGFloat = left ? 0.95 : 0.35
        let rightLevel: CGFloat = left ? 0.35 : 0.95
        ctx.setFillColor(CGColor(red: 0.2 * leftLevel, green: 0.5 * leftLevel, blue: 1.0 * leftLevel, alpha: 1))
        ctx.fill(rect(leftBox))
        ctx.setFillColor(CGColor(red: 1.0 * rightLevel, green: 0.55 * rightLevel, blue: 0.2 * rightLevel, alpha: 1))
        ctx.fill(rect(rightBox))

        let skin = CGColor(red: 0.95, green: 0.8, blue: 0.68, alpha: 1)
        ctx.setFillColor(skin)
        ctx.fillEllipse(in: rect(leftFace))
        ctx.fillEllipse(in: rect(rightFace))

        let open: CGFloat = CGFloat(8 + 28 * abs(sin(t * 9)))
        let closed: CGFloat = 4
        mouth(ctx, face: leftFace, height: left ? open : closed)
        mouth(ctx, face: rightFace, height: left ? closed : open)

        if let line {
            ctx.textPosition = CGPoint(x: 760, y: 70)
            CTLineDraw(line, ctx)
        }
    }

    /// A top-left-origin box as a CGContext rectangle.
    private static func rect(_ box: [Double]) -> CGRect {
        let y: Double = Double(height) - box[1] - box[3]
        return CGRect(x: box[0], y: y, width: box[2], height: box[3])
    }

    private static func mouth(_ ctx: CGContext, face: [Double], height h: CGFloat) {
        let x: Double = face[0] + face[2] / 2 - 40
        let top: Double = face[1] + 140
        let y: Double = Double(height) - top - Double(h)
        ctx.setFillColor(CGColor(red: 0.35, green: 0.05, blue: 0.08, alpha: 1))
        ctx.fill(CGRect(x: x, y: y, width: 80, height: h))
    }
}
