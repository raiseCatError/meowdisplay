// Integrated Tailscale: the app's own userspace Tailscale node, as an optional route (ADR-003).
//
// Off by default. While it is off, nothing of Tailscale is loaded (TailnetLibrary), no state
// directory is created and no socket is opened. Turned on, it loads MeowTailnet.framework, starts
// a node from its saved state and, the first time, shows Tailscale's own login page (opened by the
// person, in their browser; the URL is never logged). It changes nothing on the device: no VPN
// configuration, no routes, no DNS. Only MeowDisplay's own connections can use the node.
//
// A tailnet is a route, never a trust mode. Connections through the node reach the app's ordinary
// listeners on 127.0.0.1 through TailnetLoopbackBridge, and the knock, pinned TLS, pairing and input
// authorization decide everything after that, as for the LAN. The bridge bounds connections per
// peer and in total.

import Foundation

/// A port the node offers to the tailnet: a connection to `port` on the node goes to the app's
/// own listener on 127.0.0.1:`loopbackPort`.
struct TailnetService: Equatable, Sendable {
    let port: UInt16
    let loopbackPort: UInt16

    /// The Mac: the knock (connect requests) and remote pairing, and media for its own "Use This
    /// Mac as a Display" role. A service whose listener isn't up refuses the connection.
    static let mac = [WireCrypto.remoteRequestPort, WireCrypto.remotePairingPort, WireCrypto.tlsPort]
        .map { TailnetService(port: $0, loopbackPort: $0) }
        + [TailnetService(port: WireCrypto.availabilityPort, loopbackPort: WireCrypto.remoteRequestPort)]
    /// A receiver (iPhone, iPad, Mac Receiver): its pinned-TLS media listener.
    static let receiver = [TailnetService(port: WireCrypto.tlsPort, loopbackPort: WireCrypto.tlsPort)]
}

@MainActor
final class IntegratedTailnet: ObservableObject {
    /// What the person sees in Remote Access.
    enum Phase: Equatable, Sendable {
        case off
        /// It can't run here (see `TailnetLibrary.Unavailable`); the manual route still works.
        case unavailable(TailnetLibrary.Unavailable)
        case starting
        /// Waiting for the person to sign in on Tailscale's page.
        case needsLogin(URL)
        case needsApproval
        case running(addresses: [String])
        /// Starting or running failed; it retries on its own while the option stays on.
        case failed(String)
    }

    typealias NodeFactory = @Sendable (_ hostname: String) -> Result<any TailnetNode, TailnetLibrary.Unavailable>

    static let enabledKey = "integratedTailscaleEnabled"

    @Published private(set) var phase: Phase = .off
    @Published private(set) var peers: [TailnetPeer] = []
    /// The signed-in account while running (`IntegratedTailscaleSection` shows it masked).
    @Published private(set) var account: TailnetAccount?
    /// What the last sign-out could not finish, for the person; nil when it finished.
    @Published private(set) var signOutProblem: String?

    var isEnabled: Bool { defaults.bool(forKey: Self.enabledKey) }

    private let defaults: UserDefaults
    private let hostname: String
    private let services: [TailnetService]
    private let makeNode: NodeFactory
    private let pollInterval: TimeInterval
    private let retryInterval: TimeInterval
    private let isServing: @Sendable (UInt16) -> Bool
    private let routing = Routing()
    private var supervisor: Task<Void, Never>?
    private var node: (any TailnetNode)?
    private var listeners: [any TailnetListening] = []
    /// Counts `closeListeners` calls, so an accept loop that ends knows whether its listener is
    /// still one of `listeners` (a failure) or was closed with them (`stop`, a node state change).
    private var listenerGeneration = 0
    /// The last node's close or sign-out. A new node waits for it: two nodes never share the state
    /// directory, and an old sign-out never erases a new node's state.
    private var teardown: Task<Void, Never>?

    /// `isServing(port)` says whether the app's own listener holds 127.0.0.1:`port` now; a
    /// connection through the node for a port it doesn't is refused (`TailnetServing`).
    init(hostname: String, nodeTag: String? = nil, services: [TailnetService], defaults: UserDefaults = .standard,
         pollInterval: TimeInterval = 2, retryInterval: TimeInterval = 15,
         isServing: @escaping @Sendable (UInt16) -> Bool = TailnetServing.isServing,
         makeNode: @escaping NodeFactory = IntegratedTailnet.libraryNode) {
        self.defaults = defaults
        self.hostname = Self.tailnetHostname(hostname, tag: nodeTag)
        self.services = services
        self.makeNode = makeNode
        self.pollInterval = pollInterval
        self.retryInterval = retryInterval
        self.isServing = isServing
    }

