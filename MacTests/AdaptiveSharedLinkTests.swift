import XCTest

/// RESEARCH (multi-display scaling): two streams from one Mac whose adaptive controllers share one
/// uplink. Two Extend displays, or a Duo's two screens, are two `MacSender` pipelines with two
/// independent controllers, and nothing coordinates them. Over Built-In Tailscale both streams leave
/// through one node, and over DERP through one TCP connection, so the link is a FIFO they share in
/// proportion to what each sends.
///
/// SIMULATION. The link model is an assumption: when the streams together offer more than the
/// capacity, each gets the capacity times its share of the offered load, so both see the same loss
/// rate. Below capacity, each gets what it offers plus an equal part of the spare. The rest of the
/// plant is `AdaptiveStreamingSimulation.swift`, and nothing here is hardware evidence.
final class AdaptiveSharedLinkTests: XCTestCase {
    final class Link {
        var shares: [Double]
        init(count: Int, mbps: Double) { shares = Array(repeating: mbps / Double(count), count: count) }
    }

    /// Steps the streams in lockstep. Before each window, it splits `capacity(t)` by what each
    /// stream's current point offers.
    static func runShared(_ scenarios: [AdaptiveSimulationScenario], capacity: @escaping (Double) -> Double)
        -> [AdaptiveSimulationRun] {
        let link = Link(count: scenarios.count, mbps: capacity(0))
        var runners = scenarios.enumerated().map { index, base -> AdaptiveSimulation.Runner in
            var s = base
            s.capacityMbps = { _ in link.shares[index] }
            return AdaptiveSimulation.Runner(scenario: s, policy: .adaptive)
        }
        var t = 0.0
        while runners.contains(where: { !$0.isFinished }) {
            let offered = zip(runners, scenarios).map { runner, s -> Double in
                let point = runner.currentPoint
                let source = min(Double(s.sourceHz), s.sourceUniqueFPS?(t) ?? Double(s.sourceHz))
                let encoded = min(Double(point.fps), source)
                return Double(point.bitrate) / 1_000_000 * min(1, 0.1 + 0.9 * encoded / 60)
            }
            let total = offered.reduce(0, +), c = capacity(t)
            link.shares = offered.map { total > c ? c * $0 / max(total, 1e-9) : $0 + (c - total) / Double(offered.count) }
            for i in runners.indices where !runners[i].isFinished { runners[i].advance() }
            t += scenarios[0].window
        }
        return runners.indices.map { runners[$0].finish() }
    }

    private static func display(_ name: String, width: Int, height: Int, uniqueFPS: Double = 60)
        -> AdaptiveSimulationScenario {
        var s = AdaptiveSimulationScenario(name: name, summary: name)
        s.nativeWidth = width
        s.nativeHeight = height
        s.encoderMegapixelsPerSecond = 350
        s.baseRttMs = { _ in 30 }
        s.jitterMs = { _ in 5 }
        s.sourceUniqueFPS = { _ in uniqueFPS }
        return s
    }

    private struct Case {
        var name: String
        var streams: [AdaptiveSimulationScenario]
        var capacity: (Double) -> Double
    }

    private static var cases: [Case] {
        let ipad = display("iPad 2388x1668", width: 2388, height: 1668)
        let phone = display("iPhone 1704x786", width: 1704, height: 786)
        var slow = display("slow receiver 2388x1668", width: 2388, height: 1668)
        slow.decoderMegapixelsPerSecond = 150
        let typing = display("typing iPad", width: 2388, height: 1668, uniqueFPS: 12)
        return [
            Case(name: "two iPads, 12 Mbps", streams: [ipad, ipad], capacity: { _ in 12 }),
            Case(name: "iPad + iPhone, 8 Mbps", streams: [ipad, phone], capacity: { _ in 8 }),
            Case(name: "two iPads, 40>6>40 Mbps", streams: [ipad, ipad], capacity: { $0 >= 80 && $0 < 180 ? 6 : 40 }),
            Case(name: "iPad + slow receiver, 40 Mbps", streams: [ipad, slow], capacity: { _ in 40 }),
            Case(name: "scrolling + typing iPads, 8 Mbps", streams: [ipad, typing], capacity: { _ in 8 }),
        ]
    }

    func testSharedLinkStreamsStayStable() {
        for c in Self.cases {
            let runs = Self.runShared(c.streams, capacity: c.capacity)
            for (run, s) in zip(runs, c.streams) {
                XCTAssertLessThanOrEqual(run.adaptationChangesPerWindow.max() ?? 0, 1, "\(c.name): \(s.name)")
                XCTAssertLessThanOrEqual(run.metrics.flips, 8, "\(c.name): \(s.name)")
                XCTAssertLessThanOrEqual(run.metrics.changes, 30, "\(c.name): \(s.name)")
            }
        }
    }

    /// A receiver that can't decode fast enough slows only its own stream. Its neighbour does as well
    /// as it does beside a healthy receiver on the same link.
    func testASlowReceiverDoesNotSlowItsNeighbour() {
        let ipad = Self.display("iPad", width: 2388, height: 1668)
        var slow = Self.display("slow", width: 2388, height: 1668)
        slow.decoderMegapixelsPerSecond = 150
        let healthyPair = Self.runShared([ipad, ipad], capacity: { _ in 40 })
        let withSlow = Self.runShared([ipad, slow], capacity: { _ in 40 })
        XCTAssertGreaterThanOrEqual(withSlow[0].metrics.deliveredUniqueFPS, healthyPair[0].metrics.deliveredUniqueFPS - 1)
    }

    func testPrintSharedLinkTable() {
        var lines = ["case | stream | delivered fps | stall s | mean raster | MB | changes | flips | final point"]
        for c in Self.cases {
            let runs = Self.runShared(c.streams, capacity: c.capacity)
            for (run, s) in zip(runs, c.streams) {
                let m = run.metrics
                lines.append(String(format: "%@ | %@ | %.1f | %.1f | %.3f | %.0f | %d | %d | %@", c.name, s.name,
                                    m.deliveredUniqueFPS, m.stallSeconds, m.meanRaster, m.megabytes, m.changes, m.flips,
                                    m.finalPoint.description))
            }
        }
        print("SHARED-LINK\n" + lines.joined(separator: "\n"))
    }
}
