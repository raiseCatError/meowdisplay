// How MeowDisplay's own connections use the integrated Tailscale node (ADR-003).
//
// A dial to a host the running node lists as a peer goes through the node; everything else (LAN,
// AWDL, USB, a Tailscale app's VPN, the internet) is dialed exactly as before. Connections the node
// relays arrive on 127.0.0.1, so wherever the app reads a connection's source or classifies its
// route it asks here first: a loopback source the node's bridge made stands for its tailnet peer
// (a Remote route over a tunnel), and a loopback source it didn't make is never dialed back.

import Foundation
import Network

enum TailnetRoute {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var installed: IntegratedTailnet?   // guarded by `lock`

    /// The app's integrated node, or nil (the option exists only where the app installs one).
    static var current: IntegratedTailnet? {
        lock.lock()
        defer { lock.unlock() }
        return installed
    }

    static func install(_ tailnet: IntegratedTailnet?) {
        lock.lock()
        installed = tailnet
        lock.unlock()
    }

    /// Whether a dial to `endpoint` goes through the integrated node: a host:port whose host the
    /// running node lists as a peer.
    static func routes(_ endpoint: NWEndpoint, through tailnet: IntegratedTailnet? = current) -> Bool {
        guard let tailnet, let host = host(of: endpoint) else { return false }
        return tailnet.routes(host: host)
    }

    /// The tailnet address behind a connection the app accepted on `local` from `remote`: only for
    /// a connection the node's bridge made, which comes from 127.0.0.1 (never ::1) and is matched by
    /// both ports.
    static func tailnetPeer(behind remote: NWEndpoint?, local: NWEndpoint?,
                            in tailnet: IntegratedTailnet? = current) -> String? {
        guard let tailnet, let host = host(of: remote), isBridgeSource(host),
              let appPort = port(of: local), let sourcePort = port(of: remote) else { return nil }
        return tailnet.tailnetPeer(forLoopbackSourcePort: sourcePort, appPort: appPort)
    }

    /// The bridge connects from 127.0.0.1; a dual-stack listener may show it IPv4-mapped.
    private static func isBridgeSource(_ host: String) -> Bool {
        let host = host.lowercased()
        return host == "127.0.0.1" || host == "::ffff:127.0.0.1"
    }

    /// The address to dial back after an authenticated knock arrived from `observed`. A knock the
    /// node relayed names its tailnet peer (`relayedFrom`); any other loopback source gives no
    /// address at all, so 127.0.0.1 is never dialed back.
    static func dialBackHost(observed: NWEndpoint?, relayedFrom: String?) -> String? {
        guard let host = host(of: observed) else { return nil }
        guard TailnetLoopbackBridge.isLoopback(host) else { return host }
        return relayedFrom
    }

    /// A relayed connection's path is the loopback hop to the bridge. What carries it is the
    /// tailnet: a tunnel whose underlay (Wi-Fi, cellular) this side can't see.
    static func relayedPathFlags(_ flags: NetworkCost.PathFlags) -> NetworkCost.PathFlags {
        var relayed = flags
        relayed.usesLoopback = false
        relayed.usesWired = false
        relayed.isTunnel = true
        relayed.isExpensive = false
        relayed.isConstrained = false
        return relayed
    }

    static func host(of endpoint: NWEndpoint?) -> String? {
        guard case .hostPort(let host, _)? = endpoint else { return nil }
        switch host {
        case .ipv4(let address): return "\(address)".split(separator: "%").first.map(String.init)
        case .ipv6(let address): return "\(address)".split(separator: "%").first.map(String.init)
        case .name(let name, _): return name
        @unknown default: return nil
        }
    }

    static func port(of endpoint: NWEndpoint?) -> UInt16? {
        guard case .hostPort(_, let port)? = endpoint else { return nil }
        return port.rawValue
    }

    /// Where to point an outbound NWConnection for `endpoint`: `endpoint` itself when no node was
    /// chosen (`tailnet` nil), otherwise the one-shot loopback port the node's bridge opened to it.
    /// Once the node was chosen (`routes`), this never falls back to another path: a node that no
    /// longer routes the host (stopped, signed out, peer gone) fails the dial.
    static func resolve(_ endpoint: NWEndpoint, through tailnet: IntegratedTailnet?) async throws -> NWEndpoint {
        guard let tailnet else { return endpoint }
        guard let host = host(of: endpoint), let port = port(of: endpoint) else { throw TailnetRelayError.noConnection }
        let loopbackPort = try await tailnet.dial(host: host, port: port)
        guard let bridgePort = NWEndpoint.Port(rawValue: loopbackPort) else { throw TailnetRelayError.noConnection }
        return .hostPort(host: "127.0.0.1", port: bridgePort)
    }
}

/// An outbound connection that may first need a dial through the integrated node: made at once
/// for any other host, as before. Cancelling before it is made means it is never made.
@MainActor
final class TailnetConnectionSlot {
    private(set) var connection: NWConnection?
    private let endpoint: NWEndpoint
    private let parameters: NWParameters
    private let tailnet: IntegratedTailnet?
    private var cancelled = false

    init(to endpoint: NWEndpoint, using parameters: NWParameters, tailnet: IntegratedTailnet? = TailnetRoute.current) {
        self.endpoint = endpoint
        self.parameters = parameters
        var node = tailnet.flatMap { TailnetRoute.routes(endpoint, through: $0) ? $0 : nil }
        #if DEBUG
        if RouteTestPolicy.current.forbidsTailnetNode { node = nil }   // a test policy's own path
        #endif
        self.tailnet = node
        if self.tailnet == nil { connection = NWConnection(to: endpoint, using: parameters) }
    }

    /// Whether the connection goes through the integrated node.
    var throughTailnet: Bool { tailnet != nil }

    func resolve() async throws -> NWConnection {
        if let connection { return connection }
        let target = try await TailnetRoute.resolve(endpoint, through: tailnet)
        guard !cancelled else { throw CancellationError() }
        let made = NWConnection(to: target, using: parameters)
        connection = made
        return made
    }

    func cancel() {
        cancelled = true
        connection?.cancel()
    }
}

/// MeowDisplay's own listeners for the ports the integrated node offers (ADR-003). A connection
/// through the node is handed to 127.0.0.1:port only while one of them holds that port, so nothing
/// else that might bind the port while MeowDisplay's listener is down (the display role off, Pair
/// over Remote closed) is ever reachable from the tailnet.
enum TailnetServing {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var owners: [UInt16: ObjectIdentifier] = [:]   // guarded by `lock`

    /// From a listener's state handler: ready serves `port`, failed or cancelled stops.
    static func update(_ listener: ObjectIdentifier, port: UInt16, state: NWListener.State) {
        switch state {
        case .ready: listening(listener, on: port)
        case .failed, .cancelled: stopped(listener, on: port)
        default: break
        }
    }

    static func listening(_ listener: ObjectIdentifier, on port: UInt16) {
        lock.lock()
        owners[port] = listener
        lock.unlock()
    }

    /// Only the listener that serves `port` now can stop it (a replaced one's late cancel can't).
    static func stopped(_ listener: ObjectIdentifier, on port: UInt16) {
        lock.lock()
        if owners[port] == listener { owners[port] = nil }
        lock.unlock()
    }

    @Sendable static func isServing(_ port: UInt16) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return owners[port] != nil
    }
}
