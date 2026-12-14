import XCTest

/// Launch speed on the simulator (not a phone). `XCTApplicationLaunchMetric` gives the cold-launch
/// numbers in the result bundle; the explicit timings below print `PERF` lines.
final class PerformanceTests: DemoUITestCase {
    @MainActor
    func testColdLaunchMetric() {
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            let application = XCUIApplication()
            application.launchArguments = ["-demo", "-demo-reset"]
            application.launch()
        }
    }

    /// From launch until the first episode card is on screen, three times.
    @MainActor
    func testLaunchToFirstEpisodeCard() {
        var times: [Double] = []
        for i in 1...3 {
            let start = Date()
            launch()
            let appeared = waitFor("episode.demo-done", timeout: 60)
            let seconds = Date().timeIntervalSince(start)
            XCTAssertTrue(appeared, "no episode card on run \(i)")
            perf("launch_to_first_episode_card_run\(i)", seconds)
            times.append(seconds)
            if i == 1 { shot("P1-first-card") }
            app.terminate()
        }
        let sorted = times.sorted()
        perf("launch_to_first_episode_card_median", sorted[sorted.count / 2])
    }

    /// Time from tapping an episode to its clips being on screen.
    @MainActor
    func testOpenEpisode() {
        launch()
        XCTAssertTrue(waitFor("episode.demo-video", timeout: 60) || waitFor("episode.demo-done", timeout: 5))
        let start = Date()
        openEpisode("demo-video")
        XCTAssertTrue(waitForText("Why we started", timeout: 30))
        perf("open_episode_to_clip_cards", Date().timeIntervalSince(start))
    }

    /// Time from opening an audio episode to a built preview in the clip feed.
    @MainActor
    func testClipFeedReady() {
        launch()
        XCTAssertTrue(waitFor("episode.demo-done", timeout: 60))
        // Let the synthetic video finish first so the number is the app's, not the generator's.
        XCTAssertTrue(waitUntil(180) { self.element("newEpisode").isEnabled })
        let start = Date()
        openEpisode("demo-done")
        XCTAssertTrue(waitFor("clipEdit", timeout: 120))
        waitForSpinnersToStop(120)
        perf("clip_feed_first_preview_ready", Date().timeIntervalSince(start))
    }
}
