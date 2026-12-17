import Foundation

/// Settings ▸ Streaming ▸ Experimental: sender behaviours that measured well
/// on some connections but are not yet standard. Every one is off by default
/// and stored on this Mac; off means exactly the standard behaviour.
/// "Restore Standard Behavior" turns them all off at once (`standard`).
///
/// The sender reads the whole set when a stream starts and again whenever it
/// changes (`MacSender.applyExperimentalStreaming`). Each feature checks its
/// own availability (mode, route, priority) where it runs, so a stored "on"
/// never forces it onto a stream it does not suit.
struct ExperimentalStreamingSettings: Equatable, Sendable {
    /// Re-encode a still screen's last frame a few times so text and fine
    /// detail sharpen (`IdleRefinement`).
    var stillScreenRefinement = false
    /// On a Built-In Tailscale connection, a tiny message while nothing else
    /// is sent, so the next change arrives at full speed (`RemoteKeepWarm`).
    var remoteKeepWarm = false

    /// Every experiment off.
    static let standard = ExperimentalStreamingSettings()

    var isStandard: Bool { self == .standard }

    enum Key {
        static let stillScreenRefinement = "experimentalStillScreenRefinement"
        static let remoteKeepWarm = "experimentalRemoteKeepWarm"
    }

    init() {}

    init(defaults: UserDefaults) {
        stillScreenRefinement = defaults.bool(forKey: Key.stillScreenRefinement)
        remoteKeepWarm = defaults.bool(forKey: Key.remoteKeepWarm)
    }

    /// Stores each experiment. Off is stored as no value, so restoring
    /// standard behaviour leaves nothing behind.
    func save(to defaults: UserDefaults) {
        Self.store(stillScreenRefinement, forKey: Key.stillScreenRefinement, in: defaults)
        Self.store(remoteKeepWarm, forKey: Key.remoteKeepWarm, in: defaults)
    }

    private static func store(_ isOn: Bool, forKey key: String, in defaults: UserDefaults) {
        if isOn {
            defaults.set(true, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
