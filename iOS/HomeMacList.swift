import Network
import SwiftUI

/// A Mac as Home lists it: one row per Mac, whether paired, nearby or both. Shared by every Home
/// design (Classic and the new experience), so the rules for which Macs appear live in one place.
struct HomeMac: Identifiable {
    let id: String
    let name: String
    /// The pin's peer ID; nil for a Mac that is not paired yet.
    let peerID: String?
    /// The Bonjour result while the Mac is visible on this network.
    let nearby: NWBrowser.Result?
    /// Logged in on the Mac but not in front: it can't share.
    let switchedOut: Bool
    let hasRemote: Bool
    /// The Mac says macOS blocks it from connecting to devices (Local Network privacy).
    var localNetworkBlocked = false
    var isPaired: Bool { peerID != nil }
}

enum HomeMacList {
    /// Paired Macs first (by name), then nearby ones to pair. One row per
    /// Mac: a paired Mac that is also nearby or has Remote details is one row.
    @MainActor static func build(receiver: StreamReceiver) -> [HomeMac] {
        func hasRoute(_ id: String) -> Bool {
            AutomaticRemoteRoutes.receiverEndpoint(forPeerID: id, pin: TrustStore.receiverRole.cachedPin(for: id)) != nil
        }
        var nearbyPaired: [String: (result: NWBrowser.Result, switchedOut: Bool, title: String, blocked: Bool)] = [:]
        var toPair: [HomeMac] = []
        for group in receiver.nearbyMacGroups {
            for session in group.sessions {
                guard let result = receiver.discoveredMac(session) else { continue }
                // Several people's sessions on one Mac (opt-in) read "Mac — Alex".
                let title = group.isMultiSession
                    ? SenderSessionAdvertisement.displayName(hostName: group.title, sessionLabel: session.rowTitle)
                    : group.title
                let switchedOut = session.availability == .switchedOut
                if receiver.pairingMacIsPaired(result), let id = receiver.pairingMacPeerID(result) {
                    if nearbyPaired[id] == nil { nearbyPaired[id] = (result, switchedOut, title, session.localNetworkBlocked) }
                } else {
                    toPair.append(HomeMac(id: "nearby-" + session.id, name: title, peerID: nil, nearby: result,
                                          switchedOut: switchedOut, hasRemote: false))
                }
            }
        }
        var paired: [HomeMac] = TrustStore.shared.pinnedPeers().map { peer in
            let near = nearbyPaired[peer.peerID]
            return HomeMac(id: "paired-" + peer.peerID, name: peer.displayName, peerID: peer.peerID,
                           nearby: near?.result, switchedOut: near?.switchedOut ?? false,
                           hasRemote: hasRoute(peer.peerID), localNetworkBlocked: near?.blocked ?? false)
        }
        // A paired Mac that is visible always gets a row, even if the pin
        // list and the discovery record briefly disagree.
        let listed = Set(paired.compactMap(\.peerID))
        for (id, near) in nearbyPaired where !listed.contains(id) {
            paired.append(HomeMac(id: "paired-" + id, name: near.title, peerID: id, nearby: near.result,
                                  switchedOut: near.switchedOut, hasRemote: hasRoute(id),
                                  localNetworkBlocked: near.blocked))
        }
        paired.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return paired + toPair
    }
}
