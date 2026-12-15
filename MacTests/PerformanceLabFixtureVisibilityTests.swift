import XCTest

/// Whether the Performance Lab fixture could be seen while a trial measured:
/// a covered fixture keeps drawing, so only these samples show that the
/// capture measured something else.
@MainActor
final class PerformanceLabFixtureVisibilityTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    private let fixture = CGRect(x: 320, y: 140, width: 1280, height: 800)

    func testAnUncoveredFixtureOnItsScreenIsFullyVisible() {
        XCTAssertEqual(PerformanceLabFixtureVisibility.coveredShare(of: fixture, on: screen, under: []), 0)
        let elsewhere = CGRect(x: 0, y: 0, width: 300, height: 100)
        XCTAssertEqual(PerformanceLabFixtureVisibility.coveredShare(of: fixture, on: screen, under: [elsewhere]), 0)
    }

    func testAWindowOverTheFixtureCoversItsShare() {
        let leftHalf = CGRect(x: 320, y: 140, width: 640, height: 800)
        XCTAssertEqual(PerformanceLabFixtureVisibility.coveredShare(of: fixture, on: screen, under: [leftHalf]), 0.5, accuracy: 0.001)
        let fullScreenWindow = CGRect(x: 0, y: 30, width: 1920, height: 1050)
        XCTAssertEqual(PerformanceLabFixtureVisibility.coveredShare(of: fixture, on: screen, under: [fullScreenWindow]), 1)
        XCTAssertEqual(PerformanceLabFixtureVisibility.coveredShare(of: fixture, on: screen, under: [leftHalf, leftHalf]), 0.5,
                       accuracy: 0.001, "overlapping covers are not counted twice")
    }

    func testThePartOffItsScreenCountsAsCovered() {
        let halfOff = CGRect(x: 1280, y: 140, width: 1280, height: 800)
        XCTAssertEqual(PerformanceLabFixtureVisibility.coveredShare(of: halfOff, on: screen, under: []), 0.5, accuracy: 0.001)
        XCTAssertEqual(PerformanceLabFixtureVisibility.coveredShare(of: .zero, on: screen, under: []), 1)
    }

    func testATrialIsHiddenOnlyPastTheLimit() {
        var visibility = PerformanceLabFixtureVisibility()
        for _ in 0..<95 { visibility.record(coveredShare: 0, shown: true) }
        for _ in 0..<5 { visibility.record(coveredShare: 0.5, shown: true) }
        XCTAssertEqual(visibility.hiddenShare, 0.05, accuracy: 0.0001)
        XCTAssertFalse(visibility.wasHidden, "5% is at the limit, not past it")
        visibility.record(coveredShare: 0, shown: false)
        XCTAssertTrue(visibility.wasHidden, "a window that is not on screen counts as hidden")
        XCTAssertEqual(visibility.maxCoveredShare, 1)
    }

    func testASlightOverlapIsNotHidden() {
        var visibility = PerformanceLabFixtureVisibility()
        for _ in 0..<40 { visibility.record(coveredShare: 0.1, shown: true) }
        XCTAssertEqual(visibility.hiddenSamples, 0, "up to a tenth covered (a Dock edge) still shows the fixture")
        XCTAssertFalse(visibility.wasHidden)
    }

    func testAHiddenFixtureMakesTheTrialIncompleteWithItsIssue() {
        let collector = PerformanceLabTrialCollector(scenario: PerformanceLabScenarioCatalog.synthetic, trialIndex: 1,
                                                     synthetic: true, armedAtMs: 0)
        var hidden = PerformanceLabFixtureVisibility()
        for _ in 0..<10 { hidden.record(coveredShare: 1, shown: true) }
        var visible = PerformanceLabFixtureVisibility()
        for _ in 0..<10 { visible.record(coveredShare: 0, shown: true) }

        let base = collector.record(fixture: nil)
        let seen = collector.record(fixture: record(visible))
        let covered = collector.record(fixture: record(hidden))
        XCTAssertEqual(seen.issues, base.issues, "a visible fixture adds no issue")
        XCTAssertEqual(Set(covered.issues), Set(base.issues).union([.fixtureHidden]))
        XCTAssertEqual(covered.status, .incomplete, "frame rates of other screen content are never a complete trial")
        XCTAssertEqual(collector.record(fixture: record(nil)).issues, base.issues, "builds that did not sample add nothing")
    }

    func testRecordsFromBuildsWithoutSamplesStillDecode() throws {
        let json = #"{"workloadSignature":"frame-counter@1:counter/60","seconds":30,"drawnFrames":1800,"#
            + #""drawInterval":{"id":"fixture.draw_interval_ms","count":0,"sum":0,"min":0,"max":0,"buckets":[],"p50":0,"p95":0,"p99":0}}"#
        let decoded = try JSONDecoder().decode(PerformanceLabFixtureRecord.self, from: Data(json.utf8))
        XCTAssertNil(decoded.visibility)
        let encoded = try JSONEncoder().encode(record(nil))
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("visibility"), "nothing written when not sampled")
    }

    private func record(_ visibility: PerformanceLabFixtureVisibility?) -> PerformanceLabFixtureRecord {
        PerformanceLabFixtureRecord(workloadSignature: "frame-counter@1:counter/60", seconds: 30, drawnFrames: 1800,
                                    drawInterval: PerformanceLabHistogramRecord(id: "fixture.draw_interval_ms", merging: []),
                                    visibility: visibility)
    }
}
