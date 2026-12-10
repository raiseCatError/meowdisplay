#if DEBUG
import Foundation
import Network

/// Debug builds only: the route a test (or a developer) requires MeowDisplay's own sessions to use,
/// so a phone that stays on Wi-Fi for Xcode can still be tested over a genuine remote path. It is
/// never persisted: it comes from the launch environment (`MEOW_ROUTE_POLICY`, set by a UI test or
/// the device QA harness) or from Settings ▸ Developer for the life of the process, and a relaunch
/// is Automatic again. It only refuses routes; it never grants trust, and pinned TLS still decides
/// who a peer is.
///
/// Both ends enforce it on the real path, not on a label: the Mac before every dial and again on
/// the path a session lands on, the receiver before it adopts an inbound connection (which would
/// replace the current session) and again on the connection's live path.
enum RouteTestPolicy: String, CaseIterable, Identifiable, Sendable {
    case automatic
    /// LAN or AWDL. No USB, no remote path.
    case local
    /// Any Tailscale path: through the integrated node or a Tailscale app's tunnel.
    case remote
    /// Only through the app's integrated Tailscale node.
    case builtInTailscale = "builtin"
    /// Only through a Tailscale app's tunnel (never the integrated node).
    case externalTailscale = "external"

    static let environmentKey = "MEOW_ROUTE_POLICY"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .local: return "Local Network"
        case .remote: return "Remote (Any Tailscale)"
        case .builtInTailscale: return "Built-In Tailscale"
        case .externalTailscale: return "Tailscale App"
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored: RouteTestPolicy =
        RouteTestPolicy(environment: ProcessInfo.processInfo.environment)

    /// The policy in force now. Safe from any queue.
    static var current: RouteTestPolicy {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set {
            lock.lock(); let old = stored; stored = newValue; lock.unlock()
            if old != newValue { Log.info("routePolicy: requested=\(newValue.rawValue) (was \(old.rawValue))") }
        }
    }

    /// The route the receiver last saw a connection's live path take (Settings ▸ Developer shows
    /// it beside the requested policy).
    struct Observation: Equatable, Sendable {
        var route: ConnectionRoute
        var throughTailnetNode: Bool

        var label: String {
            switch (route, throughTailnetNode) {
            case (.remote, true): return "Remote, Built-In Tailscale"
            case (.remote, false): return "Remote, Tailscale App or VPN"
            default: return route.rawValue
            }
        }
    }

    nonisolated(unsafe) private static var observed: Observation?

    static var lastObserved: Observation? {
        lock.lock(); defer { lock.unlock() }; return observed
    }

    static func observe(_ route: ConnectionRoute, throughTailnetNode: Bool) {
        lock.lock(); observed = Observation(route: route, throughTailnetNode: throughTailnetNode); lock.unlock()
    }

    /// From the launch environment; anything unknown is Automatic.
    init(environment: [String: String]) {
        self = environment[Self.environmentKey].flatMap { RouteTestPolicy(rawValue: $0.lowercased()) } ?? .automatic
    }

    /// Whether a connection on `route` (through the integrated node or not) may carry a session.
    func allows(_ route: ConnectionRoute, throughTailnetNode: Bool) -> Bool {
        switch self {
        case .automatic: return true
        case .local: return route == .lan || route == .awdl
        case .remote: return route == .remote
        case .builtInTailscale: return route == .remote && throughTailnetNode
        case .externalTailscale: return route == .remote && !throughTailnetNode
        }
    }

    /// True when the Mac must not hand a dial to the integrated node even if the node routes it.
    var forbidsTailnetNode: Bool { self == .externalTailscale || self == .local }

    /// Whether the receiver should advertise itself on the local network (Bonjour, which also
    /// carries AWDL). A remote-only policy stops advertising so the Mac never finds a LAN route.
    var advertisesLocally: Bool {
        switch self {
        case .automatic, .local: return true
        case .remote, .builtInTailscale, .externalTailscale: return false
        }
    }

    /// The Mac's dial check, made immediately before a network dial. `host` is the literal host
    /// being dialed (nil for a Bonjour service), `throughTailnetNode` whether the integrated node
    /// carries it. A Remote policy accepts only a Tailscale address or the node, so a saved LAN
    /// hint or a Bonjour result can never stand in for the remote path.
    func allowsDial(host: String?, throughTailnetNode: Bool) -> Bool {
        if throughTailnetNode { return allows(.remote, throughTailnetNode: true) }
        guard let host else { return self == .automatic || self == .local }   // Bonjour: LAN/AWDL
        if ConnectionRoute.isTailscaleAddress(host) { return allows(.remote, throughTailnetNode: false) }
        return self == .automatic || self == .local
    }

    /// The receiver's check on an inbound connection before it is adopted, from its remote
    /// endpoint alone (the live path isn't known yet). A loopback source the integrated node's
    /// bridge made is that node's tailnet peer; any other loopback source is USB.
    static func inboundRoute(remote: NWEndpoint, listenerPort: UInt16) -> (route: ConnectionRoute, throughTailnetNode: Bool) {
        let local = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: listenerPort) ?? .any)
        if TailnetRoute.tailnetPeer(behind: remote, local: local) != nil { return (.remote, true) }
        let description = String(describing: remote)
        guard let host = TailnetRoute.host(of: remote) else { return (.lan, false) }
        if TailnetLoopbackBridge.isLoopback(host) { return (.usb, false) }
        if ConnectionRoute.isTailscaleAddress(host) { return (.remote, false) }
        let lowered = description.lowercased()
        if lowered.contains("%awdl") || lowered.contains("%llw") { return (.awdl, false) }
        return (.lan, false)
    }

    /// The same check for an inbound QUIC connection group, before it is adopted. Its remote end is
    /// the group's only member; a group whose remote end is unknown is refused under any policy but
    /// automatic.
    static func admitsInbound(group: NWConnectionGroup, listenerPort: UInt16) -> Bool {
        let policy = current
        guard policy != .automatic else { return true }
        guard let remote = (group.descriptor as? NWMultiplexGroup)?.members.first else {
            Log.info("routePolicy: REFUSED inbound QUIC with no remote end requested=\(policy.rawValue)")
            return false
        }
        return admitsInbound(remote: remote, listenerPort: listenerPort)
    }

    /// Logs and answers whether an inbound connection may be adopted under the current policy.
    static func admitsInbound(remote: NWEndpoint, listenerPort: UInt16) -> Bool {
        let policy = current
        guard policy != .automatic else { return true }
        let (route, node) = inboundRoute(remote: remote, listenerPort: listenerPort)
        let allowed = policy.allows(route, throughTailnetNode: node)
        if !allowed {
            Log.info("routePolicy: REFUSED inbound route=\(route.rawValue) node=\(node) requested=\(policy.rawValue)")
        }
        return allowed
    }
}
#endif
