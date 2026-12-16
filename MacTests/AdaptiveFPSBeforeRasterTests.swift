import XCTest

/// RESEARCH (branch `research/adaptive-fps-before-raster`): compares today's network downshift order
/// with `AdaptiveStreamingThresholds.networkFPSBeforeRaster`. On network congestion, the experiment
/// lowers the frame rate below 60 before the raster, and on recovery it raises the raster before the
/// frame rate.
///
/// SIMULATION. The plant in `AdaptiveStreamingSimulation.swift` is an assumption model, not hardware.
/// Two inputs here are measured, on a base M2 with HEVC low-latency rate control:
/// - Encoder throughput of about 350 Mpx/s. A blocking encode call takes 12 ms at 2560x1600
///   (`tools/research/encoder-quality/streamlab`).
/// - The text quality table `TextQuality`: edge-Y PSNR of scrolling and dragged text, per raster,
///   frame rate and bitrate (`tools/research/encoder-quality/run-fps-raster.sh`).
///
/// The printed table is the result. The assertions check only that the experiment keeps the
/// controller's stability properties: no oscillation, at most one change per window, and never above
/// the negotiated ceiling. Which order is better is read from the table, not asserted.
final class AdaptiveFPSBeforeRasterTests: XCTestCase {
    // MARK: - Measured text quality

    /// Edge-Y PSNR (dB) of moving text, by raster, fps and bitrate.
    /// It is the mean over the scroll and drag scenes of the bench at 3, 4 and 6 Mbit/s.
    /// Points the bench did not measure use the nearest measured raster at or above, which overstates
    /// low rasters and so favours today's order. They also use the nearest frame rate at or below, or
    /// 30 for 20 fps, which overstates 20 fps and so favours the experiment. Both are listed in the
    /// table's notes.
    struct TextQuality {
        /// [raster: [fps: [(Mbit/s, dB)]]]
        static let table: [Double: [Int: [(Double, Double)]]] = TextQualityData.table

        static func estimate(_ point: AdaptiveOperatingPoint) -> Double? {
            let rasters = table.keys.sorted()
            guard let raster = rasters.first(where: { $0 >= point.rasterScale - 1e-9 }) ?? rasters.last,
                  let byFPS = table[raster] else { return nil }
            let rates = byFPS.keys.sorted()
            guard let fps = rates.last(where: { $0 <= point.fps }) ?? rates.first,
                  let curve = byFPS[fps]?.sorted(by: { $0.0 < $1.0 }), let first = curve.first, let last = curve.last
            else { return nil }
            let mbps = Double(point.bitrate) / 1_000_000
            if mbps <= first.0 { return first.1 + 6 * log2(mbps / first.0) / 2 } // about 3 dB per halving below the table
            if mbps >= last.0 { return last.1 }
            for (a, b) in zip(curve, curve.dropFirst()) where mbps >= a.0 && mbps <= b.0 {
                let f = log(mbps / a.0) / log(b.0 / a.0)
                return a.1 + f * (b.1 - a.1)
            }
            return last.1
        }
    }

    // MARK: - Calibrated scenarios

    /// Typing and reading change about 12 frames a second. Scrolling text changes every frame.
    private enum Content { case typing, scrolling }

    private static func scenario(_ name: String, content: Content, capacity: @escaping (Double) -> Double,
                                 rttMs: Double = 20, jitterMs: Double = 3) -> AdaptiveSimulationScenario {
        var s = AdaptiveSimulationScenario(name: name, summary: name)
        s.encoderMegapixelsPerSecond = 350
        s.capacityMbps = capacity
        s.baseRttMs = { _ in rttMs }
        s.jitterMs = { _ in jitterMs }
        s.sourceUniqueFPS = { _ in content == .typing ? 12 : 60 }
        return s
    }

