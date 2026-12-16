// Joins connections from an embedded Tailscale node (plain file descriptors) to the app's existing
// Network.framework paths over 127.0.0.1, so TLS, pinning and the MEOW protocol run unchanged on
// top. Same shape as `USBTLSBridge`: no cryptography and no protocol awareness here, only opaque
// bytes (TLS ciphertext) in both directions. See ADR-002.
//
// - Inbound: a tailnet peer connects to the node's listener; `deliverInbound` connects to the
//   app's own listener on 127.0.0.1 and relays. The app then sees 127.0.0.1 as the source, so the
//   bridge records which tailnet peer is behind each loopback connection (`tailnetPeer(...)`).
//   A loopback source the bridge does not know is never a peer: 127.0.0.1 is never dialed back.
// - Outbound: the node dials a tailnet peer; `exposeOutbound` returns a one-shot 127.0.0.1 port for
//   the app's NWConnection to dial. As with the USB bridge, a local process that connects first only
//   gets itself relayed into a TLS handshake it cannot complete.
//
// The bridge holds at most `maxRelays` connections, and at most `maxInboundPerPeer` inbound ones
// from any one tailnet address; past either, new ones are refused, so one tailnet peer can't take
// every slot and peers together can't exhaust threads or descriptors. The app's own admission
// (pinned TLS, pairing, input grants) still decides everything after that.

import Foundation

enum TailnetRelayError: Error, Equatable {
    case tooManyConnections
    case tooManyFromPeer
    case socket(String, Int32)
    case noConnection
    case closed
    /// MeowDisplay's own listener for that port isn't up: the connection is not handed to whatever
    /// else might hold the port.
    case notListening
}

/// Relays bytes between two file descriptors until either side ends, then closes both. Each
/// direction runs on its own thread with blocking I/O; descriptors are closed only after both
/// threads are done, so a closed number is never reused while a thread still holds it.
final class TailnetFDRelay: @unchecked Sendable {
    private let a: Int32
    private let b: Int32
    private let onEnding: @Sendable () -> Void
    private let beforeClose: @Sendable () -> Void
    private let afterClose: @Sendable () -> Void
    private let lock = NSLock()
    private var shutDown = false
    private var finished = 0
    private let unprotected: Bool

    /// `onEnding` runs once, under the relay's lock, before either descriptor is shut down: neither
    /// side can see the end before it returns. Records keyed by the connection (a loopback source
    /// port) go there. When both directions have ended: `beforeClose`, then both descriptors are
    /// closed, then `afterClose`. A slot held for the relay is freed in `afterClose`, so the bound
    /// always covers open descriptors. `onEnding` must not call back into the relay.
    init(_ a: Int32, _ b: Int32, onEnding: @escaping @Sendable () -> Void = {},
         beforeClose: @escaping @Sendable () -> Void = {},
         afterClose: @escaping @Sendable () -> Void = {}) {
        self.a = a
        self.b = b
        self.onEnding = onEnding
        self.beforeClose = beforeClose
        self.afterClose = afterClose
        var failed = false
        for fd in [a, b] {
            var on: Int32 = 1
            // A write to a peer that has gone must fail with EPIPE, not kill the app.
            failed = failed || setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) != 0
        }
        unprotected = failed
    }

    func start() {
        // Without SO_NOSIGPIPE a write could kill the app: relay nothing, end at once.
        if unprotected { cancel() }
        for (source, destination) in [(a, b), (b, a)] {
            let thread = Thread { [self] in
                #if DEBUG
                // Device QA only (`MEOW_QA_SHAPE`): `a` is the node's side, `b` the app's, so b → a
                // carries what this device sends.
                if let shape = QAShapeConfig.fromEnvironment {
                    QAShapedPipe(config: shape, outgoing: source == b).run(source: source, destination: destination)
                } else {
                    pump(from: source, to: destination)
                }
                #else
                pump(from: source, to: destination)
                #endif
                end()
            }
            thread.name = "TailnetFDRelay"
            thread.start()
        }
    }

    /// Ends the relay from outside; the threads finish and close both descriptors.
    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        shutDownLocked()
    }

    private func pump(from source: Int32, to destination: Int32) {
        // 64 KiB, as the USB bridge: room for a video chunk without queueing much ciphertext.
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(source, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return }
            var sent = 0
            while sent < count {
                let written = buffer.withUnsafeBytes { write(destination, $0.baseAddress! + sent, count - sent) }
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { return }
                sent += written
            }
        }
    }

    private func end() {
        lock.lock()
        shutDownLocked()
        finished += 1
        let last = finished == 2
        lock.unlock()
        guard last else { return }
        beforeClose()
        close(a)
        close(b)
        afterClose()
    }

    /// Wakes both threads (a blocked read returns 0) without freeing the descriptor numbers.
    private func shutDownLocked() {
        guard !shutDown else { return }
        shutDown = true
        onEnding()
        shutdown(a, SHUT_RDWR)
        shutdown(b, SHUT_RDWR)
    }
}

