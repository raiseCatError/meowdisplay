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

    /// The tailnet address behind a connection whose remote end is `remote`: only for a loopback
    /// source the node's bridge made.
    static func tailnetPeer(behind remote: NWEndpoint?, in tailnet: IntegratedTailnet? = current) -> String? {
        guard let tailnet, let host = host(of: remote), TailnetLoopbackBridge.isLoopback(host),
              let port = port(of: remote) else { return nil }
        return tailnet.tailnetPeer(forLoopbackSourcePort: port)
    }

    /// The address to dial back after an authenticated knock arrived from `observed`. A knock the
    /// node relayed names its tailnet peer; any other loopback source gives no address at all, so
    /// 127.0.0.1 is never dialed back.
    static func dialBackHost(observed: NWEndpoint?, tailnetPeer: (NWEndpoint?) -> String? = { tailnetPeer(behind: $0) })
        -> String? {
        guard let host = host(of: observed) else { return nil }
        guard TailnetLoopbackBridge.isLoopback(host) else { return host }
        return tailnetPeer(observed)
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

    /// Where to point an outbound NWConnection for `endpoint`: `endpoint` itself, or, for a tailnet
    /// peer of the running node, the one-shot loopback port the node's bridge opened to it.
    static func resolve(_ endpoint: NWEndpoint, through tailnet: IntegratedTailnet?) async throws -> NWEndpoint {
        guard let tailnet, routes(endpoint, through: tailnet), let host = host(of: endpoint),
              let port = port(of: endpoint) else { return endpoint }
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
        self.tailnet = tailnet.flatMap { TailnetRoute.routes(endpoint, through: $0) ? $0 : nil }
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
