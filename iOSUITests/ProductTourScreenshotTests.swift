import XCTest

/// Screenshots of every reachable screen for design review (the `Appearance screenshots` workflow, on a
/// pull request labelled `screenshots`). A tour, not a check: a screen it cannot reach is skipped.
final class ProductTourScreenshotTests: XCTestCase {
    private static let settingsPages = [
        "General", "Display", "Input", "Gestures", "Controls", "Audio", "Connections", "Paired Macs",
        "Remote Access", "Clipboard", "Permissions", "Diagnostics", "About",
    ]

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    /// What a new user sees first, before anything is dismissed.
    @MainActor
    func testFirstLaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["-receiverAppearance", "classic", "-onboardingDismissed", "NO",
                               "-hasConnectedBefore", "NO", "-whatsNewLastSeenRelease", "999.0"]
        app.launch()
        sleep(3)
        snap(app, "tour-0-first-launch")
        // Page through whatever the first-run flow offers, one shot per page.
        for page in 1...6 {
            let next = ["Continue", "Next", "Get Started", "Done"].lazy
                .map { app.buttons[$0].firstMatch }.first { $0.exists && $0.isHittable }
            guard let next else { break }
            next.tap()
            sleep(1)
            snap(app, "tour-0-first-launch-\(page)")
        }
        app.terminate()
    }

    @MainActor
    func testHomeAndSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["-receiverAppearance", "classic", "-onboardingDismissed", "YES",
                               "-whatsNewLastSeenRelease", "999.0"]
        app.launch()
        sleep(2)
        if app.buttons["Close"].waitForExistence(timeout: 2) { app.buttons["Close"].tap() }
        XCTAssertTrue(app.buttons["exploreDemo"].waitForExistence(timeout: 8))
        snap(app, "tour-1-home")

        for (index, link) in ["How to Connect", "This Device"].enumerated() {
            let button = app.buttons[link].firstMatch
            guard button.exists, button.isHittable else { continue }
            button.tap()
            sleep(1)
            snap(app, "tour-2-\(index)-\(slug(link))")
            dismiss(app)
        }

        let settings = app.buttons["Settings & Help"].firstMatch
        guard settings.waitForExistence(timeout: 4), settings.isHittable else { return }
        settings.tap()
        sleep(1)
        snap(app, "tour-3-settings")
        for (index, page) in Self.settingsPages.enumerated() {
            let link = app.buttons[page].firstMatch
            if !link.exists { app.swipeUp(velocity: .slow) }
            guard link.waitForExistence(timeout: 2), link.isHittable else { continue }
            link.tap()
            sleep(1)
            snap(app, String(format: "tour-4-%02d-%@", index, slug(page)))
            app.swipeUp(velocity: .slow)
            snap(app, String(format: "tour-4-%02d-%@-more", index, slug(page)))
            // iPhone pushes the page (back button); iPad's split view keeps the list beside it.
            if !app.buttons["Done"].firstMatch.exists || app.navigationBars.count > 1 {
                let back = app.navigationBars.buttons.element(boundBy: 0)
                if back.exists, back.label != "Done" { back.tap() }
            }
            app.swipeDown(velocity: .slow)
            sleep(1)
        }
        app.terminate()
    }

    private func dismiss(_ app: XCUIApplication) {
        for label in ["Done", "Close", "OK"] where app.buttons[label].firstMatch.exists {
            app.buttons[label].firstMatch.tap()
            sleep(1)
            return
        }
        app.swipeDown(velocity: .fast)
        sleep(1)
    }

    private func slug(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "'", with: "")
    }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
