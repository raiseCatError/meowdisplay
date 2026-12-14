import XCTest

/// Screenshots of Classic and Liquid Glass for review (the `Appearance screenshots` workflow, on a
/// pull request labelled `screenshots`). Not a Duo CI class: it asserts only that each screen opens.
final class AppearanceScreenshotTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testBothAppearancesPortraitAndLandscape() {
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            for style in ["classic", "liquidGlass"] {
                XCUIDevice.shared.orientation = orientation
                tour(style: style, prefix: "\(style)-\(orientation == .portrait ? "portrait" : "landscape")")
            }
        }
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    private func tour(style: String, prefix: String) {
        let app = XCUIApplication()
        // A used device sees What's New once per release; these say it was already read.
            app.launchArguments = ["-receiverAppearance", style, "-onboardingDismissed", "YES",
                                   "-whatsNewLastSeenRelease", "999.0"]
        app.launch()
        sleep(2)
        if app.buttons["Close"].waitForExistence(timeout: 2) { app.buttons["Close"].tap() }
        let explore = app.buttons["exploreDemo"]
        XCTAssertTrue(explore.waitForExistence(timeout: 8))
        snap(app, "\(prefix)-1-home")

        let settings = app.buttons["Settings & Help"].firstMatch
        if settings.exists, settings.isHittable {
            settings.tap()
            let general = app.buttons["General"].firstMatch
            if general.waitForExistence(timeout: 4) {
                general.tap()
                sleep(1)
                snap(app, "\(prefix)-2-settings-general")
            }
            // iPhone pushes General over the list (a back button); iPad's split view keeps Done.
            let done = app.buttons["Done"].firstMatch
            if !done.waitForExistence(timeout: 2) {
                app.navigationBars.buttons.element(boundBy: 0).tap()
            }
            XCTAssertTrue(done.waitForExistence(timeout: 4))
            done.tap()
            XCTAssertTrue(explore.waitForExistence(timeout: 5))
        }

        let column = app.scrollViews.containing(.button, identifier: "exploreDemo").firstMatch
        for _ in 0..<4 where !explore.isHittable { (column.exists ? column : app).swipeUp(velocity: .slow) }
        explore.tap()
        XCTAssertTrue(app.buttons["Exit Demo"].waitForExistence(timeout: 6))
        sleep(2)
        snap(app, "\(prefix)-3-session")
        app.demoDesktopWakePoint().tap()
        sleep(1)
        snap(app, "\(prefix)-4-session-controls")
        app.terminate()
    }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
