import AVFoundation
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
        let line = "PERF \(name) \(String(format: "%.2f", seconds))"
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
        let settings = ClipSettings(start: 10, end: 40, layout: "active_speaker", hook: "Nobody asked us to", overrides: [:])

        let b0 = Date()
        let built = try await ClipComposition.build(asset: asset, info: info, bundle: bundle, settings: settings, style: .standard)
        report("clip_preview_build", Date().timeIntervalSince(b0))
        XCTAssertEqual(built.duration, 30, accuracy: 0.01)

        let e0 = Date()
        let url = try await ClipExporter.export(built, name: "perf-clip") { _ in }
        report("clip_export_30s_1080x1920", Date().timeIntervalSince(e0))

        let out = try await probe(url)
        XCTAssertEqual(out.width, 1080)
        XCTAssertEqual(out.height, 1920)
        XCTAssertEqual(out.fps, 30, accuracy: 1.5)
        XCTAssertEqual(out.duration, 30, accuracy: 0.8)
        XCTAssertTrue(out.hasAudio)
        try? FileManager.default.removeItem(at: url)
    }

    @MainActor
    func testEpisodeExport() async throws {
        let (asset, info) = try await source()
        let bundle = try demoBundle()
        let keep: [[Double]] = bundle.edit?.keep ?? [[0, info.duration]]
        let expected: Double = keep.reduce(0.0) { $0 + ($1[1] - $1[0]) }

        let b0 = Date()
        let built = try await EpisodeComposition.build(asset: asset, info: info, bundle: bundle, keep: keep)
        report("episode_preview_build", Date().timeIntervalSince(b0))
        XCTAssertEqual(built.duration, expected, accuracy: 0.5)

        let e0 = Date()
        let url = try await ClipExporter.export(built, name: "perf-episode") { _ in }
        report("episode_export_\(Int(expected))s_1920x1080", Date().timeIntervalSince(e0))

        let out = try await probe(url)
        XCTAssertEqual(out.width, 1920)
        XCTAssertEqual(out.height, 1080)
        XCTAssertEqual(out.fps, 30, accuracy: 1.5)
        XCTAssertEqual(out.duration, expected, accuracy: 1.0)
        XCTAssertTrue(out.hasAudio)
        try? FileManager.default.removeItem(at: url)
    }
}
