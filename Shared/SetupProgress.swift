import Foundation

/// What one device can observe, right now, about setting up a Mac with an iPhone or iPad.
///
/// Setup is never a stored "done" flag: every step is proven by live state (a pin in the trust
/// store, an admitted session, a permission the system reports), so an upgrade, a reinstall or a
/// revoked permission is reflected the moment it happens. The only remembered facts are teaching
/// receipts, which can silence a hint but never mark a step complete.
struct SetupFacts: Equatable, Sendable {
    enum Role: Equatable, Sendable {
        /// The Mac that shares its screen (sender).
        case mac
        /// The iPhone or iPad that shows it (receiver).
        case receiver
    }

    /// A permission as this device knows it. On the receiver the Mac's permissions are `.unknown`
    /// until an authenticated, admitted session reports them.
    enum Permission: Equatable, Sendable {
        case unknown
        case missing
        /// Granted in System Settings, but macOS applies it only after MeowDisplay reopens.
        case needsRelaunch
        case granted
    }

    /// Built-In Tailscale on this device, in the terms setup cares about.
    enum Remote: Equatable, Sendable {
        /// Not offered on this device or build.
        case unavailable
        case off
        case needsSignIn
        /// Signed in; an administrator must approve this device in the Tailscale network.
        case needsApproval
        /// Signed in and running; still looking for (or verifying) a paired device.
        case looking
        /// A paired device was found and its identity checked.
        case ready
    }

    var role: Role
    /// Another MeowDisplay device is advertising nearby or attached by USB right now.
    var otherDeviceNearby = false
    /// A pairing comparison is on screen on this device.
    var pairingInProgress = false
    /// Devices this role has a pinned identity for.
    var pairedDevices = 0
    /// An authenticated session is admitted with a paired device.
    var connected = false
    /// The Mac's screen is visible on the receiver in this session (receiver: a fresh frame was
    /// presented; Mac: capture is running for an admitted session).
    var pictureShown = false
    /// A session has shown the Mac's screen at some point (any paired device). Derived from
    /// observed sessions, not a button press.
    var hasShownPictureBefore = false
    var screenRecording = Permission.unknown
    var accessibility = Permission.unknown
    var remote = Remote.unavailable
    /// The person has opened the session controls at least once (a teaching receipt).
    var controlsIntroduced = false
}

/// The steps of the one setup both devices share, in the order a person meets them.
enum SetupStep: String, CaseIterable, Equatable, Sendable {
    /// MeowDisplay is open on the other device.
    case otherDevice
    /// The two devices trust each other (explicit pairing).
    case pair
    /// The Mac may record its screen (Screen Recording), needed to show anything.
    case shareScreen
    /// A session is admitted.
    case connect
    /// The Mac's screen is on the iPhone or iPad.
    case firstPicture
    /// The Mac may accept input (Accessibility). Optional: viewing works without it.
    case control
    /// Built-In Tailscale finds the paired device away from home. Optional.
    case remote

    var isOptional: Bool { self == .control || self == .remote }
}

/// Which device has to act for a step.
enum SetupActor: Equatable, Sendable {
    case thisDevice
    case otherDevice
    /// Both devices take part (pairing compares a code on each).
    case both
}

enum SetupStepStatus: Equatable, Sendable {
    case done
    /// Waiting on someone: the step the person should look at now.
    case current(SetupActor)
    case upcoming
    /// Optional and not started; offered, never pushed.
    case available
}

/// The setup as one device should present it: a pure function of `SetupFacts`.
struct SetupProgress: Equatable, Sendable {
    let facts: SetupFacts

    init(_ facts: SetupFacts) {
        self.facts = facts
    }

    /// The first required step that is not done, or nil once the Mac's screen has been shown.
    var current: SetupStep? {
        SetupStep.allCases.first { !$0.isOptional && blocks($0) }
    }

    /// Setup is over once a session has shown the Mac's screen; the optional steps stay available
    /// from their own places (Request control, Remote Access) and never block Home.
    var isComplete: Bool { current == nil }

    func status(of step: SetupStep) -> SetupStepStatus {
        if isDone(step) { return .done }
        if step.isOptional { return isComplete ? .available : .upcoming }
        guard step == current else { return .upcoming }
        // `current` only names a step that blocks.
        return .current(actor(for: step))
    }

    func isDone(_ step: SetupStep) -> Bool {
        switch step {
        case .otherDevice:
            return facts.otherDeviceNearby || facts.pairedDevices > 0 || facts.connected
        case .pair:
            return facts.pairedDevices > 0
        case .shareScreen:
            switch facts.screenRecording {
            case .granted: return true
            // The receiver cannot see the Mac's permission before a session reports it; a picture
            // proves it, and so does any picture shown before.
            case .unknown: return facts.role == .receiver && (facts.pictureShown || facts.hasShownPictureBefore)
            case .missing, .needsRelaunch: return false
            }
        case .connect:
            return facts.connected || facts.hasShownPictureBefore
        case .firstPicture:
            return facts.pictureShown || facts.hasShownPictureBefore
        case .control:
            return facts.accessibility == .granted
        case .remote:
            return facts.remote == .ready
        }
    }

    /// Whether a required step stands in the way. A step this device cannot see (the Mac's
    /// permission, on the receiver, before any session reports it) does not block: the receiver
    /// never claims the Mac needs something it has no evidence of.
    private func blocks(_ step: SetupStep) -> Bool {
        guard !isDone(step) else { return false }
        if step == .shareScreen, facts.role == .receiver, facts.screenRecording == .unknown { return false }
        return true
    }

    private func actor(for step: SetupStep) -> SetupActor {
        switch (step, facts.role) {
        case (.otherDevice, _): return .otherDevice
        case (.pair, _): return .both
        case (.shareScreen, .mac), (.control, .mac): return .thisDevice
        case (.shareScreen, .receiver), (.control, .receiver): return .otherDevice
        // The Mac dials; the receiver asks (Connect). Either can start it.
        case (.connect, _): return .thisDevice
        case (.firstPicture, .mac): return .otherDevice
        case (.firstPicture, .receiver): return .thisDevice
        case (.remote, _): return .thisDevice
        }
    }
}
