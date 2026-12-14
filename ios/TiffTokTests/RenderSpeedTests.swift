import AVFoundation
import CoreImage
import CoreVideo
import TiffTokCore
import XCTest
@testable import TiffTok

/// Times the on-phone render path on the synthetic video and checks what comes out.
/// Each result prints one line, `PERF <name> <seconds>`, so CI logs show it.
final class RenderSpeedTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func report(_ name: String, _ seconds: Double) {
        reportValue(name, seconds)
    }

    private func reportValue(_ name: String, _ value: Double) {
        let line = "PERF \(name) \(String(format: "%.2f", value))"
        print(line)
        NSLog("%@", line)
        let note = XCTAttachment(string: line)
        note.name = "PERF-\(name)"
        note.lifetime = .keepAlways
        add(note)
    }

    private func demoBundle() throws -> EditBundle {
        try JSONDecoder().decode(EditBundle.self, from: DemoStore.bundleData())
    }

    private struct Probe {
        var width: Double
        var height: Double
        var fps: Double
        var duration: Double
        var hasAudio: Bool
    }

    private func probe(_ url: URL) async throws -> Probe {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = videoTracks.first else {
            throw NSError(domain: "RenderSpeedTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "no video track"])
        }
        let (size, rate) = try await track.load(.naturalSize, .nominalFrameRate)
        return Probe(width: Double(size.width), height: Double(size.height), fps: Double(rate),
                     duration: duration, hasAudio: !audioTracks.isEmpty)
    }

    private func source() async throws -> (AVAsset, VideoInfo) {
        let url = try await SyntheticVideo.shared.ensure()
        let asset = AVURLAsset(url: url)
        let info = try await VideoLoader.info(asset)
        return (asset, info)
    }

    @MainActor
    func testClipPreviewAndExport() async throws {
        let t0 = Date()
        let (asset, info) = try await source()
        report("synthetic_video_ready", Date().timeIntervalSince(t0))
        XCTAssertEqual(info.displayWidth, 1920)
        XCTAssertEqual(info.displayHeight, 1080)

        let bundle = try demoBundle()
        let settings = ClipSettings(start: 10, end: 20, layout: "active_speaker", hook: "Nobody asked us to", overrides: [:])

        let b0 = Date()
        let built = try await ClipComposition.build(asset: asset, info: info, bundle: bundle, settings: settings, style: .standard)
        report("clip_preview_build", Date().timeIntervalSince(b0))
        XCTAssertEqual(built.duration, 10, accuracy: 0.01)

        let e0 = Date()
        let url = try await ClipExporter.export(built, name: "perf-clip") { _ in }
        let clipWall: Double = Date().timeIntervalSince(e0)
        report("clip_export_10s_1080x1920", clipWall)
        reportValue("clip_export_x_realtime", 10.0 / max(clipWall, 0.001))

        let out = try await probe(url)
        XCTAssertEqual(out.width, 1080)
        XCTAssertEqual(out.height, 1920)
        XCTAssertEqual(out.fps, 30, accuracy: 1.5)
        XCTAssertEqual(out.duration, 10, accuracy: 0.8)
        XCTAssertTrue(out.hasAudio)
        try? FileManager.default.removeItem(at: url)
    }

    @MainActor
    func testEpisodeExport() async throws {
        let (asset, info) = try await source()
        let bundle = try demoBundle()
        let allKeep: [[Double]] = bundle.edit?.keep ?? [[0, info.duration]]
        // About 20 s of the episode keeps the CI job short.
        var keep: [[Double]] = []
        var total: Double = 0
        for range in allKeep where range.count == 2 {
            let length: Double = range[1] - range[0]
            if total + length <= 20 {
                keep.append(range)
                total += length
            } else {
                let rest: Double = 20 - total
                if rest > 0.5 { keep.append([range[0], range[0] + rest]); total += rest }
                break
            }
        }
        if keep.isEmpty { keep = [[0, min(20, info.duration)]]; total = min(20, info.duration) }
        let expected: Double = total

        let b0 = Date()
        let built = try await EpisodeComposition.build(asset: asset, info: info, bundle: bundle, keep: keep)
        report("episode_preview_build", Date().timeIntervalSince(b0))
        XCTAssertEqual(built.duration, expected, accuracy: 0.5)

        let e0 = Date()
        let url = try await ClipExporter.export(built, name: "perf-episode") { _ in }
        let episodeWall: Double = Date().timeIntervalSince(e0)
        report("episode_export_\(Int(expected))s_1920x1080", episodeWall)
        reportValue("episode_export_x_realtime", expected / max(episodeWall, 0.001))

        let out = try await probe(url)
        XCTAssertEqual(out.width, 1920)
        XCTAssertEqual(out.height, 1080)
        XCTAssertEqual(out.fps, 30, accuracy: 1.5)
        XCTAssertEqual(out.duration, expected, accuracy: 1.0)
        XCTAssertTrue(out.hasAudio)
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Compositor micro-benchmark

    private func makePixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
        ]
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let made = buffer else {
            throw NSError(domain: "RenderSpeedTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "no pixel buffer"])
        }
        return made
    }

    /// Draws 30 frames of one shot kind with a caption line and times them: the cost of one frame
    /// of the picture work, without the decoder or encoder.
    @MainActor
    func testCompositorMicroBenchmark() throws {
        let context = CIContext(options: [.cacheIntermediates: false])
        let sourceBuffer = try makePixelBuffer(width: 1920, height: 1080)
        if let noise = CIFilter(name: "CIRandomGenerator")?.outputImage {
            context.render(noise.cropped(to: CGRect(x: 0, y: 0, width: 1920, height: 1080)), to: sourceBuffer)
        }
        let source = CIImage(cvPixelBuffer: sourceBuffer)
        let target = try makePixelBuffer(width: 1080, height: 1920)
        let words: [Word] = [
            Word(start: 0.0, end: 0.4, text: "Nobody"), Word(start: 0.4, end: 0.8, text: "asked"),
            Word(start: 0.8, end: 1.2, text: "us"), Word(start: 1.2, end: 1.6, text: "to"),
            Word(start: 1.6, end: 2.0, text: "stop"),
        ]
        let lines = [CaptionLineSpec(words: words)]
        let kinds: [(String, ClipLayoutKind, [String])] = [
            ("single", .single, ["left"]),
            ("dual", .dual, ["left", "right"]),
            ("wide", .wide, ["left"]),
        ]
        for (name, kind, speakers) in kinds {
            let shot = ShotSpec(start: 0, end: 10, kind: kind, speakers: speakers)
            let spec = ClipRenderSpec(
                shots: [shot], lines: lines, hook: "Nobody asked us to", hookSeconds: 2,
                leftBox: CGRect(x: 100, y: 200, width: 500, height: 600),
                rightBox: CGRect(x: 1200, y: 200, width: 500, height: 600),
                naturalSize: CGSize(width: 1920, height: 1080), transform: .identity,
                renderer: CaptionRenderer(style: .standard))
            // Two warm-up frames, then 30 timed ones.
            for i in 0..<2 {
                let frame = ClipFrameDrawer.draw(source: source, spec: spec, at: Double(i) / 30.0)
                context.render(frame, to: target, bounds: ClipFrameDrawer.out, colorSpace: nil)
            }
            let start = CFAbsoluteTimeGetCurrent()
            for i in 0..<30 {
                let t: Double = Double(i) / 30.0
                let frame = ClipFrameDrawer.draw(source: source, spec: spec, at: t)
                context.render(frame, to: target, bounds: ClipFrameDrawer.out, colorSpace: nil)
            }
            let perFrame: Double = (CFAbsoluteTimeGetCurrent() - start) / 30.0 * 1000.0
            reportValue("compositor_\(name)_ms_per_frame", perFrame)
            XCTAssertGreaterThan(perFrame, 0)
        }
    }

    /// Baseline: decode and re-encode 10 s at 1080x1920 with Apple's compositor instead of ours. If this
    /// is about as slow as the clip export, the time goes to the (software, in the simulator) codecs.
    @MainActor
    func testPlainEncodeBaseline() async throws {
        let (asset, _) = try await source()
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw XCTSkip("no export session")
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("perf-plain-\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: url)
        session.outputURL = url
        session.outputFileType = .mp4
        // Apple's own compositor at the same output size forces a full decode and re-encode
        // (without a video composition the export just copies the samples).
        let plain = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset)
        plain.renderSize = CGSize(width: 1080, height: 1920)
        session.videoComposition = plain
        let start = CMTime(seconds: 10, preferredTimescale: 600)
        let length = CMTime(seconds: 10, preferredTimescale: 600)
        session.timeRange = CMTimeRange(start: start, duration: length)
        let t0 = Date()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { cont.resume() }
        }
        let wall: Double = Date().timeIntervalSince(t0)
        XCTAssertEqual(session.status, .completed, session.error?.localizedDescription ?? "")
        report("plain_encode_10s_1080x1920", wall)
        reportValue("plain_encode_x_realtime", 10 / max(wall, 0.001))
        try? FileManager.default.removeItem(at: url)
    }

    /// Where does clip export time go? Exports the same 3 s with one switch flipped at a time.
    @MainActor
    func testClipExportVariants() async throws {
        let (asset, info) = try await source()
        let bundle = try demoBundle()
        let settings = ClipSettings(start: 10, end: 13, layout: "active_speaker", hook: "Nobody asked us to", overrides: [:])
        defer {
            RenderTuning.outputColorSpace = true
            RenderTuning.sourceOnly = false
            RenderTuning.bgraSource = true
            RenderTuning.softwareRenderer = false
        }
        // Earlier runs: colour space, source format and audio mix change nothing, and even
        // "source only" (no drawing) is ~30x slower than Apple's compositor. So the cost is the
        // Core Image GPU path in the simulator; this checks the CPU renderer against it.
        let variants: [(String, Bool, Bool, Bool, Bool, Bool)] = [
            // name, colour space, source only, BGRA source, audio mix, software renderer
            ("default", true, false, true, true, false),
            ("source_only", true, true, true, true, false),
            ("software", true, false, true, true, true),
            ("software_source_only", true, true, true, true, true),
        ]
        for v in variants {
            RenderTuning.outputColorSpace = v.1
            RenderTuning.sourceOnly = v.2
            RenderTuning.bgraSource = v.3
            RenderTuning.softwareRenderer = v.5
            let full = try await ClipComposition.build(asset: asset, info: info, bundle: bundle, settings: settings, style: .standard)
            let built: BuiltClip = v.4 ? full : BuiltClip(
                composition: full.composition, videoComposition: full.videoComposition,
                audioMix: nil, duration: full.duration)
            let t0 = Date()
            let url = try await ClipExporter.export(built, name: "perf-variant-\(v.0)") { _ in }
            report("variant_\(v.0)_3s", Date().timeIntervalSince(t0))
            try? FileManager.default.removeItem(at: url)
        }
    }
}
