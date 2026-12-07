import XCTest

/// The rules `MacSender` relies on to keep its capture stream and capture
/// start/stop lifecycle under one owner (its `queue`): a capture start
/// suspends across ScreenCaptureKit and audio-encoder calls, and a `stop()`,
/// rebuild or newer start that lands during one of those suspensions must
/// win — the suspended start may not install or keep its stream afterwards.
final class CaptureOwnershipTests: XCTestCase {
    private final class FakeStream {}

    private func reserve(_ ownership: inout CaptureOwnership<FakeStream>,
                         file: StaticString = #filePath, line: UInt = #line)
        -> CaptureOwnership<FakeStream>.Reservation? {
        switch ownership.reserveStart() {
        case .success(let reservation):
            return reservation
        case .failure(let refusal):
            XCTFail("reserve refused: \(refusal)", file: file, line: line)
            return nil
        }
    }

    func testStartInstallsThenCommitsTheLiveStream() throws {
        var ownership = CaptureOwnership<FakeStream>()
        let ticket = try XCTUnwrap(reserve(&ownership)).ticket
        XCTAssertTrue(ownership.isStartInFlight)
        let stream = FakeStream()
        XCTAssertTrue(ownership.install(stream, for: ticket))
        XCTAssertTrue(ownership.stream === stream, "frames from the starting stream are accepted")
        XCTAssertNil(ownership.liveStream, "not live until it commits")
        XCTAssertTrue(ownership.commit(ticket))
        XCTAssertTrue(ownership.liveStream === stream)
        XCTAssertFalse(ownership.isStartInFlight)
    }

    // MARK: - stop() versus a suspended start

    func testStopDuringSuspendedStartRefusesItsCommit() throws {
        var ownership = CaptureOwnership<FakeStream>()
        let ticket = try XCTUnwrap(reserve(&ownership)).ticket
        let stream = FakeStream()
        XCTAssertTrue(ownership.install(stream, for: ticket))
        // stop() lands while the start is suspended in SCStream.startCapture().
        XCTAssertTrue(ownership.stop() === stream, "stop() takes the starting stream to stop it")
        XCTAssertNil(ownership.stream)
        XCTAssertFalse(ownership.isCurrent(ticket))
        XCTAssertFalse(ownership.commit(ticket), "the start resumes and must not keep its stream")
        XCTAssertNil(ownership.liveStream)
        let abandoned = ownership.abandon(ticket)
        XCTAssertFalse(abandoned.wasCurrent, "stop() already owns the teardown")
        XCTAssertNil(abandoned.installed)
    }

    func testStopBeforeInstallRefusesTheInstall() throws {
        var ownership = CaptureOwnership<FakeStream>()
        let ticket = try XCTUnwrap(reserve(&ownership)).ticket
        XCTAssertNil(ownership.stop())
        XCTAssertFalse(ownership.install(FakeStream(), for: ticket),
                       "a start suspended in the audio-encoder reset may not install after stop()")
        XCTAssertNil(ownership.stream)
    }

    func testNothingStartsAfterStopUntilResume() throws {
        var ownership = CaptureOwnership<FakeStream>()
        _ = ownership.stop()
        XCTAssertTrue(ownership.stopped)
        XCTAssertEqual(ownership.reserveStart().refusal, .stopped)
        ownership.resume()
        XCTAssertFalse(ownership.stopped)
        let ticket = try XCTUnwrap(reserve(&ownership)).ticket
        XCTAssertTrue(ownership.install(FakeStream(), for: ticket))
        XCTAssertTrue(ownership.commit(ticket))
    }

    func testStopReleasesTheLiveStream() throws {
        var ownership = CaptureOwnership<FakeStream>()
        let ticket = try XCTUnwrap(reserve(&ownership)).ticket
        let stream = FakeStream()
        XCTAssertTrue(ownership.install(stream, for: ticket))
        XCTAssertTrue(ownership.commit(ticket))
        XCTAssertTrue(ownership.stop() === stream)
        XCTAssertNil(ownership.liveStream)
        XCTAssertNil(ownership.stop(), "a second stop has nothing left to stop")
    }

    // MARK: - Rebuilds versus a suspended start

    func testRebuildDuringSuspendedStartRefusesItsCommit() throws {
        var ownership = CaptureOwnership<FakeStream>()
        let ticket = try XCTUnwrap(reserve(&ownership)).ticket
        let stale = FakeStream()
        XCTAssertTrue(ownership.install(stale, for: ticket))
        // Video Off / reconfigure / wake recovery / a stale Extend display.
        XCTAssertTrue(ownership.releaseStream() === stale)
        XCTAssertFalse(ownership.stopped, "a rebuild is not a stop")
        XCTAssertFalse(ownership.commit(ticket))
        // The rebuild's own start proceeds normally.
        let rebuilt = try XCTUnwrap(reserve(&ownership))
        XCTAssertNil(rebuilt.superseded)
        let fresh = FakeStream()
        XCTAssertTrue(ownership.install(fresh, for: rebuilt.ticket))
        XCTAssertTrue(ownership.commit(rebuilt.ticket))
        // The stale start's late failure path changes nothing.
        XCTAssertFalse(ownership.abandon(ticket).wasCurrent)
        XCTAssertTrue(ownership.liveStream === fresh)
    }

    func testRebuildBeforeInstallRefusesTheInstall() throws {
        var ownership = CaptureOwnership<FakeStream>()
        let ticket = try XCTUnwrap(reserve(&ownership)).ticket
        XCTAssertNil(ownership.releaseStream())
        XCTAssertFalse(ownership.install(FakeStream(), for: ticket))
        XCTAssertNil(ownership.stream)
    }

    // MARK: - Overlapping starts

    func testNewerStartSupersedesASuspendedOne() throws {
        var ownership = CaptureOwnership<FakeStream>()
        let older = try XCTUnwrap(reserve(&ownership)).ticket
        let olderStream = FakeStream()
        XCTAssertTrue(ownership.install(olderStream, for: older))

        let newer = try XCTUnwrap(reserve(&ownership))
        XCTAssertTrue(newer.superseded === olderStream, "the newer start stops the older one's stream")
        XCTAssertNil(ownership.stream, "the superseded stream's frames are no longer accepted")
        XCTAssertFalse(ownership.isCurrent(older))

        let newerStream = FakeStream()
        XCTAssertTrue(ownership.install(newerStream, for: newer.ticket))
        // The older start resumes from SCStream.startCapture() after the
        // newer one installed: it can neither commit nor take the stream.
        XCTAssertFalse(ownership.commit(older))
        XCTAssertFalse(ownership.abandon(older).wasCurrent)
        XCTAssertTrue(ownership.stream === newerStream)
        XCTAssertTrue(ownership.commit(newer.ticket))
        XCTAssertTrue(ownership.liveStream === newerStream)
    }

    func testSupersededStartCannotInstallLate() throws {
        var ownership = CaptureOwnership<FakeStream>()
        let older = try XCTUnwrap(reserve(&ownership)).ticket
        let newer = try XCTUnwrap(reserve(&ownership))
        XCTAssertNil(newer.superseded, "the older start had not installed anything yet")
        XCTAssertFalse(ownership.install(FakeStream(), for: older))
        XCTAssertTrue(ownership.isCurrent(newer.ticket))
    }

    func testNoStartWhileAStreamIsLive() throws {
        var ownership = CaptureOwnership<FakeStream>()
        let ticket = try XCTUnwrap(reserve(&ownership)).ticket
        let stream = FakeStream()
        XCTAssertTrue(ownership.install(stream, for: ticket))
        XCTAssertTrue(ownership.commit(ticket))
        XCTAssertEqual(ownership.reserveStart().refusal, .streamActive)
        XCTAssertTrue(ownership.liveStream === stream, "a refused start leaves the live stream alone")
    }

    // MARK: - Failed and refused starts

    func testFailedStartGivesUpTheSlot() throws {
        var ownership = CaptureOwnership<FakeStream>()
        let ticket = try XCTUnwrap(reserve(&ownership)).ticket
        let stream = FakeStream()
        XCTAssertTrue(ownership.install(stream, for: ticket))
        // SCStream.startCapture() threw, or the commit checks (session,
        // owner, pause, media wants) refused it.
        let abandoned = ownership.abandon(ticket)
        XCTAssertTrue(abandoned.wasCurrent)
        XCTAssertTrue(abandoned.installed === stream)
        XCTAssertNil(ownership.stream)
        XCTAssertFalse(ownership.isStartInFlight)
        XCTAssertFalse(ownership.commit(ticket))
        XCTAssertNotNil(reserve(&ownership), "the next start may proceed")
    }

    // MARK: - Late callbacks for a replaced stream

    func testReleaseOnlyClearsTheMatchingStream() throws {
        var ownership = CaptureOwnership<FakeStream>()
        let ticket = try XCTUnwrap(reserve(&ownership)).ticket
        let live = FakeStream()
        XCTAssertTrue(ownership.install(live, for: ticket))
        XCTAssertTrue(ownership.commit(ticket))
        XCTAssertFalse(ownership.release(FakeStream()), "a retired stream's late stop callback")
        XCTAssertTrue(ownership.liveStream === live)
        XCTAssertTrue(ownership.release(live))
        XCTAssertNil(ownership.stream)
        XCTAssertFalse(ownership.release(live))
    }

    func testUnexpectedStopOfTheStartingStreamRefusesItsCommit() throws {
        var ownership = CaptureOwnership<FakeStream>()
        let ticket = try XCTUnwrap(reserve(&ownership)).ticket
        let stream = FakeStream()
        XCTAssertTrue(ownership.install(stream, for: ticket))
        // SCK reports the stream dead before the start commits.
        XCTAssertTrue(ownership.release(stream))
        XCTAssertFalse(ownership.commit(ticket))
        XCTAssertNotNil(reserve(&ownership), "recovery may start again")
    }

    // MARK: - QueueOwnedFlag

    func testQueueOwnedFlagMirrorsTheLastWrite() {
        let flag = QueueOwnedFlag()
        XCTAssertFalse(flag.get())
        flag.set(true)
        XCTAssertTrue(flag.get())
        flag.set(false)
        XCTAssertFalse(flag.get())
    }
}

private extension Result {
    var refusal: Failure? {
        if case .failure(let failure) = self { return failure }
        return nil
    }
}

/// #258: repeated capture starts, stops, rebuilds, newer starts and system
/// stops, interleaved at every suspension point a start has, never leave a
/// capture stream running that nothing owns, and never keep the next
/// capture from going live. A replaced stream's late stop callback changes
/// nothing. Each step does what `MacSender`
/// does with the result of a `CaptureOwnership` call (`startCapture`,
/// `prepareCaptureStart`, `haltCaptureLifecycle`, `releaseCaptureStream` and
/// the stream delegate's stop): a stream it is handed back is stopped, and a
/// start whose commit is refused stops its own stream.
final class CaptureOwnershipSequenceTests: XCTestCase {
    private final class TrackedStream {
        enum State { case created, running, stopped }
        var state = State.created
        func startCapture() { state = .running }
        func stopCapture() { if state == .running { state = .stopped } }
    }

