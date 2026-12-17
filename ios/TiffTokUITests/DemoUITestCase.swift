import XCTest

/// Shared helpers for the demo-mode UI tests. The app runs with `-demo`: an in-memory server,
/// no sign-in, no system permission prompts.
class DemoUITestCase: XCTestCase {
    @MainActor var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: Launching

    /// Starts a fresh app. `fault`: offline, server500, slow, uploadfail. `reset` wipes saved upload state.
    /// `signedOut` starts at the sign-in screen; `role: "reviewer"` makes the demo server answer as the read-only account.
    /// `noAutoplay` keeps clip previews paused until tapped, so the app can go idle between queries.
    @MainActor
    @discardableResult
    func launch(fault: String? = nil, reset: Bool = true, largeText: Bool = false,
                signedOut: Bool = false, role: String? = nil, noAutoplay: Bool = false) -> XCUIApplication {
        let application = XCUIApplication()
        var args: [String] = ["-demo"]
        if reset { args.append("-demo-reset") }
        if largeText {
            args.append(contentsOf: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        }
        if signedOut { args.append("-demo-signed-out") }
        if noAutoplay { args.append("-demo-no-autoplay") }
        application.launchArguments = args
        if let role { application.launchEnvironment["PODCLIP_DEMO_ROLE"] = role }
        if let fault { application.launchEnvironment["PODCLIP_DEMO_FAULT"] = fault }
        application.launch()
        app = application
        return application
    }

    // MARK: Finding things

    /// Any element with this accessibility identifier, whatever its type.
    @MainActor
    func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor
    @discardableResult
    func waitFor(_ id: String, timeout: TimeInterval = 60) -> Bool {
        element(id).waitForExistence(timeout: timeout)
    }

    /// Polls until the condition holds or the time runs out.
    @MainActor
    @discardableResult
    func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.4)
        }
        return condition()
    }

    /// Waits until no spinner is on screen (previews and the preview build show one while they work).
    @MainActor
    func waitForSpinnersToStop(_ timeout: TimeInterval = 120) {
        _ = waitUntil(timeout) { app.activityIndicators.count == 0 }
    }

    /// Waits until every clip preview on screen has been built (no "Building preview" spinner left).
    @MainActor
    func waitForPreviewsReady(_ timeout: TimeInterval = 180) {
        _ = waitUntil(timeout) {
            !self.app.staticTexts["Building preview"].exists && self.app.activityIndicators.count == 0
        }
    }

    @MainActor
    func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    // MARK: Actions

    /// Taps an element, scrolling the first scroll view up to a few times when it is off screen.
    @MainActor
    func tapScrolling(_ id: String) {
        let target = element(id)
        XCTAssertTrue(target.waitForExistence(timeout: 30), "\(id) never appeared")
        var tries = 0
        while !target.isHittable && tries < 5 {
            app.swipeUp()
            tries += 1
        }
        target.tap()
    }

    @MainActor
    func openEpisode(_ id: String) {
        tapScrolling("episode.\(id)")
    }

    @MainActor
    func goBack() {
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    /// Opens the episode menu and taps one of its items.
    @MainActor
    func chooseFromEpisodeMenu(_ item: String) {
        XCTAssertTrue(waitFor("episodeMenu", timeout: 30), "episode menu missing")
        element("episodeMenu").tap()
        // The screen can have its own button with the same label (a failed episode shows Delete),
        // so skip the screen's own buttons and tap the menu's copy.
        let matches = app.buttons.matching(NSPredicate(format: "label == %@", item))
        XCTAssertTrue(matches.firstMatch.waitForExistence(timeout: 10), "menu item \(item) missing")
        let all = matches.allElementsBoundByIndex
        let screenButtons: Set<String> = ["failedDelete", "failedRetry"]
        let menuItems = all.filter { !screenButtons.contains($0.identifier) }
        let button = menuItems.last(where: { $0.isHittable }) ?? menuItems.last ?? matches.firstMatch
        button.tap()
    }

    /// A button of a confirmation dialog (action sheet, alert or popover, depending on the iOS version).
    /// Call `waitForText` with the dialog's title first, so a same-named button behind it is not picked.
    @MainActor
    func dialogButton(_ title: String, timeout: TimeInterval = 10) -> XCUIElement? {
        var found: XCUIElement?
        _ = waitUntil(timeout) {
            let scopes: [XCUIElementQuery] = [app.sheets.buttons, app.alerts.buttons, app.popovers.buttons]
            for query in scopes {
                let candidate = query[title]
                if candidate.exists {
                    found = candidate
                    return true
                }
            }
            let all = app.buttons.matching(NSPredicate(format: "label == %@", title))
            if all.count > 0 {
                found = all.element(boundBy: all.count - 1)
                return true
            }
            return false
        }
        return found
    }

    @MainActor
    @discardableResult
    func waitForText(_ text: String, timeout: TimeInterval = 15) -> Bool {
        app.staticTexts[text].firstMatch.waitForExistence(timeout: timeout)
    }

    /// Pull down on the first scroll view (pull to refresh).
    @MainActor
    func pullToRefresh() {
        let list = app.scrollViews.firstMatch
        let from = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        let to = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        from.press(forDuration: 0.1, thenDragTo: to)
    }

    // MARK: Evidence

    /// Saves a screenshot with a name like `03-clip-feed` (kept even when the test passes).
    @MainActor
    func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(data: screenshot.pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Prints `PERF <name> <seconds>` and keeps the line as a text attachment.
    @MainActor
    func perf(_ name: String, _ seconds: Double) {
        let line = "PERF \(name) \(String(format: "%.2f", seconds))"
        print(line)
        NSLog("%@", line)
        let note = XCTAttachment(string: line)
        note.name = "PERF-\(name)"
        note.lifetime = .keepAlways
        add(note)
    }
}
