// ReceiverPipelineActor — RC-3 Stage C1.
//
// The sole authoritative owner of the coherent connection/session/generation
// cluster that used to live as plain `queue`-confined stored properties on
// `StreamReceiver`: the live `NWConnection`, newcomer `pendingConnections`
// racing to replace it, the `ReceiverSessionState` (phase/generation/loss
// reason), and the one reconnect timer plus the three liveness timers whose
// correctness is inseparable from that same state (see `armLivenessTimers`).
//
// Everything else — frame assembly, decode, audio, presentation, the TLS/
// pairing listener machinery itself — stays on `StreamReceiver`, still
// confined to its own `queue`. This actor never touches any of that
// directly: instead it calls two small, fixed sets of `@Sendable` host
// callbacks — `UIEffects` (permanent facade/UI-mirror outputs) and
// `HostControlEffects` (transitional bridge back onto `queue`-confined
// listener/adoption/hello/reconnect-target work) — for every side effect
// outside its own state. Each callback is itself responsible for hopping
// back onto `queue` (or `DispatchQueue.main`) before touching queue-/
// MainActor-confined state, and every closure in both sets captures
// `StreamReceiver` only weakly, so nothing here extends its lifetime.
//
import Foundation
import Network

// Bridging model: external callback -> `Task { await pipeline.handleX() }`.
// Every actor-isolated method below runs to completion with no internal
// `await`, so once entered it executes atomically — the only place two
// calls can race is at the Task-bridge entry points themselves, which is
// exactly why every decision here is generation-guarded, matching the
// staleness-check idiom already used throughout this file before C1.

/// A narrow, `NSLock`-protected snapshot of the low-frequency, HOST-owned
/// values this actor's reconnect logic needs to read but does not own:
/// the manual-Connect target, whether the peer is known-incompatible, the
/// user's Auto-Reconnect preference, and — as a reconnect-destination HINT
/// ONLY, never a trust decision — the authenticated peer ID. Every write
/// site on `StreamReceiver` updates this box synchronously at the same
/// point it would otherwise mutate its own field, so `ReceiverPipelineActor`
/// never reads `StreamReceiver` state directly off its own isolation
/// domain (an earlier revision did this via plain `@Sendable` getter
/// closures, which is unsynchronized access to state the actor does not
/// own and was rejected in review).
///
/// Invariant: `snapshot` is a value type touched only inside `lock`/
/// `unlock`; `update`/`current` never call out to anything else (no
/// dialing, no other lock, no network callback) while holding the lock, so
/// there is no reentrancy or ordering hazard from holding it.
final class ReconnectContext: @unchecked Sendable {
    struct Snapshot: Sendable {
        var manualConnectPeerID: String?
        var peerIsIncompatible: Bool = false
        var autoReconnectPreferenceEnabled: Bool = true
        /// Reconnect-destination hint only — mirrors `StreamReceiver.
        /// authenticatedPeerID` but carries none of its trust meaning.
        /// `TrustStore`/SPKI pinning/identity-change rejection are
        /// untouched and remain the only source of truth for trust.
        var authenticatedPeerIDHint: String?
        /// This device's own explicit Connect request, while it stands —
        /// see `ManualConnectRequest`. Written synchronously at the moment
        /// the user acts or withdraws, so a request `Task` that reaches
        /// `ReceiverPipelineActor` after its own withdrawal sees it gone.
        var manualConnectRequest: ManualConnectRequest?
    }

    private let lock = NSLock()
    private var snapshot = Snapshot()

    func update(_ mutate: (inout Snapshot) -> Void) {
        lock.lock(); defer { lock.unlock() }
        mutate(&snapshot)
    }

    func current() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        return snapshot
    }
}

/// This device's own explicit Connect request (Connect, Connect with
/// Mirror/Extend, Reconnect, Wake & Connect) — the only thing that may make
/// a remote connect-request knock declare `.manual` (see
/// `RemoteConnectRequestIntent`). `StreamReceiver` records it in
/// `ReconnectContext` when the user acts and clears it when it is withdrawn
/// (Wake & Connect's Cancel, Forget, Block) or answered by a connected Mac
/// it covers.
struct ManualConnectRequest: Sendable {
    /// Same window as `hello.requestedMode` (PROTOCOL.md §6.9).
    static let lifetime: TimeInterval = 30

    let id = UUID()
    /// The Mac the user asked for; nil for a Connect that names none.
    let peerID: String?
    var until: Date

    init(peerID: String?, now: Date = Date()) {
        self.peerID = peerID
        until = now.addingTimeInterval(Self.lifetime)
    }

    /// Whether a session with `peerID` would answer this request.
    func covers(_ peerID: String) -> Bool {
        self.peerID == nil || self.peerID == peerID
    }
}

