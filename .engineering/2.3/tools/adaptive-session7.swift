import Foundation

// Host-only extension of the existing 2 s plant. All inputs are synthetic.
@main
enum SessionSevenTraces {
    // Model serial delivery at 4 MB/s and offer frames at 60 Hz. Admission,
    // occupancy, drop accounting and completion epochs are the sender's own.
    static func keyframeBurst() {
        let state = MacSenderPipelineState(maxPendingEncodes: 2)
        var completions: [Double] = []
        var peak = 0
        var lastQueued = 0.0
        let epoch = state.sendEpochNow
        for frame in 0..<180 {
            let now = Double(frame) / 60
            while let first = completions.first, first <= now {
                completions.removeFirst()
                precondition(state.completeMediaSend(channel: .video, epoch: epoch))
            }
            if state.admitFrame(reason: "pending_sends") { continue }
            let size = frame == 30 ? 6_000_000 : 40_000
            lastQueued = max(lastQueued, now) + Double(size) / 4_000_000
            completions.append(lastQueued)
            peak = max(peak, state.beginMediaSend(channel: .video).inFlight)
        }
        let pendingBeforeReset = state.pendingSendsNow
        state.resetPendingSendsForNewTransport()
        precondition(!state.completeMediaSend(channel: .video, epoch: epoch))
        print("Keyframe burst: peak pending=\(peak), send-gate drops=\(state.dropsNetTotal), pending before/after migration=\(pendingBeforeReset)/\(state.pendingSendsNow)")
    }

    static func main() {
        keyframeBurst()
        typealias Scenario = AdaptiveSimulationScenario
        let disturbed: (Double) -> Bool = { (80..<180).contains($0) }
        var gradual = Scenario.healthyLAN60
        gradual.name = "Gradual 22 to 8 Mbps"
        gradual.capacityMbps = { t in disturbed(t) ? 22 - 14 * (t - 80) / 100 : 300 }
        var fluctuating = Scenario.healthyLAN60
        fluctuating.name = "Alternating capacity (8/32 Mbps every 4 s)"
        fluctuating.capacityMbps = { t in disturbed(t) && Int(t / 4).isMultiple(of: 2) ? 8 : 32 }
        var transient = Scenario.healthyLAN60
        transient.name = "One marginal send-loss window"
        transient.capacityMbps = { t in t == 80 ? 16 : 300 }
        var burst = Scenario.healthyLAN60
        burst.name = "Bursty delivery (one 10 Mbps window per 20 s)"
        burst.capacityMbps = { t in disturbed(t) && Int(t).isMultiple(of: 20) ? 10 : 300 }
        var rtt = Scenario.healthyLAN60
        rtt.name = "RTT ramp without loss"
        rtt.baseRttMs = { t in disturbed(t) ? 4 + t - 80 : 4 }

        print("scenario | first change at s | last return to initial after 80 s | reduced-quality s after 180 | modeled send-gate drops | controller changes / raster restart / flips | modeled unique fps")
        for scenario in [Scenario.bandwidthCollapse, gradual, fluctuating, transient, burst, rtt, .jitteryRemote, .thermalRamp] {
            let run = AdaptiveSimulation.run(scenario, policy: .adaptive)
            let initial = run.points[0]
            var plant = AdaptiveSimulationPlant(scenario: scenario)
            var drops = 0
            var first: Int?
            var lastReturn: Int?
            var reducedSeconds = 0
            for (index, point) in run.points.enumerated() {
                let t = Double(index) * scenario.window
                let outcome = plant.step(point: point, start: t, generation: 1, dataPolicy: scenario.dataPolicy(t))
                drops += outcome.sample.drops.network
                if first == nil && point != initial { first = Int(t) }
                if index > 0 && t >= 80 && point == initial && run.points[index - 1] != point { lastReturn = Int(t) }
                if t >= 180 && point != initial { reducedSeconds += Int(scenario.window) }
            }
            let m = run.metrics
            print("\(scenario.name) | \(first.map(String.init) ?? "-") | \(lastReturn.map(String.init) ?? "-") | \(reducedSeconds) | \(drops) | \(m.changes) / \(m.restartClassChanges) / \(m.flips) | \(String(format: "%.1f", m.deliveredUniqueFPS))")
        }
    }
}
