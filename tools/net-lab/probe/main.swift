// net-lab probe: synthetic video over the apps' real built-in Tailscale path. Mac NWConnection ->
// TailnetLoopbackBridge -> libtailscale node -> DERP (behind the control server's shaper) -> node ->
// bridge -> receiver NWListener; or the same frames over plain kernel TCP through the same shaper
// ("tcp" route). Production code: TailnetNode, TailnetRelay, LibTailscaleNode, TailnetLibrary (one
// line patched by run.sh to keep TS_DEBUG_ALWAYS_USE_DERP), StreamingPriority, VideoDeliveryWindow,
// all taken from the git ref under test. The capture tick and the "legacy" gate (MacSender's
// pendingSends < 3 on send completion) are modelled here; frame age is measured in this one
// process (one clock). Not a measurement of any device: see docs/testing/net-lab.md.
//
//   probe CONTROL_URL STATE FRAMEWORK ROUTE(tailnet|tcp) GATE(legacy|window) PRIORITY SECONDS STREAMS KBPS_OFFERED
import Foundation
import Network

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
func fail(_ s: String) -> Never { FileHandle.standardError.write(Data("FAIL \(s)\n".utf8)); exit(1) }

func waitRunning(_ node: LibTailscaleNode, control: URL) async throws -> String {
    try await node.start()
    if case .needsLogin(let url) = await node.state() {
        var c = URLComponents(url: control.appendingPathComponent("meow/complete"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        _ = try await URLSession.shared.data(from: c.url!)
    }
    for _ in 0..<600 {
        if case .running(let a) = await node.state(), let v4 = a.first(where: { $0.hasPrefix("100.") }) { return v4 }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    fail("node not running")
}

func connect(_ port: UInt16) async throws -> NWConnection {
    let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
        c.stateUpdateHandler = { s in
            switch s { case .ready: c.stateUpdateHandler = nil; k.resume()
            case .failed(let e): c.stateUpdateHandler = nil; k.resume(throwing: e)
            default: break }
        }
        c.start(queue: DispatchQueue(label: "c"))
    }
    return c
}

final class Stats: @unchecked Sendable {
    let lock = NSLock()
    var ages: [(t: Double, age: Double)] = []
    var bytes = 0
    var offered = 0, sent = 0, held = 0, legacyDrops = 0, windowOff = 0
    var heldAt: [Double] = []   // when each frame was held (sender queue only)
    var keepWarm = 0            // keep-warm messages sent (sender queue only)
    func add(_ t: Double, _ a: Double, _ b: Int) { lock.lock(); ages.append((t, a)); bytes += b; lock.unlock() }
}

/// Receiver app: frames [u32 len][i64 snd][i64 t][payload]; replies with 8-byte receipts.
final class Receiver: @unchecked Sendable {
    let listener: NWListener
    let q = DispatchQueue(label: "rx")
    let stats: Stats
    let receipts: Bool
    /// A receiver that cannot keep up (MEOW_SLOW_RX="INDEX:KBPS"): it reads no faster than KBPS, as an
    /// overloaded decoder would, so its connection backs up all the way to the Mac.
    var readKbps: Double?
    init(stats: Stats, receipts: Bool, index: Int = 0) throws {
        self.stats = stats; self.receipts = receipts
        if let spec = ProcessInfo.processInfo.environment["MEOW_SLOW_RX"]?.split(separator: ":"), spec.count == 2,
           Int(spec[0]) == index { readKbps = Double(spec[1]) }
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 0)
        listener = try NWListener(using: p)
        listener.newConnectionHandler = { [self] c in c.start(queue: q); readFrame(c) }
    }
    func start() async -> UInt16 {
        await withCheckedContinuation { k in
            listener.stateUpdateHandler = { [listener] s in
                if case .ready = s, let port = listener.port { listener.stateUpdateHandler = nil; k.resume(returning: port.rawValue) }
            }
            listener.start(queue: q)
        }
    }
    func readFrame(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 20, maximumLength: 20) { [self] h, _, done, e in
            guard let h, h.count == 20, e == nil, !done else { return }
            let len = Int(UInt32(bigEndian: h.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
            let snd = Int64(bigEndian: h.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) })
            let t = Double(bitPattern: UInt64(bigEndian: h.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt64.self) }))
            c.receive(minimumIncompleteLength: len, maximumLength: len) { [self] p, _, _, _ in
                guard let p, p.count == len else { return }
                let n = now()
                // snd < 0: a keep-warm message, which a receiver ignores (no frame, no receipt).
                if snd < 0 { readFrame(c); return }
                stats.add(n, n - t, len + 20)
                if receipts {
                    var be = snd.bigEndian
                    c.send(content: Data(bytes: &be, count: 8), completion: .contentProcessed { _ in })
                }
                if let k = readKbps {
                    q.asyncAfter(deadline: .now() + Double(len + 20) * 8 / (k * 1000)) { [self] in readFrame(c) }
                } else {
                    readFrame(c)
                }
            }
        }
    }
}

