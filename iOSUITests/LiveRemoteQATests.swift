import XCTest

/// Device QA (`tools/device-qa`, docs/testing/device-qa.md): one live session with the paired Mac
/// on a required route, checked against the route the receiver actually sees, held while the Mac's
/// side measures it, then ended. Opt-in like the other live tests: skips unless
/// MEOW_LIVE_SESSION_TESTS=1. It never clicks, types or scrolls on the Mac.
///
/// Environment (pass as TEST_RUNNER_<NAME> to xcodebuild; the harness does):
///   MEOW_QA_ROUTE            route policy for the app (MEOW_ROUTE_POLICY), default automatic
///   MEOW_QA_EXPECT_ROUTE     Settings ▸ Developer ▸ Actual Route must read this
///   MEOW_QA_HOLD_SECONDS     how long to hold the session (default 60)
///   MEOW_QA_RECEIPT_GAP      passed to the app (withholds video receipts, QAReceiptGap)
///   MEOW_QA_REQUIRE_SESSION  1: no session is a failure, never a skip (the harness sets it
///                            whenever the devices are present, so a broken connection can't pass)
final class LiveRemoteQATests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private var env: [String: String] { ProcessInfo.processInfo.environment }

    @MainActor
    func testASessionOnTheRequiredRouteHoldsAndEnds() throws {
        guard env["MEOW_LIVE_SESSION_TESTS"] == "1" else {
            throw XCTSkip("live session test: set MEOW_LIVE_SESSION_TESTS=1 with a paired Mac nearby")
        }
        let app = XCUIApplication()
        app.launchEnvironment["MEOW_ROUTE_POLICY"] = env["MEOW_QA_ROUTE"] ?? "automatic"
        if let gap = env["MEOW_QA_RECEIPT_GAP"] { app.launchEnvironment["MEOW_QA_RECEIPT_GAP"] = gap }
        app.launch()
        let surface = app.descendants(matching: .any)["Mac screen"].firstMatch
        try connect(app, surface: surface)
        mark("connected")
        snapshot(app, "qa-01-session")

        if let expected = env["MEOW_QA_EXPECT_ROUTE"] {
            let actual = try actualRoute(app)
            mark("route=\(actual)")
            XCTAssertEqual(actual, expected, "the session's live path is the required route")
        }

        let hold = TimeInterval(env["MEOW_QA_HOLD_SECONDS"].flatMap(Double.init) ?? 60)
        let until = Date().addingTimeInterval(hold)
        var reconnects = 0
        var wasReconnecting = false
        while Date() < until {
            let reconnecting = app.staticTexts["Reconnecting…"].exists || app.buttons["Reconnect"].exists
            if reconnecting, !wasReconnecting { reconnects += 1; mark("reconnecting") }
            wasReconnecting = reconnecting
            sleep(2)
        }
        mark("held seconds=\(Int(hold)) reconnects=\(reconnects)")
        snapshot(app, "qa-02-after-hold")
        XCTAssertTrue(surface.exists, "the session is still on screen after \(Int(hold)) s")

        try disconnect(app)
        mark("disconnected")
    }

    /// One line the harness reads from the test log.
    private func mark(_ text: String) { print("QA-EVENT \(text)") }

    @MainActor
    private func connect(_ app: XCUIApplication, surface: XCUIElement) throws {
        if app.buttons["Close"].waitForExistence(timeout: 3) { app.buttons["Close"].tap() }
        let connect = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH 'Connect to' OR label BEGINSWITH 'Wake and connect to' OR label BEGINSWITH 'Try again with'"
        )).firstMatch
        let reconnect = app.buttons["Reconnect"]
        let tapUntil = Date().addingTimeInterval(15)
        while Date() < tapUntil, !surface.exists {
            if reconnect.exists { reconnect.tap(); break }
            if connect.exists { connect.tap(); break }
            usleep(250_000)
        }
        let deadline = Date().addingTimeInterval(60)
        while !surface.exists, Date() < deadline {
            if app.buttons["windowModePromptNo"].exists { app.buttons["windowModePromptNo"].tap() }
            usleep(250_000)
        }
        guard surface.exists else {
            snapshot(app, "qa-no-session")
            if env["MEOW_QA_REQUIRE_SESSION"] == "1" {
                XCTFail("no session with the paired Mac on route \(env["MEOW_QA_ROUTE"] ?? "automatic")")
                throw XCTSkip("unreachable")
            }
            throw XCTSkip("no session with a paired Mac")
        }
        if app.buttons["windowModePromptNo"].waitForExistence(timeout: 3) { app.buttons["windowModePromptNo"].tap() }
        sleep(2)
    }

    /// Settings ▸ Developer ▸ Route Policy ▸ Actual Route, then back to the session.
    @MainActor
    private func actualRoute(_ app: XCUIApplication) throws -> String {
        app.descendants(matching: .any)["Settings"].firstMatch.tap()
        let developer = app.buttons["Developer"].firstMatch
        XCTAssertTrue(developer.waitForExistence(timeout: 5), "Settings ▸ Developer (Debug build)")
        developer.tap()
        let row = app.descendants(matching: .any)["routePolicyActual"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the Route Policy section")
        let known = ["Remote, Built-In Tailscale", "Remote, Tailscale App or VPN", "LAN", "AWDL", "USB", "Not Connected"]
        let value = known.first { app.staticTexts[$0].exists } ?? (row.value as? String ?? row.label)
        let back = app.buttons["BackButton"].firstMatch
        if back.exists { back.tap() }
        app.buttons["Done"].firstMatch.tap()
        sleep(1)
        return value
    }

    @MainActor
    private func disconnect(_ app: XCUIApplication) throws {
        app.descendants(matching: .any)["Settings"].firstMatch.tap()
        let connections = app.buttons["Connections"].firstMatch
        XCTAssertTrue(connections.waitForExistence(timeout: 5), "Settings opens")
        connections.tap()
        let keep = app.buttons["homeKeepConnected"]
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        keep.tap()
        let disconnect = app.buttons["homeDisconnect"]
        XCTAssertTrue(disconnect.waitForExistence(timeout: 5))
        disconnect.tap()
        XCTAssertTrue(waitUntil(8) { !app.buttons["resumeSession"].exists }, "the session ends")
    }

    private func waitUntil(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if condition() { return true }; usleep(250_000) }
        return condition()
    }

    @MainActor
    private func snapshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
