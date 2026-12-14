import Foundation

/// What this iPhone or iPad can observe about setup, for `SetupProgress`. Nothing is guessed: the
/// Mac's permissions are known only from what an authenticated session reported.
enum ReceiverSetupFacts {
    /// UserDefaults key set on the first connection (the Classic onboarding uses it too).
    static let connectedBeforeKey = "hasConnectedBefore"

    /// - Parameter pictureSeen: a frame arrived in the current session (the caller latches
    ///   `receiver.fps > 0` per session; a still screen later reports 0).
    @MainActor static func facts(receiver: StreamReceiver, pictureSeen: Bool,
                                 defaults: UserDefaults = .standard) -> SetupFacts {
        var facts = SetupFacts(role: .receiver)
        facts.otherDeviceNearby = !receiver.nearbyMacGroups.isEmpty
        facts.pairedDevices = TrustStore.shared.pinnedPeers().count
        facts.connected = receiver.connected
        facts.pictureShown = receiver.connected && pictureSeen
        facts.hasShownPictureBefore = defaults.bool(forKey: connectedBeforeKey)
        if receiver.connected && receiver.macNeedsScreenRecording {
            facts.screenRecording = .missing
        } else if facts.pictureShown {
            facts.screenRecording = .granted
        }
        return facts
    }
}
