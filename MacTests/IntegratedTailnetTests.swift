import Darwin
import Foundation
import Network
import XCTest

/// The integrated-Tailscale controller against a fake node: off by default, the lifecycle the
/// person sees, routing only to tailnet peers, and inbound connections reaching the app's loopback
/// listeners with their tailnet peer recorded.
@MainActor
final class IntegratedTailnetTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        suite = "IntegratedTailnetTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private let receiver = TailnetPeer(name: "ipad", addresses: ["100.64.0.2", "fd7a:115c:a1e0::2"],
                                       dnsName: "ipad.tail1234.ts.net", online: true)

    private func controller(_ node: FakeNode?, services: [TailnetService] = [],
                            unavailable: TailnetLibrary.Unavailable = .notInThisBuild,
                            made: Counter = Counter(),
                            serving: @escaping @Sendable (UInt16) -> Bool = { _ in true }) -> IntegratedTailnet {
        IntegratedTailnet(hostname: "Sam’s MacBook Pro", services: services, defaults: defaults,
                          pollInterval: 0.01, retryInterval: 0.01, isServing: serving) { hostname in
            made.add(hostname)
            if let node { return .success(node) }
            return .failure(unavailable)
        }
    }

    private func eventually(_ timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return condition()
    }

    // MARK: - Off by default

    func testItIsOffByDefaultAndNothingIsMadeUntilItIsTurnedOn() async {
        let made = Counter()
        let tailnet = controller(FakeNode(), made: made)
        tailnet.resumeIfEnabled()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(tailnet.isEnabled)
        XCTAssertEqual(tailnet.phase, .off)
        XCTAssertEqual(made.values, [], "no node (and no Tailscale library) while the option is off")
        XCTAssertFalse(tailnet.routes(host: "100.64.0.2"))
    }

    func testTurningItOnFollowsTheLoginToRunningAndRemembersTheChoice() async {
        let login = URL(string: "https://login.tailscale.com/a/abc")!
        let node = FakeNode(status: TailnetStatus(state: .needsLogin(login)))
        let made = Counter()
        let tailnet = controller(node, made: made)
        await tailnet.setEnabled(true)
        XCTAssertTrue(tailnet.isEnabled)
        let loginShown = await eventually { tailnet.phase == .needsLogin(login) }
        XCTAssertTrue(loginShown)
        XCTAssertEqual(made.values, ["sam-s-macbook-pro"], "the device's name, as a tailnet host name")

        node.set(TailnetStatus(state: .needsApproval))
        let approval = await eventually { tailnet.phase == .needsApproval }
        XCTAssertTrue(approval)
        XCTAssertFalse(tailnet.routes(host: "100.64.0.2"), "nothing routes before the node runs")

        node.set(TailnetStatus(state: .running(addresses: ["100.64.0.1"]), peers: [receiver]))
        let running = await eventually { tailnet.phase == .running(addresses: ["100.64.0.1"]) }
        XCTAssertTrue(running)
        XCTAssertEqual(tailnet.peers, [receiver])
        XCTAssertEqual(node.starts, 1)
        await tailnet.setEnabled(false)
    }

    func testWhereItCannotRunItSaysWhyAndTriesNothingElse() async {
        let made = Counter()
        let tailnet = controller(nil, unavailable: .operatingSystemTooOld(required: "macOS 13"), made: made)
        await tailnet.setEnabled(true)
        let shown = await eventually { tailnet.phase == .unavailable(.operatingSystemTooOld(required: "macOS 13")) }
        XCTAssertTrue(shown)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(made.values.count, 1, "no retry loop: nothing changes until the app or OS does")
    }

    func testAFailedStartIsRetriedWhileTheOptionStaysOn() async {
        let node = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"])))
        node.failStarts = 2
        let tailnet = controller(node)
        await tailnet.setEnabled(true)
        let running = await eventually { tailnet.phase == .running(addresses: ["100.64.0.1"]) }
        XCTAssertTrue(running)
        XCTAssertEqual(node.starts, 3)
        await tailnet.setEnabled(false)
    }

    // MARK: - Routing

    func testOnlyTailnetPeersOfARunningNodeRouteThroughIt() async {
        let node = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"]), peers: [receiver]))
        let tailnet = controller(node)
        await tailnet.setEnabled(true)
        let running = await eventually { tailnet.routes(host: "100.64.0.2") }
        XCTAssertTrue(running)
        XCTAssertTrue(tailnet.routes(host: "[fd7a:115c:a1e0::2]"))
        XCTAssertTrue(tailnet.routes(host: "iPad.tail1234.ts.net."))
        XCTAssertFalse(tailnet.routes(host: "192.168.1.20"), "the LAN is never routed through the node")
        XCTAssertFalse(tailnet.routes(host: "100.64.0.99"), "nor a 100.x address that isn't a peer (a Tailscale app's VPN)")
        XCTAssertFalse(tailnet.routes(host: "127.0.0.1"))
        do {
            _ = try await tailnet.dial(host: "192.168.1.20", port: 9001)
            XCTFail("dialing a host that isn't a peer must fail, not go through the node")
        } catch {}
        XCTAssertEqual(node.dials, [])

        await tailnet.setEnabled(false)
        XCTAssertFalse(tailnet.routes(host: "100.64.0.2"), "nothing routes once it is off")
        XCTAssertEqual(tailnet.phase, .off)
        XCTAssertEqual(tailnet.peers, [])
    }

    func testADialGoesThroughTheNodeToAOneShotLoopbackPort() async throws {
        let node = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"]), peers: [receiver]))
        let tailnet = controller(node)
        await tailnet.setEnabled(true)
        let running = await eventually { tailnet.routes(host: "100.64.0.2") }
        XCTAssertTrue(running)

        let port = try await tailnet.dial(host: "100.64.0.2", port: 9001)
        XCTAssertEqual(node.dials, ["100.64.0.2:9001"])
        let app = connectLoopback(port)
        XCTAssertGreaterThanOrEqual(app, 0)
        defer { close(app) }
        XCTAssertEqual(write(app, "meow", 4), 4)
        var buffer = [UInt8](repeating: 0, count: 4)
        let far = try XCTUnwrap(node.farEnds.first)
        XCTAssertEqual(read(far, &buffer, 4), 4)
        XCTAssertEqual(String(decoding: buffer, as: UTF8.self), "meow")
        await tailnet.setEnabled(false)
    }

    // MARK: - Inbound

    func testLoginAndApprovalCloseExistingRelaysAndReopenOnlyAfterAuthorization() async throws {
        let running = TailnetStatus(state: .running(addresses: ["100.64.0.1"]), peers: [receiver])
        let login = try XCTUnwrap(URL(string: "https://login.tailscale.com/a/example"))
        let server = try LoopbackListener()
        let node = FakeNode(status: running)
        let tailnet = controller(node, services: [TailnetService(port: 9003, loopbackPort: server.port)])
        await tailnet.setEnabled(true)

        for state in [TailnetNodeState.needsLogin(login), .needsApproval] {
            let ready = await eventually { tailnet.runningStatus != nil }
            XCTAssertTrue(ready)
            let listener = try XCTUnwrap(node.listeners.last)
            let peer = try listener.deliver(from: "100.64.0.2")
            defer { close(peer) }
            guard server.hasPendingConnection() else { XCTFail("No inbound relay"); break }
            let (local, source) = try server.accept()
            defer { close(local) }
            let relayed = await eventually {
                tailnet.tailnetPeer(forLoopbackSourcePort: source, appPort: server.port) != nil
            }
            XCTAssertTrue(relayed)
            node.set(TailnetStatus(state: state))
            let suspended = await eventually { tailnet.runningStatus == nil }
            XCTAssertTrue(suspended)
            XCTAssertTrue(listener.isClosed)
            XCTAssertNil(tailnet.tailnetPeer(forLoopbackSourcePort: source, appPort: server.port))
            let hungUp = await eventually {
                var byte: UInt8 = 0
                return recv(local, &byte, 1, MSG_DONTWAIT) == 0
            }
            XCTAssertTrue(hungUp, "the existing relay hung up")
            node.set(running)
        }
        let restored = await eventually { tailnet.runningStatus != nil }
        XCTAssertTrue(restored)
        XCTAssertEqual(node.listenedPorts, [9003, 9003, 9003])
        await tailnet.setEnabled(false)
    }

    func testInboundConnectionsReachTheLoopbackServiceAndNameTheirTailnetPeer() async throws {
        let server = try LoopbackListener()
        let node = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"]), peers: [receiver]))
        let tailnet = controller(node, services: [TailnetService(port: 9003, loopbackPort: server.port)])
        await tailnet.setEnabled(true)
        let listening = await eventually { node.listeners.count == 1 }
        XCTAssertTrue(listening)
        XCTAssertEqual(node.listenedPorts, [9003])

        let peerEnd = try XCTUnwrap(node.listeners.first?.deliver(from: "100.64.0.2"))
        defer { close(peerEnd) }
        let (accepted, sourcePort) = try server.accept()
        defer { close(accepted) }
        // The service can accept before the bridge records the peer (its connect returns first). No
        // production lookup sees that gap: each runs once TLS bytes have come through the relay, which
        // starts after the record (R-020). So look it up the same way, after a byte arrives.
        XCTAssertEqual(write(peerEnd, "m", 1), 1)
        var byte: UInt8 = 0
        XCTAssertEqual(read(accepted, &byte, 1), 1, "the relay carries the peer's bytes")
        XCTAssertEqual(tailnet.tailnetPeer(forLoopbackSourcePort: sourcePort, appPort: server.port), "100.64.0.2")
        XCTAssertNil(tailnet.tailnetPeer(forLoopbackSourcePort: sourcePort &+ 1, appPort: server.port),
                     "an unknown loopback source is never a tailnet peer")

        // Still running on the next polls: the listener is opened once, not per poll.
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(node.listenedPorts, [9003])

        await tailnet.setEnabled(false)
        XCTAssertTrue(node.listeners.allSatisfy(\.isClosed), "turning it off closes the node's listeners")
        XCTAssertNil(tailnet.tailnetPeer(forLoopbackSourcePort: sourcePort, appPort: server.port))
    }

    func testAListenerWhoseAcceptFailsIsClosedAndOpenedAgain() async throws {
        let server = try LoopbackListener()
        let node = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"]), peers: [receiver]))
        let tailnet = controller(node, services: [TailnetService(port: 9003, loopbackPort: server.port)])
        await tailnet.setEnabled(true)
        let listening = await eventually { node.listeners.count == 1 }
        XCTAssertTrue(listening)
        let listener = try XCTUnwrap(node.listeners.first)
        XCTAssertFalse(listener.isClosed)
        listener.fail()
        let closed = await eventually { listener.isClosed }
        XCTAssertTrue(closed, "a listener whose accept loop ended keeps its descriptor until the tailnet stops")
        let reopened = await eventually { node.listeners.count == 2 }
        XCTAssertTrue(reopened, "the service whose accept loop ended is listened on again")
        XCTAssertEqual(node.listenedPorts, [9003, 9003])
        XCTAssertFalse(try XCTUnwrap(node.listeners.last).isClosed)
        await tailnet.setEnabled(false)
        XCTAssertTrue(node.listeners.allSatisfy(\.isClosed))
    }

    func testAnAcceptLoopEndingWhileTheNextServiceOpensStillReopensEveryService() async throws {
        let server = try LoopbackListener()
        let node = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"]), peers: [receiver]))
        let tailnet = controller(node, services: [TailnetService(port: 9003, loopbackPort: server.port),
                                                  TailnetService(port: 9004, loopbackPort: server.port)])
        node.heldPort = 9004
        await tailnet.setEnabled(true)
        let secondWaiting = await eventually { node.listenCalls == [9003, 9004] && node.listeners.count == 1 }
        XCTAssertTrue(secondWaiting)
        let first = try XCTUnwrap(node.listeners.first)
        first.fail()
        let firstClosed = await eventually { first.isClosed }
        XCTAssertTrue(firstClosed)
        node.heldPort = nil
        // The late listener of the failed attempt is dropped, and both services open again.
        let reopened = await eventually { node.listeners.count == 4 }
        XCTAssertTrue(reopened, "listened \(node.listenedPorts)")
        XCTAssertEqual(node.listenedPorts, [9003, 9004, 9003, 9004])
        XCTAssertEqual(node.listeners.map(\.isClosed), [true, true, false, false])
        await tailnet.setEnabled(false)
        XCTAssertTrue(node.listeners.allSatisfy(\.isClosed))
    }

    func testAConnectionForAServiceWhoseListenerIsDownNeverReachesThePort() async throws {
        // The display role is off (or Pair over Remote closed) and something else holds the port.
        let other = try LoopbackListener()
        let node = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"]), peers: [receiver]))
        let tailnet = controller(node, services: [TailnetService(port: 9001, loopbackPort: other.port)],
                                 serving: { _ in false })
        await tailnet.setEnabled(true)
        let listening = await eventually { node.listeners.count == 1 }
        XCTAssertTrue(listening)

        let peerEnd = try XCTUnwrap(node.listeners.first?.deliver(from: "100.64.0.2"))
        defer { close(peerEnd) }
        let refused = await closesSoon(peerEnd)
        XCTAssertTrue(refused, "the tailnet peer's connection is refused")
        XCTAssertFalse(other.hasPendingConnection(), "and nothing connected to the port")
        await tailnet.setEnabled(false)
    }

    func testADeviceIsBoundOnceForItsIPv4AndIPv6Addresses() async throws {
        let server = try LoopbackListener()
        let node = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"]), peers: [receiver]))
        let tailnet = controller(node, services: [TailnetService(port: 9003, loopbackPort: server.port)])
        await tailnet.setEnabled(true)
        let listening = await eventually { node.listeners.count == 1 && tailnet.routes(host: "100.64.0.2") }
        XCTAssertTrue(listening)
        let listener = try XCTUnwrap(node.listeners.first)

        var open: [Int32] = []
        defer { open.forEach { close($0) } }
        for address in ["100.64.0.2", "100.64.0.2", "fd7a:115c:a1e0::2", "fd7a:115c:a1e0::2"] {
            open.append(try listener.deliver(from: address))
            open.append(try server.accept().0)
        }
        let fifth = try listener.deliver(from: "fd7a:115c:a1e0::2")
        defer { close(fifth) }
        let refused = await closesSoon(fifth)
        XCTAssertTrue(refused, "its IPv6 address doesn't get the device a second set of slots")
        await tailnet.setEnabled(false)
    }

    // MARK: - The app's connections (TailnetRoute)

    func testAKnockTheNodeRelayedIsDialedBackAtItsTailnetPeerAndNeverAtLoopback() async throws {
        let server = try LoopbackListener()
        let node = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"]), peers: [receiver]))
        let tailnet = controller(node, services: [TailnetService(port: 9003, loopbackPort: server.port)])
        await tailnet.setEnabled(true)
        let listening = await eventually { node.listeners.count == 1 }
        XCTAssertTrue(listening)
        let peerEnd = try XCTUnwrap(node.listeners.first?.deliver(from: "100.64.0.2"))
        defer { close(peerEnd) }
        let (accepted, sourcePort) = try server.accept()
        defer { close(accepted) }

        let local = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: server.port)!)
        func dialBack(_ observed: NWEndpoint, on local: NWEndpoint = local) -> String? {
            TailnetRoute.dialBackHost(observed: observed,
                                      relayedFrom: TailnetRoute.tailnetPeer(behind: observed, local: local, in: tailnet))
        }
        let source = NWEndpoint.Port(rawValue: sourcePort)!
        let relayed = NWEndpoint.hostPort(host: "127.0.0.1", port: source)
        XCTAssertEqual(dialBack(relayed), "100.64.0.2")
        XCTAssertNil(dialBack(.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: sourcePort &+ 1)!)),
                     "a loopback source the bridge didn't make gives no address: 127.0.0.1 is never dialed back")
        XCTAssertNil(dialBack(.hostPort(host: "::1", port: source)),
                     "a local ::1 connection with the same source port is not the relayed one")
        XCTAssertNil(dialBack(relayed, on: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: server.port &+ 1)!)),
                     "nor one from the same source port to another of the app's ports")
        XCTAssertNil(dialBack(.hostPort(host: "::1", port: 9003)))
        XCTAssertEqual(dialBack(.hostPort(host: "192.168.1.5", port: 50123)), "192.168.1.5", "LAN knocks are unchanged")
        XCTAssertEqual(dialBack(.hostPort(host: "100.64.0.7", port: 50123)), "100.64.0.7",
                       "a knock over a Tailscale app's VPN is unchanged")
        await tailnet.setEnabled(false)
    }

    func testOnlyHostPortsOfPeersAreDialedThroughTheNode() async throws {
        let node = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"]), peers: [receiver]))
        let tailnet = controller(node)
        await tailnet.setEnabled(true)
        let running = await eventually { tailnet.routes(host: "100.64.0.2") }
        XCTAssertTrue(running)

        let peer = NWEndpoint.hostPort(host: "100.64.0.2", port: 9001)
        XCTAssertTrue(TailnetRoute.routes(peer, through: tailnet))
        XCTAssertTrue(TailnetRoute.routes(.hostPort(host: "ipad.tail1234.ts.net", port: 9001), through: tailnet))
        XCTAssertFalse(TailnetRoute.routes(.hostPort(host: "192.168.1.5", port: 9001), through: tailnet))
        XCTAssertFalse(TailnetRoute.routes(.service(name: "iPad", type: "_opendisplay._tcp", domain: "local.", interface: nil),
                                           through: tailnet), "Bonjour is never routed through the node")
        XCTAssertFalse(TailnetRoute.routes(peer, through: nil), "nothing is routed where the app installs no node")

        let lan = NWEndpoint.hostPort(host: "192.168.1.5", port: 9001)
        let unchanged = try await TailnetRoute.resolve(lan, through: nil)
        XCTAssertEqual(unchanged, lan, "no node chosen: the endpoint itself")
        do {
            _ = try await TailnetRoute.resolve(lan, through: tailnet)
            XCTFail("once the node was chosen, a host it doesn't route fails instead of taking another path")
        } catch {}
        XCTAssertEqual(node.dials, [])
        let relayed = try await TailnetRoute.resolve(peer, through: tailnet)
        XCTAssertEqual(TailnetRoute.host(of: relayed), "127.0.0.1")
        XCTAssertEqual(node.dials, ["100.64.0.2:9001"])
        await tailnet.setEnabled(false)
    }

    func testAConnectionSlotIsMadeAtOnceForOtherHostsAndNeverAfterACancel() async throws {
        let node = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"]), peers: [receiver]))
        let tailnet = controller(node)
        await tailnet.setEnabled(true)
        _ = await eventually { tailnet.routes(host: "100.64.0.2") }

        let lan = TailnetConnectionSlot(to: .hostPort(host: "192.168.1.5", port: 9004), using: .tcp, tailnet: tailnet)
        XCTAssertNotNil(lan.connection, "made at once, as before")
        XCTAssertFalse(lan.throughTailnet)
        lan.cancel()

        let cancelled = TailnetConnectionSlot(to: .hostPort(host: "100.64.0.2", port: 9004), using: .tcp, tailnet: tailnet)
        XCTAssertTrue(cancelled.throughTailnet)
        XCTAssertNil(cancelled.connection)
        cancelled.cancel()
        do {
            _ = try await cancelled.resolve()
            XCTFail("a cancelled slot makes no connection")
        } catch {}
        XCTAssertNil(cancelled.connection)

        let slot = TailnetConnectionSlot(to: .hostPort(host: "100.64.0.2", port: 9004), using: .tcp, tailnet: tailnet)
        let connection = try await slot.resolve()
        XCTAssertEqual(TailnetRoute.host(of: connection.endpoint), "127.0.0.1")
        slot.cancel()

        // Chosen while the node ran; the node stops before the dial.
        let late = TailnetConnectionSlot(to: .hostPort(host: "100.64.0.2", port: 9004), using: .tcp, tailnet: tailnet)
        XCTAssertTrue(late.throughTailnet)
        node.set(TailnetStatus(state: .stopped))
        let stopped = await eventually { !tailnet.routes(host: "100.64.0.2") }
        XCTAssertTrue(stopped)
        do {
            _ = try await late.resolve()
            XCTFail("it fails instead of dialing 100.64.0.2 some other way")
        } catch {}
        XCTAssertNil(late.connection)
        await tailnet.setEnabled(false)
    }

    func testDialsWaitingOnTheNodeAreBounded() async throws {
        let node = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"]), peers: [receiver]))
        node.dialDelay = 300_000_000
        let tailnet = controller(node)
        await tailnet.setEnabled(true)
        _ = await eventually { tailnet.routes(host: "100.64.0.2") }

        let waiting = (0..<IntegratedTailnet.maxPendingDials).map { _ in
            Task { try await tailnet.dial(host: "100.64.0.2", port: 9001) }
        }
        let allWaiting = await eventually { node.dialsStarted == IntegratedTailnet.maxPendingDials }
        XCTAssertTrue(allWaiting)
        do {
            _ = try await tailnet.dial(host: "100.64.0.2", port: 9001)
            XCTFail("one more dial must fail at once")
        } catch {
            XCTAssertEqual(error as? TailnetRelayError, .tooManyConnections)
        }
        for task in waiting { _ = try? await task.value }
        let again = try await tailnet.dial(host: "100.64.0.2", port: 9001)
        XCTAssertGreaterThan(again, 0, "slots come back when the dials end")
        await tailnet.setEnabled(false)
    }

    func testRelayedConnectionsAreRemoteTunnelsNotUSBOrLoopback() {
        XCTAssertEqual(ConnectionRoute.classify(isUSB: true, interfaceNames: ["lo0"], remoteEndpointDescription: "127.0.0.1:50000"),
                       .usb, "an ordinary loopback peer is still USB")
        XCTAssertEqual(ConnectionRoute.classify(isUSB: true, interfaceNames: ["lo0"], remoteEndpointDescription: "100.64.0.2",
                                                throughTailnetNode: true), .remote)
        XCTAssertEqual(ConnectionRoute.classify(isUSB: false, interfaceNames: ["lo0"], remoteEndpointDescription: "127.0.0.1:9001",
                                                throughTailnetNode: true), .remote)

        let loopback = NetworkCost.PathFlags(usesWired: true, usesLoopback: true)
        let plain = NetworkCost.endpointReport(loopback, reachability: .remote)
        let relayed = NetworkCost.endpointReport(TailnetRoute.relayedPathFlags(loopback), reachability: .remote)
        XCTAssertEqual(plain.interface, .wired)
        XCTAssertEqual(relayed.interface, .tunnel, "the tailnet's underlay may be cellular: never reported as an unmetered wire")
        XCTAssertNotEqual(relayed.cost, plain.cost)
    }

    func testTheAddressReportAddsTheNodesAddresses() {
        XCTAssertEqual(RemoteEndpointsWire.ownAddresses(system: [], integrated: ["fd7a:115c:a1e0::1", "100.64.0.1"]),
                       ["100.64.0.1", "fd7a:115c:a1e0::1"])
        XCTAssertEqual(RemoteEndpointsWire.ownAddresses(system: ["100.64.0.1"], integrated: ["100.64.0.1", "100.70.0.3"]),
                       ["100.64.0.1", "100.70.0.3"], "an address both report is listed once")
        XCTAssertEqual(RemoteEndpointsWire.ownAddresses(system: [], integrated: []), [])
        XCTAssertEqual(RemoteEndpointsWire.ownAddresses(system: ["100.80.0.9"], integrated: ["100.64.0.1"]),
                       ["100.64.0.1", "100.80.0.9"], "the node's first: a peer that tries only the first IPv4 reaches it")
    }

    func testOnlyTheListenerThatHoldsAPortStopsServingIt() {
        final class Owner {}
        let old = Owner(), new = Owner()
        let port: UInt16 = 61_917
        TailnetServing.update(ObjectIdentifier(old), port: port, state: .ready)
        XCTAssertTrue(TailnetServing.isServing(port))
        TailnetServing.update(ObjectIdentifier(new), port: port, state: .ready)
        TailnetServing.update(ObjectIdentifier(old), port: port, state: .cancelled)
        XCTAssertTrue(TailnetServing.isServing(port), "a replaced listener's late cancel leaves the new one serving")
        TailnetServing.update(ObjectIdentifier(new), port: port, state: .failed(.posix(.EADDRINUSE)))
        XCTAssertFalse(TailnetServing.isServing(port))
        XCTAssertFalse(TailnetServing.isServing(port &+ 1))
    }

    // MARK: - Off, relaunch, sign out

    func testTurningItOffStopsTheNodeButKeepsItsLoginForNextTime() async {
        let node = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"])))
        let tailnet = controller(node)
        await tailnet.setEnabled(true)
        _ = await eventually { tailnet.phase == .running(addresses: ["100.64.0.1"]) }
        await tailnet.setEnabled(false)
        XCTAssertEqual(node.closes, 1)
        XCTAssertEqual(node.logouts, 0)
        XCTAssertFalse(tailnet.isEnabled)
    }

    func testARelaunchResumesItOnlyIfItWasLeftOn() async {
        let first = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"])))
        let before = controller(first)
        await before.setEnabled(true)
        _ = await eventually { before.phase == .running(addresses: ["100.64.0.1"]) }

        let second = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"])))
        let relaunched = controller(second)
        relaunched.resumeIfEnabled()
        let resumed = await eventually { relaunched.phase == .running(addresses: ["100.64.0.1"]) }
        XCTAssertTrue(resumed)
        await relaunched.setEnabled(false)
        await before.setEnabled(false)
    }

    func testSigningOutLogsTheRunningNodeOutAndTurnsTheOptionOff() async {
        let node = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"]), peers: [receiver]))
        let tailnet = controller(node)
        await tailnet.setEnabled(true)
        _ = await eventually { tailnet.phase == .running(addresses: ["100.64.0.1"]) }
        await tailnet.signOut()
        XCTAssertEqual(node.logouts, 1)
        XCTAssertEqual(node.closesBeforeLogout, 0, "the node is still up when it logs out, so it leaves the tailnet")
        XCTAssertFalse(tailnet.isEnabled)
        XCTAssertEqual(tailnet.phase, .off)
        XCTAssertFalse(tailnet.routes(host: "100.64.0.2"))
        XCTAssertNil(tailnet.signOutProblem)
    }

    func testASignOutTheControlServerDidNotConfirmIsSaid() async {
        let node = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"])))
        node.failLogout = true
        let tailnet = controller(node)
        await tailnet.setEnabled(true)
        _ = await eventually { tailnet.phase == .running(addresses: ["100.64.0.1"]) }
        await tailnet.signOut()
        XCTAssertEqual(tailnet.phase, .off)
        XCTAssertNotNil(tailnet.signOutProblem, "the person learns the device may still be in the tailnet")
        await tailnet.setEnabled(true)
        XCTAssertNil(tailnet.signOutProblem)
        await tailnet.setEnabled(false)
    }

    func testANewNodeWaitsUntilTheLastOneHasClosed() async {
        let events = Counter()
        let node = FakeNode(status: TailnetStatus(state: .running(addresses: ["100.64.0.1"])))
        node.closeDelay = 200_000_000
        node.events = events
        let tailnet = IntegratedTailnet(hostname: "mac", services: [], defaults: defaults, pollInterval: 0.01,
                                        retryInterval: 0.01, isServing: { _ in true }) { _ in
            events.add("made")
            return .success(node)
        }
        await tailnet.setEnabled(true)
        _ = await eventually { tailnet.phase == .running(addresses: ["100.64.0.1"]) }

        let off = Task { await tailnet.setEnabled(false) }
        let closing = await eventually { events.values.contains("closing") }
        XCTAssertTrue(closing)
        await tailnet.setEnabled(true)   // turned on again while the old node is still closing
        await off.value
        let remade = await eventually { events.values.filter { $0 == "made" }.count == 2 }
        XCTAssertTrue(remade)
        XCTAssertEqual(events.values, ["made", "closing", "closed", "made"],
                       "two nodes never share the state directory")
        let running = await eventually { tailnet.phase == .running(addresses: ["100.64.0.1"]) }
        XCTAssertTrue(running, "and the late end of turning it off doesn't hide the new run")
        await tailnet.setEnabled(false)
    }

    // MARK: - Names

    func testHostNamesAreDNSLabels() {
        XCTAssertEqual(IntegratedTailnet.tailnetHostname("Sam’s iPad Pro (M4)"), "sam-s-ipad-pro-m4")
        XCTAssertEqual(IntegratedTailnet.tailnetHostname("  "), "meowdisplay")
        XCTAssertEqual(IntegratedTailnet.tailnetHostname("ЖЖЖ"), "meowdisplay")
        XCTAssertEqual(IntegratedTailnet.tailnetHostname(String(repeating: "a", count: 80)).count, 63)
    }

    func testErrorsShownToThePersonCarryNoDetailFromTailscale() {
        let detail = "visit https://login.tailscale.com/a/secret to authenticate"
        let shown = IntegratedTailnet.describe(LibTailscaleNode.Failure.call("start", detail))
        XCTAssertEqual(shown, "start failed")
        XCTAssertFalse("\(LibTailscaleNode.Failure.call("dial", detail))".contains("https"),
                       "nor when a failure is interpolated into a log line")
    }

    func testTheLoadedFrameworkIsFoundOnEveryPlatformsLayout() {
        XCTAssertTrue(TailnetLibrary.isFrameworkBinary("/A.app/Frameworks/MeowTailnet.framework/MeowTailnet"), "iOS")
        XCTAssertTrue(TailnetLibrary.isFrameworkBinary(
            "/A.app/Contents/Frameworks/MeowTailnet.framework/Versions/A/MeowTailnet"), "macOS, as dyld names it")
        XCTAssertTrue(TailnetLibrary.isFrameworkBinary("/A.app/Contents/Frameworks/MeowTailnet.framework/MeowTailnet"))
        XCTAssertFalse(TailnetLibrary.isFrameworkBinary("/usr/lib/libMeowTailnet.dylib"))
        XCTAssertFalse(TailnetLibrary.isFrameworkBinary("/A.framework/MeowTailnet"))
        XCTAssertFalse(TailnetLibrary.isFrameworkBinary("/MeowTailnet.framework/Resources/MeowTailnet"))
    }

    func testTailscaleEnvironmentVariablesNeverReachTheNode() {
        // A deliberately invalid value, not shaped like a Tailscale key, so secret scanning has nothing to flag.
        setenv("TS_AUTHKEY", "invalid-auth-fixture", 1)
        setenv("TS_CONTROL_URL", "https://control.example", 1)
        setenv("MEOW_TEST_KEEP", "1", 1)
        TailnetLibrary.scrubTailscaleEnvironment()
        XCTAssertNil(getenv("TS_AUTHKEY"))
        XCTAssertNil(getenv("TS_CONTROL_URL"))
        XCTAssertNotNil(getenv("MEOW_TEST_KEEP"), "nothing else is touched")
        unsetenv("MEOW_TEST_KEEP")
    }

    func testOnlyHTTPSLoginPagesAreOffered() {
        XCTAssertTrue(LibTailscaleNode.isLoginURL(URL(string: "https://login.tailscale.com/a/abc")!))
        XCTAssertTrue(LibTailscaleNode.isLoginURL(URL(string: "http://127.0.0.1:4000/auth/abc")!))
        XCTAssertFalse(LibTailscaleNode.isLoginURL(URL(string: "http://login.tailscale.com/a/abc")!))
        XCTAssertFalse(LibTailscaleNode.isLoginURL(URL(string: "file:///etc/passwd")!))
        XCTAssertFalse(LibTailscaleNode.isLoginURL(URL(string: "javascript:alert(1)")!))
    }

    func testTheStatusJSONGivesTheSignedInAccount() {
        let json = #"{"BackendState":"Running","TailscaleIPs":["100.64.0.1"],"Self":{"UserID":42},"#
            + #""User":{"42":{"LoginName":"jane@example.com"},"7":{"LoginName":"other@example.com"}},"#
            + #""CurrentTailnet":{"Name":"jane@example.com"}}"#
        let status = LibTailscaleNode.status(fromStatusJSON: Data(json.utf8))
        XCTAssertEqual(status.account, TailnetAccount(loginName: "jane@example.com", tailnetName: "jane@example.com"))
        let unknownUser = #"{"BackendState":"Running","Self":{"UserID":1},"User":{"2":{"LoginName":"x@y.z"}}}"#
        XCTAssertNil(LibTailscaleNode.status(fromStatusJSON: Data(unknownUser.utf8)).account, "only the node's own user")
        XCTAssertNil(LibTailscaleNode.status(fromStatusJSON: Data(#"{"BackendState":"NeedsMachineAuth","Self":{"UserID":42},"User":{"42":{"LoginName":"a@b.c"}}}"#.utf8)).account,
                     "only while running")
    }

    func testAccountNamesAreMaskedByDefault() {
        XCTAssertEqual(TailnetAccount.masked("jane.doe@gmail.com"), "j•••@g•••.com")
        XCTAssertEqual(TailnetAccount.masked("jane@mail.example.co.uk"), "j•••@m•••.uk")
        XCTAssertEqual(TailnetAccount.masked("octocat@github"), "o•••@github")
        XCTAssertEqual(TailnetAccount.masked("tailnet-name"), "t•••")
        XCTAssertEqual(TailnetAccount.masked("@x.com"), "•••@x•••.com")
        XCTAssertEqual(TailnetAccount.masked(""), "•••")
        XCTAssertFalse(TailnetAccount.masked("jane.doe@gmail.com").contains("jane"))
    }

    func testTheStatusJSONGivesStatesAndPeers() {
        func status(_ json: String) -> TailnetStatus {
            LibTailscaleNode.status(fromStatusJSON: Data(json.utf8))
        }
        XCTAssertEqual(status(#"{"BackendState":"NeedsMachineAuth"}"#).state, .needsApproval)
        XCTAssertEqual(status(#"{"BackendState":"NeedsLogin","AuthURL":"http://evil.example/a"}"#).state, .starting)
        let running = status("""
        {"BackendState":"Running","TailscaleIPs":["100.64.0.1"],"Peer":{
          "nodekey:b":{"HostName":"ipad","DNSName":"ipad.tail1234.ts.net.","TailscaleIPs":["100.64.0.2"],"Online":true},
          "nodekey:a":{"HostName":"","DNSName":"","TailscaleIPs":["100.64.0.3"]},
          "nodekey:c":{"HostName":"no-address","TailscaleIPs":[]}}}
        """)
        XCTAssertEqual(running.state, .running(addresses: ["100.64.0.1"]))
        XCTAssertEqual(running.peers.map(\.name), ["100.64.0.3", "ipad"],
                       "sorted by name; a peer without a name is listed by its address; one without addresses is left out")
        XCTAssertEqual(running.peer(for: "100.64.0.2")?.dnsName, "ipad.tail1234.ts.net")
        XCTAssertEqual(running.peer(for: "100.64.0.2")?.online, true)
        XCTAssertEqual(running.peer(for: "100.64.0.3")?.online, false)
        XCTAssertNil(running.peer(for: "100.64.0.9"))
        XCTAssertEqual(status(#"{"BackendState":"NeedsLogin","Peer":{"k":{"HostName":"x","TailscaleIPs":["100.64.0.5"]}}}"#).peers,
                       [], "peers are only listed while the node runs")
    }

    // MARK: - Helpers

    /// Whether the far end closes `fd` within five seconds, as long as `eventually` waits.
    /// Polls without blocking: the refusal runs on a cooperative thread too, and a
    /// busy runner can take longer than a second to get to it.
    private func closesSoon(_ fd: Int32) async -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while true {
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&poller, 1, 0) > 0 {
                var byte: UInt8 = 0
                return read(fd, &byte, 1) == 0
            }
            guard Date() < deadline else { return false }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private func connectLoopback(_ port: UInt16) -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if result != 0 { close(fd); return -1 }
        return fd
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var values: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    func add(_ value: String) { lock.lock(); stored.append(value); lock.unlock() }
}

/// A node that does what the test says: scripted status, socketpair connections.
final class FakeNode: TailnetNode, @unchecked Sendable {
    private let lock = NSLock()
    private var current: TailnetStatus
    private var started = 0
    private var closed = 0
    private var loggedOut = 0
    private var closedBeforeLogout = 0
    private var dialed: [String] = []
    private var far: [Int32] = []
    private var opened: [FakeListener] = []
    private var ports: [UInt16] = []
    private var calls: [UInt16] = []
    private var held: UInt16?
    var failStarts = 0
    var failLogout = false
    var dialDelay: UInt64 = 0
    var closeDelay: UInt64 = 0
    var events: Counter?
    private var dialing = 0

    init(status: TailnetStatus = TailnetStatus(state: .starting)) { current = status }
    deinit { far.forEach { Darwin.close($0) } }

    private func synced<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    func set(_ status: TailnetStatus) { synced { current = status } }
    var starts: Int { synced { started } }
    var closes: Int { synced { closed } }
    var logouts: Int { synced { loggedOut } }
    var closesBeforeLogout: Int { synced { closedBeforeLogout } }
    var dials: [String] { synced { dialed } }
    var dialsStarted: Int { synced { dialing } }
    var farEnds: [Int32] { synced { far } }
    var listeners: [FakeListener] { synced { opened } }
    var listenedPorts: [UInt16] { synced { ports } }
    /// Ports `listen` was called for, including one still held.
    var listenCalls: [UInt16] { synced { calls } }
    /// A `listen` on this port waits until it is set to another value (or nil).
    var heldPort: UInt16? {
        get { synced { held } }
        set { synced { held = newValue } }
    }

    func start() async throws {
        let fail: Bool = synced {
            started += 1
            if failStarts > 0 { failStarts -= 1; return true }
            return false
        }
        if fail { throw LibTailscaleNode.Failure.timedOut }
    }

    func status() async -> TailnetStatus { synced { current } }

    func dial(host: String, port: UInt16) async throws -> TailnetConnection {
        synced { dialing += 1 }
        if dialDelay > 0 { try? await Task.sleep(nanoseconds: dialDelay) }
        var pair: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw TailnetRelayError.noConnection }
        synced {
            dialed.append("\(host):\(port)")
            far.append(pair[1])
        }
        return TailnetConnection(fileDescriptor: pair[0], remoteAddress: nil)
    }

    func listen(port: UInt16) async throws -> any TailnetListening {
        synced { calls.append(port) }
        while heldPort == port { try await Task.sleep(nanoseconds: 2_000_000) }
        let listener = FakeListener()
        synced {
            opened.append(listener)
            ports.append(port)
        }
        return listener
    }

    func close() async {
        events?.add("closing")
        if closeDelay > 0 { try? await Task.sleep(nanoseconds: closeDelay) }
        synced { closed += 1 }
        events?.add("closed")
    }

    func logout() async throws {
        synced {
            loggedOut += 1
            closedBeforeLogout = closed
        }
        if failLogout { throw LibTailscaleNode.Failure.logoutUnconfirmed }
    }
}

final class FakeListener: TailnetListening, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [TailnetConnection] = []
    private var closed = false
    private var failed = false

    var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }

    /// The next `accept` throws, as libtailscale's does after a record it could not read whole.
    func fail() {
        lock.lock()
        failed = true
        lock.unlock()
    }

    /// A connection from `peer`; returns the peer's end.
    func deliver(from peer: String) throws -> Int32 {
        var pair: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw TailnetRelayError.noConnection }
        lock.lock()
        queue.append(TailnetConnection(fileDescriptor: pair[0], remoteAddress: peer))
        lock.unlock()
        return pair[1]
    }

    func accept() async throws -> TailnetConnection {
        while true {
            if let next = try take() { return next }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    private func take() throws -> TailnetConnection? {
        lock.lock()
        defer { lock.unlock() }
        if closed || failed { throw TailnetRelayError.closed }
        return queue.isEmpty ? nil : queue.removeFirst()
    }

    func close() {
        lock.lock()
        closed = true
        let pending = queue
        queue = []
        lock.unlock()
        pending.forEach { Darwin.close($0.fileDescriptor) }
    }
}

/// A plain TCP listener on 127.0.0.1 standing in for the app's own listener.
final class LoopbackListener {
    let fd: Int32
    let port: UInt16

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        self.fd = fd
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer -> Bool in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && listen(fd, 8) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard bound else {
            close(fd)
            throw TailnetRelayError.socket("bind", errno)
        }
        port = UInt16(bigEndian: address.sin_port)
    }

    deinit { close(fd) }

    func accept() throws -> (Int32, UInt16) {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let accepted = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(fd, $0, &length) }
        }
        guard accepted >= 0 else { throw TailnetRelayError.socket("accept", errno) }
        return (accepted, UInt16(bigEndian: address.sin_port))
    }

    /// Whether a connection is waiting to be accepted (a short poll).
    func hasPendingConnection() -> Bool {
        var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        return poll(&poller, 1, 100) > 0
    }
}
