import XCTest

final class SetupProgressTests: XCTestCase {
    private func progress(_ role: SetupFacts.Role, _ edit: (inout SetupFacts) -> Void = { _ in }) -> SetupProgress {
        var facts = SetupFacts(role: role)
        edit(&facts)
        return SetupProgress(facts)
    }

    func testANewMacWaitsForTheOtherDevice() {
        let setup = progress(.mac) { $0.screenRecording = .missing; $0.accessibility = .missing }
        XCTAssertEqual(setup.current, .otherDevice)
        XCTAssertEqual(setup.status(of: .otherDevice), .current(.otherDevice))
        XCTAssertEqual(setup.status(of: .pair), .upcoming)
    }

    func testADeviceNearbyMakesPairingTheStepForBoth() {
        let setup = progress(.receiver) { $0.otherDeviceNearby = true }
        XCTAssertEqual(setup.current, .pair)
        XCTAssertEqual(setup.status(of: .pair), .current(.both))
    }

    func testTheMacAsksForScreenRecordingRightAfterPairing() {
        let setup = progress(.mac) { $0.pairedDevices = 1; $0.screenRecording = .missing }
        XCTAssertEqual(setup.current, .shareScreen)
        XCTAssertEqual(setup.status(of: .shareScreen), .current(.thisDevice))
    }

    func testARelaunchStillBlocksScreenSharing() {
        let setup = progress(.mac) { $0.pairedDevices = 1; $0.screenRecording = .needsRelaunch }
        XCTAssertEqual(setup.current, .shareScreen)
    }

    /// Before any session the receiver has no evidence about the Mac's permissions, so it must not
    /// claim the Mac needs screen sharing: the next step is to connect.
    func testTheReceiverNeverGuessesTheMacsPermission() {
        let setup = progress(.receiver) { $0.pairedDevices = 1 }
        XCTAssertEqual(setup.current, .connect)
        XCTAssertEqual(setup.status(of: .shareScreen), .upcoming)
    }

    func testAReportedMissingPermissionPointsTheReceiverAtTheMac() {
        let setup = progress(.receiver) { $0.pairedDevices = 1; $0.connected = true; $0.screenRecording = .missing }
        XCTAssertEqual(setup.current, .shareScreen)
        XCTAssertEqual(setup.status(of: .shareScreen), .current(.otherDevice))
    }

    func testTheFirstPictureCompletesSetupWithoutAccessibilityOrRemote() {
        let setup = progress(.receiver) {
            $0.pairedDevices = 1; $0.connected = true; $0.pictureShown = true
        }
        XCTAssertTrue(setup.isComplete)
        XCTAssertNil(setup.current)
        XCTAssertEqual(setup.status(of: .control), .available)
        XCTAssertEqual(setup.status(of: .remote), .available)
    }

    func testOptionalStepsWaitUntilSetupIsComplete() {
        let setup = progress(.mac) { $0.pairedDevices = 1; $0.screenRecording = .granted }
        XCTAssertEqual(setup.current, .connect)
        XCTAssertEqual(setup.status(of: .control), .upcoming)
    }

    /// An existing user (upgrade) is proven set up by their pins and earlier sessions.
    func testAnExistingUserIsNotShownSetup() {
        let setup = progress(.receiver) { $0.pairedDevices = 2; $0.hasShownPictureBefore = true }
        XCTAssertTrue(setup.isComplete)
    }

    /// Forgetting every paired device brings pairing back, even after earlier sessions.
    func testForgettingEveryDeviceReopensPairing() {
        let setup = progress(.receiver) { $0.hasShownPictureBefore = true; $0.otherDeviceNearby = true }
        XCTAssertEqual(setup.current, .pair)
    }

    /// A Mac whose Screen Recording was revoked is back in setup, whatever happened before.
    func testARevokedPermissionReopensSetupOnTheMac() {
        let setup = progress(.mac) {
            $0.pairedDevices = 1; $0.hasShownPictureBefore = true; $0.screenRecording = .missing
        }
        XCTAssertEqual(setup.current, .shareScreen)
        XCTAssertFalse(setup.isComplete)
    }

    func testRemoteIsDoneOnlyWhenAPairedDeviceIsVerified() {
        for remote in [SetupFacts.Remote.unavailable, .off, .needsSignIn, .needsApproval, .looking] {
            XCTAssertFalse(progress(.receiver) { $0.remote = remote }.isDone(.remote), "\(remote)")
        }
        XCTAssertTrue(progress(.receiver) { $0.remote = .ready }.isDone(.remote))
    }
}

@MainActor
final class JourneyPresentationTests: XCTestCase {
    func testADeviceChoiceOrInvitationComesBeforeTheCaptureGuide() {
        var facts = SetupFacts(role: .mac)
        facts.pairedDevices = 1
        facts.screenRecording = .missing
        var content = SetupWindowContent(progress: SetupProgress(facts))
        for pause in [SetupWindowContent.Pause.choose, .unavailable, .checkDevice, .checkMac, .pairing] {
            content.pause = pause
            XCTAssertNil(content.guide)
        }
        content.pause = nil
        XCTAssertEqual(content.guide, .screenRecording)
    }

    func testControlsTipKeepsClearOfToolbarAndHidesIfThereIsNoRoom() throws {
        let safe = CGRect(x: 0, y: 44, width: 393, height: 720)
        let toolbar = CGRect(x: 0, y: 44, width: 393, height: 72)
        let centre = try XCTUnwrap(JourneyControlTip.placement(in: safe, avoiding: [toolbar]))
        XCTAssertGreaterThan(centre.y - 36, toolbar.maxY)
        XCTAssertNil(JourneyControlTip.placement(in: safe, avoiding: [safe]))
        XCTAssertNil(JourneyControlTip.placement(in: .null, avoiding: []))
    }

    func testControlsTipCanUseOneSideOfADivision() throws {
        let safe = CGRect(x: 0, y: 0, width: 900, height: 700)
        let division = CGRect(x: 440, y: 0, width: 20, height: 700)
        let centre = try XCTUnwrap(JourneyControlTip.placement(in: safe, avoiding: [division]))
        XCTAssertGreaterThan(abs(centre.x - division.midX), 180)
    }
}
