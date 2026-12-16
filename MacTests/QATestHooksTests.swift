import XCTest

final class QATestHooksTests: XCTestCase {
    func testAShapeIsParsedExactlyAndAnythingMalformedIsRefused() {
        let shape = QAShapeConfig.parse("rate=8000;delay=30;jitter=5;queue=1024;steps=20@20000,10@4000;stalls=40+8,90+2")
        XCTAssertEqual(shape?.kbps, 8000)
        XCTAssertEqual(shape?.delayMs, 30)
        XCTAssertEqual(shape?.jitterMs, 5)
        XCTAssertEqual(shape?.queueBytes, 1024 * 1024)
        XCTAssertEqual(shape?.steps, [.init(seconds: 20, kbps: 20000), .init(seconds: 10, kbps: 4000)])
        XCTAssertEqual(shape?.stalls, [.init(start: 40, duration: 8), .init(start: 90, duration: 2)])
        // A typo must never run an unshaped test.
        for bad in ["rate=fast", "delay=-1", "steps=20", "stalls=40", "bandwidth=8000", "queue=0", "rate"] {
            XCTAssertNil(QAShapeConfig.parse(bad), bad)
        }
        XCTAssertEqual(QAShapeConfig.parse(""), QAShapeConfig())
    }

    func testTheScheduleGivesTheRateAtEachMoment() throws {
        let shape = try XCTUnwrap(QAShapeConfig.parse("rate=1000;steps=10@8000,5@0,5@4000;stalls=30+2"))
        XCTAssertEqual(shape.outgoingBytesPerSecond(at: 0), 1_000_000)        // 8000 kbit/s
        XCTAssertEqual(shape.outgoingBytesPerSecond(at: 12), 0)               // a 0 step is an outage
        XCTAssertEqual(shape.outgoingBytesPerSecond(at: 17), 500_000)
        XCTAssertEqual(shape.outgoingBytesPerSecond(at: 25), 500_000)         // the last step holds
        XCTAssertEqual(shape.outgoingBytesPerSecond(at: 31), 0)               // stalled
        XCTAssertTrue(shape.isStalled(at: 31.9))
        XCTAssertFalse(shape.isStalled(at: 32))
        XCTAssertNil(try XCTUnwrap(QAShapeConfig.parse("delay=30")).outgoingBytesPerSecond(at: 5), "no rate: unpaced")
        XCTAssertNil(try XCTUnwrap(QAShapeConfig.parse("rate=0")).outgoingBytesPerSecond(at: 5), "rate=0: unpaced")
    }

    func testAReceiptGapIsStartPlusDuration() {
        XCTAssertEqual(QAReceiptGap.parse("30+12")?.start, 30)
        XCTAssertEqual(QAReceiptGap.parse("30+12")?.duration, 12)
        XCTAssertNil(QAReceiptGap.parse("30"))
        XCTAssertNil(QAReceiptGap.parse("30+0"))
        XCTAssertNil(QAReceiptGap.parse("-1+5"))
    }
}
