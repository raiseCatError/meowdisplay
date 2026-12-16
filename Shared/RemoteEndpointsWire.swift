import CryptoKit
import Foundation

/// `remoteEndpoints` (PROTOCOL.md 6.17; Android: RemoteEndpointsWire.kt): after admission, each side
/// tells the other where it can be reached over Tailscale, so automatic Remote Access needs no typed
/// address. Additive and capability-gated: the Mac lists `welcomeFeature` in `welcome.features`, a
/// receiver sends `hello.remoteEndpoints: 1`, and neither sends the message unless the other said so.
///
/// A report is a routing hint about the sender itself: no ports, no peer field, never anyone else's
/// address. It is filtered (`TailnetEndpointFilter`), kept apart from typed addresses
/// (`AutomaticRemoteEndpointStore`), and only ever dialed through the same pinned handshake.
enum RemoteEndpointsWire {
    static let type = "remoteEndpoints"
    static let welcomeFeature = "remoteEndpoints"
    static let helloField = "remoteEndpoints"
    static let helloVersion = 1

    /// A larger frame is dropped whole.
    static let maxFrameBytes = 1024
    /// More values than this in either list drops the message (the filter keeps fewer still).
    static let maxListedValues = 8
    static let maxValueLength = 253
    /// A side sends at most one report per this interval, and ignores reports closer together.
    static let minInterval: TimeInterval = 10

    struct Report: Equatable, Sendable {
        var names: [String] = []
        var ips: [String] = []
        /// Which of `ips` belong to the reporting side's built-in Tailscale node (the rest are its
        /// Tailscale app's). Additive `node` key: a receiver that ignores it still gets every address.
        var node: [String] = []
        var nodeID: String? = nil

        /// Nothing to report (no Tailscale, or automatic Remote Access turned off): the receiving
        /// side forgets what it learned from this peer.
        var isEmpty: Bool { names.isEmpty && ips.isEmpty }
    }

    static let nodeField = "node"

    static func message(_ report: Report) -> [String: Any] {
        var message: [String: Any] = ["type": type, "names": report.names, "ips": report.ips]
        if !report.node.isEmpty { message[nodeField] = report.node }
        if let id = report.nodeID, !report.node.isEmpty { message["nodeID"] = id }
        return message
    }

    /// The report in a control frame, filtered, or nil when the frame is dropped.
    static func decode(frame: Data, tailnet: String? = nil) -> Report? {
        guard frame.count <= maxFrameBytes,
              let object = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
              object["type"] as? String == type,
              let names = list(object["names"]), let ips = list(object["ips"]),
              let node = list(object[nodeField]) else { return nil }
        let kept = TailnetEndpointFilter.filter(names: names, addresses: ips, tailnet: tailnet)
        let own = nodeSubset(node, of: kept.addresses)
        let id = object["nodeID"] as? String
        return Report(names: kept.names, ips: kept.addresses, node: own,
                      nodeID: !own.isEmpty && (1...128).contains(id?.utf8.count ?? 0) ? id : nil)
    }

    /// The `node` entries that are also kept `ips`, in their normalized form.
    static func nodeSubset(_ node: [String], of ips: [String]) -> [String] {
        let normalized = Set(TailnetEndpointFilter.filter(names: [], addresses: node).addresses)
        return ips.filter { normalized.contains($0) }
    }

    private static func list(_ value: Any?) -> [String]? {
        guard let value else { return [] }
        // JSONSerialization reads `[5]` as [NSNumber]; only real strings pass.
        guard let array = value as? [Any], array.count <= maxListedValues else { return nil }
        var out: [String] = []
        for element in array {
            guard let string = element as? String, !(element is NSNumber),
                  string.utf8.count <= maxValueLength else { return nil }
            out.append(string)
        }
        return out
    }

    /// The pin a stored report is bound to: SHA-256 of the peer's pinned SPKI, hex.
    static func pinDigest(_ spki: Data) -> String {
        SHA256.hash(data: spki).map { String(format: "%02x", $0) }.joined()
    }
}

/// One report per `RemoteEndpointsWire.minInterval` from a peer; the rest are ignored.
struct RemoteEndpointsRateGate: Equatable {
    private(set) var lastAccepted: TimeInterval?

    mutating func admit(now: TimeInterval) -> Bool {
        if let lastAccepted, now - lastAccepted < RemoteEndpointsWire.minInterval, now >= lastAccepted { return false }
        lastAccepted = now
        return true
    }
}

extension RemoteEndpointsWire {
    /// What this side reports: its tunnel addresses and, while it runs, its integrated Tailscale
    /// node's, or nothing when automatic Remote Access is off.
    static func ownReport(_ role: RolePreferences,
                          integrated: [String]? = nil) -> Report {
        guard AutomaticRemoteAccessPreference.isEnabled(role) else { return Report() }
        let status = TailnetRoute.current?.runningStatus
        let addresses: [String]
        if let integrated { addresses = integrated }
        else if case .running(let current)? = status?.state { addresses = current }
        else { addresses = [] }
        let ips = ownAddresses(system: TailnetInterfaces.current(), integrated: addresses)
        return Report(ips: ips, node: nodeSubset(addresses, of: ips), nodeID: integrated == nil ? status?.ownNodeID : nil)
    }

    /// The integrated node's addresses, then the system's tunnel addresses, IPv4 first, without
    /// repeats and capped as a report is. The node's come first: a peer that tries only the first
    /// IPv4 address (Android 2.0) reaches the node from its tailnet whether that peer runs the
    /// node or a Tailscale app, while a system tunnel address may be in another network.
    static func ownAddresses(system: [String], integrated: [String]) -> [String] {
        var seen = Set<String>()
        let all = (integrated + system).filter { seen.insert($0.lowercased()).inserted }
        let ordered = all.filter { !$0.contains(":") } + all.filter { $0.contains(":") }
        return TailnetEndpointFilter.filter(names: [], addresses: ordered).addresses
    }
}

/// This side's own reports: once per connection and again whenever its addresses change (a
/// built-in node that starts mid-session), never two within the peer's rate limit (a report the
/// limit would drop waits for a later check).
struct RemoteEndpointsOutbox: Equatable {
    private(set) var lastSentAt: TimeInterval?
    private(set) var lastConnection: UInt64?
    private(set) var lastReport: RemoteEndpointsWire.Report?

    mutating func shouldSend(connection: UInt64, report: RemoteEndpointsWire.Report, now: TimeInterval) -> Bool {
        if lastConnection == connection, lastReport == report { return false }
        if let lastSentAt, now >= lastSentAt, now - lastSentAt < RemoteEndpointsWire.minInterval { return false }
        lastConnection = connection
        lastReport = report
        lastSentAt = now
        return true
    }
}
