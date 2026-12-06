// The boundary between MeowDisplay and an embedded, userspace Tailscale node (ADR-001, ADR-002).
//
// Nothing here starts a node, opens a socket or touches the network: the option is off by
// default, and only `LibTailscaleNode` (scripts/tailscale/, not linked into the apps yet) talks to
// Tailscale. A tailnet is a route, never a trust mode. A connection that arrives through the node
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
    /// Signed in and connected. The node's own tailnet addresses (100.x, fd7a:…).
    case running(addresses: [String])
    case failed(String)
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
    func state() async -> TailnetNodeState
    func dial(host: String, port: UInt16) async throws -> TailnetConnection
    func listen(port: UInt16) async throws -> any TailnetListening
    /// Stops the node and keeps its saved state, so the next `start()` reconnects without a login.
    func close() async
    /// Stops the node and deletes its saved state (its node key): the next start needs a login.
    func logout() async throws
}

/// Where a node keeps its state. Its `tailscaled.state` holds the node's private key, so the
/// directory is private to the app, protected at rest where the platform offers it, and never
/// backed up (a restored backup must not clone a node onto another device).
struct TailnetStateDirectory: Sendable {
    let url: URL

    /// `<Application Support>/MeowDisplay/Tailnet/<name>` in the app's own container.
    static func standard(name: String = "node") throws -> TailnetStateDirectory {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        return TailnetStateDirectory(url: base.appendingPathComponent("MeowDisplay/Tailnet", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true))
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