    /// Called with the running status when its peers change, and at least once a minute.
    var onRunningPeers: (@Sendable (TailnetStatus) -> Void)?
    private var lastRunningPeersCall: Date?

    /// At launch: starts the node again if the person left the option on. Nothing otherwise.
    func resumeIfEnabled() {
        if isEnabled, supervisor == nil { startSupervisor() }
    }

    func setEnabled(_ enabled: Bool) async {
        defaults.set(enabled, forKey: Self.enabledKey)
        if enabled {
            signOutProblem = nil
            if supervisor == nil { startSupervisor() }
        } else {
            await stop()
            // Unless it was turned on again while the node closed.
            if supervisor == nil { phase = .off }
        }
    }

    /// Signs this device out of the tailnet and forgets it (its node key), and turns the option off.
    /// The next time it is turned on, it needs a new login.
    func signOut() async {
        defaults.set(false, forKey: Self.enabledKey)
        signOutProblem = nil
        let node = self.node
        // The node stays up until it has told the control server it is logging out, so the device
        // leaves the tailnet's list instead of lingering there signed in.
        await stop(closingNode: false)
        phase = .off
        let finished: Bool = await retire {
            do {
                if let node {
                    try await node.logout()
                } else {
                    // Not started this launch: only the saved state is left to forget.
                    try TailnetStateDirectory.standard().erase()
                }
                return true
            } catch {
                return false
            }
        }
        if !finished {
            signOutProblem = String(localized: "Tailscale couldn't confirm the sign-out. To be sure this device left your tailnet, remove it in your tailnet's admin console.")
        }
    }

    // MARK: - Launch

    /// Whether this build includes MeowTailnet.framework. Builds without it show no option at all.
    nonisolated static var isOffered: Bool { TailnetLibrary.bundledBinaryURL() != nil }

    /// At launch: the app's integrated node, installed for its connections (`TailnetRoute`). It
    /// starts only if the person left the option on; otherwise nothing of Tailscale loads.
    @discardableResult
    /// `nodeTag` is read only when the node is offered (it may touch the Keychain).
    static func launch(services: [TailnetService], deviceName: String,
                       nodeTag: @autoclosure () -> String? = nil) -> IntegratedTailnet? {
        guard isOffered else { return nil }
        if let installed = TailnetRoute.current { return installed }
        let tailnet = IntegratedTailnet(hostname: deviceName, nodeTag: nodeTag(), services: services)
        // A receiver looks for its paired Macs' nodes as soon as it can see them.
        if services == TailnetService.receiver { tailnet.onRunningPeers = { _ in PairedNodeVerifier.check() } }
        TailnetRoute.install(tailnet)
        tailnet.resumeIfEnabled()
        return tailnet
    }

    // MARK: - Routing (any thread)

    /// Whether a connection to `host` goes through the node: only when it is running and `host` is
    /// one of its peers. Anything else (LAN, a Tailscale app's VPN, the internet) is untouched.
    nonisolated func routes(host: String) -> Bool { routing.routes(host: host) }

    /// The node's own tailnet addresses while it runs, for this side's `remoteEndpoints` report.
    nonisolated var tailnetAddresses: [String] { routing.addresses }

    nonisolated var runningStatus: TailnetStatus? { routing.runningStatus }

    /// Dials `host` through the node and returns a one-shot 127.0.0.1 port for the app's own
    /// NWConnection (TLS and pinning run on top, unchanged).
    /// At most `maxPendingDials` dials wait on the node at once; past that a dial fails at once.
    nonisolated func dial(host: String, port: UInt16) async throws -> UInt16 {
        guard let (node, bridge) = routing.route(to: host) else { throw TailnetRelayError.noConnection }
        guard routing.beginDial() else { throw TailnetRelayError.tooManyConnections }
        defer { routing.endDial() }
        let connection = try await node.dial(host: host, port: port)
        return try bridge.exposeOutbound(connection)
    }

    nonisolated static let maxPendingDials = 8

    /// The tailnet address behind a loopback connection the bridge made to the app's `appPort`, or
    /// nil: a loopback source the bridge doesn't know is not a tailnet peer (and never an address to
    /// dial back).
    nonisolated func tailnetPeer(forLoopbackSourcePort port: UInt16, appPort: UInt16) -> String? {
        routing.bridge?.tailnetPeer(forLoopbackSourcePort: port, appPort: appPort)
    }

