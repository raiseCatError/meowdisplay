// The boundary between MeowDisplay and an embedded, userspace Tailscale node (ADR-001, ADR-002).
//
// Nothing here starts a node, opens a socket or touches the network: the option is off by
// default, and only `LibTailscaleNode` (loaded through `TailnetLibrary` once the person turns the
// option on) talks to Tailscale. A tailnet is a route, never a trust mode. A connection that arrives through the node
// gets the same knock, mutual-TLS pin check, pairing and input authorization as one from the LAN;
// being in the same tailnet grants nothing.

import Foundation

/// What an embedded node is doing.
enum TailnetNodeState: Equatable, Sendable {
    case stopped
    case starting
    /// Tailscale's own login page for this node. Opened only when the person taps to sign in, and
    /// never logged: until it is finished, the URL can enroll the node.
    case needsLogin(URL)
    /// Signed in, but the tailnet's admin must approve this device before it can connect
    /// (device approval is on for the tailnet). Nothing for the app to do but wait.
    case needsApproval
    /// Signed in and connected. The node's own tailnet addresses (100.x, fd7a:…).
    case running(addresses: [String])
    case failed(String)
}

/// Another device in the tailnet, as the node's status reports it. Used to list candidates and to
/// decide whether a host is reachable through the node; never to decide trust.
struct TailnetPeer: Equatable, Sendable {
    /// The device's name in the tailnet (Tailscale's HostName).
    var name: String
    /// Its tailnet addresses (100.x, fd7a:…).
    var addresses: [String]
    /// The MagicDNS name, without the trailing dot, if the tailnet has MagicDNS.
    var dnsName: String?
    var online: Bool
    var nodeID: String? = nil
}

/// A node's state and the peers it can see.
/// Who the running node is signed in as. Shown masked by default and never logged or stored.
struct TailnetAccount: Equatable, Sendable {
    /// Tailscale's login name: usually an email address, or `name@github` and the like.
    var loginName: String
    /// The tailnet's name, which for a personal tailnet is itself an email address.
    var tailnetName: String?

    /// `j•••@g•••.com`: the first character of each part and the last domain label; a domain
    /// without a dot (`github`) is kept. Anything else keeps its first character only.
    static func masked(_ text: String) -> String {
        let dots = "•••"
        func first(_ part: Substring) -> String { part.first.map { String($0) + dots } ?? dots }
        guard let at = text.lastIndex(of: "@") else { return first(Substring(text)) }
        let local = text[..<at], domain = text[text.index(after: at)...]
        guard let dot = domain.lastIndex(of: ".") else { return first(local) + "@" + domain }
        return first(local) + "@" + first(domain[..<dot]) + domain[dot...]
    }
}

struct TailnetStatus: Equatable, Sendable {
    var state: TailnetNodeState
    var peers: [TailnetPeer] = []
    /// While running: the signed-in account, when the node reports it.
    var account: TailnetAccount?

    var ownNodeID: String? = nil

    /// Resolve a hint learned over an admitted session against this node's current network map.
    /// Older peers report only addresses. A known ID must never fall back to a reassigned IP.
    func reportedNodeHost(id: String?, addresses: [String]) -> String? {
        guard case .running = state else { return nil }
        let peer: TailnetPeer?
        if let id {
            peer = peers.first { $0.nodeID == id }
        } else {
            peer = addresses.lazy.compactMap { self.peer(for: $0) }.first
        }
        // A signed-out or recreated node can linger in the map. It must not hide an
        // online replacement from discovery or take precedence over a manual route.
        guard let peer, peer.online else { return nil }
        let allowed = TailnetEndpointFilter.filter(names: [], addresses: peer.addresses).addresses
        return allowed.first { !$0.contains(":") } ?? allowed.first
    }

    /// Whether `host` (an address or MagicDNS name) is a peer this node can reach.
    func peer(for host: String) -> TailnetPeer? {
        let wanted = Self.normalized(host)
        return peers.first { peer in
            peer.addresses.contains { Self.normalized($0) == wanted }
                || peer.dnsName.map { Self.normalized($0) == wanted } == true
        }
    }

    private static func normalized(_ host: String) -> String {
        var text = host.lowercased()
        if text.hasPrefix("["), text.hasSuffix("]") { text = String(text.dropFirst().dropLast()) }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}

/// One TCP connection through the node, as a file descriptor the holder must close exactly once
/// (or hand to `TailnetLoopbackBridge`, which then owns it).
struct TailnetConnection: Sendable {
    let fileDescriptor: Int32
    /// For an accepted connection, the peer's tailnet IP address, as the node saw it.
    let remoteAddress: String?
}

protocol TailnetListening: Sendable {
    /// The next connection from the tailnet; throws once the listener is closed.
    func accept() async throws -> TailnetConnection
    func close()
}

/// An embedded Tailscale node. `LibTailscaleNode` in production; a socketpair fake in tests.
protocol TailnetNode: AnyObject, Sendable {
    /// Starts the node from its saved state. Returns once it is running or needs a login; never
    /// waits for the person to sign in (see `state()`).
    func start() async throws
    func status() async -> TailnetStatus
    func dial(host: String, port: UInt16) async throws -> TailnetConnection
    func listen(port: UInt16) async throws -> any TailnetListening
    /// Stops the node and keeps its saved state, so the next `start()` reconnects without a login.
    func close() async
    /// Stops the node and deletes its saved state (its node key): the next start needs a login.
    func logout() async throws
}

extension TailnetNode {
    func state() async -> TailnetNodeState { await status().state }
}

/// Where a node keeps its state. Its `tailscaled.state` holds the node's private key, so the
/// directory is private to the app, protected at rest where the platform offers it, and never
/// backed up (a restored backup must not clone a node onto another device).
struct TailnetStateDirectory: Sendable {
    let url: URL

    /// `<Application Support>/MeowDisplay/Tailnet/<name>`.
    static func standard(name: String = defaultName()) throws -> TailnetStateDirectory {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        return TailnetStateDirectory(url: base.appendingPathComponent("MeowDisplay/Tailnet", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true))
    }

    /// One node per app. On iOS, Application Support is already the app's own container. The Mac
    /// apps aren't sandboxed, so MeowDisplay, MeowDisplay Receiver and their Dev builds all see the
    /// same Application Support, and they may run at once (`ReceiverOwnershipLock`). Sharing one
    /// directory, two of them ran one node key at once, each renamed the other's node (the Mac's
    /// key tag left its name, so paired devices lost it), and one's sign-out erased the other's.
    static func defaultName(bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> String {
        #if os(macOS)
        guard let bundleIdentifier, !bundleIdentifier.isEmpty, !bundleIdentifier.hasPrefix("."),
              bundleIdentifier.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
        else { return "node" }
        return bundleIdentifier
        #else
        return "node"
        #endif
    }

    /// Creates the directory if needed and (re)applies its protection.
    func prepare() throws {
        let fileManager = FileManager.default
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        // Readable after the first unlock, so the node can reconnect in the background.
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true, attributes: attributes)
        try fileManager.setAttributes(attributes, ofItemAtPath: url.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try mutable.setResourceValues(values)
    }

    /// Deletes everything the node saved. Missing is fine: logging out twice is not an error.
    func erase() throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
        }
    }
}
