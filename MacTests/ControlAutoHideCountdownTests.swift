import XCTest

/// Auto-hide's countdown on a simulated clock. These replace the timing half of the iPhone Duo
/// UI tests that waited out the real 9-second countdown, and they enforce the first-touch
/// contract the UI tests' wake helper used to retry around (D-010): one activity always shows
/// the controls.
final class ControlAutoHideCountdownTests: XCTestCase {
    private let delay = ControlAutoHideCountdown.delay

    func testOneActivityRevealsIdleControlsAtOnce() {
        var countdown = ControlAutoHideCountdown()
        countdown.activityEnded(at: 0, mayCountDown: true)
        XCTAssertTrue(countdown.advance(to: delay, mayCountDown: true))
        XCTAssertTrue(countdown.idle)

        XCTAssertTrue(countdown.activityBegan(), "the first activity reveals the controls")
        XCTAssertFalse(countdown.idle)
        XCTAssertNil(countdown.deadline, "nothing fades them while the activity lasts")
        XCTAssertFalse(countdown.advance(to: delay * 10, mayCountDown: true))
        XCTAssertFalse(countdown.idle)
    }

    func testIdleExactlyAtTheDelayAfterTheLastActivityEnded() {
        var countdown = ControlAutoHideCountdown()
        countdown.activityEnded(at: 100, mayCountDown: true)
        XCTAssertEqual(countdown.deadline, 100 + delay)
        XCTAssertFalse(countdown.advance(to: 100 + delay - 0.001, mayCountDown: true))
        XCTAssertFalse(countdown.idle)
        XCTAssertTrue(countdown.advance(to: 100 + delay, mayCountDown: true))
        XCTAssertTrue(countdown.idle)
        XCTAssertNil(countdown.deadline)
    }

    func testActivityDuringTheCountdownStartsItOver() {
        var countdown = ControlAutoHideCountdown()
        countdown.activityEnded(at: 0, mayCountDown: true)
        countdown.activityBegan()
        countdown.activityEnded(at: 5, mayCountDown: true)
        XCTAssertFalse(countdown.advance(to: delay, mayCountDown: true), "the first countdown no longer counts")
        XCTAssertTrue(countdown.advance(to: 5 + delay, mayCountDown: true))
    }

    func testNoCountdownWhileSomethingHoldsTheControlsUp() {
        var countdown = ControlAutoHideCountdown()
        countdown.activityEnded(at: 0, mayCountDown: false)
        XCTAssertNil(countdown.deadline)
        XCTAssertFalse(countdown.advance(to: 1_000, mayCountDown: true))
        XCTAssertFalse(countdown.idle)
    }

    func testAHoldThatStartsDuringTheCountdownKeepsTheControlsUp() {
        var countdown = ControlAutoHideCountdown()
        countdown.activityEnded(at: 0, mayCountDown: true)
        XCTAssertFalse(countdown.advance(to: delay, mayCountDown: false), "re-checked when the countdown ends")
        XCTAssertFalse(countdown.idle)
        XCTAssertNil(countdown.deadline, "the countdown is over; the hold's end starts a new one")
    }

    func testRevealReportsOnlyARealChange() {
        var countdown = ControlAutoHideCountdown()
        XCTAssertFalse(countdown.activityBegan(), "visible controls are not revealed again")
    }

    /// Random interleavings of touches and holds (Move View, Session Actions, an open menu) on a
    /// simulated clock, driven the way `ReceiverControlStore` drives the countdown, against the
    /// contract stated directly: any touch or hold beginning shows the controls; a touch ending
    /// with no hold, or a hold ending, starts the countdown at e; the controls go idle at e + delay
    /// if nothing began since and no hold is on then, and stay idle until something begins.
    func testRandomSequencesMatchTheContract() {
        for seed in UInt64(1)...300 {
            var rng = CountdownRandom(seed: seed)
            var countdown = ControlAutoHideCountdown()
            var now: TimeInterval = 0
            var touching = false
            var held = false
            var countdownStart: TimeInterval?   // the reference: a running countdown
            var expected = false                // the reference: idle
            for step in 0..<200 {
                now += Double(rng.next() % 4_000) / 1_000   // 0 to 4 s
                // The store's timer fires at the deadline and re-checks the holds then.
                if let deadline = countdown.deadline, deadline <= now {
                    countdown.advance(to: deadline, mayCountDown: !held)
                }
                if let start = countdownStart, now >= start + delay {
                    expected = expected || !held
                    countdownStart = nil
                }
                switch rng.next() % 4 {
                case 0 where !touching:
                    touching = true
                    countdown.activityBegan()
                    countdownStart = nil
                    expected = false
                case 1 where touching:
                    touching = false
                    countdown.activityEnded(at: now, mayCountDown: !held)
                    countdownStart = held ? nil : now
                case 2 where !held:
                    held = true
                    countdown.activityBegan()
                    countdownStart = nil
                    expected = false
                case 3 where held:
                    held = false
                    countdown.activityEnded(at: now, mayCountDown: true)
                    countdownStart = now
                default:
                    break
                }
                if countdown.deadline.map({ $0 <= now }) == true {
                    countdown.advance(to: now, mayCountDown: !held)
                }
                if let start = countdownStart, now >= start + delay {
                    expected = expected || !held
                    countdownStart = nil
                }
                XCTAssertEqual(countdown.idle, expected, "seed \(seed) step \(step) at \(now)")
                if countdown.idle != expected { break }
            }
        }
    }
}

/// SplitMix64: seeded, so a failing sequence replays.
private struct CountdownRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