/// The Mac's side of one stream.
final class Sender: @unchecked Sendable {
    let c: NWConnection
    let q = DispatchQueue(label: "tx")
    let stats: Stats
    let useWindow: Bool
    var pending = 0
    var window: VideoDeliveryWindow
    var snd: Int64 = 0
    #if NETLAB_KEEPWARM
    // Keep Remote Connections Ready, as MacSender drives `RemoteKeepWarm` (from NETLAB_KEEPWARM_REF): round
    // trips from receipts, timed from the last write, a small message that is not counted as a write.
    let keepWarmOn = ProcessInfo.processInfo.environment["MEOW_KEEPWARM"] == "1"
    var keepWarm = RemoteKeepWarm()
    var keepWarmTimer: DispatchSourceTimer?
    var lastWrite = 0.0                  // seconds, `now()` / 1000
    var sentAt: [Int64: Double] = [:]    // snd -> ms
    #endif
    init(_ c: NWConnection, stats: Stats, useWindow: Bool, priority: StreamingPriority) {
        self.c = c; self.stats = stats; self.useWindow = useWindow
        window = VideoDeliveryWindow(policy: VideoDeliveryWindow.policy(for: priority))
        #if NETLAB_ARMED
        window.expectReceipts()   // the receiver's hello advertised receipts (refs with #397)
        #endif
        readReceipts()
    }
    func readReceipts() {
        c.receive(minimumIncompleteLength: 8, maximumLength: 8) { [self] d, _, done, e in
            guard let d, d.count == 8, e == nil, !done else { return }
            let s = Int64(bigEndian: d.withUnsafeBytes { $0.loadUnaligned(as: Int64.self) })
            q.async { [self] in
                window.noteReceipt(snd: s, nowMs: now())
                #if NETLAB_KEEPWARM
                if let t = sentAt.removeValue(forKey: s) {
                    keepWarm.noteRoundTrip((now() - t) / 1000)
                    armKeepWarm()
                }
                #endif
            }
            readReceipts()
        }
    }
    /// One capture tick (on q).
    func tick(bytes: Int) {
        stats.offered += 1
        if pending >= 3 { stats.legacyDrops += 1; return }
        if useWindow, !window.isActive(nowMs: now()) { stats.windowOff += 1 }
        if useWindow, window.shouldHold(nowMs: now()) { stats.held += 1; stats.heldAt.append(now()); return }
        snd += 1
        var h = Data(count: 20)
        h.withUnsafeMutableBytes {
            $0.storeBytes(of: UInt32(bytes).bigEndian, as: UInt32.self)
            $0.storeBytes(of: snd.bigEndian, toByteOffset: 4, as: Int64.self)
            $0.storeBytes(of: now().bitPattern.bigEndian, toByteOffset: 12, as: UInt64.self)
        }
        h.append(Data(count: bytes))
        pending += 1
        stats.sent += 1
        window.noteSent(snd: snd, nowMs: now())
        #if NETLAB_KEEPWARM
        lastWrite = now() / 1000
        sentAt[snd] = now()
        #endif
        c.send(content: h, completion: .contentProcessed { [self] _ in q.async { self.pending -= 1 } })
    }
    #if NETLAB_KEEPWARM
    func armKeepWarm() {
        guard keepWarmOn, keepWarmTimer == nil, let due = keepWarm.nextDue(lastWrite: lastWrite) else { return }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.setEventHandler { [weak self] in self?.keepWarmFired() }
        t.resume()
        keepWarmTimer = t
        scheduleKeepWarm(at: due)
    }
    func scheduleKeepWarm(at s: Double) {
        keepWarmTimer?.schedule(deadline: .now() + max(0, s - now() / 1000), leeway: .milliseconds(5))
    }
    func keepWarmFired() {
        switch keepWarm.step(now: now() / 1000, lastWrite: lastWrite) {
        case .stop:
            keepWarmTimer?.cancel(); keepWarmTimer = nil
        case .wait(let until):
            scheduleKeepWarm(at: until)
        case .send(let next):
            // About the size of the Mac's `{"type":"pong"}` control frame.
            var h = Data(count: 20)
            h.withUnsafeMutableBytes {
                $0.storeBytes(of: UInt32(16).bigEndian, as: UInt32.self)
                $0.storeBytes(of: Int64(-1).bigEndian, toByteOffset: 4, as: Int64.self)
                $0.storeBytes(of: now().bitPattern.bigEndian, toByteOffset: 12, as: UInt64.self)
            }
            h.append(Data(count: 16))
            stats.keepWarm += 1
            c.send(content: h, completion: .contentProcessed { _ in })
            scheduleKeepWarm(at: next)
        }
    }
    #endif
}

