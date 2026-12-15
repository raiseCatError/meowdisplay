import Foundation

/// Which kinds of reported tailnet address automatic Remote Access may dial on a path (Android:
/// AutomaticRemoteRoutes.kt). A family is turned on for a path only once it has been verified on
/// real devices; a typed address is never limited by this.
struct TailnetFamilies: Equatable, Sendable {
    var ipv4: Bool
    var ipv6: Bool
    var names: Bool

    static let none = TailnetFamilies(ipv4: false, ipv6: false, names: false)

    /// The Mac dialing an Android device (9001) after its knock over Tailscale IPv4: verified live
    /// over LTE + Tailscale (handoff-2.0/COMPLETION-MATRIX.md, "Android Remote devices"). IPv6 and
    /// MagicDNS names have not been verified on this path.
    static let android = TailnetFamilies(ipv4: true, ipv6: false, names: false)

    /// The Mac dialing a receiver that said `device` in its hello. iPhone, iPad and Mac receivers
    /// accepting connections over the tailnet have not been verified on devices yet.
    static func macDialing(device: String?) -> TailnetFamilies {
        device == "Android" ? .android : .none
    }

    /// An iPhone, iPad or Mac receiver knocking its Mac (9003) over the tailnet: not verified yet.
    static let appleReceiverKnocking = TailnetFamilies.none
}

enum AutomaticRemoteRoutes {
    /// The address to use from a report, or nil: a MagicDNS name first (it survives address
    /// changes), then IPv4, then IPv6, each only where `families` allows it.
    static func host(names: [String], ips: [String], families: TailnetFamilies) -> String? {
        if families.names, let name = names.first { return name }
        if families.ipv4, let v4 = ips.first(where: { !$0.contains(":") }) { return v4 }
        if families.ipv6, let v6 = ips.first(where: { $0.contains(":") }) { return v6 }
        return nil
    }

    struct KnockEndpoint {
        let host: String
        let requiresBuiltIn: Bool
    }

    /// Resolve at each attempt so sign-out, changed pins and a changed network map take effect.
    /// Only verified routes: a node the paired Mac reported over an admitted session, or one
    /// `PairedNodeVerifier` proved with the Mac's pinned key. A matching name alone is never used.
    static func receiverEndpoint(forPeerID peerID: String, pin: Data?) -> KnockEndpoint? {
        guard let pin else { return nil }
        if AutomaticRemoteAccessPreference.isEnabled(.receiverRole),
           let status = TailnetRoute.current?.runningStatus,
           let report = AutomaticRemoteEndpointStore(role: .receiverRole).entry(forPeerID: peerID, currentPin: pin),
           let host = status.reportedNodeHost(id: report.nodeID, addresses: report.node ?? []) {
            return KnockEndpoint(host: host, requiresBuiltIn: true)
        }
        guard let manual = RemoteEndpointStore.connectRequestEndpoint(forPeerID: peerID, role: .receiverRole) else { return nil }
        return KnockEndpoint(host: manual.host, requiresBuiltIn: false)
    }

    /// Where the Mac dials `peerID`'s media listener: its typed address, else what it reported,
    /// on a verified path only and only while automatic Remote Access is on.
    static func macMediaEndpoint(forPeerID peerID: String, pin: Data?, now: Date = Date()) -> (host: String, port: UInt16, automatic: Bool)? {
        if let typed = RemoteEndpointStore.mediaEndpoint(forPeerID: peerID, role: .sender) {
            return (typed.host, typed.port, false)
        }
        guard AutomaticRemoteAccessPreference.isEnabled(.sender),
              let entry = AutomaticRemoteEndpointStore(role: .sender).entry(forPeerID: peerID, currentPin: pin, now: now),
              let host = host(names: entry.names, ips: entry.ips, families: .macDialing(device: entry.device)) else { return nil }
        return (host, WireCrypto.tlsPort, true)
    }
}

