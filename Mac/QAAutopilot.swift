#if DEBUG
import AppKit
import Foundation

/// Device QA (`tools/device-qa`, docs/testing/device-qa.md): runs Performance Lab without anyone at
/// the Mac, and keeps a journal the harness reads as the Mac's side of the truth. Debug builds only,
/// and only when the app is launched with `MEOW_QA_DIR` (the harness's run folder). Nothing here is
/// persisted: diagnostics are switched on for this process only, and a launch without the variable
/// is an ordinary Debug launch.
///
/// With it set:
/// - Streaming Diagnostics are on (not saved), and Performance Lab bundles go to `<dir>/perf`.
/// - A start request (`tools/perf-lab start`, the existing notification) runs unattended: the
///   fixture window opens with the scenario's workload, operator prompts are answered, and the
///   fixture closes when the run ends. The harness, not a person, makes sure the receiving device
///   is in the session the scenario names before it asks.
/// - `<dir>/journal.jsonl` gets one JSON object per event: launch, session route changes, and
///   Performance Lab phases. No device names, addresses or account details: a session is its
///   short id, its route and its protocol. (Whether the integrated node carries it is in the app
///   log's `routePolicy:` and `connectDebug:` lines.)
@MainActor
enum QAAutopilot {
    static let environmentKey = "MEOW_QA_DIR"
    static let directory: URL? = ProcessInfo.processInfo.environment[environmentKey]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    private static var timer: Timer?
    private static var lastSessions: [String: String] = [:]
    private static var lastPhase = ""
    private static var fixtureOpenedForRun = false

    static func install() {
        guard let directory else { return }
        try? FileManager.default.createDirectory(at: directory.appendingPathComponent("perf"), withIntermediateDirectories: true)
        StreamDiagnosticsSwitch.shared.set(true, persist: false)
        PerformanceLabPanelModel.shared.outputParent = directory.appendingPathComponent("perf", isDirectory: true)
        let env = ProcessInfo.processInfo.environment
        journal("launch", [
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?",
            "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?",
            "routePolicy": env["MEOW_ROUTE_POLICY"] ?? "automatic",
            "transportPolicy": env["MEOW_TRANSPORT_POLICY"] ?? "saved",
            "shape": env[QAShapeConfig.environmentKey] ?? "none",
            "shapeValid": env[QAShapeConfig.environmentKey] == nil || QAShapeConfig.fromEnvironment != nil,
            "streamingPriority": UserDefaults.standard.string(forKey: "streamingPriority") ?? "auto",
        ])
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private static func tick() {
        observeSessions()
        observePerformanceLab()
    }

    private static func observeSessions() {
        var now: [String: String] = [:]
        for session in SenderController.shared.sessions {
            let route = session.route?.rawValue ?? "none"
            let proto = session.networkProtocol?.rawValue ?? (session.onUSB ? "usb" : "none")
            now[shortID(session.id)] = "\(route)|\(proto)|\(session.failed ? "failed" : "live")"
        }
        for (id, state) in now where lastSessions[id] != state {
            let parts = state.split(separator: "|").map(String.init)
            journal("session", ["id": id, "route": parts[0], "protocol": parts[1], "state": parts[2]])
        }
        for id in lastSessions.keys where now[id] == nil {
            journal("session", ["id": id, "state": "ended"])
        }
        lastSessions = now
    }

    private static func observePerformanceLab() {
        let model = PerformanceLabPanelModel.shared
        guard let run = model.run else { return }
        var phase: String
        var fields: [String: Any] = [:]
        switch run.phase {
        case .idle: phase = "idle"
        case .waitingForOperator(let trial, _):
            phase = "waiting-\(trial ?? 0)"
            if !fixtureOpenedForRun, let workload = run.plan?.scenario.workload {
                PerformanceLabFixtureWindow.shared.open(workload)
                fixtureOpenedForRun = true
            }
            run.operatorReady()
        case .warmingUp(let trial, _): phase = "warmup-\(trial)"
        case .measuring(let trial, _, _): phase = "measuring-\(trial)"
        case .finished(let folder):
            phase = "finished"
            fields["bundle"] = folder.lastPathComponent
        case .failed(let failure):
            phase = "failed"
            fields["reason"] = failure.rawValue
        case .cancelled(let folder):
            phase = "cancelled"
            fields["bundle"] = folder?.lastPathComponent ?? ""
        }
        guard phase != lastPhase else { return }
        lastPhase = phase
        if let plan = run.plan { fields["scenario"] = plan.scenario.id; fields["trials"] = plan.trials }
        journal("perf", fields.merging(["phase": phase]) { a, _ in a })
        if ["finished", "failed", "cancelled"].contains(phase), fixtureOpenedForRun {
            PerformanceLabFixtureWindow.shared.close()
            fixtureOpenedForRun = false
        }
    }

    /// A stable, non-reversible handle for a session in the journal.
    private static func shortID(_ id: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in id.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return String(hash, radix: 16).suffix(8).description
    }

    static func journal(_ event: String, _ fields: [String: Any]) {
        guard let directory else { return }
        var object = fields
        object["event"] = event
        object["t"] = Date().timeIntervalSince1970
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        let url = directory.appendingPathComponent("journal.jsonl")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data + Data("\n".utf8))
            try? handle.close()
        } else {
            try? (data + Data("\n".utf8)).write(to: url)
        }
    }
}
#endif
