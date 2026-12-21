import Foundation

/// Whether `MacSender`'s own in-place retry loop (`scheduleReconnect`) may
/// run another automatic attempt, or must give up and end the session
/// instead. Applies only to automatic calls — an explicit Connect/Reconnect
/// (`forceReconnect`, `scheduleReconnect(automatic: false)`) always bypasses
/// this and proceeds regardless of `autoReconnectEnabled`.
///
/// A session that has never connected yet keeps retrying regardless of the
/// preference: its first connection was already gated at creation (either an
/// explicit user action, or `SenderController.autoConnect()`'s own
/// `AutoConnectPolicy` check before the session was ever created), so a
/// struggling *initial* dial — including one behind Wake & Connect, which
/// depends on redialing while the Mac wakes — is part of that same attempt,
/// not background Auto-Reconnect. Only a loss *after* a session has proven
/// itself is "ordinary transport loss" in the Auto-Reconnect sense.
enum ReconnectPolicy {
    static func automaticRetryAllowed(autoReconnectEnabled: Bool, everConnected: Bool) -> Bool {
        !everConnected || autoReconnectEnabled
    }

    /// Whether a session whose Bonjour service was withdrawn ends now. Never while its
    /// connection is up: a live connection outranks a flapping mDNS cache.
    ///
    /// A session that was connected ends: service and connection both gone means the
    /// receiver app quit. One that never connected ends too when this Mac started it on
    /// its own, because there is no service left for its dials to reach and
    /// `SenderController.autoConnect()` starts a fresh attempt as soon as the service
    /// returns; without this it redials for as long as the device stays away. An explicit
    /// Connect keeps its own limit and message (`PendingConnectPolicy`), and a session
    /// waiting for a locked device to wake keeps waiting.
    static func endsWhenServiceWithdrawn(connected: Bool, everConnected: Bool,
                                         startedAutomatically: Bool, awaitingWake: Bool) -> Bool {
        guard !connected else { return false }
        return everConnected || (startedAutomatically && !awaitingWake)
    }

    /// The longest wait between redials of a session that has never connected.
    static let maxRetryDelay: TimeInterval = 10

    /// How long to wait before redial number `attempt` (1 for the first since the
    /// transport was last up). A session that was connected redials every second: it
    /// is inside its short disconnect grace, where every second of picture counts. One
    /// that has never connected (a device asleep, out of range, or a Mac still waking)
    /// can retry for a long time, so it backs off, 1, 2, 4, 8 and then every 10
    /// seconds, instead of dialing every second forever.
    static func retryDelay(attempt: Int, everConnected: Bool) -> TimeInterval {
        guard !everConnected, attempt > 1 else { return 1 }
        let doubled = pow(2, Double(min(attempt - 1, 10)))
        return min(doubled, maxRetryDelay)
    }
}

/// Whether a discovered service belongs to a session's device. The install ID decides
/// whenever both sides have one: iPhones share the default name "iPhone", so by name alone
/// another device that appears after this one left would pass for it. Before the hello the
/// session's ID is the pinned peer the dial is aimed at. The name is the fallback for a
/// receiver that advertises no ID.
enum SessionServiceMatch {
    static func matches(advertisedID: String?, advertisedName: String?,
                        peerID: String?, sessionNames: [String]) -> Bool {
        if let advertisedID, let peerID { return advertisedID == peerID }
        guard let advertisedName else { return false }
        return sessionNames.contains(advertisedName)
    }

    /// Whether two peer IDs are known and differ. An unknown ID proves nothing.
    static func isAnotherDevice(_ sessionPeerID: String?, _ targetPeerID: String?) -> Bool {
        guard let sessionPeerID, let targetPeerID else { return false }
        return sessionPeerID != targetPeerID
    }

    /// Whether a withdrawn service says anything about a session. Not one on a cable, and not
    /// one on Remote Access: that never had a service, so its absence is no news.
    static func dependsOnService(onUSB: Bool, wifiServiceName: String?) -> Bool {
        !onUSB && wifiServiceName != nil
    }
}