extension TailnetStatus {
    /// Online nodes that may be a paired Mac's built-in node: those whose host name ends in the
    /// tag of its pinned key (renames and recreated nodes keep it), else, for a Mac from before
    /// tags, those named like it. Only leads for `PairedNodeVerifier`, which accepts one after
    /// pinned mutual TLS. Offline nodes are skipped; more than three is treated as ambiguous.
    func candidates(pairedName: String, tag: String?) -> [TailnetPeer] {
        guard case .running = state else { return [] }
        let online = peers.filter(\.online)
        if let tag, !tag.isEmpty {
            let tagged = online.filter { $0.name.lowercased().hasSuffix("-" + tag) }
            if !tagged.isEmpty { return tagged.count <= 3 ? tagged : [] }
        }
        guard !pairedName.isEmpty else { return [] }
        let name = IntegratedTailnet.tailnetHostname(pairedName)
        let matches = online.filter { $0.name.lowercased() == name }
        return matches.count <= 3 ? matches : []
    }
}

/// Finds a paired Mac's built-in node before any session has reported it, so Remote Access sets
/// itself up once both devices are signed in. A node whose name matches the paired Mac is only a
/// candidate: it is saved as the Mac's route after it answers the availability check with the
/// Mac's pinned key over mutual TLS. Nothing here creates, changes or relaxes trust.
enum PairedNodeVerifier {
    static let didVerify = Notification.Name("PairedNodeVerifier.didVerify")
    /// One check per paired Mac and candidate address in this interval.
    static let minimumInterval: TimeInterval = 30

    private static let queue = DispatchQueue(label: "com.opendisplay.paired-node-verifier")
    private struct ProbeKey: Hashable {
        let peerID: String
        let pin: Data
        let nodeID: String?
        let host: String
    }
    /// Queue-confined. A replacement node or new pairing gets its own attempt.
    nonisolated(unsafe) private static var lastCheck: [ProbeKey: Date] = [:]
    nonisolated(unsafe) private static var pending: [ProbeKey: RemoteKnock] = [:]

    /// What the last look found for a paired Mac without a working built-in route.
    enum Finding: Equatable, Sendable {
        /// No online node with the Mac's tag or name: its Built-In Tailscale is off, signed in to
        /// another tailnet, or not allowed to reach this device.
        case notFound
        /// Its node is online but MeowDisplay didn't answer: not open, Remote Access off there, or an
        /// older version without the availability check.
        case notAnswering
        case checking
    }
    private static let findingsLock = NSLock()
    nonisolated(unsafe) private static var findings: [String: Finding] = [:]

    static func finding(forPeerID peerID: String) -> Finding? {
        findingsLock.withLock { findings[peerID] }
    }

    private static func note(_ finding: Finding?, peerID: String) {
        let changed = findingsLock.withLock { () -> Bool in
            guard findings[peerID] != finding else { return false }
            findings[peerID] = finding
            return true
        }
        if changed { NotificationCenter.default.post(name: didVerify, object: nil) }
    }

    /// Pairing and preference changes can happen without a network map change.
    static func check() {
        queue.async {
            guard let status = TailnetRoute.current?.runningStatus else { return }
            run(status, now: Date())
        }
    }

    /// Invalidate queued completions as well as live probes. Re-enabling or re-pairing
    /// should not inherit the old attempt's cooldown or readiness message.
    static func invalidate(peerID: String? = nil) {
        queue.async {
            let matches: (ProbeKey) -> Bool = { peerID == nil || $0.peerID == peerID }
            for key in pending.keys.filter(matches) {
                pending.removeValue(forKey: key)?.cancel()
            }
            lastCheck = lastCheck.filter { !matches($0.key) }
            findingsLock.withLock {
                if let peerID { findings[peerID] = nil } else { findings.removeAll() }
            }
            NotificationCenter.default.post(name: didVerify, object: nil)
        }
    }

