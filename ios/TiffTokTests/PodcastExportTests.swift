import AVFoundation
import CoreMedia
import TiffTokCore
import XCTest
@testable import TiffTok

/// Exports about 20 s of the synthetic demo video as a podcast m4a and checks what comes out:
/// AAC audio only, the right length, two chapters, title and artist. Prints
/// `PERF podcast_export_x_realtime <n>`.
final class PodcastExportTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func report(_ name: String, _ value: Double) {
        let line = "PERF \(name) \(String(format: "%.2f", value))"
        print(line)
        NSLog("%@", line)
        let note = XCTAttachment(string: line)
        note.name = "PERF-\(name)"
        note.lifetime = .keepAlways
        add(note)
    }

    private func strings(of items: [AVMetadataItem]) async -> [String] {
        var out: [String] = []
        for item in items {
            if let text = try? await item.load(.stringValue) { out.append(text) }
        }
        return out
    }

    @MainActor
    func testPodcastExportHasChaptersAndAAC() async throws {
        let sourceURL = try await SyntheticVideo.shared.ensure()
        let asset = AVURLAsset(url: sourceURL)
        let info = try await VideoLoader.info(asset)
        let bundle = try JSONDecoder().decode(EditBundle.self, from: DemoStore.bundleData())

        // Two pieces that add up to 20 s of edited audio, and a chapter at 0 s and at 10 s.
        let keep: [[Double]] = [[5, 15], [30, 40]]
        let expected: Double = 20
        let request = PodcastExportRequest(
            keep: keep, sourceDuration: info.duration, loudness: bundle.loudness,
            targetLufs: LoudnessMath.podcastDefaultLufs, title: "Test episode", artist: "Test show",
            chapters: [Chapter(at: 0, title: "Opening"), Chapter(at: 10, title: "Second part")],
            fileName: "perf-podcast")

        let t0 = Date()
        let url = try await PodcastExporter.export(asset: asset, request: request) { _ in }
        let wall: Double = Date().timeIntervalSince(t0)
        report("podcast_export_20s", wall)
        report("podcast_export_x_realtime", expected / max(wall, 0.001))
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertEqual(url.pathExtension, "m4a")
        let out = AVURLAsset(url: url)

        // Duration matches the keep ranges (AAC adds a few milliseconds of priming).
        let duration: Double = try await out.load(.duration).seconds
        XCTAssertEqual(duration, expected, accuracy: 0.5)

        // Audio only, AAC.
        let audio = try await out.loadTracks(withMediaType: .audio)
        let video = try await out.loadTracks(withMediaType: .video)
        XCTAssertEqual(video.count, 0)
        let track = try XCTUnwrap(audio.first)
        let formats = try await track.load(.formatDescriptions)
        let format = try XCTUnwrap(formats.first)
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(format), kAudioFormatMPEG4AAC)

        // Two chapters, at 0 s and 10 s.
        var groups = try await out.loadChapterMetadataGroups(bestMatchingPreferredLanguages: ["en"])
        if groups.isEmpty {
            let locales = try await out.load(.availableChapterLocales)
            let tags: [String] = locales.map { $0.identifier }
            groups = try await out.loadChapterMetadataGroups(bestMatchingPreferredLanguages: tags)
        }
        XCTAssertEqual(groups.count, 2, "expected two chapters")
        if groups.count == 2 {
            XCTAssertEqual(groups[0].timeRange.start.seconds, 0, accuracy: 0.1)
            XCTAssertEqual(groups[1].timeRange.start.seconds, 10, accuracy: 0.1)
            let first = await strings(of: groups[0].items)
            let second = await strings(of: groups[1].items)
            XCTAssertTrue(first.contains("Opening"), "\(first)")
            XCTAssertTrue(second.contains("Second part"), "\(second)")
        }

        // Title and artist.
        let all = try await out.load(.metadata)
        let texts = await strings(of: all)
        XCTAssertTrue(texts.contains("Test episode"), "\(texts)")
        XCTAssertTrue(texts.contains("Test show"), "\(texts)")
    }

    func testChapterMarksFollowTheEditedTimeline() {
        let marks = PodcastChapters.marks(
            [Chapter(at: 3, title: "A"), Chapter(at: 12, title: "B")], total: 20)
        XCTAssertEqual(marks.map { $0.start }, [0, 12])
    }

    /// Which part of the m4a writer fails, if any: chapters (tx3g or QuickTime text) and metadata,
    /// each on and off. Prints `PODCAST_VARIANT <name> ok|failed <error>`.
    @MainActor
    func testPodcastExportVariants() async throws {
        let sourceURL = try await SyntheticVideo.shared.ensure()
        let asset = AVURLAsset(url: sourceURL)
        let info = try await VideoLoader.info(asset)
        defer { PodcastExporter.chapterTextIsQuickTime = false }
        let chapters = [Chapter(at: 0, title: "Opening"), Chapter(at: 3, title: "Second part")]
        let variants: [(String, Bool, Bool, Bool)] = [
            // name, chapters, QuickTime text, metadata
            ("plain", false, false, false),
            ("metadata", false, false, true),
            ("tx3g", true, false, false),
            ("qttext", true, true, false),
            ("tx3g_metadata", true, false, true),
        ]
        var lines: [String] = []
        for v in variants {
            PodcastExporter.chapterTextIsQuickTime = v.2
            let request = PodcastExportRequest(
                keep: [[5, 11]], sourceDuration: info.duration, loudness: nil,
                targetLufs: LoudnessMath.podcastDefaultLufs,
                title: v.3 ? "Test episode" : "", artist: v.3 ? "Test show" : "",
                chapters: v.1 ? chapters : [], fileName: "variant-\(v.0)")
            var line: String
            do {
                let url = try await PodcastExporter.export(asset: asset, request: request) { _ in }
                let groups = try await AVURLAsset(url: url).loadChapterMetadataGroups(bestMatchingPreferredLanguages: ["en"])
                line = "PODCAST_VARIANT \(v.0) ok chapters=\(groups.count)"
                try? FileManager.default.removeItem(at: url)
            } catch {
                line = "PODCAST_VARIANT \(v.0) failed \(error)"
            }
            print(line)
            NSLog("%@", line)
            lines.append(line)
        }
        let note = XCTAttachment(string: lines.joined(separator: "\n"))
        note.name = "PODCAST_VARIANTS"
        note.lifetime = .keepAlways
        add(note)
    }
}
