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
