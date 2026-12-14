import XCTest

final class CaptureBlockedWireTests: XCTestCase {
    func testWelcomeSaysNothingWhenCaptureIsAllowed() {
        XCTAssertTrue(CaptureBlockedWire.welcomeFields(screenRecordingAllowed: true).isEmpty)
    }

    func testWelcomeNamesMissingScreenRecording() {
        let fields = CaptureBlockedWire.welcomeFields(screenRecordingAllowed: false)
        XCTAssertTrue(CaptureBlockedWire.needsScreenRecording(welcome: fields))
    }

    func testOlderMacOrUnknownReasonIsNotAPermissionProblem() {
        XCTAssertFalse(CaptureBlockedWire.needsScreenRecording(welcome: ["type": "welcome"]))
        XCTAssertFalse(CaptureBlockedWire.needsScreenRecording(welcome: ["captureBlocked": "somethingNew"]))
        XCTAssertFalse(CaptureBlockedWire.needsScreenRecording(welcome: ["captureBlocked": true]))
    }

    func testFirstFrameClearsTheCoverForGood() {
        XCTAssertTrue(MacPermissionCoverPolicy.needsScreenRecording(after: 0, was: true))
        XCTAssertFalse(MacPermissionCoverPolicy.needsScreenRecording(after: 12, was: true))
        // A static screen later reports 0 fps: the cover must not come back.
        XCTAssertFalse(MacPermissionCoverPolicy.needsScreenRecording(after: 0, was: false))
    }

    func testCoverOnlyOverTheSession() {
        XCTAssertTrue(MacPermissionCoverPolicy.showsCover(needsScreenRecording: true, sessionOnScreen: true))
        XCTAssertFalse(MacPermissionCoverPolicy.showsCover(needsScreenRecording: true, sessionOnScreen: false))
        XCTAssertFalse(MacPermissionCoverPolicy.showsCover(needsScreenRecording: false, sessionOnScreen: true))
    }
}