    private static var scenarios: [AdaptiveSimulationScenario] {
        var list: [AdaptiveSimulationScenario] = []
        for mbps in [2.0, 4, 6, 10, 20] {
            list.append(scenario("typing \(Int(mbps)) Mbps", content: .typing, capacity: { _ in mbps }))
            list.append(scenario("scrolling \(Int(mbps)) Mbps", content: .scrolling, capacity: { _ in mbps }))
        }
        list.append(scenario("typing 40>4>40 Mbps", content: .typing, capacity: { $0 >= 80 && $0 < 180 ? 4 : 40 }))
        list.append(scenario("scrolling 40>4>40 Mbps", content: .scrolling, capacity: { $0 >= 80 && $0 < 180 ? 4 : 40 }))
        list.append(scenario("scrolling remote 6 Mbps, 120 ms, 40 ms jitter", content: .scrolling,
                             capacity: { _ in 6 }, rttMs: 120, jitterMs: 40))
        return list
    }

    private static func experimental(_ s: AdaptiveSimulationScenario) -> AdaptiveSimulationScenario {
        var copy = s
        copy.thresholds.networkFPSBeforeRaster = true
        return copy
    }

    // MARK: - Stability: the experiment keeps the controller's properties

    func testTheExperimentalOrderKeepsTheStabilityProperties() {
        for base in AdaptiveSimulationScenario.all + Self.scenarios {
            for seed: UInt64 in [1, 2, 3] {
                var scenario = Self.experimental(base)
                scenario.noiseSeed = seed &+ base.noiseSeed
                let run = AdaptiveSimulation.run(scenario, policy: .adaptive)
                XCTAssertLessThanOrEqual(run.adaptationChangesPerWindow.max() ?? 0, 1, scenario.name)
                XCTAssertLessThanOrEqual(run.metrics.flips, 8, "\(scenario.name) seed \(seed)")
                XCTAssertLessThanOrEqual(run.metrics.changes, 30, "\(scenario.name) seed \(seed)")
                for point in run.points {
                    XCTAssertLessThanOrEqual(point.fps, scenario.negotiation.capabilityCeilingFPS, scenario.name)
                }
            }
        }
    }

    func testTheExperimentalOrderIsOffByDefault() {
        XCTAssertFalse(AdaptiveStreamingThresholds.standard.networkFPSBeforeRaster)
    }

    // MARK: - Comparison table

    struct Row {
        var deliveredFPS: Double
        var stallSeconds: Double
        var meanRaster: Double
        var megabytes: Double
        var changes: Int
        var flips: Int
        /// Time-weighted estimated text quality over the run (dB).
        var textQuality: Double
        /// Seconds from the capacity's return to the pre-drop point, or nil.
        var recoverySeconds: Double?
    }

    /// `step`: when the capacity dropped and when it came back, for the recovery time.
    static func row(_ scenario: AdaptiveSimulationScenario, step: (drop: Double, restore: Double)?) -> Row {
        let run = AdaptiveSimulation.run(scenario, policy: .adaptive)
        let qualities = run.points.compactMap(TextQuality.estimate)
        var recovery: Double?
        if let step {
            let before = run.points[Int(step.drop / scenario.window) - 1]
            let start = Int(step.restore / scenario.window)
            if let back = run.points[start...].firstIndex(where: { $0 == before }) {
                recovery = Double(back - start) * scenario.window
            }
        }
        return Row(deliveredFPS: run.metrics.deliveredUniqueFPS, stallSeconds: run.metrics.stallSeconds,
                   meanRaster: run.metrics.meanRaster, megabytes: run.metrics.megabytes,
                   changes: run.metrics.changes, flips: run.metrics.flips,
                   textQuality: qualities.reduce(0, +) / Double(max(qualities.count, 1)), recoverySeconds: recovery)
    }

    func testPrintComparison() {
        var lines = ["scenario | order | delivered fps | stall s | mean raster | MB | changes | flips | text dB | recovery s"]
        for s in Self.scenarios {
            let step: (drop: Double, restore: Double)? = s.name.contains(">") ? (80, 180) : nil
            for (order, scenario) in [("today", s), ("fps-first", Self.experimental(s))] {
                let r = Self.row(scenario, step: step)
                lines.append(String(format: "%@ | %@ | %.1f | %.1f | %.3f | %.0f | %d | %d | %.2f | %@", s.name, order,
                                    r.deliveredFPS, r.stallSeconds, r.meanRaster, r.megabytes, r.changes, r.flips,
                                    r.textQuality, r.recoverySeconds.map { String(format: "%.0f", $0) } ?? "-"))
            }
        }
        print("FPS-BEFORE-RASTER\n" + lines.joined(separator: "\n"))
    }
}