/// This process's threads (a blocked dial holds one) and open descriptors.
func threadCount() -> Int {
    var info = proc_taskinfo()
    let size = Int32(MemoryLayout<proc_taskinfo>.size)
    return proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &info, size) == size ? Int(info.pti_threadnum) : -1
}
func fdCount() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1 }

final class DialLog: @unchecked Sendable {
    let lock = NSLock()
    var inFlight = 0, started = 0, failed = 0, succeeded = 0
    var failDurations: [Double] = []
    var firstSuccessAt: Double?
}

/// MEOW_DIALTEST: the receiver's node goes away (closed, as when the device sleeps) for `outageMs` and comes
/// back from the same state, while the Mac redials as the app's knocks do: one dial a second, at most 8 in
/// flight (the knocks' cap, modelled here). Reconnect is measured from the moment the receiver's node is
/// running again to the first dial that succeeds. Goroutines are not visible from here; a dial blocked in
/// the library holds one thread, so threads and descriptors stand in for them.
func dialTest(mac: LibTailscaleNode, rx: LibTailscaleNode, rxIP: String, control: URL, outageMs: Double,
              restart: @Sendable () -> LibTailscaleNode) async {
    func serve(_ node: LibTailscaleNode) async -> (any TailnetListening)? {
        guard let l = try? await node.listen(port: 9101) else { return nil }
        Task.detached { while let c = try? await l.accept() { Darwin.close(c.fileDescriptor) } }
        return l
    }
    var listener = await serve(rx)
    let t0 = now()
    guard let c0 = try? await mac.dial(host: rxIP, port: 9101) else { fail("baseline dial") }
    let baseDial = now() - t0
    Darwin.close(c0.fileDescriptor)
    try? await Task.sleep(nanoseconds: 2_000_000_000)
    let base = (threadCount(), fdCount())
    listener?.close()
    await rx.close()
    let left = now()
    let log = DialLog()
    var maxThreads = base.0, maxFDs = base.1, maxInFlight = 0
    var back: Double?, backIP = "-"
    var rx2: LibTailscaleNode?
    func sample() {
        let n = log.lock.withLock { log.inFlight }
        maxThreads = max(maxThreads, threadCount()); maxFDs = max(maxFDs, fdCount()); maxInFlight = max(maxInFlight, n)
    }
    while now() - left < outageMs + 180_000 {
        if back == nil, now() - left >= outageMs {
            let n = restart()
            backIP = (try? await waitRunning(n, control: control)) ?? "-"
            listener = await serve(n)
            rx2 = n
            back = now()
        }
        if log.lock.withLock({ log.firstSuccessAt != nil }) { break }
        if log.lock.withLock({ log.inFlight }) < 8 {
            log.lock.withLock { log.inFlight += 1; log.started += 1 }
            Task.detached {
                let s = now()
                let r = try? await mac.dial(host: rxIP, port: 9101)
                let e = now()
                log.lock.withLock {
                    log.inFlight -= 1
                    if let r {
                        log.succeeded += 1
                        if log.firstSuccessAt == nil { log.firstSuccessAt = e }
                        Darwin.close(r.fileDescriptor)
                    } else {
                        log.failed += 1; log.failDurations.append(e - s)
                    }
                }
            }
        }
        sample()
        try? await Task.sleep(nanoseconds: 1_000_000_000)
    }
    let reconnect = (log.lock.withLock { log.firstSuccessAt }).flatMap { f in back.map { f - $0 } }
    // The dials still blocked when the receiver came back: how long until they have all ended.
    let drainFrom = now()
    while log.lock.withLock({ log.inFlight }) > 0, now() - drainFrom < 150_000 {
        sample()
        try? await Task.sleep(nanoseconds: 1_000_000_000)
    }
    let drained = now() - drainFrom
    try? await Task.sleep(nanoseconds: 5_000_000_000)
    let end = (threadCount(), fdCount())
    log.lock.withLock {
        print(String(format: "RESULT dialtest outage=%.0fms baselineDial=%.0fms reconnect=%.0fms (receiver back %.0fms after it left, IP %@ -> %@) "
                     + "dials started=%d failed=%d (each failed after p50 %.0f max %.0f ms) succeeded=%d inFlightMax=%d "
                     + "inFlightEnded=%.0fms after reconnect leftInFlight=%d threads base=%d max=%d end=%d fds base=%d max=%d end=%d",
                     outageMs, baseDial, reconnect ?? .nan, back.map { $0 - left } ?? .nan, rxIP, backIP,
                     log.started, log.failed, pct(log.failDurations, 0.5), log.failDurations.max() ?? .nan, log.succeeded,
                     maxInFlight, drained, log.inFlight, base.0, maxThreads, end.0, base.1, maxFDs, end.1))
    }
    _ = rx2
}

