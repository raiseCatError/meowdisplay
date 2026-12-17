import XCTest

/// Settings ▸ Streaming ▸ Experimental: every experiment is off by default,
/// persists across launches, and Restore Standard Behavior turns all of them
/// off and leaves nothing stored.
final class ExperimentalStreamingSettingsTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suiteName = "ExperimentalStreamingSettingsTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    func testEveryExperimentIsOffOnAFreshInstall() {
        let settings = ExperimentalStreamingSettings(defaults: defaults)
        XCTAssertEqual(settings, .standard)
        XCTAssertTrue(settings.isStandard)
        XCTAssertFalse(settings.stillScreenRefinement)
        XCTAssertFalse(settings.remoteKeepWarm)
    }

    func testATurnedOnExperimentIsStillOnAfterARelaunch() {
        var settings = ExperimentalStreamingSettings(defaults: defaults)
        settings.stillScreenRefinement = true
        settings.save(to: defaults)

        let relaunched = ExperimentalStreamingSettings(defaults: defaults)
        XCTAssertTrue(relaunched.stillScreenRefinement)
        XCTAssertFalse(relaunched.remoteKeepWarm, "each experiment is stored on its own")
        XCTAssertFalse(relaunched.isStandard)
    }

    func testKeepWarmIsStillOnAfterARelaunch() {
        var settings = ExperimentalStreamingSettings(defaults: defaults)
        settings.remoteKeepWarm = true
        settings.save(to: defaults)

        let relaunched = ExperimentalStreamingSettings(defaults: defaults)
        XCTAssertTrue(relaunched.remoteKeepWarm)
        XCTAssertFalse(relaunched.stillScreenRefinement)
        XCTAssertFalse(relaunched.isStandard)
    }

    func testRestoringStandardBehaviorTurnsEverythingOffAndStoresNothing() {
        var settings = ExperimentalStreamingSettings()
        settings.stillScreenRefinement = true
        settings.remoteKeepWarm = true
        settings.save(to: defaults)
        XCTAssertNotNil(defaults.object(forKey: ExperimentalStreamingSettings.Key.stillScreenRefinement))
        XCTAssertNotNil(defaults.object(forKey: ExperimentalStreamingSettings.Key.remoteKeepWarm))

        ExperimentalStreamingSettings.standard.save(to: defaults)

        XCTAssertNil(defaults.object(forKey: ExperimentalStreamingSettings.Key.stillScreenRefinement))
        XCTAssertNil(defaults.object(forKey: ExperimentalStreamingSettings.Key.remoteKeepWarm))
        XCTAssertEqual(ExperimentalStreamingSettings(defaults: defaults), .standard)
    }

    func testTheResearchBuildsSwitchDoesNotTurnTheSettingOn() {
        // research/idle-refinement stored its own switch; it is not this setting.
        defaults.set(true, forKey: "experimentIdleRefinement")
        XCTAssertFalse(ExperimentalStreamingSettings(defaults: defaults).stillScreenRefinement)
    }
}
