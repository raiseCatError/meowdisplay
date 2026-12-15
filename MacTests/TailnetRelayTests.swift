import XCTest

/// `TailnetLoopbackBridge` and `TailnetFDRelay` with socketpairs standing in for the embedded
/// node's connections (a tsnet connection is a socketpair end too). The real node is checked by
/// scripts/tailscale/interop.sh against a local test control server.
final class TailnetRelayTests: XCTestCase {
    // MARK: - Helpers

    /// (the end the bridge gets, the end the "tailnet peer" keeps)
    private func tailnetPair() throws -> (Int32, Int32) {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        var on: Int32 = 1
        setsockopt(fds[1], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return (fds[0], fds[1])
    }

    private final class LoopbackServer {
        let fd: Int32
        let port: UInt16
        init() throws {
            let sock = socket(AF_INET, SOCK_STREAM, 0)
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let ok = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(sock, $0, length) == 0 && Darwin.listen(sock, 8) == 0 && getsockname(sock, $0, &length) == 0
                }
            }
            guard ok else {
                Darwin.close(sock)
                throw TailnetRelayError.socket("server", errno)
            }
            fd = sock
            port = UInt16(bigEndian: address.sin_port)
        }

        /// Accepts one connection; returns it and its source port.
        func accept() throws -> (Int32, UInt16) {
            var address = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(fd, $0, &length) }
            }
            guard client >= 0 else { throw TailnetRelayError.socket("accept", errno) }
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            return (client, UInt16(bigEndian: address.sin_port))
        }

        /// Whether a connection is waiting to be accepted (a short poll).
        func hasPendingConnection() -> Bool {
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            return poll(&poller, 1, 100) > 0
        }

        deinit { close(fd) }
    }

    private func connectLoopback(_ port: UInt16) -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result != 0 {
            close(fd)
            return -1
        }
        return fd
    }

    /// True once the other end of `fd` has been closed (a read returns EOF within 5 s).
    private func seesEOF(_ fd: Int32) -> Bool {
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var byte: UInt8 = 0
        return Darwin.read(fd, &byte, 1) == 0
    }

    private func eventually(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if condition() { return true }
            usleep(10_000)
        }
        return condition()
    }

    // MARK: - Inbound

    func testInboundConnectionReachesTheLoopbackListenerAndNamesItsTailnetPeer() throws {
        let server = try LoopbackServer()
        let bridge = TailnetLoopbackBridge()
        let (bridgeEnd, peer) = try tailnetPair()
        defer { close(peer) }

        try bridge.deliverInbound(TailnetConnection(fileDescriptor: bridgeEnd, remoteAddress: "100.64.0.7"),
                                  toLoopbackPort: server.port)
        let (app, sourcePort) = try server.accept()
        defer { close(app) }

        XCTAssertEqual(bridge.tailnetPeer(forLoopbackSourcePort: sourcePort, appPort: server.port), "100.64.0.7")
        XCTAssertNil(bridge.tailnetPeer(forLoopbackSourcePort: sourcePort &+ 1, appPort: server.port),
                     "an unknown loopback source is nobody")
        XCTAssertNil(bridge.tailnetPeer(forLoopbackSourcePort: sourcePort, appPort: server.port &+ 1),
                     "the same source port to another of the app's ports is another (local) connection")

        let hello = Data("client hello".utf8)
        write(peer, hello)
        XCTAssertEqual(read(app, hello.count), hello)
        let reply = Data("server hello".utf8)
        write(app, reply)
        XCTAssertEqual(read(peer, reply.count), reply)
    }

    func testAnInboundConnectionWithoutATailnetAddressIsRefusedAndClosed() throws {
        let server = try LoopbackServer()
        let bridge = TailnetLoopbackBridge()
        let (bridgeEnd, peer) = try tailnetPair()
        defer { close(peer) }

        XCTAssertThrowsError(try bridge.deliverInbound(TailnetConnection(fileDescriptor: bridgeEnd, remoteAddress: nil),
                                                       toLoopbackPort: server.port)) {
            XCTAssertEqual($0 as? TailnetRelayError, .noConnection)
        }
        XCTAssertTrue(seesEOF(peer))
        XCTAssertEqual(bridge.relayCount, 0)
    }

    func testThePeerRecordEndsWithTheConnection() throws {
        let server = try LoopbackServer()
        let bridge = TailnetLoopbackBridge()
        let (bridgeEnd, peer) = try tailnetPair()

        try bridge.deliverInbound(TailnetConnection(fileDescriptor: bridgeEnd, remoteAddress: "100.64.0.9"),
                                  toLoopbackPort: server.port)
        let (app, sourcePort) = try server.accept()
        defer { close(app) }
        XCTAssertEqual(bridge.tailnetPeer(forLoopbackSourcePort: sourcePort, appPort: server.port), "100.64.0.9")

        close(peer)   // the tailnet peer goes away
        XCTAssertTrue(seesEOF(app), "the app's side closes too")
        // Removed before either socket is shut down: by the time the app sees the end, its port
        // (which a new connection could reuse) names nobody.
        XCTAssertNil(bridge.tailnetPeer(forLoopbackSourcePort: sourcePort, appPort: server.port))
        XCTAssertTrue(eventually { bridge.relayCount == 0 })
    }

    func testNeitherSideSeesTheEndBeforeTheRelaysRecordsAreGone() throws {
        let (relayEnd, tailnet) = try tailnetPair()
        let (relayApp, app) = try tailnetPair()
        defer { close(app) }
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let closed = DispatchSemaphore(value: 0)
        // `onEnding` holds the relay's end open: until it returns, the app must not see the end.
        let relay = TailnetFDRelay(relayEnd, relayApp, onEnding: { entered.signal(); release.wait() },
                                   afterClose: { closed.signal() })
        relay.start()

        close(tailnet)   // the tailnet peer goes away
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        var timeout = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(app, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var byte: UInt8 = 0
        XCTAssertEqual(Darwin.read(app, &byte, 1), -1, "the app saw the end while the records were still there")
        release.signal()
        XCTAssertTrue(seesEOF(app))
        XCTAssertEqual(closed.wait(timeout: .now() + 5), .success)
    }

    func testAConnectionForAPortTheAppIsNotListeningOnIsRefusedAndNeverReachesThePort() throws {
        // Another process holds the port while the app's own listener is down (ADR-003).
        let other = try LoopbackServer()
        let bridge = TailnetLoopbackBridge(accepting: { _ in false })
        let (bridgeEnd, peer) = try tailnetPair()
        defer { close(peer) }

        XCTAssertThrowsError(try bridge.deliverInbound(TailnetConnection(fileDescriptor: bridgeEnd, remoteAddress: "100.64.0.7"),
                                                       toLoopbackPort: other.port)) {
            XCTAssertEqual($0 as? TailnetRelayError, .notListening)
        }
        XCTAssertTrue(seesEOF(peer))
        XCTAssertFalse(other.hasPendingConnection(), "nothing connected to the port")
        XCTAssertEqual(bridge.relayCount, 0)
    }

    func testOneDeviceIsBoundOnceForAllItsAddresses() throws {
        let server = try LoopbackServer()
        let bridge = TailnetLoopbackBridge(maxInboundPerPeer: 1)
        let (first, peerA) = try tailnetPair()
        let (second, peerB) = try tailnetPair()
        defer { close(peerA); close(peerB) }

        try bridge.deliverInbound(TailnetConnection(fileDescriptor: first, remoteAddress: "100.64.0.2"),
                                  toLoopbackPort: server.port, peerKey: "ipad")
        let (app, _) = try server.accept()
        defer { close(app) }
        XCTAssertThrowsError(try bridge.deliverInbound(TailnetConnection(fileDescriptor: second,
                                                                         remoteAddress: "fd7a:115c:a1e0::2"),
                                                       toLoopbackPort: server.port, peerKey: "ipad")) {
            XCTAssertEqual($0 as? TailnetRelayError, .tooManyFromPeer, "its IPv6 address is the same device")
        }
        XCTAssertEqual(bridge.inboundCount(from: "ipad"), 1)
    }

    func testALoopbackPeerIsNeverAccepted() throws {
        let server = try LoopbackServer()
        let bridge = TailnetLoopbackBridge()
        for address in ["127.0.0.1", "127.8.9.10", "::1", "::ffff:127.0.0.1", "localhost"] {
            let (bridgeEnd, peer) = try tailnetPair()
            defer { close(peer) }
            XCTAssertThrowsError(try bridge.deliverInbound(TailnetConnection(fileDescriptor: bridgeEnd, remoteAddress: address),
                                                           toLoopbackPort: server.port), address) {
                XCTAssertEqual($0 as? TailnetRelayError, .noConnection)
            }
            XCTAssertTrue(seesEOF(peer), address)
        }
        XCTAssertEqual(bridge.relayCount, 0)
    }

    func testInboundToAPortNobodyListensOnIsRefusedAndClosed() throws {
        let port = try LoopbackServer().port   // closed again at once
        let bridge = TailnetLoopbackBridge()
        let (bridgeEnd, peer) = try tailnetPair()
        defer { close(peer) }

        XCTAssertThrowsError(try bridge.deliverInbound(TailnetConnection(fileDescriptor: bridgeEnd, remoteAddress: "100.64.0.1"),
                                                       toLoopbackPort: port))
        XCTAssertTrue(seesEOF(peer))
        XCTAssertEqual(bridge.relayCount, 0)
    }

    // MARK: - Bound

    func testTheBridgeRefusesConnectionsPastItsBound() throws {
        let server = try LoopbackServer()
        let bridge = TailnetLoopbackBridge(maxRelays: 2)
        var keep: [Int32] = []
        defer { keep.forEach { close($0) } }
        for index in 1...2 {
            let (bridgeEnd, peer) = try tailnetPair()
            keep.append(peer)
            try bridge.deliverInbound(TailnetConnection(fileDescriptor: bridgeEnd, remoteAddress: "100.64.0.\(index)"),
                                      toLoopbackPort: server.port)
            keep.append(try server.accept().0)
        }
        XCTAssertEqual(bridge.relayCount, 2)

        let (third, thirdPeer) = try tailnetPair()
        defer { close(thirdPeer) }
        XCTAssertThrowsError(try bridge.deliverInbound(TailnetConnection(fileDescriptor: third, remoteAddress: "100.64.0.3"),
                                                       toLoopbackPort: server.port)) {
            XCTAssertEqual($0 as? TailnetRelayError, .tooManyConnections)
        }
        XCTAssertTrue(seesEOF(thirdPeer), "a refused connection is closed, not leaked")

        let (outbound, outboundPeer) = try tailnetPair()
        defer { close(outboundPeer) }
        XCTAssertThrowsError(try bridge.exposeOutbound(TailnetConnection(fileDescriptor: outbound, remoteAddress: nil))) {
            XCTAssertEqual($0 as? TailnetRelayError, .tooManyConnections)
        }
        XCTAssertTrue(seesEOF(outboundPeer))
    }

    func testOnePeerCannotTakeEverySlotAndItsSlotsComeBackWhenItsConnectionsEnd() throws {
        let server = try LoopbackServer()
        let bridge = TailnetLoopbackBridge(maxRelays: 8, maxInboundPerPeer: 2)
        var peers: [Int32] = []
        var apps: [Int32] = []
        defer { (peers + apps).forEach { close($0) } }
        for _ in 1...2 {
            let (bridgeEnd, peer) = try tailnetPair()
            peers.append(peer)
            try bridge.deliverInbound(TailnetConnection(fileDescriptor: bridgeEnd, remoteAddress: "100.64.0.9"),
                                      toLoopbackPort: server.port)
            apps.append(try server.accept().0)
        }
        XCTAssertEqual(bridge.inboundCount(from: "100.64.0.9"), 2)

        let (third, thirdPeer) = try tailnetPair()
        defer { close(thirdPeer) }
        XCTAssertThrowsError(try bridge.deliverInbound(TailnetConnection(fileDescriptor: third, remoteAddress: "100.64.0.9"),
                                                       toLoopbackPort: server.port)) {
            XCTAssertEqual($0 as? TailnetRelayError, .tooManyFromPeer)
        }
        XCTAssertTrue(seesEOF(thirdPeer), "a refused connection is closed, not leaked")

        // Another peer still gets in.
        let (other, otherPeer) = try tailnetPair()
        peers.append(otherPeer)
        try bridge.deliverInbound(TailnetConnection(fileDescriptor: other, remoteAddress: "100.64.0.10"),
                                  toLoopbackPort: server.port)
        apps.append(try server.accept().0)

        // A refused attempt and a failed delivery give their slot back.
        let (failing, failingPeer) = try tailnetPair()
        defer { close(failingPeer) }
        XCTAssertThrowsError(try bridge.deliverInbound(TailnetConnection(fileDescriptor: failing, remoteAddress: "100.64.0.11"),
                                                       toLoopbackPort: try LoopbackServer().port))
        XCTAssertEqual(bridge.inboundCount(from: "100.64.0.11"), 0)

        // When one of the first peer's connections ends, it can connect once more.
        close(peers.removeFirst())
        XCTAssertTrue(eventually { bridge.inboundCount(from: "100.64.0.9") == 1 })
        let (again, againPeer) = try tailnetPair()
        peers.append(againPeer)
        try bridge.deliverInbound(TailnetConnection(fileDescriptor: again, remoteAddress: "100.64.0.9"),
                                  toLoopbackPort: server.port)
        apps.append(try server.accept().0)
        XCTAssertEqual(bridge.inboundCount(from: "100.64.0.9"), 2)
    }

    // MARK: - Outbound

    func testOutboundIsAOneShotLoopbackPort() throws {
        let bridge = TailnetLoopbackBridge()
        let (bridgeEnd, peer) = try tailnetPair()
        defer { close(peer) }

        let port = try bridge.exposeOutbound(TailnetConnection(fileDescriptor: bridgeEnd, remoteAddress: "100.64.0.2"))
        let app = connectLoopback(port)
        XCTAssertGreaterThanOrEqual(app, 0)
        defer { close(app) }

        let request = Data("knock".utf8)
        write(app, request)
        XCTAssertEqual(read(peer, request.count), request)
        let answer = Data("welcome".utf8)
        write(peer, answer)
        XCTAssertEqual(read(app, answer.count), answer)

        XCTAssertTrue(eventually { connectLoopback(port) < 0 }, "the port accepts exactly one connection")
    }

    func testAnOutboundPortNobodyConnectsToClosesTheTailnetConnection() throws {
        let bridge = TailnetLoopbackBridge()
        let (bridgeEnd, peer) = try tailnetPair()
        defer { close(peer) }

        _ = try bridge.exposeOutbound(TailnetConnection(fileDescriptor: bridgeEnd, remoteAddress: nil), acceptTimeout: 0.2)
        XCTAssertTrue(seesEOF(peer))
        XCTAssertTrue(eventually { bridge.relayCount == 0 })
        // The reservation was returned: the bound still admits a full set.
        let server = try LoopbackServer()
        let (again, againPeer) = try tailnetPair()
        defer { close(againPeer) }
        XCTAssertNoThrow(try bridge.deliverInbound(TailnetConnection(fileDescriptor: again, remoteAddress: "100.64.0.4"),
                                                   toLoopbackPort: server.port))
        close(try server.accept().0)
    }

    // MARK: - Relay

    func testLargeTransfersArriveIntactInBothDirections() throws {
        let bridge = TailnetLoopbackBridge()
        let (bridgeEnd, peer) = try tailnetPair()
        defer { close(peer) }
        let port = try bridge.exposeOutbound(TailnetConnection(fileDescriptor: bridgeEnd, remoteAddress: nil))
        let app = connectLoopback(port)
        defer { close(app) }

        let payload = Data((0..<(4 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 2_654_435_761 >> 13) })
        let writer = Thread { write(app, payload) }
        writer.start()
        XCTAssertEqual(read(peer, payload.count), payload)
        let back = Thread { write(peer, payload) }
        back.start()
        XCTAssertEqual(read(app, payload.count), payload)
    }

    func testCloseAllEndsEveryRelayAndRefusesNewOnes() throws {
        let server = try LoopbackServer()
        let bridge = TailnetLoopbackBridge()
        let (bridgeEnd, peer) = try tailnetPair()
        defer { close(peer) }
        try bridge.deliverInbound(TailnetConnection(fileDescriptor: bridgeEnd, remoteAddress: "100.64.0.5"),
                                  toLoopbackPort: server.port)
        let (app, _) = try server.accept()
        defer { close(app) }

        bridge.closeAll()
        XCTAssertTrue(seesEOF(peer))
        XCTAssertTrue(seesEOF(app))
        XCTAssertTrue(eventually { bridge.relayCount == 0 })

        // A port waiting for its one connection ends too, long before its 10 s timeout.
        let (pending, pendingPeer) = try tailnetPair()
        defer { close(pendingPeer) }
        let bridge2 = TailnetLoopbackBridge()
        let port = try bridge2.exposeOutbound(TailnetConnection(fileDescriptor: pending, remoteAddress: nil))
        let started = Date()
        bridge2.closeAll()
        XCTAssertTrue(seesEOF(pendingPeer))
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertTrue(eventually { connectLoopback(port) < 0 }, "the pending port no longer accepts")

        let (late, latePeer) = try tailnetPair()
        defer { close(latePeer) }
        XCTAssertThrowsError(try bridge.deliverInbound(TailnetConnection(fileDescriptor: late, remoteAddress: "100.64.0.6"),
                                                       toLoopbackPort: server.port)) {
            XCTAssertEqual($0 as? TailnetRelayError, .closed)
        }
        XCTAssertTrue(seesEOF(latePeer))
    }

    // MARK: - State directory

    func testTheStateDirectoryIsPrivateNotBackedUpAndErasable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tailnet-state-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = TailnetStateDirectory(url: root.appendingPathComponent("node"))

        try directory.prepare()
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        let values = try directory.url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)

        // A looser directory left by something else is tightened again.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.url.path)
        try directory.prepare()
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: directory.url.path)[.posixPermissions] as? NSNumber)?.intValue, 0o700)

        try Data("node key".utf8).write(to: directory.url.appendingPathComponent("tailscaled.state"))
        try directory.erase()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.url.path))
        XCTAssertNoThrow(try directory.erase(), "logging out twice is not an error")
    }

    /// The Mac apps aren't sandboxed: MeowDisplay, MeowDisplay Receiver and the Dev builds share one
    /// Application Support, and each must keep its own node (its own key, name and sign-in).
    func testEachMacAppKeepsItsOwnNodeState() throws {
        let apps = ["com.raisecaterror.meowdisplay.mac", "com.raisecaterror.meowdisplay.mac.debug",
                    "com.raisecaterror.meowdisplay.mac.receiver", "com.raisecaterror.meowdisplay.mac.receiver.debug"]
        let directories = try apps.map { try TailnetStateDirectory.standard(name: TailnetStateDirectory.defaultName(bundleIdentifier: $0)).url }
        XCTAssertEqual(Set(directories).count, apps.count, "no two Mac apps share a node directory")
        for (app, directory) in zip(apps, directories) {
            XCTAssertEqual(directory.lastPathComponent, app)
            XCTAssertEqual(directory.deletingLastPathComponent().lastPathComponent, "Tailnet")
        }
        // Signing one app out erases only its own node.
        XCTAssertNotEqual(try TailnetStateDirectory.standard(name: TailnetStateDirectory.defaultName(bundleIdentifier: apps[0])).url,
                          try TailnetStateDirectory.standard(name: TailnetStateDirectory.defaultName(bundleIdentifier: apps[2])).url)
        // Nothing usable as a path component falls back to the old name, never "..", "/" or empty.
        for odd in [nil, "", "..", "a/b", "com.example/../x", "é.app"] {
            XCTAssertEqual(TailnetStateDirectory.defaultName(bundleIdentifier: odd), "node", "\(odd ?? "nil")")
        }
        // The running test host has its own.
        XCTAssertEqual(TailnetStateDirectory.defaultName(), Bundle.main.bundleIdentifier.map { TailnetStateDirectory.defaultName(bundleIdentifier: $0) } ?? "node")
    }
}

private func write(_ fd: Int32, _ data: Data) {
    data.withUnsafeBytes { raw in
        var sent = 0
        while sent < raw.count {
            let n = Darwin.write(fd, raw.baseAddress! + sent, raw.count - sent)
            XCTAssertGreaterThan(n, 0)
            if n <= 0 { return }
            sent += n
        }
    }
}


/// Reads exactly `count` bytes, or what arrives before EOF (5 s receive timeout).
private func read(_ fd: Int32, _ count: Int) -> Data {
    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var out = Data()
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while out.count < count {
        let n = Darwin.read(fd, &buffer, min(buffer.count, count - out.count))
        if n <= 0 { break }
        out.append(buffer, count: n)
    }
    return out
}
