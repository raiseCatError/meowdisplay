import XCTest

/// Which reported address is dialed, by verified family (Android: AutomaticRemoteRoutesTest, same cases).
final class AutomaticRemoteRoutesTests: XCTestCase {
    private let names = ["mac.tail1.ts.net"]
    private let ips = ["fd7a:115c:a1e0::1", "100.64.0.1"]

    func testOnlyVerifiedFamiliesAreUsedNamesFirstThenIPv4ThenIPv6() {
        XCTAssertEqual(AutomaticRemoteRoutes.host(names: names, ips: ips, families: .android), "100.64.0.1")
        XCTAssertNil(AutomaticRemoteRoutes.host(names: names, ips: ips, families: .none))
        XCTAssertEqual(AutomaticRemoteRoutes.host(names: names, ips: ips, families: .init(ipv4: true, ipv6: true, names: true)), "mac.tail1.ts.net")
        XCTAssertEqual(AutomaticRemoteRoutes.host(names: names, ips: ips, families: .init(ipv4: false, ipv6: true, names: false)), "fd7a:115c:a1e0::1")
        XCTAssertNil(AutomaticRemoteRoutes.host(names: [], ips: ["fd7a:115c:a1e0::1"], families: .android), "no IPv4 reported")
    }

    func testOnlyAndroidDialingIsVerifiedSoFar() {
        XCTAssertEqual(TailnetFamilies.macDialing(device: "Android"), .android)
        for device in ["iPhone", "iPad", "Mac", nil] {
            XCTAssertEqual(TailnetFamilies.macDialing(device: device), .none, "\(device ?? "nil")")
        }
        XCTAssertEqual(TailnetFamilies.appleReceiverKnocking, .none)
    }

    func testCurrentNodeIdentityWinsAfterAddressChangeAndRejectsReassignment() {
        let peer = TailnetPeer(name: "same-name", addresses: ["100.64.0.42"], dnsName: nil, online: true, nodeID: "node-A")
        let other = TailnetPeer(name: "same-name", addresses: ["100.64.0.7"], dnsName: nil, online: true, nodeID: "node-B")
        let live = TailnetStatus(state: .running(addresses: ["100.64.0.1"]), peers: [other, peer])
        XCTAssertEqual(live.reportedNodeHost(id: "node-A", addresses: ["100.64.0.7"]), "100.64.0.42")
        XCTAssertNil(live.reportedNodeHost(id: "absent", addresses: ["100.64.0.7"]))
        XCTAssertEqual(live.reportedNodeHost(id: nil, addresses: ["100.64.0.42"]), "100.64.0.42")
        XCTAssertNil(live.reportedNodeHost(id: nil, addresses: ["100.64.0.99"]))
        XCTAssertNil(TailnetStatus(state: .stopped, peers: [peer]).reportedNodeHost(id: "node-A", addresses: []))
    }

    func testOfflineReportDoesNotBlockDiscoveryOfARecreatedMac() {
        let old = TailnetPeer(name: "mac-deadbeef", addresses: ["100.64.0.7"], dnsName: nil, online: false, nodeID: "old")
        let new = TailnetPeer(name: "renamed-deadbeef", addresses: ["100.64.0.8"], dnsName: nil, online: true, nodeID: "new")
        var status = TailnetStatus(state: .running(addresses: []), peers: [old, new])

        XCTAssertNil(status.reportedNodeHost(id: old.nodeID, addresses: old.addresses))
        XCTAssertNil(status.reportedNodeHost(id: nil, addresses: old.addresses))
        XCTAssertEqual(status.candidates(pairedName: "Mac", tag: "deadbeef"), [new])

        status.peers[0].online = true
        XCTAssertEqual(status.reportedNodeHost(id: old.nodeID, addresses: old.addresses), "100.64.0.7")
    }

    func testNameMatchesAreOnlyOnlineCandidatesAndNeverARoute() {
        let mac = TailnetPeer(name: "studio-mac", addresses: ["100.64.0.42"], dnsName: nil, online: true, nodeID: "node-A")
        let stale = TailnetPeer(name: "studio-mac", addresses: ["100.64.0.9"], dnsName: nil, online: false, nodeID: "node-old")
        let status = TailnetStatus(state: .running(addresses: ["100.64.0.1"]), peers: [stale, mac])
        XCTAssertEqual(status.candidates(pairedName: "Studio Mac", tag: nil).map(\.nodeID), ["node-A"], "an old offline node is skipped")
        XCTAssertTrue(status.candidates(pairedName: "Another Mac", tag: nil).isEmpty)
        XCTAssertTrue(status.candidates(pairedName: "", tag: nil).isEmpty)
        XCTAssertTrue(TailnetStatus(state: .stopped, peers: [mac]).candidates(pairedName: "Studio Mac", tag: nil).isEmpty)
        let crowd = (0..<4).map { TailnetPeer(name: "studio-mac", addresses: ["100.64.1.\($0)"], dnsName: nil, online: true, nodeID: "n\($0)") }
        XCTAssertTrue(TailnetStatus(state: .running(addresses: []), peers: crowd).candidates(pairedName: "Studio Mac", tag: nil).isEmpty)
    }

    func testTheKeyTagFindsARenamedMacAndSeparatesSameNamedOnes() {
        let tag = TrustStore.tailnetNodeTag(spki: Data(repeating: 7, count: 91))
        XCTAssertEqual(tag.count, 8)
        XCTAssertNotEqual(tag, TrustStore.tailnetNodeTag(spki: Data(repeating: 8, count: 91)))
        let renamed = TailnetPeer(name: IntegratedTailnet.tailnetHostname("Office Mac", tag: tag), addresses: ["100.64.0.5"],
                                  dnsName: nil, online: true, nodeID: "node-new")
        let sameName = TailnetPeer(name: "studio-mac", addresses: ["100.64.0.6"], dnsName: nil, online: true, nodeID: "node-other")
        let status = TailnetStatus(state: .running(addresses: []), peers: [sameName, renamed])
        // Paired as "Studio Mac", since renamed: the tag wins and the same-named node is not tried.
        XCTAssertEqual(status.candidates(pairedName: "Studio Mac", tag: tag).map(\.nodeID), ["node-new"])
        // A Mac from before tags is still found by name.
        XCTAssertEqual(status.candidates(pairedName: "Studio Mac", tag: "00000000").map(\.nodeID), ["node-other"])
        let long = IntegratedTailnet.tailnetHostname(String(repeating: "Mac ", count: 40), tag: tag)
        XCTAssertLessThanOrEqual(long.count, 63)
        XCTAssertTrue(long.hasSuffix("-" + tag))
        XCTAssertFalse(long.contains("--"))
    }

    func testTheMacRecordsWhatKindOfDeviceReported() throws {
        let suite = "AutomaticRemoteRoutesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let store = AutomaticRemoteEndpointStore(role: .sender, defaults: defaults)
        store.record(.init(ips: ["100.64.0.1"]), forPeerID: "A", pin: Data([1]), device: "Android")
        XCTAssertEqual(store.entry(forPeerID: "A", currentPin: Data([1]))?.device, "Android")
        XCTAssertEqual(store.peerIDs(), ["A"])
    }
}