    // MARK: - Lifecycle

    private func startSupervisor() {
        phase = .starting
        supervisor = Task { [weak self] in await self?.supervise() }
    }

    private func supervise() async {
        while !Task.isCancelled {
            if node == nil {
                await teardown?.value
                guard !Task.isCancelled else { return }
                switch makeNode(hostname) {
                case .failure(let reason):
                    phase = .unavailable(reason)
                    supervisor = nil
                    return   // nothing will change until the app is updated or the OS is
                case .success(let made):
                    node = made
                }
            }
            guard let node else { return }
            do {
                try await node.start()
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(Self.describe(error))
                await wait(retryInterval)
                continue
            }
            await follow(node)
            guard !Task.isCancelled else { return }
            await wait(retryInterval)
        }
    }

    /// Follows a started node's state until it fails or the option is turned off.
    private func follow(_ node: any TailnetNode) async {
        while !Task.isCancelled {
            let status = await node.status()
            guard !Task.isCancelled else { return }
            let peersChanged = peers != status.peers
            if peersChanged { peers = status.peers }
            if account != status.account { account = status.account }
            switch status.state {
            case .running(let addresses):
                if listeners.isEmpty, routing.bridge == nil {
                    do {
                        try await open(node)
                    } catch {
                        guard !Task.isCancelled else { return }
                        phase = .failed(Self.describe(error))
                        closeListeners()
                        return
                    }
                }
                routing.update(node: node, status: status)
                let becameRunning = phase != .running(addresses: addresses)
                if becameRunning { phase = .running(addresses: addresses) }
                if let onRunningPeers, peersChanged || becameRunning
                    || lastRunningPeersCall.map({ Date().timeIntervalSince($0) >= 60 }) ?? true {
                    lastRunningPeersCall = Date()
                    onRunningPeers(status)
                }
            case .needsLogin(let url):
                suspendForAuthorization(status)
                if phase != .needsLogin(url) { phase = .needsLogin(url) }
            case .needsApproval:
                suspendForAuthorization(status)
                if phase != .needsApproval { phase = .needsApproval }
            case .starting:
                routing.update(node: nil, status: status)
                if phase != .starting { phase = .starting }
            case .stopped, .failed:
                routing.update(node: nil, status: status)
                closeListeners()
                // The node's own message can name its control server or more: never shown.
                if case .failed = status.state { phase = .failed(String(localized: "not running")) } else { phase = .starting }
                await node.close()
                return
            }
            await wait(pollInterval)
        }
    }

    /// Inbound accept loops and existing relays run independently of outbound route lookup.
    /// Retire both until the node is authorized again, keeping the login flow alive.
    private func suspendForAuthorization(_ status: TailnetStatus) {
        routing.update(node: nil, status: status)
        if routing.bridge != nil { closeListeners() }
    }

    private func open(_ node: any TailnetNode) async throws {
        let bridge = TailnetLoopbackBridge(accepting: isServing)
        let routing = self.routing
        routing.bridge = bridge
        let generation = listenerGeneration
        for service in services {
            let listener = try await node.listen(port: service.port)
            guard !Task.isCancelled else {   // turned off meanwhile: `stop` already closed the rest
                listener.close()
                throw CancellationError()
            }
            guard generation == listenerGeneration else {
                // An accept loop of this attempt ended meanwhile and closed its listeners and
                // bridge: drop this one too, so the next poll opens every service again.
                listener.close()
                return
            }
            listeners.append(listener)
            Task.detached { [weak self, loopbackPort = service.loopbackPort] in
                while let connection = try? await listener.accept() {
                    // Refusals (bounds, the app's listener not up) close the connection. A device's
                    // addresses (IPv4, IPv6) share its bound.
                    try? bridge.deliverInbound(connection, toLoopbackPort: loopbackPort,
                                               peerKey: connection.remoteAddress.flatMap(routing.peerKey(for:)))
                }
                // An accept that fails ends this listener (libtailscale shuts it down after a
                // record it could not read whole): free its descriptor now, not at `stop`.
                listener.close()
                await self?.acceptLoopEnded(generation: generation)
            }
        }
    }

    /// A listener's accept loop ended while its listeners were still open: that service no longer
    /// takes connections. Close them all, so `follow`'s next poll opens every service again.
    private func acceptLoopEnded(generation: Int) {
        guard generation == listenerGeneration, !listeners.isEmpty else { return }
        closeListeners()
    }

    private func closeListeners() {
        listenerGeneration += 1
        listeners.forEach { $0.close() }
        listeners = []
        routing.bridge?.closeAll()
        routing.bridge = nil
    }