    private static func run(_ status: TailnetStatus, now: Date) {
        guard AutomaticRemoteAccessPreference.isEnabled(.receiverRole) else { return }
        lastCheck = lastCheck.filter { key, date in
            pending[key] != nil || (0..<minimumInterval).contains(now.timeIntervalSince(date))
        }
        var identity: SecIdentity?
        let store = AutomaticRemoteEndpointStore(role: .receiverRole)
        let snapshot = store.snapshot()
        for paired in TrustStore.receiverRole.pinnedPeers() {
            guard let pin = TrustStore.receiverRole.cachedPin(for: paired.peerID) else { continue }
            let entry = snapshot.entry(forPeerID: paired.peerID, currentPin: pin, now: now)
            // A route the Mac reported (or one proved earlier) that still resolves needs nothing.
            if let entry, status.reportedNodeHost(id: entry.nodeID, addresses: entry.node ?? []) != nil {
                note(nil, peerID: paired.peerID)
                continue
            }
            let tag = TrustStore.tailnetNodeTag(spki: pin)
            let candidates = status.candidates(pairedName: paired.displayName, tag: tag)
            if candidates.isEmpty { note(.notFound, peerID: paired.peerID); continue }
            for peer in candidates {
                guard let host = status.reportedNodeHost(id: peer.nodeID, addresses: peer.addresses) else { continue }
                let key = ProbeKey(peerID: paired.peerID, pin: pin, nodeID: peer.nodeID, host: host)
                guard lastCheck[key] == nil, pending[key] == nil else { continue }
                if identity == nil { identity = TrustStore.receiverRole.ownIdentity() }
                guard let identity else { return }
                lastCheck[key] = now
                if finding(forPeerID: paired.peerID) != .notAnswering { note(.checking, peerID: paired.peerID) }
                probe(key, peer: peer, identity: identity, started: now)
            }
        }
    }

    private static func probe(_ key: ProbeKey, peer: TailnetPeer, identity: SecIdentity, started: Date) {
        let peerID = key.peerID, pin = key.pin
        pending[key] = RemoteKnock.start(
            host: key.host, port: WireCrypto.availabilityPort, frame: Data(), expected: pin,
            requiresBuiltIn: true, availabilityOnly: true,
            makeTLS: { onPeerKey in
                TLSConfigurator.mutualTLSOptions(identity: identity, pinnedSPKIs: {
                    AutomaticRemoteAccessPreference.isEnabled(.receiverRole)
                        && TrustStore.receiverRole.cachedPin(for: peerID) == pin ? [pin] : []
                }, isListener: false, queue: queue, onPeerKey: onPeerKey)
            },
            queue: queue,
            completion: { result in
                queue.async {
                    guard lastCheck[key] == started else { return }
                    pending[key] = nil
                    if result == .delivered { record(peer: peer, peerID: peerID, pin: pin) }
                    else if !pending.keys.contains(where: { $0.peerID == peerID }),
                            finding(forPeerID: peerID) == .checking { note(.notAnswering, peerID: peerID) }
                }
            })
    }

    /// The pinned Mac answered at `peer`: keep that node as its route, unless the pairing or the
    /// network map changed meanwhile. A later session's own report replaces it.
    private static func record(peer: TailnetPeer, peerID: String, pin: Data) {
        guard AutomaticRemoteAccessPreference.isEnabled(.receiverRole),
              TrustStore.receiverRole.cachedPin(for: peerID) == pin,
              let current = TailnetRoute.current?.runningStatus?.peers.first(where: {
                  $0.online && $0.nodeID == peer.nodeID && $0.addresses == peer.addresses
              }) else { return }
        let addresses = TailnetEndpointFilter.filter(names: [], addresses: current.addresses).addresses
        guard !addresses.isEmpty else { return }
        let report = RemoteEndpointsWire.Report(names: [], ips: addresses, node: addresses, nodeID: current.nodeID)
        AutomaticRemoteEndpointStore(role: .receiverRole).record(report, forPeerID: peerID, pin: pin)
        findingsLock.withLock { findings[peerID] = nil }
        NotificationCenter.default.post(name: didVerify, object: nil)
    }
}
