import Foundation

/// Why a connected Mac can't show its screen yet, sent in the welcome (authenticated session only).
/// Absent means nothing is blocking capture, so older apps on either side behave as before.
enum CaptureBlockedWire {
    static let key = "captureBlocked"
    /// MeowDisplay on the Mac lacks Screen Recording permission.
    static let screenRecording = "screenRecording"

    static func welcomeFields(screenRecordingAllowed: Bool) -> [String: Any] {
        screenRecordingAllowed ? [:] : [key: screenRecording]
    }

    static func needsScreenRecording(welcome: [String: Any]) -> Bool {
        (welcome[key] as? String) == screenRecording
    }
}

/// The receiver's "allow MeowDisplay on your Mac" cover: only over the session, and only until the
/// first picture arrives (a static screen later sends no frames, so the flag clears on the first).
enum MacPermissionCoverPolicy {
    static func showsCover(needsScreenRecording: Bool, sessionOnScreen: Bool) -> Bool {
        needsScreenRecording && sessionOnScreen
    }

    /// The flag after a frame-rate report: any frame means capture works.
    static func needsScreenRecording(after fps: Int, was needs: Bool) -> Bool {
        needs && fps == 0
    }
}