final class TailnetLoopbackBridge: @unchecked Sendable {
    let maxRelays: Int
    let maxInboundPerPeer: Int
    private let lock = NSLock()
    private var relays: [ObjectIdentifier: TailnetFDRelay] = [:]
    private var reserved = 0
    /// Each inbound relay's connection to the app (its 127.0.0.1 source port and the app's port) →
    /// the tailnet peer, with a token so a relay that ends removes only its own entry (the port may
    /// be reused at once). Both ports: another local connection may use the same source port to a
    /// different app port at the same time.
    private var peers: [LoopbackPair: (address: String, token: UUID)] = [:]
    /// Inbound relays (and reservations) per tailnet peer (see `deliverInbound`'s `peerKey`).
    private var inboundPerPeer: [String: Int] = [:]
    private var closed = false
    private let accepting: @Sendable (UInt16) -> Bool

    private struct LoopbackPair: Hashable {
        let source: UInt16
        let app: UInt16
    }

    /// `accepting(port)` says whether the app's own listener holds 127.0.0.1:`port` now; a
    /// connection for a port it doesn't is refused (ADR-003).
    init(maxRelays: Int = 16, maxInboundPerPeer: Int = 4,
         accepting: @escaping @Sendable (UInt16) -> Bool = { _ in true }) {
        self.maxRelays = maxRelays
        self.maxInboundPerPeer = maxInboundPerPeer
        self.accepting = accepting
    }

    var relayCount: Int { synced { relays.count } }

    /// Hands a connection that arrived through the node to the app's listener on 127.0.0.1:`port`.
    /// The bridge owns `connection` from here on, also when this throws. `peerKey` names the tailnet
    /// device for the per-peer bound (one key for all its addresses); the address itself by default.
    func deliverInbound(_ connection: TailnetConnection, toLoopbackPort port: UInt16, peerKey: String? = nil) throws {
        // A loopback "peer" would make the app dial itself back: never accepted as a tailnet source.
        guard let remote = connection.remoteAddress, !remote.isEmpty, !Self.isLoopback(remote) else {
            Darwin.close(connection.fileDescriptor)
            throw TailnetRelayError.noConnection
        }
        guard accepting(port) else {
            Darwin.close(connection.fileDescriptor)
            throw TailnetRelayError.notListening
        }
        let limitKey = peerKey ?? remote
        try reserve(closingOnFailure: connection.fileDescriptor, inboundFrom: limitKey)
        let local: Int32
        let sourcePort: UInt16
        do {
            (local, sourcePort) = try Self.connectLoopback(port: port)
        } catch {
            unreserve(inboundFrom: limitKey)
            Darwin.close(connection.fileDescriptor)
            throw error
        }
        // Recorded before the relay starts, so no byte reaches the app before its source is known.
        let token = UUID()
        let pair = LoopbackPair(source: sourcePort, app: port)
        synced { peers[pair] = (remote, token) }
        // The record goes before either side can see the end; the peer's slot is freed when both
        // directions have ended.
        startRelay(connection.fileDescriptor, local, onEnding: { [weak self] in
            self?.synced { if self?.peers[pair]?.token == token { self?.peers[pair] = nil } }
        }, onClosed: { [weak self] in
            self?.synced { self?.releasePeerSlot(limitKey) }
        })
    }

    /// Exposes a connection the node dialed as a one-shot listener on 127.0.0.1; returns its port.
    /// The first connection to it is relayed and the listener closes. Nothing connecting within
    /// `acceptTimeout` closes everything. The bridge owns `connection` from here on.
    func exposeOutbound(_ connection: TailnetConnection, acceptTimeout: TimeInterval = 10) throws -> UInt16 {
        try reserve(closingOnFailure: connection.fileDescriptor)
        let listener: Int32
        let port: UInt16
        do {
            (listener, port) = try Self.listenLoopback()
        } catch {
            unreserve()
            Darwin.close(connection.fileDescriptor)
            throw error
        }
        let deadline = Date().addingTimeInterval(max(0, acceptTimeout))
        let thread = Thread { [self] in
            // Short polls, so `closeAll()` also ends a port nobody has connected to yet.
            var ready: Int32 = 0
            while ready == 0, !synced({ closed }), Date() < deadline {
                var poller = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
                ready = poll(&poller, 1, 100)
                if ready < 0, errno == EINTR { ready = 0 }
            }
            let accepted = ready > 0 && !synced({ closed }) ? accept(listener, nil, nil) : -1
            Darwin.close(listener)
            guard accepted >= 0 else {
                Darwin.close(connection.fileDescriptor)
                unreserve()
                return
            }
            startRelay(connection.fileDescriptor, accepted) {}
        }
        thread.name = "TailnetLoopbackBridge.accept"
        thread.start()
        return port
    }