func pct(_ xs: [Double], _ p: Double) -> Double {
    guard !xs.isEmpty else { return .nan }
    let s = xs.sorted(); return s[min(s.count - 1, Int(Double(s.count - 1) * p))]
}

@main struct Probe {
    static func main() async throws {
        let a = CommandLine.arguments
        guard a.count == 10, let control = URL(string: a[1]) else { fail("usage") }
        let route = a[4], gate = a[5]
        let priority: StreamingPriority = ["latency": .preferLatency, "balanced": .auto, "smooth": .preferFPS][a[6]] ?? .auto
        let seconds = Double(a[7])!, streams = Int(a[8])!
        var offeredKbps = Double(a[9])!
        let fps = 60.0
        let stats = (0..<streams).map { _ in Stats() }
        var senders: [Sender] = []
        var keep: [AnyObject] = []
        if route == "tailnet" {
            let api: TailnetLibraryAPI
            switch TailnetLibrary.load(frameworkBinary: URL(fileURLWithPath: a[3])) {
            case .success(let l): api = l
            case .failure(let r): fail("load \(r)")
            }
            let root = URL(fileURLWithPath: a[2], isDirectory: true)
            func node(_ n: String) -> LibTailscaleNode {
                LibTailscaleNode(configuration: .init(stateDirectory: TailnetStateDirectory(url: root.appendingPathComponent(n)),
                                                      hostname: n, controlURL: control), api: api)
            }
            let mac = node("meow-mac"), rx = node("meow-receiver")
            _ = try await waitRunning(mac, control: control)
            let rxIP = try await waitRunning(rx, control: control)
            if let spec = ProcessInfo.processInfo.environment["MEOW_DIALTEST"], let outageMs = Double(spec) {
                let dir = TailnetStateDirectory(url: root.appendingPathComponent("meow-receiver"))
                let config = LibTailscaleNode.Configuration(stateDirectory: dir, hostname: "meow-receiver", controlURL: control)
                await dialTest(mac: mac, rx: rx, rxIP: rxIP, control: control, outageMs: outageMs) {
                    LibTailscaleNode(configuration: config, api: api)
                }
                exit(0)
            }
            for i in 0..<streams {
                let r = try Receiver(stats: stats[i], receipts: gate == "window", index: i)
                let appPort = await r.start()
                let rb = TailnetLoopbackBridge()
                let tl = try await rx.listen(port: UInt16(9001 + i))
                Task.detached { while let c = try? await tl.accept() { try? rb.deliverInbound(c, toLoopbackPort: appPort) } }
                let mb = TailnetLoopbackBridge()
                let dialed = try await mac.dial(host: rxIP, port: UInt16(9001 + i))
                let conn = try await connect(try mb.exposeOutbound(dialed))
                senders.append(Sender(conn, stats: stats[i], useWindow: gate == "window", priority: priority))
                keep += [r, rb, tl as AnyObject, mb]
            }
            keep += [mac, rx]
        } else {
            for i in 0..<streams {
                let r = try Receiver(stats: stats[i], receipts: gate == "window", index: i)
                let appPort = await r.start()
                var comps = URLComponents(url: control.appendingPathComponent("meow/shape"), resolvingAgainstBaseURL: false)!
                comps.queryItems = [URLQueryItem(name: "port", value: "\(appPort)")]
                let (d, _) = try await URLSession.shared.data(from: comps.url!)
                let shaped = UInt16(String(decoding: d, as: UTF8.self))!
                senders.append(Sender(try await connect(shaped), stats: stats[i], useWindow: gate == "window", priority: priority))
                keep.append(r)
            }
        }
        // Offered load per stream: a keyframe (8x) every 2 s, P-frames otherwise.
        var perFrame = offeredKbps * 1000 / 8 / fps
        var pBytes = Int(perFrame * 120 / 127), kBytes = pBytes * 8
        let start = now()
        var frame = 0
        var outageEnd: Double? = nil
        var outageEnds: [Double] = []
        // "10:idle12000": from 10 s the Mac offers no frames for 12 s (a still screen), then resumes;
        // "6:delay150": from 6 s each link's one-way delay is 150 ms. Resume is measured after idle.
        var idleUntil: Double? = nil, resumeAt: Double? = nil
        // MEOW_STEPS="10:4000,20:20000": at 10 s the link drops to 4 Mbps, at 20 s rises to 20.
        // "15:pause8000": at 15 s nothing moves for 8 s (an outage); recovery is measured after it.
        var steps: [(Double, String)] = (ProcessInfo.processInfo.environment["MEOW_STEPS"] ?? "").split(separator: ",").compactMap {
            let p = $0.split(separator: ":"); return p.count == 2 ? (Double(p[0])! * 1000, String(p[1])) : nil }
        // With the lab framework (tools/net-lab/lab-framework), the direct UDP path's links follow the
        // same steps through MEOW_LAB_UDP_CTL, a file each link polls.
        var labControl: [String: String] = [:]
        func labStep(_ key: String, _ value: String) {
            guard let path = ProcessInfo.processInfo.environment["MEOW_LAB_UDP_CTL"] else { return }
            labControl[key] = value
            try? labControl.map { "\($0.key) \($0.value)\n" }.joined().write(toFile: path, atomically: true, encoding: .utf8)
        }
        func setRate(_ k: String) async {
            labStep("rate", k)
            var c = URLComponents(url: control.appendingPathComponent("meow/rate"), resolvingAgainstBaseURL: false)!
            c.queryItems = [URLQueryItem(name: "kbps", value: k)]
            _ = try? await URLSession.shared.data(from: c.url!)
        }
        // MEOW_TRACE=1: every 250 ms, stream 0's window state (stderr).
        // The relay outlives one case: clear a delay or rate an earlier case's steps left behind.
        for (path, name) in [("meow/delay", "ms"), ("meow/rate", "kbps")] {
            var c = URLComponents(url: control.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
            c.queryItems = [URLQueryItem(name: name, value: "0")]
            _ = try? await URLSession.shared.data(from: c.url!)
        }
        let trace = ProcessInfo.processInfo.environment["MEOW_TRACE"] == "1"
        var nextTrace = 0.0
        while now() - start < seconds * 1000 {
            if trace, now() - start >= nextTrace, let s0 = senders.first {
                nextTrace += 250
                let t = now() - start
                s0.q.async {
                    let w = s0.window, n = now()
                    let line = String(format: "trace t=%.2f active=%d base=%@ out=%d oldest=%@ sent=%d held=%d\n", t / 1000,
                                      w.isActive(nowMs: n) ? 1 : 0, w.baseRoundTripMs.map { String(format: "%.0f", $0) } ?? "-",
                                      w.outstandingCount, w.oldestAgeMs(nowMs: n).map { String(format: "%.0f", $0) } ?? "-",
                                      s0.stats.sent, s0.stats.held)
                    FileHandle.standardError.write(Data(line.utf8))
                }
            }
            if let s = steps.first, now() - start >= s.0 {
                steps.removeFirst()
                if s.1.hasPrefix("idle"), let ms = Double(s.1.dropFirst(4)) {
                    idleUntil = now() - start + ms
                    resumeAt = idleUntil
                } else if s.1.hasPrefix("delay"), let ms = Double(s.1.dropFirst(5)) {
                    var c = URLComponents(url: control.appendingPathComponent("meow/delay"), resolvingAgainstBaseURL: false)!
                    c.queryItems = [URLQueryItem(name: "ms", value: String(Int(ms)))]
                    _ = try? await URLSession.shared.data(from: c.url!)
                    labStep("delay", String(Int(ms)))
                } else if s.1.hasPrefix("offer"), let k = Double(s.1.dropFirst(5)) {
                    // "20:offer9000": from 20 s the Mac offers 9 Mbit/s (high motion after a still screen).
                    offeredKbps = k
                    perFrame = offeredKbps * 1000 / 8 / fps
                    pBytes = Int(perFrame * 120 / 127); kBytes = pBytes * 8
                } else if s.1.hasPrefix("pause"), let ms = Double(s.1.dropFirst(5)) {
                    labStep("pause", String(Int64((Date().timeIntervalSince1970 + ms / 1000) * 1e9)))
                    outageEnd = now() - start + ms
                    outageEnds.append(outageEnd!)
                    var c = URLComponents(url: control.appendingPathComponent("meow/pause"), resolvingAgainstBaseURL: false)!
                    c.queryItems = [URLQueryItem(name: "ms", value: String(Int(ms)))]
                    _ = try? await URLSession.shared.data(from: c.url!)
                } else {
                    await setRate(s.1)
                }
            }
            let isKey = frame % 120 == 0
            if let until = idleUntil, now() - start < until {
                // Idle: nothing offered. The first frame after it is a key frame, as after a still screen.
            } else {
                let resumeKey = idleUntil != nil && now() - start - idleUntil! < 1000 / fps
                for s in senders { s.q.async { s.tick(bytes: isKey || resumeKey ? kBytes : pBytes) } }
            }
            frame += 1
            let next = start + Double(frame) * 1000 / fps
            let wait = next - now()
            if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1e6)) }
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        for (i, st) in stats.enumerated() { st.lock.withLock {
            let late = st.ages.filter { $0.t - start > 5000 }.map(\.age)
            let all = st.ages.map(\.age)
            var series: [String] = []
            for sec in stride(from: 0, to: Int(seconds), by: 2) {
                let w = st.ages.filter { Int(($0.t - start) / 1000) / 2 * 2 == sec }.map(\.age)
                series.append(w.isEmpty ? "-" : String(format: "%.0f", pct(w, 0.5)))
            }
            let mbps = Double(st.bytes) * 8 / (seconds * 1e6)
            // After an outage: the age of frames that arrive in the 10 s once the link is back.
            var recovery = ""
            if let r = resumeAt {
                // The first 2 s after the Mac resumes: what was held, what arrived and how old.
                let after = st.ages.filter { $0.t - start >= r && $0.t - start < r + 2000 }.map(\.age)
                let heldN = st.heldAt.filter { $0 - start >= r && $0 - start < r + 2000 }.count
                let first = st.ages.filter { $0.t - start >= r }.min { $0.t < $1.t }
                recovery += String(format: " resume first age=%.0f arrived=%.0f resume2s held=%d delivered=%d p50=%.0f p95=%.0f max=%.0f keepWarm=%d",
                                   first?.age ?? .nan, first.map { $0.t - start - r } ?? .nan, heldN, after.count,
                                   pct(after, 0.5), pct(after, 0.95), after.max() ?? .nan, st.keepWarm)
            }
            // Repeated outages: for each, how long until the first frame arrived after it ended, and the
            // p95 age in the 2 s after it.
            if outageEnds.count > 1 {
                let each = outageEnds.map { end -> String in
                    let after = st.ages.filter { $0.t - start >= end && $0.t - start < end + 2000 }
                    let first = after.map { $0.t - start - end }.min()
                    return String(format: "%.0f/%.0f", first ?? .nan, pct(after.map(\.age), 0.95))
                }
                recovery += " outages(first ms/p95 2s)=[" + each.joined(separator: " ") + "]"
            }
            if let end = outageEnd, outageEnds.count <= 1 {
                let after = st.ages.filter { $0.t - start >= end && $0.t - start < end + 10_000 }.map(\.age)
                recovery = String(format: " recovery10s p50=%.0f p95=%.0f max=%.0f n=%d", pct(after, 0.5), pct(after, 0.95), after.max() ?? .nan, after.count)
            }
            print(String(format: "%@ %@ %@ s%d offered=%dkbps delivered=%.1ffps %.2fMbps age p50=%.0f p95=%.0f max=%.0f (after 5s p50=%.0f p95=%.0f) sent=%d held=%d (%.0f%%) legacyDrops=%d windowOffTicks=%d%@ per2s=[%@]",
                         route, gate, a[6], i, Int(offeredKbps), Double(st.ages.count) / seconds, mbps,
                         pct(all, 0.5), pct(all, 0.95), all.max() ?? .nan, pct(late, 0.5), pct(late, 0.95),
                         st.sent, st.held, 100 * Double(st.held) / Double(max(1, st.offered)), st.legacyDrops, st.windowOff,
                         recovery, series.joined(separator: " ")))
        } }
        _ = keep
        exit(0)
    }
}