actor ReceiverPipelineActor {

    // MARK: - Authoritative state

    private(set) var connection: NWConnection?
    /// Newcomers that haven't proved themselves yet (see `park`): bounded,
    /// and each one has a deadline, so connections that never finish their
    /// pinned TLS handshake can't pile up.
    private var pendingConnections: [NWConnection] = []
    static let maxPendingConnections = 8
    static let pendingDeadline: TimeInterval = 15
    private(set) var sessionState = ReceiverSessionState()
    private var reconnectTimer: DispatchSourceTimer?
    private var pingTimer: DispatchSourceTimer?
    private var addrWatchTimer: DispatchSourceTimer?
    private var watchdogTimer: DispatchSourceTimer?
    /// Stored when a connection is lost, so `armReconnect()` can knock the
    /// Mac even after `authenticatedPeerID` (a host/UI mirror) has been
    /// cleared. Moved verbatim from `StreamReceiver` — it exists only to
    /// serve this cluster's own reconnect targeting.
    private var recoveryPeerID: String?

    // Extended Remote recovery (F8): after the quick attempts give up, keep knocking on
    // Android's schedule (RemoteRecoveryPolicy) and on network changes.
    private let remoteRecovery: RemoteRecoveryPolicy
    private var remoteRecoveryTimer: DispatchSourceTimer?
    private var remoteRecoveryPathMonitor: NWPathMonitor?
    private var remoteRecoveryPathSignature: String?
    private var remoteRecoveryGeneration = 0
    /// The explicit user request (`ManualConnectRequest.id`) behind the
    /// current recovery run, bound to that run by generation: any adoption
    /// or loss bumps the generation and so ends the binding, which is what
    /// keeps later automatic recovery `.automatic` (see `knockIntent`).
    /// `startedRun` is false when the request joined an automatic run that
    /// was already under way.
    private var manualRun: (requestID: UUID, generation: Int, startedRun: Bool)?
    /// When the current quick recovery run's first attempt started (uptime ms), keyed by its
    /// generation — the clock `LocalFirstKnockPolicy` measures the local head start against.
    private var knockRunStart: (generation: Int, atMs: Int64)?
    /// The one knock held back for the local head start, keyed by the generation it belongs to.
    private var deferredKnock: (generation: Int, timer: DispatchSourceTimer)?

    // MARK: - Dependencies

    /// The receiver's own serial queue. Timers created here schedule on it
    /// (unchanged cadence/semantics), and `NWConnection.start(queue:)` still
    /// uses it too, so every connection callback keeps arriving exactly
    /// where it always did — this actor merely decides what those callbacks
    /// mean, via `Task`-bridged re-entry.
    nonisolated let queue: DispatchQueue
    /// Shared with `StreamReceiver`: the single synchronous, lock-protected
    /// read path for the `@MainActor` input-send surface (Stage B/SendTarget
    /// checkpoint). This actor is now the sole writer.
    nonisolated let sendTargetBox: StreamReceiver.SendTargetBox
    /// See `ReconnectContext` — the synchronized replacement for the
    /// unsynchronized `getManualConnectPeerID`/`getAuthenticatedPeerID`/
    /// `getPeerIsIncompatible`/`getAutoReconnectPreferenceEnabled` getter
    /// closures an earlier revision used.
    nonisolated let reconnectContext: ReconnectContext
    nonisolated let uiEffects: UIEffects
    nonisolated let hostEffects: HostControlEffects
    /// C3: the high-frequency receive/frame-assembly actor. `adopt()`
    /// sequences this actor's reset and receive-loop start directly — see
    /// `ReceiverFramePipeline`'s file header for why that is one `Task`'s
    /// two sequential `await`s, never two independent ones.
    nonisolated let framePipeline: ReceiverFramePipeline
    /// Live accepted QUIC connections. Whenever this actor lets go of a
    /// connection (replaced, dropped, revoked, failed) it retires it here
    /// too, so a QUIC Control stream's whole connection — Video and Audio
    /// included — can never outlive its place as the session connection.
    nonisolated let quicGroups: QUICReceiverGroupRegistry
    /// How long each quick reconnect attempt waits, relative to `nextReconnectDelay`. Always 1 in
    /// the apps; tests that only need the attempts to run out (about 23.5 s) shorten them.
    nonisolated let reconnectDelayScale: Double

    init(queue: DispatchQueue, sendTargetBox: StreamReceiver.SendTargetBox,
         reconnectContext: ReconnectContext, uiEffects: UIEffects, hostEffects: HostControlEffects,
         framePipeline: ReceiverFramePipeline,
         quicGroups: QUICReceiverGroupRegistry = QUICReceiverGroupRegistry(),
         reconnectDelayScale: Double = 1, remoteRecoveryConfig: RemoteRecoveryPolicy.Config = .init()) {
        self.queue = queue
        self.sendTargetBox = sendTargetBox
        self.reconnectContext = reconnectContext
        self.uiEffects = uiEffects
        self.hostEffects = hostEffects
        self.framePipeline = framePipeline
        self.quicGroups = quicGroups
        self.reconnectDelayScale = reconnectDelayScale
        self.remoteRecovery = RemoteRecoveryPolicy(config: remoteRecoveryConfig)
    }

    /// The one way this actor drops a connection: cancel it and, when it is
    /// a QUIC Control stream, close its whole QUIC connection.
    private func retire(_ conn: NWConnection, error: QUICApplicationError? = nil) {
        conn.cancel()
        quicGroups.retire(controlStream: conn, error: error)
    }

    /// `retire` for a connection that was just handed a goodbye: a QUIC
    /// connection stays open until the Mac has read it
    /// (`QUICReceiverGroup.closeAfterGoodbye`, issue #162). TCP delivers
    /// queued data before its close, so a TCP connection is cancelled as
    /// before.
    private func retireAfterGoodbye(_ conn: NWConnection) {
        guard !quicGroups.retireAfterGoodbye(controlStream: conn) else { return }
        conn.cancel()
    }

    /// Permanent facade/UI-mirror outputs: every call here means "publish
    /// this to the UI," nothing more. Each closure hops onto
    /// `DispatchQueue.main` (via the host's `publishToUI`) before touching
    /// `@MainActor` state; `setStatusConnected` additionally reads the one
    /// piece of queue-confined host context it needs (`transport`) before
    /// composing the string it publishes, but its job — like every member
    /// here — is still "produce a UI update," not "do host work." This is
    /// the long-term shape for this half of what C1 called `HostEffects`:
    /// later stages (frame/decode/presentation/audio) add to
    /// `HostControlEffects`, if anything, never here.
    struct UIEffects: Sendable {
        var publishSessionSnapshot: @Sendable (ReceiverSessionState) -> Void
        var setStatus: @Sendable (String) -> Void
        var setStatusConnected: @Sendable () -> Void
        var applyConnectedUIMirror: @Sendable (Bool) -> Void
    }

    /// Transitional bridge back onto `queue`-confined `StreamReceiver` host
    /// state: listener control, hello/ping sends, adoption reset work, and
    /// the reconnect-target lookups that still live outside this actor.
    /// Every closure captures `StreamReceiver` weakly and is responsible for
    /// its OWN thread-safety — one that touches `queue`-confined state hops
    /// onto `queue` itself — because this actor never assumes a particular
    /// execution context on the other side of the call. This is scaffolding,
    /// not a permanent boundary: it narrows only as the listener/adoption/
    /// hello machinery it calls into gets absorbed into actors of its own in
    /// a later stage. Frame/decode/presentation/audio work must not be added
    /// here.
    struct HostControlEffects: Sendable {
        /// Clears the host's `transport` label on disconnect (it is only
        /// ever meaningful for a live connection).
        var clearTransport: @Sendable () -> Void

        // Reconnect targeting/listener control (unrelated network concerns
        // that stay host-owned; C2 territory, not duplicated here).
        var ensureTLSListening: @Sendable () -> Void
        /// One authenticated knock at `peerID`, declaring `intent` — see
        /// `knockIntent(for:request:)` for when that may be `.manual`.
        var requestRemoteConnect: @Sendable (_ peerID: String, _ intent: SessionInvitationIntent) -> Void
        /// Whether `peerID` can be knocked at all: a saved Remote address and a current pin.
        var remoteRecoveryEligible: @Sendable (_ peerID: String) -> Bool = { _ in false }
        /// One `.automatic` knock for the extended recovery, reporting how it ended.
        var remoteRecoveryKnock: @Sendable (_ peerID: String,
                                            _ completion: @escaping @Sendable (RemoteKnockResult) -> Void) -> Void = { _, _ in }
        /// Whether the local network (Wi-Fi or AWDL) shows `peerID` right now. While it does,
        /// a run's knock waits for `LocalFirstKnockPolicy.localHeadStart` so the local route
        /// wins. Discovery metadata only — it never decides trust.
        var macVisibleLocally: @Sendable (_ peerID: String) -> Bool = { _ in false }
        /// The pinned peer a connection's own certificate resolves to NOW
        /// (`TrustStore.peerID(forSPKI:)`), or nil — its pin was removed
        /// after the handshake, or it has not finished TLS yet. Read-only
        /// and thread-safe: it touches only the connection's TLS metadata
        /// and `TrustStore`'s lock-protected snapshot.
        var resolvePinnedPeerID: @Sendable (NWConnection) -> String?

        // `lastDataReceived` and the active receive generation are read
        // together, as ONE atomic pair, synchronously, from inside the
        // watchdog timer's own handler — which runs ON `queue` because the
        // timer is scheduled there. Both values now live in `framePipeline.
        // syncState` (C3, `FramePipelineSyncState`) — an `NSLock`-protected
        // mirror of actor-isolated state, not a queue-confined property —
        // and MUST be read via its single `snapshot()` call, never two
        // independent reads: a `recordAdoption` landing in between two
        // separate calls would hand the watchdog a torn pair (a fresh
        // generation with a stale timestamp from the connection it just
        // superseded), which could misjudge a brand-new, healthy
        // connection as silent.
        var getReceiveLiveness: @Sendable () -> (generation: Int, lastDataReceived: Date)
        var advertisesAddresses: @Sendable () -> Bool

        // Adoption seam (resetStreamState boundary): runs exactly once per
        // accepted adoption, strictly before the connection's own callbacks
        // can reach `queue` (see `adopt`) — a plain `queue.async` hop, never
        // a detached `Task`, so GCD's own FIFO-per-queue ordering is what
        // keeps this host-only reset (display/decoder/audio state — the
        // frame-assembly reset itself is `framePipeline.beginAdoption`,
        // sequenced separately, see `adopt`) deterministic relative to the
        // rest of `queue`-confined host work. `generation` (the just-bumped
        // `sessionState.generation`) is threaded through for parity with
        // that call, though this closure no longer needs to stamp anything
        // with it itself.
        var beginAdoption: @Sendable (NWConnection, _ generation: Int) -> Void

        // Ready-transition host work (manualConnectPeerID/lastDataReceived/
        // transport/authenticatedPeerID) and the two remaining callers of
        // `sendHello` that only ever needed to know "there is a live,
        // ready connection" — never connection identity/ownership.
        var onConnectionReady: @Sendable (NWConnection) -> Void
        var sendHello: @Sendable (NWConnection) -> Void
        var onPathUpdate: @Sendable (NWConnection, NWPath) -> Void
        var sendPing: @Sendable () -> Void
        var checkAddressChangeAndSendHello: @Sendable (NWConnection) -> Void

        // F2, make-before-break: another Mac waits while this session is
        // admitted (see `heldNewcomer`). Defaults keep every other caller
        // (and the old replace-on-proof behavior) unchanged.
        /// Is the session at `generation` admitted? (`ReceiverMediaAdmissionGate`.)
        var sessionAdmitted: @Sendable (_ generation: Int) -> Bool = { _ in false }
        /// The waiting Mac's invitation (raw JSON payload): the host judges it
        /// and answers with `resolveHeldNewcomer`.
        var judgeNewcomer: @Sendable (NWConnection, _ peerID: String, _ invitation: Data) -> Void = { _, _, _ in }
        /// The waiting Mac went away undecided: its prompt, if any, goes too.
        var newcomerDropped: @Sendable (NWConnection) -> Void = { _ in }
    }

    // MARK: - Session transition input

    // MARK: - Startup / shutdown

    func armLivenessTimers() {
        pingTimer?.cancel()
        let ping = DispatchSource.makeTimerSource(queue: queue)
        ping.schedule(deadline: .now() + 2.0, repeating: 2.0)
        ping.setEventHandler { [weak self] in
            guard let self else { return }
            Task { await self.pingTick() }
        }
        ping.resume()
        pingTimer = ping

        addrWatchTimer?.cancel()
        if hostEffects.advertisesAddresses() {
            let addrWatch = DispatchSource.makeTimerSource(queue: queue)
            addrWatch.schedule(deadline: .now() + 5.0, repeating: 5.0)
            addrWatch.setEventHandler { [weak self] in
                guard let self else { return }
                Task { await self.addrWatchTick() }
            }
            addrWatch.resume()
            addrWatchTimer = addrWatch
        }

        watchdogTimer?.cancel()
        let watchdog = DispatchSource.makeTimerSource(queue: queue)
        watchdog.schedule(deadline: .now() + 2.0, repeating: 2.0)
        watchdog.setEventHandler { [weak self] in
            guard let self else { return }
            // ONE call, so the pair can never be observed torn — see
            // `HostControlEffects.getReceiveLiveness`.
            let liveness = self.hostEffects.getReceiveLiveness()
            Task { await self.watchdogTick(lastDataReceived: liveness.lastDataReceived, generation: liveness.generation) }
        }
        watchdog.resume()
        watchdogTimer = watchdog
    }

    /// `stop()`'s teardown of everything this actor owns: the three
    /// liveness timers and any newcomer still racing to replace the
    /// session. The live `connection` itself is left to the immediately
    /// following `closeSession(...)` (routed through
    /// `disconnectCurrentConnection`), exactly as today's `stop()` defers
    /// to `closeSession` for that half of the teardown.
    func teardownForStop() {
        stopRemoteRecovery(reason: "stopped")
        pingTimer?.cancel(); pingTimer = nil
        watchdogTimer?.cancel(); watchdogTimer = nil
        addrWatchTimer?.cancel(); addrWatchTimer = nil
        cancelPendingConnections()
    }

    private func pingTick() {
        // A Mac waiting on this device's answer is kept alive too (PROTOCOL.md 8.2).
        if let held = heldNewcomer, held.judged { Self.sendPing(on: held.conn) }
        guard let conn = connection, conn.state == .ready else { return }
        hostEffects.sendPing()
    }

    private func addrWatchTick() {
        guard let conn = connection, conn.state == .ready else { return }
        hostEffects.checkAddressChangeAndSendHello(conn)
    }

    /// `generation` was captured together with `lastDataReceived`, as one
    /// atomic pair (see `armLivenessTimers`/`FramePipelineSyncState.
    /// snapshot`). If a fresh adoption has already superseded it by the
    /// time this actually runs, the captured `lastDataReceived` no longer
    /// describes the connection this actor currently holds — skip rather
    /// than judge a new, healthy connection by a stale timestamp that
    /// raced its own reset (see `ReceiverFramePipeline.beginAdoption`,
    /// which records both together, and `StreamReceiver.
    /// onConnectionReadyHostWork`, which refreshes the timestamp again at
    /// ready-time, so a still-current generation's timestamp is always
    /// trustworthy here).
    private func watchdogTick(lastDataReceived: Date, generation: Int) {
        guard generation == sessionState.generation else { return }
        guard let conn = connection, conn.state == .ready,
              Date().timeIntervalSince(lastDataReceived) > 5 else { return }
        Log.info("watchdog: nothing from the Mac for >5s — dropping connection")
        retire(conn)
        connection = nil
        setConnected(false)
    }

    // MARK: - Incoming connections / adoption

    func cancelPendingConnections() {
        pendingConnections.forEach { retire($0) }
        pendingConnections.removeAll()
        dropHeldNewcomer()
    }

    /// Forget (`trustRemoved`) or Block of `peerID` — see `StreamReceiver.
    /// revokeSessionAuthority`. A parked candidate is authority captured
    /// before the user acted: one that belongs to that Mac, or that no
    /// longer resolves to a pinned peer at all, is cancelled here instead of
    /// being left to prove itself and replace the session. The Mac stops
    /// being a recovery target, and the current connection ends when it is
    /// that Mac's (`revocationEndsCurrentConnection`).
    func revokePeer(_ peerID: String, trustRemoved: Bool) {
        let revoked = pendingConnections.filter { candidate in
            let owner = hostEffects.resolvePinnedPeerID(candidate)
            return owner == nil || owner == peerID
        }
        revoked.forEach { retire($0, error: .peerRevoked) }
        pendingConnections.removeAll { candidate in revoked.contains { $0 === candidate } }
        if let held = heldNewcomer {
            let owner = hostEffects.resolvePinnedPeerID(held.conn)
            if owner == nil || owner == peerID { dropHeldNewcomer(error: .peerRevoked) }
        }
        // QUIC connections that have not handed a Control stream to this
        // actor yet carry no application authority; after Forget/Block
        // none of them may go on to present one.
        quicGroups.closeUnboundGroups(error: .peerRevoked)
        if !revoked.isEmpty {
            Log.info("reconnectDebug: cancelled \(revoked.count) parked candidate(s) for revoked peer=\(peerID)")
        }
        if recoveryPeerID == peerID { recoveryPeerID = nil }
        if remoteRecovery.run?.peerID == peerID { stopRemoteRecovery(reason: "Mac forgotten or blocked") }
        if Self.revocationEndsCurrentConnection(hasConnection: connection != nil,
                                                owner: connection.flatMap { hostEffects.resolvePinnedPeerID($0) },
                                                revokedPeerID: peerID, trustRemoved: trustRemoved) {
            disconnectCurrentConnection(reason: .explicitDisconnect)
        }
    }

    /// Whether Forget/Block of `revokedPeerID` ends the current session,
    /// given the pinned peer the live connection resolves to now (`owner`).
    /// Block ends only that Mac's connection. Forget removes the pin before
    /// this runs, so the forgotten Mac's own connection no longer resolves to
    /// it: one that resolves to no pinned peer ends too, as the
    /// parked-candidate filter above does, and with no live connection
    /// (connecting or recovering) Forget still stops what is in progress. A
    /// live connection that still resolves to another pinned Mac carries none
    /// of the forgotten Mac's authority and keeps its session: forgetting
    /// another Mac from Home or Settings mustn't end this one.
    nonisolated static func revocationEndsCurrentConnection(hasConnection: Bool, owner: String?,
                                                            revokedPeerID: String, trustRemoved: Bool) -> Bool {
        guard hasConnection, let owner else { return trustRemoved }
        return owner == revokedPeerID
    }

    // MARK: - Another Mac waits (F2, make-before-break)

    /// Another Mac's connection that proved itself while this session was
    /// admitted. It replaces the session only when this device accepts its
    /// invitation; declined, blocked, revoked or gone, it is closed and the
    /// session carries on. It is read only up to its invitation: a
    /// `receive` can't be withdrawn, so none is outstanding by the time the
    /// answer comes, and adoption replays everything it said (`welcome`,
    /// invitation) through the normal path.
    private struct HeldNewcomer {
        let conn: NWConnection
        let peerID: String
        var buffer: Data
        var reads: Int
        var judged = false
    }
    private var heldNewcomer: HeldNewcomer?
    private static let heldNewcomerReadLimit = 8
    private static let heldNewcomerByteLimit = 1 << 20

    private func holdsNewcomer(peerID: String) -> Bool {
        guard let current = connection, current.state == .ready,
              hostEffects.sessionAdmitted(sessionState.generation),
              let currentPeer = hostEffects.resolvePinnedPeerID(current) else { return false }
        return currentPeer != peerID
    }

    private func hold(_ conn: NWConnection, peerID: String, data: Data) {
        if heldNewcomer != nil { dropHeldNewcomer() }
        Log.info("sessionInvite: another Mac waits for its invitation to be accepted peer=\(peerID)")
        heldNewcomer = HeldNewcomer(conn: conn, peerID: peerID, buffer: data, reads: 1)
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: Task { await self?.heldNewcomerEnded(conn) }
            default: break
            }
        }
        examineHeldNewcomer()
    }

    private func examineHeldNewcomer() {
        guard var held = heldNewcomer, !held.judged else { return }
        let messages = ControlFrameScan.messages(in: held.buffer)
        if let invitation = messages.first(where: { ControlFrameScan.type(of: $0) == WireMessage.sessionInvite }) {
            held.judged = true
            heldNewcomer = held
            hostEffects.judgeNewcomer(held.conn, held.peerID, invitation)
            return
        }
        if let welcome = messages.first(where: { ControlFrameScan.type(of: $0) == WireMessage.welcome }),
           let pv = ControlFrameScan.object(welcome)?["pv"] as? Int, pv < WireProtocol.sessionInvitationWireVersion {
            // Too old to be asked: replaces the session only when a background attempt would be accepted.
            if ReceiverSessionAdmission.admitsLegacySender(peerID: held.peerID) {
                heldNewcomer = nil
                adopt(held.conn, greeted: true, initialData: held.buffer)
            } else {
                dropHeldNewcomer()
            }
            return
        }
        guard held.reads < Self.heldNewcomerReadLimit, held.buffer.count < Self.heldNewcomerByteLimit else {
            dropHeldNewcomer()
            return
        }
        held.reads += 1
        heldNewcomer = held
        let conn = held.conn
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, isComplete, error in
            Task { await self?.continueHeldNewcomer(conn, data: data, ended: isComplete || error != nil) }
        }
    }

    private func continueHeldNewcomer(_ conn: NWConnection, data: Data?, ended: Bool) {
        guard var held = heldNewcomer, held.conn === conn else { return }
        if let data, !data.isEmpty {
            held.buffer.append(data)
            heldNewcomer = held
        }
        if ended { dropHeldNewcomer(); return }
        examineHeldNewcomer()
    }

    private func heldNewcomerEnded(_ conn: NWConnection) {
        guard let held = heldNewcomer, held.conn === conn else { return }
        dropHeldNewcomer()
    }

    /// This device's answer to the waiting Mac's invitation: `accept`
    /// replaces the session with it, anything else closes it.
    func resolveHeldNewcomer(_ conn: NWConnection, accept: Bool) {
        guard let held = heldNewcomer, held.conn === conn else {
            if !accept { retire(conn) }
            return
        }
        heldNewcomer = nil
        guard accept, conn.state == .ready, hostEffects.resolvePinnedPeerID(conn) == held.peerID else {
            retire(conn, error: accept ? .peerRevoked : nil)
            if accept { hostEffects.newcomerDropped(conn) }
            return
        }
        Log.info("sessionInvite: the waiting Mac was accepted — it replaces the session peer=\(held.peerID)")
        adopt(conn, greeted: true, initialData: held.buffer)
    }

    private func dropHeldNewcomer(error: QUICApplicationError? = nil) {
        guard let held = heldNewcomer else { return }
        heldNewcomer = nil
        retire(held.conn, error: error)
        hostEffects.newcomerDropped(held.conn)
    }

    /// The session ended while another Mac waited: that Mac is judged as a
    /// new connection now (everything it said is replayed), unless this
    /// device ended the session itself.
    private func promoteHeldNewcomerAfterLoss(reason: ReceiverSessionLossReason) {
        guard let held = heldNewcomer else { return }
        guard reason != .explicitDisconnect, held.conn.state == .ready else {
            dropHeldNewcomer()
            return
        }
        heldNewcomer = nil
        Log.info("sessionInvite: the session ended — the waiting Mac is judged as a new connection peer=\(held.peerID)")
        adopt(held.conn, greeted: true, initialData: held.buffer)
    }

    private static func sendPing(on conn: NWConnection) {
        guard let payload = try? JSONSerialization.data(withJSONObject: ["type": "ping", "t": Date().timeIntervalSince1970 * 1000]) else { return }
        var header = UInt32(payload.count).bigEndian
        var frame = Data(bytes: &header, count: 4)
        frame.append(payload)
        conn.send(content: frame, completion: .contentProcessed { _ in })
    }

    private static func isFailed(_ state: NWConnection.State) -> Bool {
        if case .failed = state { return true }
        return false
    }

    /// The TLS listener's `newConnectionHandler`: decide whether `newConnection`
    /// wins the session outright or must first prove itself against a still-
    /// live incumbent. Moved verbatim from `startTLSListener` — this decision
    /// reads/writes `connection`/`pendingConnections` and is inseparable from
    /// `adopt` itself.
    func handleIncomingConnection(_ newConnection: NWConnection) {
        if hasLiveConnection {
            Log.info("reconnectDebug: incomingReplacement peer via TLS listener — parked pending proof")
            park(newConnection)
            if newConnection.state == .ready {
                // A QUIC Control stream arrives already started and ready
                // (its preface was read first): no `.ready` callback will
                // come again, so prove it now.
                handlePendingConnectionReady(newConnection)
            } else {
                newConnection.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready: Task { await self.handlePendingConnectionReady(newConnection) }
                    case .failed, .cancelled: Task { await self.dropPending(newConnection) }
                    default: break
                    }
                }
                newConnection.start(queue: queue)
            }
        } else if newConnection.state == .ready || quicGroups.owner(ofControlStream: newConnection) != nil {
            // Already authenticated: a ready connection, or the Control
            // stream of a QUIC connection whose pinned handshake is done.
            Log.info("reconnectDebug: incomingReplacement peer via TLS listener")
            adopt(newConnection)
        } else {
            // Idle: adopted once its pinned TLS handshake completes, not
            // before. Adopting ends any reconnect in progress, and a stranger
            // that never authenticates must not be able to do that.
            Log.info("reconnectDebug: incoming peer via TLS listener — adopting once its handshake completes")
            park(newConnection)
            newConnection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready: Task { await self.adoptAuthenticatedNewcomer(newConnection) }
                case .failed, .cancelled: Task { await self.dropPending(newConnection) }
                default: break
                }
            }
            newConnection.start(queue: queue)
        }
    }

    private var hasLiveConnection: Bool {
        guard let current = connection else { return false }
        return current.state != .cancelled && !Self.isFailed(current.state)
    }

    /// Tracks a newcomer until it proves itself: the oldest is dropped when
    /// too many are waiting, and each is dropped at `pendingDeadline`.
    private func park(_ newcomer: NWConnection) {
        if pendingConnections.count >= Self.maxPendingConnections {
            Log.info("reconnectDebug: too many connections waiting — dropping the oldest")
            retire(pendingConnections.removeFirst())
        }
        pendingConnections.append(newcomer)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.pendingDeadline * 1_000_000_000))
            await self?.expirePending(newcomer)
        }
    }

    private func expirePending(_ newcomer: NWConnection) {
        guard pendingConnections.contains(where: { $0 === newcomer }) else { return }
        Log.info("reconnectDebug: a waiting connection never proved itself — dropping it")
        pendingConnections.removeAll { $0 === newcomer }
        retire(newcomer)
    }

    private func dropPending(_ newcomer: NWConnection) {
        pendingConnections.removeAll { $0 === newcomer }
    }

    /// An idle-time newcomer finished its pinned handshake. If another
    /// connection became the session meanwhile, it proves itself like any
    /// replacement; otherwise it is the session.
    private func adoptAuthenticatedNewcomer(_ newcomer: NWConnection) {
        guard pendingConnections.contains(where: { $0 === newcomer }) else { return }
        if hasLiveConnection {
            handlePendingConnectionReady(newcomer)
            return
        }
        pendingConnections.removeAll { $0 === newcomer }
        adopt(newcomer)
    }

    private func handlePendingConnectionReady(_ pending: NWConnection) {
        hostEffects.sendHello(pending)
        pending.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            Task { await self.finishPendingConnection(pending, data: data, isComplete: isComplete, error: error) }
        }
    }

    private func finishPendingConnection(_ pending: NWConnection, data: Data?, isComplete: Bool, error: NWError?) {
        // Only a still-tracked candidate may adopt — a rival that lost the
        // race (or was cancelled by a newer adoption in the meantime) must
        // not resurrect itself here.
        guard pendingConnections.contains(where: { $0 === pending }) else {
            retire(pending)
            return
        }
        pendingConnections.removeAll { $0 === pending }
        // Re-checked here, not only at the handshake: Forget may have
        // removed its pin while it waited, and an unpinned peer must never
        // replace the session.
        guard let peerID = hostEffects.resolvePinnedPeerID(pending) else {
            Log.info("reconnectDebug: parked candidate no longer resolves to a pinned peer — not adopting it")
            retire(pending, error: .peerRevoked)
            return
        }
        if let data, !data.isEmpty {
            if holdsNewcomer(peerID: peerID) {
                hold(pending, peerID: peerID, data: data)
                return
            }
            adopt(pending, greeted: true, initialData: data)
        } else {
            Log.info("ignored a stale TLS connection that closed at once"
                     + (error.map { " (\($0))" } ?? ""))
            retire(pending)
        }
        _ = isComplete
    }

    /// Make `conn` the session: replace any existing connection and reset
    /// decoder state. `greeted` marks a newcomer that already got its hello
    /// while it proved itself, with the bytes it sent back in `initialData`.
    private func adopt(_ conn: NWConnection, greeted: Bool = false, initialData: Data? = nil) {
        if greeted { Log.info("newcomer proved itself — adopting it as the session") }
        let supersededGeneration = sessionState.generation
        let hadPriorConnection = connection != nil
        if let previous = connection, previous !== conn { retire(previous) }
        connection = conn
        // A new session supersedes any recovery run: retries scheduled
        // against the old generation can no longer win.
        cancelReconnect()
        mutateSession { $0.connectionAdopted() }
        if hadPriorConnection {
            Log.info("reconnectDebug: superseded oldGeneration=\(supersededGeneration)"
                     + " newGeneration=\(sessionState.generation)")
        }
        // Install synchronously, right here, as soon as the replacement and
        // its generation are both committed — matching the un-gated
        // (no `.ready` check) implicit-send behavior this checkpoint always
        // had, with no publication lag.
        sendTargetBox.install(StreamReceiver.SendTarget(connection: conn, generation: sessionState.generation))
        // The race is decided: rival candidates die here.
        for pending in pendingConnections where pending !== conn { retire(pending) }
        pendingConnections.removeAll()

        // Host-owned reset — enqueued to `queue` now, strictly before `conn`
        // starts (or, if already started/ready, before any of its own
        // callbacks can reach `queue`), so it always runs first. The
        // generation travels with it (never merged with `videoGeneration`,
        // a distinct, decode-level counter) so `queue`-confined code can
        // gate on it directly instead of re-asking this actor per packet.
        let generation = sessionState.generation
        hostEffects.beginAdoption(conn, generation)

        conn.pathUpdateHandler = { [weak self] path in
            Task { await self?.handlePathUpdate(conn: conn, path: path) }
        }
        conn.stateUpdateHandler = { [weak self] state in
            Task { await self?.handleStateUpdate(conn: conn, state: state) }
        }
        if conn.state == .ready {
            performOnReady(conn, greeted: greeted)   // already up: the handler will not fire again
        } else {
            conn.start(queue: queue)
        }

        // `framePipeline`'s own reset, then its receive-loop start — ONE
        // `Task`'s two sequential `await`s, never two independent sibling
        // Tasks (see `ReceiverFramePipeline`'s file header for why that
        // distinction matters: this actor's mailbox does not guarantee two
        // separately-created Tasks enter in creation order, but it does
        // guarantee one Task's own sequential awaits do).
        // A QUIC Control stream: its connection's validated Video/Audio
        // streams are attached right after the receive loop starts, in the
        // SAME Task, so they can never race ahead of this generation's reset.
        let framePipeline = framePipeline
        let quicOwner = quicGroups.owner(ofControlStream: conn)
        let media = quicOwner?.takePendingMedia() ?? []
        Task {
            await framePipeline.beginAdoption(generation: generation)
            await framePipeline.finishAdoption(connection: conn, generation: generation, initialData: initialData,
                                               quicConnection: quicOwner)
            if let quicOwner {
                for (channel, stream) in media {
                    await framePipeline.beginMediaReceiving(on: stream, channel: channel,
                                                            generation: generation, connection: quicOwner)
                }
            }
        }
    }

    private func handlePathUpdate(conn: NWConnection, path: NWPath) {
        guard conn === connection else { return }
        hostEffects.onPathUpdate(conn, path)
        if conn.state == .ready {
            uiEffects.setStatusConnected()
        }
    }

    private func handleStateUpdate(conn: NWConnection, state: NWConnection.State) {
        guard conn === connection else { return }   // replaced: stay quiet
        switch state {
        case .ready:
            // Reaching `.ready` only via this later callback (rather than
            // already-ready at `adopt` time) never happens for a `greeted`
            // newcomer — that path always adopts an already-`.ready`
            // connection synchronously in `adopt` itself.
            performOnReady(conn, greeted: false)
        case .failed, .cancelled:
            quicGroups.retire(controlStream: conn)
            setConnected(false)
        default:
            break
        }
    }

    /// A QUIC connection validated another Video/Audio stream. It is fed to
    /// the frame pipeline only while that connection's Control stream IS the
    /// adopted session connection; otherwise it stays parked on its owner
    /// (a candidate still proving itself), and `adopt` attaches it later.
    func attachQUICMedia(from owner: QUICReceiverGroup) {
        guard let control = owner.controlStream, let current = connection, control === current else { return }
        let generation = sessionState.generation
        let media = owner.takePendingMedia()
        guard !media.isEmpty else { return }
        let framePipeline = framePipeline
        Task {
            for (channel, stream) in media {
                await framePipeline.beginMediaReceiving(on: stream, channel: channel,
                                                        generation: generation, connection: owner)
            }
        }
    }

    private func performOnReady(_ conn: NWConnection, greeted: Bool) {
        hostEffects.onConnectionReady(conn)
        setConnected(true)
        if !greeted { hostEffects.sendHello(conn) }
    }

    // MARK: - Session state + automatic recovery

    /// Apply one transition to the authoritative session state, publish it,
    /// and let the recovery driver react. Every call happens synchronously
    /// within this actor's isolation — no interleaving is possible mid-
    /// transition.
    private func mutateSession(_ transition: (inout ReceiverSessionState) -> Bool) {
        let previous = sessionState.phase
        let changed = transition(&sessionState)
        let snapshot = sessionState
        uiEffects.publishSessionSnapshot(snapshot)
        guard changed else { return }
        #if DEBUG
        Log.info("sessionState: \(previous.rawValue) -> \(snapshot.phase.rawValue)"
                 + " reason=\(snapshot.lossReason?.rawValue ?? "none")"
                 + " generation=\(snapshot.generation)"
                 + " attempt=\(snapshot.reconnectAttempt)")
        #else
        Log.info("sessionState: \(previous.rawValue) -> \(snapshot.phase.rawValue)"
                 + " reason=\(snapshot.lossReason?.rawValue ?? "none")")
        #endif
        if snapshot.phase == .reconnecting {
            armReconnect()
        } else {
            cancelReconnect()
        }
    }

    private func cancelReconnect() {
        reconnectTimer?.cancel()
        reconnectTimer = nil
    }

    /// Auto-Reconnect turned off mid-recovery: settle into the stable
    /// "Connection Lost" state immediately.
    func cancelAutomaticRecoveryIfNeeded() {
        // Extended recovery runs after the quick attempts have already entered reconnectFailed.
        if remoteRecovery.run != nil {
            stopRemoteRecovery(reason: "disabled")
            uiEffects.setStatus("Connection lost")
        }
        guard sessionState.phase == .reconnecting else { return }
        Log.info("reconnectPolicy: automaticRetry cancelled reason=disabled")
        mutateSession { $0.exhaustRecovery() }
        uiEffects.setStatus("Connection lost")
    }

    /// One automatic recovery step. Never starts a second attempt or timer.
    private func armReconnect() {
        cancelReconnect()
        guard sessionState.phase == .reconnecting else { return }
        let delay = sessionState.nextReconnectDelay
        guard let attempt = sessionState.beginReconnectAttempt() else {
            mutateSession { $0.exhaustRecovery() }
            Log.info("reconnectDebug: retryExhausted generation=\(sessionState.generation)")
            uiEffects.setStatus("Connection lost")
            startRemoteRecoveryIfEligible()
            return
        }
        let generation = sessionState.generation
        uiEffects.publishSessionSnapshot(sessionState)
        Log.info("reconnect attempt \(attempt)/\(ReceiverSessionState.maximumReconnectAttempts)"
                 + " generation=\(generation) in \(delay)s")
        Log.info("reconnectDebug: attemptStarted generation=\(generation) attempt=\(attempt) delay=\(delay)")
        uiEffects.setStatus("Reconnecting…")
        hostEffects.ensureTLSListening()
        if attempt == 1 || knockRunStart?.generation != generation {
            knockRunStart = (generation, Self.nowMs())
        }
        knockOrDeferForLocalRoute(generation: generation)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + delay * reconnectDelayScale)
        timer.setEventHandler { [weak self] in
            Task { await self?.reconnectAttemptTimedOut(generation: generation) }
        }
        timer.resume()
        reconnectTimer = timer
        Log.info("reconnectDebug: retryScheduled generation=\(generation) in \(delay)s")
    }

    /// Knocks the Mac over Remote Access for this attempt — at once when the local network
    /// does not show it, otherwise once the run's local head start is over
    /// (`LocalFirstKnockPolicy`). A held-back knock is sent only if the run is still
    /// recovering in the same generation: a local session adopted meanwhile bumps the
    /// generation, so Remote is never asked to dial over a route that already won.
    private func knockOrDeferForLocalRoute(generation: Int) {
        let reconnect = reconnectContext.current()
        guard let peerID = reconnect.manualConnectPeerID ?? reconnect.authenticatedPeerIDHint ?? recoveryPeerID
        else { return }
        let elapsedMs = knockRunStart.map { Self.nowMs() - $0.atMs } ?? 0
        let decision = LocalFirstKnockPolicy.decide(
            macVisibleLocally: hostEffects.macVisibleLocally(peerID),
            elapsedSinceRunStart: TimeInterval(elapsedMs) / 1000)
        switch decision {
        case .knockNow:
            cancelDeferredKnock()
            let intent = knockIntent(for: peerID, request: reconnect.manualConnectRequest)
            Log.info("reconnectDebug: knock peer=\(peerID) intent=\(intent.rawValue)")
            hostEffects.requestRemoteConnect(peerID, intent)
        case .knockAfter(let delay):
            if deferredKnock?.generation == generation { return }   // one already waits
            cancelDeferredKnock()
            Log.info("routeDebug: Mac peer=\(peerID) visible locally — Remote knock waits \(delay)s for the local route")
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + delay)
            timer.setEventHandler { [weak self] in
                Task { await self?.deferredKnockFired(generation: generation) }
            }
            timer.resume()
            deferredKnock = (generation, timer)
        }
    }

    private func deferredKnockFired(generation: Int) {
        guard deferredKnock?.generation == generation else { return }
        deferredKnock = nil
        guard sessionState.phase == .reconnecting, sessionState.generation == generation else {
            Log.info("routeDebug: held-back Remote knock dropped — the run ended or a session was adopted")
            return
        }
        knockOrDeferForLocalRoute(generation: generation)
    }

    private func cancelDeferredKnock() {
        deferredKnock?.timer.cancel()
        deferredKnock = nil
    }

    /// What a knock at `peerID` from this attempt declares. `.manual` only
    /// while this very run is still the one the user's own request started
    /// or joined (same generation), that request still stands (not
    /// withdrawn, answered or expired), and it names this Mac or none.
    /// Everything else — above all, automatic recovery after a lost
    /// connection, however recent the user's last tap — is `.automatic`,
    /// which can never raise an approval prompt on the Mac.
    private func knockIntent(for peerID: String, request: ManualConnectRequest?,
                             now: Date = Date()) -> SessionInvitationIntent {
        guard let manualRun, manualRun.generation == sessionState.generation,
              let request, request.id == manualRun.requestID,
              now < request.until, request.covers(peerID) else { return .automatic }
        return .manual
    }

    private func reconnectAttemptTimedOut(generation: Int) {
        guard sessionState.generation == generation else { return }
        _ = sessionState.endReconnectAttempt()
        armReconnect()
    }

    /// The user tapped Connect or Reconnect (`StreamReceiver.requestConnect`,
    /// `connectPrimary`, `reconnectNow`, Wake & Connect). Runs one clean
    /// recovery run through exactly the same path as automatic recovery,
    /// bound to `requestID` — the request `StreamReceiver` recorded in
    /// `reconnectContext` — so its knocks can say `.manual`. A request
    /// already withdrawn by the time this runs starts nothing.
    func requestManualReconnectTransition(requestID: UUID) {
        guard reconnectContext.current().manualConnectRequest?.id == requestID else {
            Log.info("connectDebug: manual connect request withdrawn before it started")
            return
        }
        stopRemoteRecovery(reason: "a Connect request starts over")
        mutateSession { state in
            let started = state.requestManualReconnect()
            // Bound before `mutateSession` arms the run's first attempt:
            // the run this request just started, or the one it joined. A run
            // an earlier explicit request started stays a manual run, now
            // this request's to end.
            if state.phase == .reconnecting {
                let ownsRun = started
                    || (manualRun?.generation == state.generation && manualRun?.startedRun == true)
                manualRun = (requestID, state.generation, ownsRun)
            }
            return started
        }
    }

    /// The user withdrew their own request (Wake & Connect's Cancel,
    /// Forget, Block): drop its claim on the current run, and end the run
    /// if that request is what started it. Automatic recovery it merely
    /// joined, and any connection adopted since (which bumped the
    /// generation), are left alone — withdrawing never tears down a live
    /// session.
    func endManualRun(requestID: UUID) {
        guard let run = manualRun, run.requestID == requestID else { return }
        manualRun = nil
        guard run.startedRun, run.generation == sessionState.generation,
              sessionState.phase == .reconnecting else { return }
        Log.info("connectDebug: manual connect request withdrawn — ending its recovery run generation=\(run.generation)")
        setConnected(false, reason: .explicitDisconnect)
    }

    /// The Mac's `displayState` pause/resume — a later-stage (control-
    /// message) concern that still needs to drive this one session
    /// transition. Pause is intentional, never a failure, so it must never
    /// start automatic recovery; `displayPaused()`/`displayResumed()`
    /// already encode that.
    func applyDisplayPauseTransition(paused: Bool) {
        mutateSession { paused ? $0.displayPaused() : $0.displayResumed() }
    }

    func suspendReconnectForBackground() {
        cancelReconnect()
        cancelDeferredKnock()   // a held-back knock is foreground work too; resume re-decides it
        // Foreground only, as on Android: the extended Remote recovery ends with the app in the back.
        stopRemoteRecovery(reason: "background")
        // Deliberately not through `mutateSession`: the phase is unchanged
        // (still reconnecting), and its reactive arm would immediately
        // schedule the very attempt this is parking.
        guard sessionState.suspendRecoveryForBackground() else { return }
        Log.info("sessionState: recovery parked for background"
                 + " generation=\(sessionState.generation)"
                 + " attempt=\(sessionState.reconnectAttempt)")
        uiEffects.publishSessionSnapshot(sessionState)
    }

    func resumeReconnectIfNeeded() {
        guard sessionState.phase == .reconnecting, reconnectTimer == nil else { return }
        armReconnect()
    }

    var currentPhase: ReceiverSessionPhase { sessionState.phase }
    var currentGeneration: Int { sessionState.generation }

    /// The connection of `generation` failed or was closed by the Mac. A report that arrives
    /// after a newer connection was adopted (the old socket's error or EOF still in flight while
    /// the Mac redialed, e.g. after Wi-Fi gave way to Tailscale) belongs to the replaced
    /// connection and is ignored: it must not mark the new session lost or clear its send target.
    func connectionEnded(generation: Int) {
        guard generation == sessionState.generation else {
            Log.info("reconnectDebug: ignored the end of a replaced connection generation=\(generation) current=\(sessionState.generation)")
            return
        }
        setConnected(false)
    }

    // MARK: - Connect / disconnect funnel

    /// The single funnel for connection up/down. `reason` classifies a loss
    /// so the session state can tell an interruption worth recovering from
    /// apart from a deliberate end.
    func setConnected(_ value: Bool, reason: ReceiverSessionLossReason = .transportLost) {
        let peerID = reconnectContext.current().authenticatedPeerIDHint
        uiEffects.applyConnectedUIMirror(value)
        if !value {
            let oldGeneration = sessionState.generation
            // Clearing here, synchronously, covers every "connection went
            // away" path (explicit disconnect, watchdog drop, peer close,
            // receive error/EOF) uniformly. Guarded by generation so a clear
            // racing a newer adopt() can never remove a target that has
            // already superseded this one.
            sendTargetBox.clear(forGeneration: oldGeneration)
            hostEffects.clearTransport()
            let peerIsIncompatible = reconnectContext.current().peerIsIncompatible
            let classified: ReceiverSessionLossReason = {
                guard peerIsIncompatible, reason == .transportLost else { return reason }
                return .protocolIncompatible
            }()
            let wasConnected = sessionState.phase == .connected || sessionState.phase == .paused
            Log.info("reconnectDebug: lost reason=\(classified.rawValue) oldGeneration=\(oldGeneration)")
            let staleAfterIntent = classified == .transportLost
                && (sessionState.lossReason == .explicitDisconnect || sessionState.lossReason == .peerClosed)
                && (sessionState.phase == .disconnected || sessionState.phase == .peerDisconnected)
            if staleAfterIntent {
                Log.info("connectDebug: ignored stale transportLost after explicit disconnect generation=\(oldGeneration)")
            } else if classified == .explicitDisconnect {
                Log.info("connectDebug: localExplicitDisconnect generation=\(oldGeneration)")
                recoveryPeerID = nil
                stopRemoteRecovery(reason: "disconnected here")
            } else {
                recoveryPeerID = peerID
            }
            mutateSession { $0.connectionLost(reason: classified,
                                              autoReconnectPreferenceEnabled: reconnectContext.current().autoReconnectPreferenceEnabled) }
            if sessionState.phase != .reconnecting {
                if classified == .peerClosed {
                    uiEffects.setStatus("Mac Disconnected")
                } else {
                    uiEffects.setStatus(wasConnected && classified != .explicitDisconnect
                        ? "Connection lost" : "Waiting for Mac")
                }
            }
            if !staleAfterIntent { promoteHeldNewcomerAfterLoss(reason: classified) }
        } else {
            recoveryPeerID = nil
            stopRemoteRecovery(reason: "connected")
            // The box, not `StreamReceiver` directly — this actor is one of
            // its true owners for this one field (the other is the host
            // write sites below `StreamReceiver.reconnectContext`).
            reconnectContext.update { $0.peerIsIncompatible = false }
            mutateSession { $0.connectionEstablished() }
            Log.info("reconnectDebug: authenticated generation=\(sessionState.generation)")
            uiEffects.setStatusConnected()
            if !UserDefaults.standard.bool(forKey: "hasConnectedBefore") {
                UserDefaults.standard.set(true, forKey: "hasConnectedBefore")
            }
        }
    }

    // MARK: - Extended Remote recovery (F8)

    private static func nowMs() -> Int64 { Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000) }

    /// The quick attempts gave up. If this Mac can be knocked over Remote Access, keep knocking
    /// on `RemoteRecoveryPolicy`'s schedule (about three minutes, plus immediate attempts on
    /// network changes for ten), instead of stopping at about 23.5 s.
    private func startRemoteRecoveryIfEligible() {
        let reconnect = reconnectContext.current()
        guard remoteRecovery.run == nil,
              let peerID = reconnect.authenticatedPeerIDHint ?? recoveryPeerID else { return }
        let context = RemoteRecoveryPolicy.DropContext(
            automaticallyRecoverable: sessionState.lossReason?.isAutomaticallyRecoverable ?? false,
            wasRemote: true,
            autoReconnectEnabled: reconnect.autoReconnectPreferenceEnabled,
            foreground: true,   // recovery is parked (and this run stopped) in the background
            hasSavedAddress: hostEffects.remoteRecoveryEligible(peerID),
            stillPaired: true,  // `remoteRecoveryEligible` requires the current pin
            nearby: false,      // this device can't see Macs on the local network
            otherSessionLive: connection != nil)
        guard remoteRecovery.shouldStart(context) else { return }
        remoteRecovery.start(peerID: peerID, now: Self.nowMs())
        remoteRecoveryGeneration &+= 1
        startRemoteRecoveryPathMonitor()
        Log.info("remoteRecovery: started peer=\(peerID) after the quick attempts")
        uiEffects.setStatus("Reconnecting over Remote Access…")
        driveRemoteRecovery()
    }

    private func driveRemoteRecovery() {
        remoteRecoveryTimer?.cancel()
        remoteRecoveryTimer = nil
        let now = Self.nowMs()
        switch remoteRecovery.next(now: now) {
        case .idle:
            stopRemoteRecovery(reason: "schedule over")
        // Even without a path change, wake once at the end of the network window
        // to release the monitor. The policy returns idle at that deadline.
        case .wait(let at) where at > now, .dormant(let at):
            let generation = remoteRecoveryGeneration
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(Int(at - now)))
            timer.setEventHandler { [weak self] in
                Task { await self?.driveRemoteRecovery(ifCurrent: generation) }
            }
            timer.resume()
            remoteRecoveryTimer = timer
        case .wait:
            guard let run = remoteRecovery.run else { return }
            guard reconnectContext.current().autoReconnectPreferenceEnabled else {
                cancelAutomaticRecoveryIfNeeded()
                return
            }
            remoteRecovery.knockStarted(now: now)
            let generation = remoteRecoveryGeneration
            Log.info("remoteRecovery: knock peer=\(run.peerID) attempt=\(run.attempts)")
            hostEffects.remoteRecoveryKnock(run.peerID) { [weak self] result in
                Task { await self?.remoteRecoveryKnockFinished(result, generation: generation) }
            }
        }
    }

    private func driveRemoteRecovery(ifCurrent generation: Int) {
        guard generation == remoteRecoveryGeneration else { return }
        driveRemoteRecovery()
    }

    private func remoteRecoveryKnockFinished(_ result: RemoteKnockResult, generation: Int) {
        guard generation == remoteRecoveryGeneration else { return }
        remoteRecovery.knockFinished(now: Self.nowMs(), result: result)
        if result.isSecurityFailure {
            Log.info("SECURITY: remote recovery stopped, the saved address answered with \(result)")
        } else {
            Log.info("remoteRecovery: knock result=\(result)")
        }
        driveRemoteRecovery()
    }

    /// Network changes (Wi-Fi to cellular, Tailscale coming up) bring the next attempt forward.
    private func startRemoteRecoveryPathMonitor() {
        remoteRecoveryPathMonitor?.cancel()
        remoteRecoveryPathSignature = nil
        let monitor = NWPathMonitor()
        let generation = remoteRecoveryGeneration
        monitor.pathUpdateHandler = { [weak self] path in
            let signature = "\(path.status)|" + path.availableInterfaces.map(\.name).joined(separator: ",")
            Task { await self?.remoteRecoveryPathChanged(signature, generation: generation) }
        }
        monitor.start(queue: queue)
        remoteRecoveryPathMonitor = monitor
    }

    private func remoteRecoveryPathChanged(_ signature: String, generation: Int) {
        guard generation == remoteRecoveryGeneration else { return }
        defer { remoteRecoveryPathSignature = signature }
        // The first report is the network as it is now, not a change.
        guard let previous = remoteRecoveryPathSignature, previous != signature,
              signature.hasPrefix("satisfied") else { return }
        if remoteRecovery.networkChanged(now: Self.nowMs()) {
            Log.info("remoteRecovery: network changed — trying again")
            driveRemoteRecovery()
        }
    }

    private func stopRemoteRecovery(reason: String) {
        // next() and knockFinished() can clear the run before the driver gets here.
        guard remoteRecovery.run != nil || remoteRecoveryPathMonitor != nil else { return }
        remoteRecoveryTimer?.cancel()
        remoteRecoveryTimer = nil
        remoteRecoveryPathMonitor?.cancel()
        remoteRecoveryPathMonitor = nil
        remoteRecoveryPathSignature = nil
        remoteRecovery.stop()
        remoteRecoveryGeneration &+= 1
        Log.info("remoteRecovery: stopped (\(reason))")
        if connection == nil, sessionState.phase == .reconnectFailed, reason == "schedule over" {
            uiEffects.setStatus("Connection lost")
        }
    }

    /// For tests: the extended Remote recovery is running.
    var remoteRecoveryActive: Bool { remoteRecovery.run != nil || remoteRecoveryPathMonitor != nil }

    /// Explicit teardown of the live connection (Forget, Disconnect,
    /// explicit-pairing suppression, the Mac's own `closing` message, the
    /// watchdog's stale-link drop): cancel it, clear the field, cancel any
    /// scheduled retry, then run it through the same `setConnected` funnel.
    /// `goodbyeSentOn`: the connection this device just queued `closing` on
    /// (`StreamReceiver.disconnect()`). If it is still the live one, its
    /// transport closes only once the Mac has had the goodbye
    /// (`retireAfterGoodbye`); the session ends here at once either way.
    func disconnectCurrentConnection(reason: ReceiverSessionLossReason, goodbyeSentOn: NWConnection? = nil) {
        if let connection {
            if let goodbyeSentOn, goodbyeSentOn === connection {
                retireAfterGoodbye(connection)
            } else {
                retire(connection)
            }
        }
        connection = nil
        cancelReconnect()
        setConnected(false, reason: reason)
    }
}

/// Whole control messages in bytes read off a connection, which may end
/// mid-frame (PROTOCOL.md 3 and 4): a 4-byte big-endian length, then a
/// payload that is JSON when shorter than 32768 bytes, starts with `{` and
/// holds no NUL. Video frames and a trailing partial frame are skipped.
enum ControlFrameScan {
    static func messages(in data: Data) -> [Data] {
        let bytes = [UInt8](data)
        var out: [Data] = []
        var i = 0
        while bytes.count - i >= 4 {
            let length = Int(bytes[i]) << 24 | Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
            let start = i + 4
            guard bytes.count - start >= length else { break }
            let payload = bytes[start..<start + length]
            if length > 0, length < 32768, payload.first == 0x7B, !payload.contains(0) { out.append(Data(payload)) }
            i = start + length
        }
        return out
    }

    static func object(_ payload: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any]
    }

    static func type(of payload: Data) -> String? { object(payload)?["type"] as? String }
}