    /// A start suspended between two of its steps.
    private struct Start {
        enum Step { case reserved, created, installed, started }
        let ticket: CaptureStartTicket
        var step = Step.reserved
        var stream: TrackedStream?
    }

    /// SplitMix64: the same sequence for a seed on every run.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private struct Model {
        var ownership = CaptureOwnership<TrackedStream>()
        var starts: [Start] = []
        var streams: [TrackedStream] = []
        /// Streams that are no longer current, for late delegate callbacks.
        var retired: [TrackedStream] = []
        var commits = 0

        mutating func beginStart() {
            guard case .success(let reservation) = ownership.reserveStart() else { return }
            reservation.superseded?.stopCapture()
            starts.append(Start(ticket: reservation.ticket))
        }

        /// One step of start `index`; `fails` stands for SCK or the session refusing it.
        mutating func advance(_ index: Int, fails: Bool) {
            var start = starts[index]
            switch start.step {
            case .reserved:
                if fails {
                    _ = ownership.abandon(start.ticket)
                    starts.remove(at: index)
                    return
                }
                let stream = TrackedStream()
                streams.append(stream)
                start.stream = stream
                start.step = .created
            case .created:
                guard let stream = start.stream, ownership.install(stream, for: start.ticket) else {
                    starts.remove(at: index)   // never started: nothing to stop
                    return
                }
                start.step = .installed
            case .installed:
                if fails {
                    _ = ownership.abandon(start.ticket)   // startCapture threw: never ran
                    starts.remove(at: index)
                    return
                }
                start.stream?.startCapture()
                start.step = .started
            case .started:
                let stream = start.stream
                if !fails, ownership.isCurrent(start.ticket), ownership.stream === stream,
                   ownership.commit(start.ticket) {
                    commits += 1
                } else {
                    _ = ownership.abandon(start.ticket)
                    stream?.stopCapture()
                }
                starts.remove(at: index)
                return
            }
            starts[index] = start
        }

