import Foundation

/// What this iPhone or iPad can observe about setup, for `SetupProgress`. Nothing is guessed: the
/// Mac's permissions are known only from what an authenticated session reported.
enum ReceiverSetupFacts {
    /// Neither a past connection nor retained video geometry proves a picture.
    @MainActor static func facts(receiver: StreamReceiver) -> SetupFacts {
        var facts = SetupFacts(role: .receiver)
        facts.otherDeviceNearby = !receiver.nearbyMacGroups.isEmpty
        facts.pairingInProgress = receiver.pairingPrompt.pending != nil || receiver.pairingPrompt.confirmedLocally != nil
        facts.pairedDevices = TrustStore.shared.pinnedPeers().count
        facts.connected = receiver.connected
        facts.pictureShown = receiver.connected && receiver.hasSessionPicture
        if receiver.connected && receiver.macNeedsScreenRecording {
            facts.screenRecording = .missing
        } else if facts.pictureShown {
            facts.screenRecording = .granted
        }
        return facts
    }
}