    private func stop(closingNode: Bool = true) async {
        supervisor?.cancel()
        supervisor = nil
        routing.update(node: nil, status: TailnetStatus(state: .stopped))
        if onRunningPeers != nil { PairedNodeVerifier.invalidate() }
        closeListeners()
        peers = []
        account = nil
        let node = self.node
        self.node = nil
        if closingNode, let node { await retire { await node.close() } }
    }

    /// Runs a node's close or sign-out after the one before; the next node waits for it.
    private func retire<T: Sendable>(_ body: @escaping @Sendable () async -> T) async -> T {
        let previous = teardown
        let task = Task<T, Never> {
            await previous?.value
            return await body()
        }
        teardown = Task { _ = await task.value }
        return await task.value
    }

    private func wait(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
    }

    // MARK: - Helpers

    /// The node's name in the tailnet: what the person calls this device, as a DNS label.
    /// `name` as a host name label, ending in `-<tag>` when given (the Mac's `tailnetNodeTag`).
    nonisolated static func tailnetHostname(_ name: String, tag: String?) -> String {
        guard let tag, !tag.isEmpty else { return tailnetHostname(name) }
        var label = String(tailnetHostname(name).prefix(62 - tag.count))
        while label.hasSuffix("-") { label.removeLast() }
        return label + "-" + tag
    }

    nonisolated static func tailnetHostname(_ name: String) -> String {
        var label = ""
        for scalar in name.lowercased().unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                label.unicodeScalars.append(scalar)
            } else if !label.isEmpty, !label.hasSuffix("-") {
                label.append("-")
            }
        }
        while label.hasSuffix("-") { label.removeLast() }
        label = String(label.prefix(63))
        while label.hasSuffix("-") { label.removeLast() }
        return label.isEmpty ? "meowdisplay" : label
    }

    /// An error for the person, without anything that could carry a login URL.
    nonisolated static func describe(_ error: Error) -> String {
        if let failure = error as? LibTailscaleNode.Failure { return failure.description }
        return "\(type(of: error))"
    }

    /// The production node: MeowTailnet.framework from this app's bundle, Tailscale's own control
    /// server, state in the app's container.
    nonisolated static func libraryNode(hostname: String) -> Result<any TailnetNode, TailnetLibrary.Unavailable> {
        TailnetLibrary.load().flatMap { api in
            do {
                let directory = try TailnetStateDirectory.standard()
                return .success(LibTailscaleNode(configuration: .init(stateDirectory: directory, hostname: hostname,
                                                                      controlURL: nil),
                                                 api: api))
            } catch {
                return .failure(.loadFailed("no state directory"))
            }
        }
    }
}

/// What the network paths read from any thread: whether the node is running, its peers, and the
/// bridge for the current run.
private final class Routing: @unchecked Sendable {
    private let lock = NSLock()
    private var node: (any TailnetNode)?
    private var status = TailnetStatus(state: .stopped)
    private var currentBridge: TailnetLoopbackBridge?
    private var pendingDials = 0

    var bridge: TailnetLoopbackBridge? {
        get { lock.withLock { currentBridge } }
        set { lock.withLock { currentBridge = newValue } }
    }

    func update(node: (any TailnetNode)?, status: TailnetStatus) {
        lock.withLock {
            self.node = node
            self.status = status
        }
    }

    func routes(host: String) -> Bool { route(to: host) != nil }

    /// One key per tailnet device for the bridge's per-peer bound: its lowest address.
    func peerKey(for address: String) -> String? {
        lock.withLock { status.peer(for: address)?.addresses.map { $0.lowercased() }.min() }
    }

    func beginDial() -> Bool {
        lock.withLock {
            guard pendingDials < IntegratedTailnet.maxPendingDials else { return false }
            pendingDials += 1
            return true
        }
    }

    func endDial() { lock.withLock { pendingDials -= 1 } }

    var runningStatus: TailnetStatus? {
        lock.withLock {
            guard node != nil, currentBridge != nil, case .running = status.state else { return nil }
            return status
        }
    }

    var addresses: [String] {
        lock.withLock {
            guard node != nil, currentBridge != nil, case .running(let addresses) = status.state else { return [] }
            return addresses
        }
    }

    func route(to host: String) -> (any TailnetNode, TailnetLoopbackBridge)? {
        lock.withLock {
            guard let node, let currentBridge, case .running = status.state, status.peer(for: host) != nil else {
                return nil
            }
            return (node, currentBridge)
        }
    }
}