        mutating func stop() { retire(ownership.stop()) }
        mutating func rebuild() { retire(ownership.releaseStream()) }

        private mutating func retire(_ stream: TrackedStream?) {
            guard let stream else { return }
            stream.stopCapture()
            retired.append(stream)
        }

        /// ScreenCaptureKit stopped the current stream on its own (display gone, sleep): the
        /// live one, or one a start installed and has not committed yet.
        mutating func systemStop() {
            guard let current = ownership.stream else { return }
            current.state = .stopped
            ownership.release(current)
            retired.append(current)
        }

        /// A stop callback for a stream that was replaced: it changes nothing.
        mutating func lateCallback(_ index: Int) -> Bool {
            let stream = retired[index % retired.count]
            guard stream !== ownership.stream else { return true }
            let before = (ownership.stream, ownership.isStartInFlight, ownership.stopped)
            let released = ownership.release(stream)
            return !released && before.0 === ownership.stream && before.1 == ownership.isStartInFlight
                && before.2 == ownership.stopped
        }

        /// Streams running that neither the owner nor a start still in progress holds.
        var orphans: Int {
            let held = starts.compactMap(\.stream) + [ownership.stream].compactMap { $0 }
            return streams.filter { stream in
                stream.state == .running && !held.contains { $0 === stream }
            }.count
        }

