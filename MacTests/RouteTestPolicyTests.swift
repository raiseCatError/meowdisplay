import Network
import XCTest

final class RouteTestPolicyTests: XCTestCase {
    func testTheLaunchEnvironmentChoosesThePolicyAndAnythingElseIsAutomatic() {
        XCTAssertEqual(RouteTestPolicy(environment: [:]), .automatic)
        XCTAssertEqual(RouteTestPolicy(environment: ["MEOW_ROUTE_POLICY": "builtin"]), .builtInTailscale)
        XCTAssertEqual(RouteTestPolicy(environment: ["MEOW_ROUTE_POLICY": "External"]), .externalTailscale)
        XCTAssertEqual(RouteTestPolicy(environment: ["MEOW_ROUTE_POLICY": "remote"]), .remote)
        XCTAssertEqual(RouteTestPolicy(environment: ["MEOW_ROUTE_POLICY": "local"]), .local)
        XCTAssertEqual(RouteTestPolicy(environment: ["MEOW_ROUTE_POLICY": "lan-please"]), .automatic)
    }

    func testEachPolicyAllowsOnlyItsRoutes() {
        let cases: [(ConnectionRoute, Bool)] = [(.usb, false), (.lan, false), (.awdl, false), (.remote, false), (.remote, true)]
        let expected: [RouteTestPolicy: [Bool]] = [
            .automatic: [true, true, true, true, true],
            .local: [false, true, true, false, false],
            .remote: [false, false, false, true, true],
            .builtInTailscale: [false, false, false, false, true],
            .externalTailscale: [false, false, false, true, false],
        ]
        for (policy, answers) in expected {
            for ((route, node), answer) in zip(cases, answers) {
                XCTAssertEqual(policy.allows(route, throughTailnetNode: node), answer, "\(policy) \(route) node=\(node)")
            }
        }
    }

    func testARemoteDialMustBeATailscaleAddressOrTheNode() {
        // A Bonjour result (no host) and a saved LAN hint never stand in for the remote path.
        for policy in [RouteTestPolicy.remote, .builtInTailscale, .externalTailscale] {
            XCTAssertFalse(policy.allowsDial(host: nil, throughTailnetNode: false), "\(policy) bonjour")
            XCTAssertFalse(policy.allowsDial(host: "192.168.1.20", throughTailnetNode: false), "\(policy) LAN hint")
        }
        XCTAssertTrue(RouteTestPolicy.remote.allowsDial(host: "100.101.2.3", throughTailnetNode: false))
        XCTAssertTrue(RouteTestPolicy.remote.allowsDial(host: "fd7a:115c:a1e0::12", throughTailnetNode: false))
        XCTAssertTrue(RouteTestPolicy.remote.allowsDial(host: "100.101.2.3", throughTailnetNode: true))
        XCTAssertTrue(RouteTestPolicy.builtInTailscale.allowsDial(host: "100.101.2.3", throughTailnetNode: true))
        XCTAssertFalse(RouteTestPolicy.builtInTailscale.allowsDial(host: "100.101.2.3", throughTailnetNode: false))
        XCTAssertTrue(RouteTestPolicy.externalTailscale.allowsDial(host: "100.101.2.3", throughTailnetNode: false))
        XCTAssertFalse(RouteTestPolicy.externalTailscale.allowsDial(host: "100.101.2.3", throughTailnetNode: true))
        // 100.0.0.0/10's neighbours are not Tailscale.
        XCTAssertFalse(RouteTestPolicy.remote.allowsDial(host: "100.63.255.1", throughTailnetNode: false))
        XCTAssertFalse(RouteTestPolicy.remote.allowsDial(host: "100.128.0.1", throughTailnetNode: false))
    }

    func testLocalAndAutomaticDialsAreUnchanged() {
        XCTAssertTrue(RouteTestPolicy.local.allowsDial(host: nil, throughTailnetNode: false))
        XCTAssertTrue(RouteTestPolicy.local.allowsDial(host: "192.168.1.20", throughTailnetNode: false))
        XCTAssertFalse(RouteTestPolicy.local.allowsDial(host: "100.101.2.3", throughTailnetNode: false))
        XCTAssertFalse(RouteTestPolicy.local.allowsDial(host: "100.101.2.3", throughTailnetNode: true))
        XCTAssertTrue(RouteTestPolicy.local.forbidsTailnetNode)
        for (host, node) in [(nil, false), ("192.168.1.20", false), ("100.101.2.3", true)] as [(String?, Bool)] {
            XCTAssertTrue(RouteTestPolicy.automatic.allowsDial(host: host, throughTailnetNode: node))
        }
        XCTAssertFalse(RouteTestPolicy.automatic.forbidsTailnetNode)
    }

    func testOnlyRemotePoliciesStopAdvertisingLocally() {
        XCTAssertTrue(RouteTestPolicy.automatic.advertisesLocally)
        XCTAssertTrue(RouteTestPolicy.local.advertisesLocally)
        XCTAssertFalse(RouteTestPolicy.remote.advertisesLocally)
        XCTAssertFalse(RouteTestPolicy.builtInTailscale.advertisesLocally)
        XCTAssertFalse(RouteTestPolicy.externalTailscale.advertisesLocally)
    }

    func testAnInboundConnectionIsClassifiedFromItsSource() {
        func route(_ host: String) -> (ConnectionRoute, Bool) {
            let r = RouteTestPolicy.inboundRoute(remote: .hostPort(host: NWEndpoint.Host(host), port: 50_000), listenerPort: 9001)
            return (r.route, r.throughTailnetNode)
        }
        XCTAssertTrue(route("192.168.1.20") == (.lan, false))
        XCTAssertTrue(route("100.101.2.3") == (.remote, false))
        XCTAssertTrue(route("fd7a:115c:a1e0::12") == (.remote, false))
        // No integrated node here: a loopback source is USB, never Remote.
        XCTAssertTrue(route("127.0.0.1") == (.usb, false))
    }

    @MainActor
    func testTheMacPolicySetsTheRouteToggles() {
        let overrides = RouteOverrides.shared
        defer { overrides.resetAll(); RouteTestPolicy.current = .automatic }
        overrides.policy = .local
        XCTAssertEqual(RouteTestPolicy.current, .local)
        XCTAssertEqual([overrides.isAllowed(.usb), overrides.isAllowed(.lan), overrides.isAllowed(.awdl), overrides.isAllowed(.remote)],
                       [false, true, true, false])
        overrides.policy = .builtInTailscale
        XCTAssertEqual([overrides.isAllowed(.usb), overrides.isAllowed(.lan), overrides.isAllowed(.awdl), overrides.isAllowed(.remote)],
                       [false, false, false, true])
        overrides.resetAll()
        XCTAssertEqual(RouteTestPolicy.current, .automatic)
        XCTAssertTrue([ConnectionRoute.usb, .lan, .awdl, .remote].allSatisfy(overrides.isAllowed))
    }
}