    /// The tailnet peer behind a connection the app accepted on `appPort` from 127.0.0.1:`port`, or
    /// nil when the bridge did not make that connection. Never a loopback address: callers must not
    /// dial back a loopback source. Look it up while that connection is open (when it is accepted):
    /// the record ends with the relay, before either side sees the end and so before its port can
    /// be reused.
    func tailnetPeer(forLoopbackSourcePort port: UInt16, appPort: UInt16) -> String? {
        synced { peers[LoopbackPair(source: port, app: appPort)]?.address }
    }

    /// Ends every relay; later deliveries are refused.
    func closeAll() {
        let current = synced { () -> [TailnetFDRelay] in
            closed = true
            return Array(relays.values)
        }
        current.forEach { $0.cancel() }
    }

    // MARK: -

    /// `NSLock.withLock` needs macOS 13; the Mac Receiver supports macOS 12.
    private func synced<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func reserve(closingOnFailure fd: Int32, inboundFrom peer: String? = nil) throws {
        let error: TailnetRelayError? = synced {
            if closed { return .closed }
            if relays.count + reserved >= maxRelays { return .tooManyConnections }
            if let peer {
                if inboundPerPeer[peer, default: 0] >= maxInboundPerPeer { return .tooManyFromPeer }
                inboundPerPeer[peer, default: 0] += 1
            }
            reserved += 1
            return nil
        }
        if let error {
            Darwin.close(fd)
            throw error
        }
    }

    private func unreserve(inboundFrom peer: String? = nil) {
        synced {
            reserved -= 1
            if let peer { releasePeerSlot(peer) }
        }
    }

    /// Under `lock`.
    private func releasePeerSlot(_ peer: String) {
        let count = inboundPerPeer[peer, default: 0] - 1
        inboundPerPeer[peer] = count > 0 ? count : nil
    }

    /// Inbound relays now open from `peer` (its key; tests and diagnostics).
    func inboundCount(from peer: String) -> Int { synced { inboundPerPeer[peer, default: 0] } }

    private func startRelay(_ a: Int32, _ b: Int32, onEnding: @escaping @Sendable () -> Void = {},
                            onClosed: @escaping @Sendable () -> Void) {
        let box = RelayBox()
        let relay = TailnetFDRelay(a, b, onEnding: onEnding, beforeClose: onClosed) { [weak self] in
            if let id = box.id { self?.synced { _ = self?.relays.removeValue(forKey: id) } }
        }
        let id = ObjectIdentifier(relay)
        box.id = id
        let cancelNow = synced { () -> Bool in
            reserved -= 1
            relays[id] = relay
            return closed
        }
        relay.start()
        if cancelNow { relay.cancel() }
    }

    private final class RelayBox: @unchecked Sendable {
        var id: ObjectIdentifier?
    }

    static func isLoopback(_ address: String) -> Bool {
        let host = address.lowercased()
        return host.hasPrefix("127.") || host == "::1" || host == "localhost" || host.hasPrefix("::ffff:127.")
    }

    private static func loopbackAddress(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return address
    }

    private static func localPort(_ fd: Int32) throws -> UInt16 {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard result == 0 else { throw TailnetRelayError.socket("getsockname", errno) }
        return UInt16(bigEndian: address.sin_port)
    }

    private static func connectLoopback(port: UInt16) throws -> (Int32, UInt16) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TailnetRelayError.socket("socket", errno) }
        var address = loopbackAddress(port: port)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            Darwin.close(fd)
            throw TailnetRelayError.socket("connect", code)
        }
        do {
            return (fd, try localPort(fd))
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    private static func listenLoopback() throws -> (Int32, UInt16) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TailnetRelayError.socket("socket", errno) }
        var address = loopbackAddress(port: 0)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 1) == 0 else {
            let code = errno
            Darwin.close(fd)
            throw TailnetRelayError.socket("bind/listen", code)
        }
        do {
            return (fd, try localPort(fd))
        } catch {
            Darwin.close(fd)
            throw error
        }
    }
}