        var running: Int { streams.filter { $0.state == .running }.count }

        /// A stopped stream never runs again (its start is past `startCapture`).
        mutating func forgetStopped() {
            streams.removeAll { $0.state == .stopped }
            if retired.count > 32 { retired.removeFirst(retired.count - 32) }
        }
    }

    func testRepeatedTransitionsNeverLeaveACaptureStreamRunning() {
        var totalCommits = 0
        for seed in UInt64(1)...100 {
            var random = Seeded(state: seed)
            var model = Model()
            for step in 0..<300 {
                switch Int.random(in: 0..<100, using: &random) {
                case 0..<12: model.beginStart()
                case 12..<82 where !model.starts.isEmpty:
                    // Half the time the newest start, the one that may still commit.
                    let index = Bool.random(using: &random) ? model.starts.count - 1
                        : Int.random(in: 0..<model.starts.count, using: &random)
                    model.advance(index, fails: Int.random(in: 0..<10, using: &random) == 0)
                case 82..<86: model.stop()
                case 86..<92: model.ownership.resume()
                case 92..<97: model.rebuild()
                case 97..<99: model.systemStop()
                case 99 where !model.retired.isEmpty:
                    guard model.lateCallback(Int.random(in: 0..<1_000, using: &random)) else {
                        return XCTFail("seed \(seed) step \(step): a replaced stream's callback changed the owner")
                    }
                default: break
                }
                model.forgetStopped()
                guard model.orphans == 0, model.running <= model.starts.count + 1 else {
                    return XCTFail("seed \(seed) step \(step): \(model.orphans) running streams nobody holds, "
                                   + "\(model.running) running for \(model.starts.count) starts")
                }
            }
            // Recovery is never stranded in this session: once the suspended starts finish,
            // a capture starts and goes live (after a resume if the pipeline was stopped).
            while !model.starts.isEmpty { model.advance(0, fails: false) }
            if model.ownership.stopped { model.ownership.resume() }
            if model.ownership.liveStream == nil {
                model.beginStart()
                while !model.starts.isEmpty { model.advance(0, fails: false) }
            }
            XCTAssertEqual(model.ownership.liveStream?.state, .running, "seed \(seed): recovery could not go live")
            // The session ends while a start is suspended: nothing outlives it.
            model.ownership.releaseStream()?.stopCapture()
            model.beginStart()
            if !model.starts.isEmpty { model.advance(0, fails: false) }
            model.stop()
            while !model.starts.isEmpty { model.advance(0, fails: false) }
            XCTAssertEqual(model.running, 0, "seed \(seed): a capture stream outlived the session")
            XCTAssertNil(model.ownership.stream, "seed \(seed)")
            totalCommits += model.commits
        }
        XCTAssertGreaterThan(totalCommits, 300, "the sequences must reach the live state often")
    }
}
