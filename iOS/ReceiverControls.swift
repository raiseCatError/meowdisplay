import CoreHaptics
import SwiftUI
import UIKit

@MainActor
final class ReceiverControlStore: ObservableObject {
    @Published private(set) var preferences: ReceiverControlPreferences
    // Live, per-session input-consent state (per-device/per-session
    // milestone) — deliberately NOT part of `ReceiverControlPreferences`,
    // which persists to disk: this must never survive a relaunch or a new
    // connection as anything but `.off`, since the Mac defines a brand-new
    // logical session as starting with no grant. Mirrors `preferences.
    // allowInput` (kept for every existing call site that already gates
    // input generation on that bool) purely for richer receiver UI text.
    @Published private(set) var sessionInputState: SessionInputWireState = .off
    /// Transient Auto-hide presentation state — deliberately separate from
    /// `preferences.trayCollapsed` (the user's manual, persisted choice).
    /// Owned here (rather than by `ReceiverControlOverlay`) so ANY
    /// receiver-surface interaction — not just a touch on the tray itself —
    /// can reveal it (see `VideoLayerView`'s `onActivityBegan`/
    /// `onActivityEnded` in `OpenSidecarPhoneApp.swift`). Never persisted: a
    /// relaunch always starts `false`.
    @Published private(set) var autoHideIdle = false
    var autoHidden: Bool {
        autoHideIdle && ControlAutoHidePolicy.mayHide(enabled: preferences.autoHideEnabled,
            trayCanBeShown: preferences.trayCanBeShown, trayCollapsed: preferences.trayCollapsed,
            moveViewActive: moveViewActive, sessionActionsOpen: sessionActionsOpen,
            isPad: isPad, layout: effectivePadLayout)
    }
    @Published private(set) var workspaceMenuOpen = false
    /// The countdown's rules (host-tested in ControlAutoHideCountdownTests); this store only
    /// supplies the clock, the holds and the timer.
    private var autoHideCountdown = ControlAutoHideCountdown()
    private var autoHideTask: Task<Void, Never>?
    private let autoHideClock = ContinuousClock()
    private lazy var autoHideOrigin = autoHideClock.now
    private let repository: ReceiverControlPreferencesRepository
    var onInputResetRequested: (() -> Void)?
    /// iPads can switch to the roomy presentation as their window grows.
    /// iPhones keep the phone tray across window sizes and fold states.
    let supportsPadControls: Bool
    @Published private(set) var isPad: Bool
    /// Move View: while true the receiver surface moves the local viewport
    /// instead of controlling the Mac. Transient — never persisted, and
    /// dropped whenever input stops reaching the Mac.
    @Published private(set) var moveViewActive = false
    /// Bumped to ask the receiver surface to reset its local viewport.
    @Published private(set) var viewportResetGeneration = 0
    /// The modifiers the on-screen chord currently holds down on the Mac —
    /// a read-only projection of the overlay's `ControlInteractionState`,
    /// so the software keyboard can type ⌘C after ⌘ is latched. Never a
    /// second modifier state.
    @Published private(set) var activeChordModifiers: Set<ControlModifier> = []
    /// Whether the user turned input off themselves (Settings → Input →
    /// Turn Off), so the on-surface prompt offers Enable rather than
    /// Request. Transient.
    @Published private(set) var userTurnedOffInput = false
    /// The local calculator's calculation and panel for this app session —
    /// memory only, independent of the session and of input grants.
    let calculator = LocalCalculatorModel()

    /// The arrow keypad (#179) is open. Transient: never persisted, and
    /// closed by a touch on the remote surface or whenever input stops
    /// reaching the Mac (see `ReceiverControlOverlay`'s reset hooks).
    @Published private(set) var arrowKeypadOpen = false

    func setArrowKeypadOpen(_ open: Bool) {
        guard arrowKeypadOpen != open else { return }
        arrowKeypadOpen = open
        if open { beginAutoHideActivity() } else { scheduleAutoHide() }
    }

    /// A touch began on the remote surface: the keypad closes. Purely a
    /// notification; the touch itself still goes to the Mac.
    func noteSurfaceTouch() {
        #if DEBUG
        if UITestTouchProbe.isEnabled { UITestTouchProbe.shared.noteTouch() }
        #endif
        guard arrowKeypadOpen else { return }
        arrowKeypadOpen = false
    }

    func projectChord(_ modifiers: Set<ControlModifier>) {
        guard modifiers != activeChordModifiers else { return }
        activeChordModifiers = modifiers
    }

    func noteInputTurnedOffByUser(_ turnedOff: Bool) {
        userTurnedOffInput = turnedOff
    }

    /// The roomy decision and the first-run defaults on a roomy window (see
    /// `updateLayoutClass`).
    private var layoutClass: ReceiverLayoutClassState

    init(repository: ReceiverControlPreferencesRepository = ReceiverControlPreferencesRepository(),
         isPad: Bool = UIDevice.current.userInterfaceIdiom == .pad) {
        self.repository = repository
        supportsPadControls = isPad
        self.isPad = isPad
        layoutClass = ReceiverLayoutClassState(startsRoomy: isPad, supportsPadControls: isPad)
        preferences = repository.load(initial: .initial(isPad: isPad))
    }

    /// The iPad layout mode actually in effect. Custom needs a layout to show.
    var effectivePadLayout: PadControlLayoutMode {
        let stored = preferences.padControlLayout
        return stored == .custom && preferences.activeCustomLayout == nil ? .overlay : stored
    }

    /// The window's size classes changed. The iPad layout needs regular space
    /// in both directions. Saved preferences are never replaced.
    func updateLayoutClass(horizontalRegular: Bool, verticalRegular: Bool) {
        let change = layoutClass.update(horizontalRegular: horizontalRegular, verticalRegular: verticalRegular,
                                        hasSavedPreferences: repository.hasSavedPreferences)
        if let defaults = change.adoptedPreferences { preferences = defaults }
        guard change.roomyChanged else { return }
        isPad = layoutClass.isRoomy
        beginAutoHideActivity()
    }

    /// Window view is on: Move View is unavailable there (its whole-picture
    /// zoom would separate the pane chrome from where clicks land, #92), so
    /// it turns off when Window view starts and can't be turned on until it ends.
    @Published private(set) var windowViewActive = false

    func setWindowViewActive(_ active: Bool) {
        guard windowViewActive != active else { return }
        windowViewActive = active
        if !LocalViewNavigationPolicy.allowsMoveView(windowViewActive: active) { setMoveViewActive(false) }
    }

    func setMoveViewActive(_ active: Bool) {
        guard !active || LocalViewNavigationPolicy.allowsMoveView(windowViewActive: windowViewActive) else { return }
        guard moveViewActive != active else { return }
        moveViewActive = active
        if active { beginAutoHideActivity() } else { scheduleAutoHide() }
    }

    /// Session Actions (touch and hold Settings): the controls stay up while
    /// it is open, and the countdown starts over when it closes, whichever
    /// way it closes (Cancel, a tap outside, escape, an action, the session
    /// ending, Settings opening).
    private(set) var sessionActionsOpen = false

    func setSessionActionsOpen(_ open: Bool) {
        guard sessionActionsOpen != open else { return }
        sessionActionsOpen = open
        if open { beginAutoHideActivity() } else { scheduleAutoHide() }
    }

    /// Rearrange Controls (Session Actions): the trays and palettes are put
    /// in order in a sheet (`ControlRearrangeSheet`). Transient, never
    /// persisted; nothing reaches the Mac while it is on (ReceiverScreen
    /// folds it into `localInputSurfaceOpen`), and the controls stay up.
    @Published private(set) var rearrangingControls = false

    func setRearrangingControls(_ on: Bool) {
        guard rearrangingControls != on else { return }
        rearrangingControls = on
        if on { beginAutoHideActivity() } else { scheduleAutoHide() }
    }

    /// Whether Session Actions offers Rearrange Controls right now.
    var canRearrangeControls: Bool {
        ControlRearrangePolicy.available(
            trayShown: preferences.trayCanBeShown && !preferences.trayCollapsed,
            functionTrayShown: preferences.functionTrayCanBeShown,
            customLayout: isPad && effectivePadLayout == .custom)
    }

    func setWorkspaceMenuOpen(_ open: Bool) {
        guard workspaceMenuOpen != open else { return }
        workspaceMenuOpen = open
        if open { beginAutoHideActivity() } else { scheduleAutoHide() }
    }

    func requestViewportReset() {
        viewportResetGeneration &+= 1
    }

    /// Call at the start of ANY meaningful interaction — anywhere on the
    /// receiver surface, not only the tray. Reveals immediately (never
    /// touches `trayEnabled`/`functionTrayEnabled`/`trayCollapsed`/profile
    /// state) and suspends the countdown; pair with `scheduleAutoHide` once
    /// the interaction is fully over.
    func beginAutoHideActivity() {
        autoHideTask?.cancel()
        autoHideTask = nil
        autoHideCountdown.activityBegan()
        publishAutoHideIdle()
    }

    /// The tray and focused app menus share the idle timer. The tray's
    /// visibility rules remain independent of the app menu bar.
    func scheduleAutoHide(interactionIdle: Bool = true) {
        autoHideTask?.cancel()
        autoHideTask = nil
        autoHideCountdown.activityEnded(at: autoHideNow(), mayCountDown: canCountDownToAutoHide && interactionIdle)
        guard let deadline = autoHideCountdown.deadline else { return }
        let wake = autoHideOrigin.advanced(by: .seconds(deadline))
        autoHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(until: wake, clock: .continuous)
            guard let self, !Task.isCancelled else { return }
            // The sleep ended at or after the deadline; don't let rounding put it before.
            self.autoHideCountdown.advance(to: max(self.autoHideNow(), deadline),
                                           mayCountDown: self.canCountDownToAutoHide)
            self.publishAutoHideIdle()
        }
    }

    private func autoHideNow() -> TimeInterval {
        let elapsed = autoHideOrigin.duration(to: autoHideClock.now).components
        return TimeInterval(elapsed.seconds) + TimeInterval(elapsed.attoseconds) / 1e18
    }

    private func publishAutoHideIdle() {
        if autoHideIdle != autoHideCountdown.idle { autoHideIdle = autoHideCountdown.idle }
    }

    private var canCountDownToAutoHide: Bool {
        preferences.autoHideEnabled && !arrowKeypadOpen && !moveViewActive
            && !sessionActionsOpen && !workspaceMenuOpen && !rearrangingControls
    }

    #if DEBUG
    /// The inputs of Auto-hide, for the UI-test fixture's readout.
    var autoHideDebugState: String {
        "idle=\(autoHideIdle) hidden=\(autoHidden) countdown=\(autoHideCountdown.deadline != nil) "
            + "enabled=\(preferences.autoHideEnabled) trayCanBeShown=\(preferences.trayCanBeShown) "
            + "trayCollapsed=\(preferences.trayCollapsed) moveView=\(moveViewActive) "
            + "sessionActions=\(sessionActionsOpen) menuOpen=\(workspaceMenuOpen) arrows=\(arrowKeypadOpen) "
            + "isPad=\(isPad) layout=\(effectivePadLayout)"
    }
    #endif

    /// Cancels any pending countdown and clears auto-hidden state, then
    /// restarts the countdown from now. The shared "something happened"
    /// entry point for state transitions (new session, profile switch, a
    /// preference changing) where the right behavior is simply "start over
    /// from visible."
    func resetAutoHide() {
        beginAutoHideActivity()
        scheduleAutoHide()
    }

    var activeProfile: ControlProfile {
        preferences.profile(for: preferences.activeControlProfile)
    }

    /// Independent of `activeProfile` — the Function Tray's own profile
    /// selection never moves in lockstep with the Main Tray's.
    var activeFunctionTrayProfile: FunctionTrayProfile {
        preferences.functionTrayProfile(for: preferences.activeFunctionTrayProfile)
    }

    func update(_ change: (inout ReceiverControlPreferences) -> Void) {
        let previous = preferences
        let previousActiveProfile = activeProfile
        let previousActiveFunctionProfile = activeFunctionTrayProfile
        change(&preferences)
        repository.save(preferences)
        let activeProfileChanged = previous.activeControlProfile != preferences.activeControlProfile
            || previousActiveProfile != activeProfile
        let activeFunctionProfileChanged = previous.activeFunctionTrayProfile != preferences.activeFunctionTrayProfile
            || previousActiveFunctionProfile != activeFunctionTrayProfile
        // Allow Input turning off must cancel any in-flight session (PRODUCT
        // RULE — see the milestone's SETTINGS / ALLOW INPUT INVARIANTS), and
        // an input-mode switch must never leave a stale touch/drag behind
        // either — both reuse this same cancellation hook.
        let allowInputDisabled = previous.allowInput && !preferences.allowInput
        let inputModeChanged = previous.inputMode != preferences.inputMode
        if (previous.trayEnabled && !preferences.trayEnabled) || activeProfileChanged
            || activeFunctionProfileChanged || allowInputDisabled || inputModeChanged {
            onInputResetRequested?()
        }
    }

    func updateActiveProfile(_ change: (inout ControlProfile) -> Void) {
        var profile = activeProfile
        change(&profile)
        update { $0.updateProfile(profile) }
    }

    /// Never coupled to `updateActiveProfile`/the Main Tray's profile —
    /// switching one tray's profile must never move the other's.
    func updateActiveFunctionTrayProfile(_ change: (inout FunctionTrayProfile) -> Void) {
        var profile = activeFunctionTrayProfile
        change(&profile)
        update { $0.updateFunctionTrayProfile(profile) }
    }

    /// Reuses `ReceiverUIPreferenceUpdate.apply(to:)` — the exact same
    /// mapping `MacSender`'s push and this receiver's decode both already
    /// agree on — rather than re-enumerating the field list a third time.
    func applyRemote(_ preferenceUpdate: ReceiverUIPreferenceUpdate) {
        update { preferenceUpdate.apply(to: &$0) }
    }

    /// The connected Mac is authoritative for input consent (a security-
    /// relevant, Mac-owned decision — see `StreamReceiver.
    /// onAllowInputStateChange`) so its confirmed state always overwrites
    /// local state rather than merging with it — exactly one source of
    /// truth once connected, and NEVER set optimistically ahead of this.
    func applySessionInputState(_ state: SessionInputWireState) {
        sessionInputState = state
        update { $0.allowInput = (state == .allowed) }
    }
}

@MainActor
final class ReceiverHaptics {
    private let enabled: () -> Bool
    // Kept, so `prepare()` can warm the Taptic Engine before the haptic a
    // touch is about to earn (#131); a fresh generator per tap starts cold.
    private lazy var selection = UISelectionFeedbackGenerator()
    private lazy var light = UIImpactFeedbackGenerator(style: .light)
    private lazy var medium = UIImpactFeedbackGenerator(style: .medium)
    private lazy var notification = UINotificationFeedbackGenerator()

    init(enabled: @escaping () -> Bool) { self.enabled = enabled }

    func play(_ event: ControlHapticEvent) {
        guard ControlHapticPolicy.shouldPlay(event, enabled: enabled()) else { return }
        switch event {
        case .selection:
            selection.selectionChanged()
        case .latch, .expandCollapse, .profileChange, .settings:
            light.impactOccurred()
        case .confirmation, .reset:
            notification.notificationOccurred(.success)
        case .sessionActions:
            // A firmer tap than Settings: the hold was recognized and a modal opened.
            medium.impactOccurred()
        }
    }

    /// A modifier was touched: its tap (latch) or hold (palette) haptic is
    /// moments away. Does nothing while haptics are off.
    func prepareForModifier() {
        guard enabled() else { return }
        selection.prepare()
        light.prepare()
    }
}

/// Renders `SmartTouchFeedback` as haptics. Owned by the video surface for
/// its lifetime, since the title bar build-up is a continuous pattern that
/// must be stopped again, not a one-shot event.
///
/// Title bar hold: a soft continuous haptic ramps up while the hold builds,
/// then a single crisp tick confirms the window drag has armed.
@MainActor
final class SmartTouchHaptics {
    /// `SmartTouchHapticPolicy` for the current settings. Turning it off
    /// mid-hold stops the build-up at once.
    var isEnabled = true {
        didSet { if !isEnabled { stopBuildUp() } }
    }

    private let supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    private var engine: CHHapticEngine?
    private var buildUp: CHHapticPatternPlayer?

    func play(_ feedback: SmartTouchFeedback) {
        switch feedback {
        case .directTouchOverride:
            guard isEnabled else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .titleBarHoldBegan(let deadline):
            guard isEnabled else { return }
            startBuildUp(duration: deadline - CACurrentMediaTime())
        case .titleBarHoldCancelled:
            stopBuildUp()
        case .windowDragArmed:
            stopBuildUp()
            guard isEnabled else { return }
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.8)
        case .longPressRightClick:
            guard isEnabled else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    /// One continuous event whose intensity rises from barely-there to
    /// moderate over the rest of the hold. Low sharpness keeps it a soft
    /// swell rather than a buzz. Devices without Core Haptics (iPad) get
    /// nothing here, like every other receiver haptic.
    private func startBuildUp(duration: TimeInterval) {
        stopBuildUp()
        guard supportsHaptics, duration > 0.05 else { return }
        do {
            let engine = try hapticEngine()
            let event = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.45),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.2),
            ], relativeTime: 0, duration: duration)
            let ramp = CHHapticParameterCurve(parameterID: .hapticIntensityControl, controlPoints: [
                .init(relativeTime: 0, value: 0.15),
                .init(relativeTime: duration, value: 1),
            ], relativeTime: 0)
            let player = try engine.makePlayer(with: CHHapticPattern(events: [event], parameterCurves: [ramp]))
            try player.start(atTime: CHHapticTimeImmediate)
            buildUp = player
        } catch {
            buildUp = nil
        }
    }

    private func stopBuildUp() {
        guard let player = buildUp else { return }
        buildUp = nil
        try? player.stop(atTime: CHHapticTimeImmediate)
    }

    private func hapticEngine() throws -> CHHapticEngine {
        if let engine {
            try engine.start()
            return engine
        }
        let engine = try CHHapticEngine()
        engine.isAutoShutdownEnabled = true
        engine.playsHapticsOnly = true
        engine.stoppedHandler = { [weak self] _ in
            Task { @MainActor in self?.buildUp = nil }
        }
        engine.resetHandler = { [weak self] in
            Task { @MainActor in self?.buildUp = nil }
        }
        try engine.start()
        self.engine = engine
        return engine
    }
}

private struct ControlFramePreference: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct ReceiverControlOverlay<Receiver: ReceiverControlSource>: View {
    @ObservedObject var store: ReceiverControlStore
    @ObservedObject var receiver: Receiver
    @Binding var keyboardActive: Bool
    @Binding var showSettings: Bool
    let keyboardAvailable: Bool
    let keyboardVisibleRect: CGRect?
    let containerSize: CGSize
    let safeInsets: ControlSafeInsets
    /// Physical notch side — see `PhysicalNotchSide`. `nil` in portrait, on
    /// a flat/unknown orientation, or a non-notched device.
    let notchSide: LandscapeTraySide?
    /// Active system-reserved regions (iOS 27.1+; empty before). Divisions
    /// can move the tray's effective side — see `ControlPlacementArea`.
    let reservedRegions: [ControlReservedRegion]
    let haptics: ReceiverHaptics
    let onOccupiedFramesChange: ([CGRect]) -> Void
    /// iPad only: where the Mac canvas goes (the Strip reserves rails),
    /// with the container size it was laid out for.
    var onCanvasChange: (PadCanvasPublication) -> Void = { _ in }
    /// Where the receiver surface starts in this overlay's coordinates —
    /// `keyboardVisibleRect` is in the surface's own.
    var surfaceOrigin: CGPoint = .zero
    /// Opens Session Actions (Back to Home, Disconnect from Mac) on a touch
    /// and hold of Settings. nil in Demo Mode and while no session is on
    /// screen, where Settings stays a plain button.
    var onSessionActions: (() -> Void)? = nil

    @State private var interaction = ControlInteractionState()
    /// The Rearrange Controls sheet is on screen. `store.rearrangingControls` (which keeps
    /// input from the Mac) turns off only once the sheet has finished leaving.
    @State private var rearrangeSheetPresented = false
    @State private var initiatingMoveView = false
    /// A touch began on the roomy Arrow Keys control: a tap toggles the keypad.
    @State private var initiatingArrowKeys = false
    @State private var initiatingReturn = false
    /// The Wheel palette on screen, for hit-testing its wedges.
    @State private var wheelHit: WheelHitTarget?
    /// The modifier whose placement a Custom-layout palette blooms around.
    @State private var paletteAnchor: ControlModifier?
    @State private var frames: [String: CGRect] = [:]
    @State private var holdTask: Task<Void, Never>?
    @State private var initiatingModifier: ControlModifier?
    @State private var initiatingItem: ControlTrayItem?
    @State private var gestureActive = false
    @State private var lastHoveredModifier: ControlModifier?
    /// The local calculator's open panel (`LocalCalculatorLayer`), reported
    /// as occupied like the other controls.
    @State private var calculatorPanelFrames: [CGRect] = []
    /// A stashed calculator's strip: kept clear by the workspace, not by the arrow keys.
    @State private var calculatorStashFrames: [CGRect] = []
    /// Down while a finger is on the controls. Resets on a cancelled touch
    /// too, where `onEnded` never runs (see `cancelControlGesture`).
    @GestureState private var controlTouchDown = false
    /// The controls moved under a finger that is still down (a fold, a
    /// rotation, the keyboard): the rest of that touch is ignored, so it can
    /// never land on whatever moved under it.
    @State private var controlTouchAbandoned = false

    /// Arrow keys (#179): the key a finger holds on the keypad, its repeat
    /// timer, and the button/keypad frames frozen while a finger is down so
    /// nothing moves under it (an opening palette would otherwise push them).
    @State private var arrowHold = ArrowKeyHold()
    @State private var arrowRepeatTask: Task<Void, Never>?
    @State private var heldArrowLayout: ArrowKeysLayout?
    /// The keypad's own ⇧ ⌥ ⌘, apart from the tray's chord. Cleared whenever
    /// the keypad closes and on every input reset.
    @State private var keypadModifiers = ArrowKeypadModifiers()
    /// The arrow just sent, kept readable for a moment after its key goes up.
    @State private var arrowPreviewLinger: ArrowKeyPreview?
    @State private var arrowPreviewLingerTask: Task<Void, Never>?
    @GestureState private var keypadFinger: CGPoint?
    @GestureState private var arrowButtonDrag: CGSize?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    /// Visual diagnostic for the Avoid Notch runtime path (see the
    /// "Notch Debug Overlay" toggle in Settings → Analytics): red =
    /// computed unsafe/obstacle regions, yellow = the raw (Avoid Notch OFF)
    /// tray frame, green = the final (Avoid Notch's actual effect) frame.
    @AppStorage("notchDebugOverlay") private var notchDebugOverlayEnabled = false
    #endif

    /// Every control is its own free-floating circle: there is no tray card
    /// and no palette card, so nothing blurs the stream except the chips
    /// themselves. The geometry below has to agree with the chip sizes — the
    /// tray/palette frames it produces are what the gesture region hit-tests.
    private enum Metrics {
        static var trayItem: CGFloat { 40 }
        static var trayGap: CGFloat { 4 }
        static var functionTarget: CGFloat { trayItem + trayGap }
        static var collapsed: CGFloat { 46 }
        static var paletteKey: CGFloat { 38 }
        static var paletteGap: CGFloat { 5 }
        /// Arrow keypad keys: drawn at 42pt, each answering across 46pt.
        static var arrowKey: CGFloat { 42 }
        static var arrowGap: CGFloat { 4 }
        /// Slack around the chips so a slightly-off finger still lands inside
        /// the gesture region.
        static var touchSlack: CGFloat { 4 }
    }

    private var profile: ControlProfile { store.activeProfile }
    /// Portrait and landscape keep their own tray orders (Rearrange Controls).
    private var landscapeOrder: Bool { containerSize.width > containerSize.height }
    /// `visibleGroups` (see its doc) — the Function Tray's ordered item
    /// list clustered for rendering; `functionItems` is the flattened form
    /// used wherever only "is there anything to show at all" matters.
    private var functionGroups: [[ShortcutItem]] {
        // Deliberately independent of `store.autoHidden` — Auto-hide fades
        // this content out in place (opacity/offset/hit-testing, see
        // `body`) rather than removing it, so the transition has something
        // to animate. Never touches the user's own "Show Function Tray"
        // preference.
        guard store.preferences.functionTrayCanBeShown else { return [] }
        return store.activeFunctionTrayProfile.visibleGroups(landscape: landscapeOrder)
    }
    private var functionItems: [ShortcutItem] { functionGroups.flatMap { $0 } }
    private var controls: [ControlTrayItem] {
        // The gear is permanent receiver chrome, never a tray item subject
        // to the tray's own visibility rules: it stays reachable whenever
        // the actual shortcut/action tray can't show, whether that's
        // because Allow Input is off or simply because the user turned
        // "Show Control Tray" off — those every-other-item cases only ever
        // drive remote input, which either isn't allowed or isn't wanted
        // right now.
        guard store.preferences.trayCanBeShown else { return [.settings] }
        // Collapsed means the tray is gone — a single gear remains so
        // Settings (where it is un-collapsed) stays reachable without a
        // shake. It ignores per-profile visibility for that reason.
        guard !store.preferences.trayCollapsed else { return [.settings] }
        // Deliberately NOT gated on `store.autoHidden` here — see
        // `functionGroups`'s doc above; the full tray (settings gear
        // included, since it is one of `visibleTrayItems` whenever the tray
        // isn't manually collapsed) stays mounted and fades out in place.
        return profile.visibleTrayItems(landscape: landscapeOrder).filter(capabilityAllows)
    }

    /// Modifiers need a Mac that understands receiver controls; Keyboard
    /// needs the keyboard wire and its own switch.
    private func capabilityAllows(_ item: ControlTrayItem) -> Bool {
        if item.modifier != nil {
            return receiver.macProtocolVersion >= WireProtocol.receiverControlsWireVersion
        }
        return item != .keyboard || (store.preferences.keyboardButtonEnabled && keyboardAvailable)
    }

    /// The tray items the chord gesture can start on in the current
    /// presentation. Custom layouts place items themselves, independent of
    /// the profile's tray visibility.
    private var interactiveTrayItems: [ControlTrayItem] {
        if presentation == .keyboardBar { return keyboardBarTrayItems }
        guard store.isPad, store.effectivePadLayout == .custom else { return controls }
        guard store.preferences.trayCanBeShown, !store.preferences.trayCollapsed else { return [.settings] }
        return ControlTrayItem.allCases.filter(capabilityAllows)
    }

    private var presentation: ReceiverControlPresentation {
        ReceiverControlPresentation.mode(softwareKeyboardVisible: keyboardVisibleRect != nil)
    }

    var body: some View {
        Group {
            // Rearrange Controls edits the normal trays; the keyboard closed as it began.
            switch store.rearrangingControls ? ReceiverControlPresentation.normal : presentation {
            case .keyboardBar:
                keyboardBarBody
            case .normal:
                if store.isPad {
                    padBody
                } else {
                    phoneBody
                }
            }
        }
        .modifier(ReceiverGlassGroup())
        .onAppear {
            if !interaction.latchedModifiers.isEmpty || !interaction.temporaryModifiers.isEmpty {
                apply(interaction.resetAll())
            }
        }
        // Rearrange Controls: a modal sheet over the session. Nothing reaches the Mac until it
        // has gone completely (`onDismiss`), however it is closed.
        .sheet(isPresented: $rearrangeSheetPresented, onDismiss: { store.setRearrangingControls(false) }) {
            rearrangeSheet()
        }
        .onAppear { if store.rearrangingControls { rearrangeSheetPresented = true } }
        .onChange(of: store.rearrangingControls) { on in rearrangeSheetPresented = on }
        // A fresh mount (new session, view recreated) always begins visible
        // according to the normal tray settings, then starts counting down
        // if Auto-hide is on.
        .onAppear { store.resetAutoHide() }
        .animation(.snappy(duration: 0.24), value: store.preferences.trayCollapsed)
        // One coordinated animation for the whole Auto-hide fade (Main Tray +
        // Function Tray, see their `.opacity`/`.scaleEffect`/`.offset`)
        // — restrained and short, never the tray's own spring/snappy feel.
        // Reduce Motion collapses it to a near-instant fade.
        .animation(reduceMotion ? .easeInOut(duration: 0.12) : .easeInOut(duration: 0.28), value: store.autoHidden)
        .animation(.snappy(duration: 0.2), value: interaction.phase)
        // Any session interruption — pause, recovery, a failed recovery or a
        // plain disconnect — drops every latched modifier/held control, so no
        // transient control state survives into the next live session.
        .onChange(of: receiver.controlSessionPhase) { phase in
            if phase != .connected {
                closeArrowKeys()
                apply(interaction.resetAll())
                store.setMoveViewActive(false)
            }
            store.resetAutoHide()
        }
        .onChange(of: receiver.displayState) { state in
            if state != .running {
                closeArrowKeys()
                apply(interaction.resetAll())
                store.setMoveViewActive(false)
            }
            store.resetAutoHide()
        }
        .onChange(of: receiver.videoEnabled) { enabled in
            if !enabled { store.setMoveViewActive(false) }
        }
        .onChange(of: store.preferences.activeControlProfile) { _ in
            resetArrowKeypad()
            apply(interaction.resetAll())
            store.resetAutoHide()
        }
        .onChange(of: store.preferences.activeFunctionTrayProfile) { _ in
            resetArrowKeypad()
            apply(interaction.resetAll())
            store.resetAutoHide()
        }
        // The Mac released its synthetic input state; drop the matching
        // local latch silently. A Mac-originated refresh is not a
        // receiver-confirmed action and must not buzz.
        .onChange(of: receiver.inputResetGeneration) { _ in
            closeArrowKeys()
            apply(interaction.resetAll())
            store.resetAutoHide()
        }
        .onChange(of: receiver.controlResetGeneration) { _ in
            closeArrowKeys()
            apply(interaction.resetAll())
            store.resetAutoHide()
        }
        // Arrow keys: a held key is released, and the keypad closes, whenever
        // input may stop reaching the Mac or the controls change shape.
        .onChange(of: store.arrowKeypadOpen) { open in
            if !open { resetArrowKeypad() }
        }
        // An older Mac adds the tray's held modifiers to every key: the
        // keypad's own are dropped while the tray holds any (see also
        // `interaction.activeChord` below).
        .onChange(of: receiver.macSupportsExactKeyModifiers) { _ in reconcileKeypadModifiers() }
        .onChange(of: store.preferences.allowInput) { allowed in
            if !allowed { closeArrowKeys() }
        }
        .onChange(of: store.preferences.arrowKeysEnabled) { enabled in
            if !enabled { closeArrowKeys() }
        }
        .onChange(of: keyboardAvailable) { available in
            if !available { closeArrowKeys() }
        }
        .onChange(of: presentation) { _ in closeArrowKeys() }
        .onChange(of: store.isPad) { _ in closeArrowKeys() }
        .onChange(of: showSettings) { showing in
            if showing { closeArrowKeys() }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active { closeArrowKeys() }
        }
        .onDisappear { closeArrowKeys() }
        .onChange(of: store.preferences.autoHideEnabled) { _ in store.resetAutoHide() }
        // Rearrange Controls: nothing held or open carries into it, and it
        // ends by itself once there is nothing left it could rearrange.
        .onChange(of: store.rearrangingControls) { on in
            guard on else { return }
            closeArrowKeys()
            apply(interaction.resetAll())
        }
        // Nothing left to rearrange: the sheet goes, and input waits until it has gone (`onDismiss`).
        .onChange(of: store.canRearrangeControls) { can in
            if !can { rearrangeSheetPresented = false }
        }
        // Taken away with the sheet up (a new layout, the session ending): the sheet goes with it.
        .onDisappear { if rearrangeSheetPresented { store.setRearrangingControls(false) } }
        .onChange(of: store.preferences.trayCollapsed) { _ in store.resetAutoHide() }
        .onChange(of: store.preferences.trayCanBeShown) { _ in store.resetAutoHide() }
        .onChange(of: store.preferences.padControlLayout) { _ in
            apply(interaction.resetAll())
            store.resetAutoHide()
        }
        .onChange(of: store.preferences.activeCustomLayoutID) { _ in apply(interaction.resetAll()) }
        .onChange(of: interaction.activeChord) {
            store.projectChord($0.modifiers)
            reconcileKeypadModifiers()
        }
        // A touch the system took never reaches `onEnded`. On a normal lift
        // `onEnded` has already cleared `gestureActive` by the time this
        // runs; the hop to the next turn of the run loop makes sure of it.
        .onChange(of: controlTouchDown) { down in
            guard !down else { return }
            DispatchQueue.main.async {
                if gestureActive { cancelControlGesture() }
                controlTouchAbandoned = false
            }
        }
        // Targets are hit-tested against live frames: when the controls'
        // geometry changes under a held touch, drop the touch rather than
        // let it finish on a different key.
        .onChange(of: containerSize) { _ in abandonControlTouch() }
        .onChange(of: reservedRegions) { _ in abandonControlTouch() }
        .onChange(of: presentation) { _ in abandonControlTouch() }
        .onDisappear { store.projectChord([]) }
        .onPreferenceChange(WheelHitPreference.self) { wheelHit = $0 }
        .onPreferenceChange(LocalCalculatorFramesPreference.self) { calculatorPanelFrames = $0 }
        .onPreferenceChange(LocalCalculatorStashFramesPreference.self) { calculatorStashFrames = $0 }
    }

    @ViewBuilder
    private var phoneBody: some View {
        // The gear is permanent receiver chrome and must always be
        // reachable while this overlay exists at all (its parent only
        // mounts it while actively streaming) — `controls` and `collapsed`
        // already fall back to gear-only whenever the real tray can't show
        // (Allow Input off, or the stored "Show Control Tray" preference
        // off), so there is deliberately no top-level condition here that
        // could hide the gear itself.
        let portrait = containerSize.height > containerSize.width
        let collapsed = store.preferences.trayCollapsed || !store.preferences.trayCanBeShown
        let count = max(controls.count, 1)
        // Shrinks only when the chips wouldn't fit the screen edge (nine
        // standard chips are wider than a 390pt iPhone).
        let trayItem = ControlTrayGeometry.fittedChipDiameter(
            count: count, length: portrait ? containerSize.width : containerSize.height,
            preferred: Metrics.trayItem, gap: Metrics.trayGap, slack: Metrics.touchSlack)
        let traySize = calculatedTraySize(collapsed: collapsed, portrait: portrait, count: count, item: trayItem)
        // Auto-hide takes the tray content out of the tree with a fade
        // (`autoHideTransition`): kept mounted at opacity 0, it stayed in the
        // accessibility tree and answered hit tests even with
        // `.accessibilityHidden`, so VoiceOver and UI tests still reached the
        // invisible controls (Duo, Xcode Cloud). `collapsed` above is untouched
        // by it, since `store.autoHidden` can only ever be true while
        // `collapsed` is false (see `ReceiverControlStore.scheduleAutoHide`'s
        // guard). Reduce Motion drops the positional/scale nudge and shortens
        // the animation to a near-instant fade.
        let autoHiding = store.autoHidden
        let autoHideRetreat: CGFloat = reduceMotion ? 0 : 3
        let paletteChord = interaction.paletteChord
        let actions = paletteChord.map(profile.actions(for:)) ?? []
        let paletteSize = calculatedPaletteSize(actions: actions, portrait: portrait)
        let safe = safeInsets
        let baseLayout = ControlTrayGeometry.layout(
            container: CGRect(origin: .zero, size: containerSize),
            safeInsets: safe,
            keyboardVisibleRect: keyboardVisibleRect,
            portrait: portrait,
            side: store.preferences.preferredLandscapeSide,
            traySize: traySize,
            paletteSize: paletteSize,
            avoidNotch: store.preferences.avoidNotch,
            notchSide: notchSide,
            reservedRegions: reservedRegions)
        // A row too wide for the piece beside a vertical fold is split around
        // it; nil (the layout above, unchanged) in every other case.
        let foldedTray = foldedTrayRow(baseFrame: baseLayout.trayFrame, traySize: traySize, count: count,
                                       collapsed: collapsed, portrait: portrait)
        let faceDiameter = foldedTray?.item ?? trayItem
        let layout = foldedTray.map { baseLayout.replacingTrayFrame($0.frame) } ?? baseLayout
        let renderedTraySize = foldedTray?.frame.size ?? traySize
        let trayRegions: [CGRect] = autoHiding ? [CGRect.zero] : (foldedTray?.groups ?? [layout.trayFrame])
        // Retreats toward the edge the tray actually uses this pass, which a
        // fold can move away from the stored preference.
        let autoHideOffset: CGSize = portrait
            ? CGSize(width: 0, height: autoHideRetreat)
            : CGSize(width: layout.side == .leading ? -autoHideRetreat : autoHideRetreat, height: 0)
        let autoHideTransition: AnyTransition = .opacity
            .combined(with: .scale(scale: reduceMotion ? 1 : 0.98))
            .combined(with: .offset(autoHideOffset))
        let rawLayout = ControlTrayGeometry.layout(
            container: CGRect(origin: .zero, size: containerSize),
            safeInsets: safe,
            keyboardVisibleRect: keyboardVisibleRect,
            portrait: portrait,
            side: store.preferences.preferredLandscapeSide,
            traySize: traySize,
            paletteSize: paletteSize,
            avoidNotch: false,
            notchSide: notchSide,
            reservedRegions: reservedRegions)
        // Independent of the Main Tray's own visibility — only `allowInput`
        // and the Function Tray's own "Show Function Tray" preference
        // gate it (see `functionGroups`). One frame per visual group (see
        // `ControlTrayGeometry.functionTrayLayout`), displaced only while a
        // temporary shortcut palette would actually collide with it.
        let functionGroupSizes = functionGroups.map { calculatedFunctionGroupSize($0, portrait: portrait) }
        // A SwiftUI stack keeps drawing at its intrinsic size when its
        // enclosing frame is smaller. Geometry clamps `layout.trayFrame`
        // to the visible screen, so reconstruct the actual rendered
        // footprint for collision detection instead of under-reporting it.
        let renderedMainTrayFrame = CGRect(
            x: layout.trayFrame.midX - renderedTraySize.width / 2,
            y: layout.trayFrame.midY - renderedTraySize.height / 2,
            width: renderedTraySize.width,
            height: renderedTraySize.height)
        // The palette's Grid has the same intrinsic-overflow behavior as
        // the Main Tray stack. Use its live intrinsic footprint whenever
        // `paletteChord` is non-nil; closing the palette passes nil again,
        // so no space remains reserved and the group animates home.
        let renderedPaletteFrame = paletteChord.map { _ in
            CGRect(x: layout.paletteFrame.midX - paletteSize.width / 2,
                   y: layout.paletteFrame.midY - paletteSize.height / 2,
                   width: paletteSize.width,
                   height: paletteSize.height)
        }
        let functionFrames = ControlTrayGeometry.functionTrayLayout(
            container: CGRect(origin: .zero, size: containerSize),
            safeInsets: safe,
            keyboardVisibleRect: keyboardVisibleRect,
            portrait: portrait,
            mainSide: layout.side,
            position: store.preferences.functionTrayPosition,
            mainTrayFrame: renderedMainTrayFrame,
            groupSizes: functionGroupSizes,
            avoiding: renderedPaletteFrame,
            avoidNotch: store.preferences.avoidNotch,
            notchSide: notchSide,
            reservedRegions: reservedRegions,
            bottomRow: true)
        #if DEBUG
        // Only computed when the overlay is actually on — a second,
        // avoidNotch:false pass purely for the debug visualization below.
        let rawFunctionFrames = notchDebugOverlayEnabled ? ControlTrayGeometry.functionTrayLayout(
            container: CGRect(origin: .zero, size: containerSize),
            safeInsets: safe,
            keyboardVisibleRect: keyboardVisibleRect,
            portrait: portrait,
            mainSide: rawLayout.side,
            position: store.preferences.functionTrayPosition,
            mainTrayFrame: renderedMainTrayFrame,
            groupSizes: functionGroupSizes,
            avoiding: renderedPaletteFrame,
            avoidNotch: false,
            reservedRegions: reservedRegions,
            bottomRow: true) : []
        #endif
        // The local calculator's button, once added: beside the Main Tray (or
        // a Function group) when there is room, else the upper-left usable
        // spot; clear of everything above, which never moves for it.
        let calculatorButton: CGRect? = LocalCalculatorPolicy.showsButton(
            added: store.preferences.showsCalculatorButton, trayCollapsed: store.preferences.trayCollapsed,
            keyboardBarShown: false) ? LocalCalculatorPlacement.phoneButtonFrame(
                container: CGRect(origin: .zero, size: containerSize), safeInsets: safe,
                keyboardVisibleRect: keyboardVisibleRect, portrait: portrait, diameter: Metrics.trayItem,
                occupied: [renderedMainTrayFrame] + functionFrames + (renderedPaletteFrame.map { [$0] } ?? []),
                avoidNotch: store.preferences.avoidNotch, notchSide: notchSide,
                reservedRegions: reservedRegions,
                // Beside the Main Tray as drawn; with no tray shown, beside the lone gear
                // (its rendered footprint), never the top lane.
                tray: renderedMainTrayFrame,
                trayHorizontal: layout.axis == .horizontal,
                beside: functionFrames, arrowSide: arrowKeysShown ? store.preferences.arrowKeysSide : nil) : nil
        // Arrow keys (#179): placed after everything else, around it,
        // the calculator's button and open panel included. The calculator
        // never moves for them, so the two can't push each other around.
        // The keypad's ⇧ ⌥ ⌘ strip is placed with the T as one block.
        let computedArrows: ArrowKeysLayout? = arrowKeysShown ? ControlTrayGeometry.arrowKeysLayoutWithModifiers(
            container: CGRect(origin: .zero, size: containerSize),
            safeInsets: safe,
            portrait: portrait,
            side: store.preferences.arrowKeysSide,
            toggleSize: CGSize(width: Metrics.trayItem + Metrics.touchSlack,
                               height: Metrics.trayItem + Metrics.touchSlack),
            keypadOpen: store.arrowKeypadOpen, key: Metrics.arrowKey, gap: Metrics.arrowGap,
            mainTrayFrame: renderedMainTrayFrame,
            obstacles: [renderedMainTrayFrame] + functionFrames + (renderedPaletteFrame.map { [$0] } ?? [])
                + (calculatorButton.map { [$0] } ?? []) + calculatorPanelFrames,
            avoidNotch: store.preferences.avoidNotch,
            notchSide: notchSide,
            reservedRegions: reservedRegions) : nil
        let arrows = arrowKeysShown ? (heldArrowLayout ?? computedArrows) : nil
        let occupiedFrames = [renderedMainTrayFrame]
            + functionFrames
            + (renderedPaletteFrame.map { [$0] } ?? [])
            + (calculatorButton.map { [$0] } ?? []) + calculatorPanelFrames + calculatorStashFrames
            + (arrows?.occupied ?? [])

        ZStack(alignment: .topLeading) {
            if let paletteChord {
                shortcutPalette(actions, portrait: portrait, chord: paletteChord)
                    .frame(width: layout.paletteFrame.width, height: layout.paletteFrame.height)
                    .position(x: layout.paletteFrame.midX, y: layout.paletteFrame.midY)
                    .transition(.scale(scale: 0.75).combined(with: .opacity))
            }

            if collapsed {
                Image(systemName: ControlTrayItem.settings.displayLabel)
                    .font(.system(size: (18 * faceDiameter / Metrics.trayItem).rounded(), weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: faceDiameter, height: faceDiameter)
                    .background(chip(selected: false))
                    .frame(width: Metrics.collapsed, height: Metrics.collapsed)
                    .background(frameReader("tray:more"))
                    .accessibilityLabel(ControlTrayItem.settings.title)
                    .accessibilityInputLabels(ControlTrayItem.settings.spokenNames)
                    .trayButtonAccessibility { activateForAccessibility(.settings) }
                    .sessionActionsAccessibility(onSessionActions == nil ? nil : { openSessionActions() })
                    .position(x: layout.trayFrame.midX, y: layout.trayFrame.midY)
            } else if !autoHiding {
                controlsRow(axis: layout.axis == .horizontal ? .horizontal : .vertical, item: trayItem,
                            fold: foldedTray)
                    .frame(width: layout.trayFrame.width, height: layout.trayFrame.height)
                    .position(x: layout.trayFrame.midX, y: layout.trayFrame.midY)
                    .transition(autoHideTransition)
            }

            if !autoHiding {
                ForEach(Array(functionGroups.enumerated()), id: \.offset) { index, group in
                    if index < functionFrames.count {
                        let frame = functionFrames[index]
                        functionGroupCluster(group, axis: layout.axis == .horizontal ? .horizontal : .vertical,
                                             faceDiameter: faceDiameter)
                            .frame(width: frame.width, height: frame.height)
                            .position(x: frame.midX, y: frame.midY)
                            .transition(autoHideTransition)
                            .animation(.snappy(duration: 0.24), value: frame)
                    }
                }
            }

            if let selected = selectedAction(in: actions) {
                shortcutHUD(selected)
                    .position(x: containerSize.width / 2,
                              y: max(safeInsets.top + 48, layout.paletteFrame.minY - 34))
                    .transition(.opacity.combined(with: .scale))
            }

            Color.clear
                .frame(width: containerSize.width, height: containerSize.height)
                .contentShape(ControlRegionShape(rects: trayRegions
                                                    + (paletteChord == nil ? [] : [layout.paletteFrame])))
                .gesture(controlGesture())

            if let arrows {
                if !autoHiding {
                    arrowKeysButton(frame: arrows.toggle, faceDiameter: faceDiameter)
                        .transition(autoHideTransition)
                        .animation(.snappy(duration: 0.24), value: arrows.toggle)
                }
                arrowKeypadCluster(arrows, frozen: computedArrows)
            }
            // The full tray's gear fades out with Auto-hide (a tap there
            // first reveals it); the collapsed gear never hides.
            settingsHoldTarget(reachable: collapsed || !autoHiding)

            LocalCalculatorLayer(
                model: store.calculator, containerSize: containerSize, buttonFrame: calculatorButton,
                buttonFaceDiameter: faceDiameter,
                panelBounds: safe.safeRect(in: containerSize).insetBy(dx: LocalCalculatorPlacement.margin,
                                                                       dy: LocalCalculatorPlacement.margin),
                dragClip: CGRect(origin: .zero, size: containerSize),
                obstacles: [renderedMainTrayFrame] + functionFrames
                    + ControlTrayGeometry.reservedObstacles(reservedRegions, avoidNotch: store.preferences.avoidNotch),
                stashObstacles: (renderedPaletteFrame.map { [$0] } ?? []) + (arrows?.occupied ?? [])
                    + (calculatorButton.map { [$0] } ?? []),
                autoHiding: autoHiding, haptics: haptics) { chip(selected: $0) }

            #if DEBUG
            if notchDebugOverlayEnabled {
                notchDebugOverlay(container: CGRect(origin: .zero, size: containerSize),
                                  safeInsets: safe, portrait: portrait, notchSide: notchSide,
                                  mainRaw: rawLayout.trayFrame, mainFinal: layout.trayFrame,
                                  functionRaw: rawFunctionFrames, functionFinal: functionFrames)
                    .allowsHitTesting(false)
            }
            #endif
        }
        .coordinateSpace(name: "receiverControls")
        .frame(width: containerSize.width, height: containerSize.height,
               alignment: .topLeading)
        .animation(reduceMotion ? .easeInOut(duration: 0.12) : .snappy(duration: 0.2), value: store.arrowKeypadOpen)
        .onPreferenceChange(ControlFramePreference.self) {
            frames = $0
            #if DEBUG
            // `windowScene.interfaceOrientation` and the raw
            // `window.safeAreaInsets` that fed `notchSide`/`safe` are logged
            // separately as `safeAreaTrace:` (see `ReceiverSafeAreaProbe`,
            // the only place with a UIWindow reference); this line covers
            // everything downstream of that: the resolved insets this pass
            // actually used, which physical side (if any) was treated as the
            // notch, the depth used for its obstacle, and the raw vs. final
            // tray frame.
            let notchDepth: CGFloat = notchSide == .leading ? safe.leading
                : notchSide == .trailing ? safe.trailing : 0
            Log.info("notchTrace: orientation=\(portrait ? "portrait" : "landscape") "
                     + "avoidNotch=\(store.preferences.avoidNotch) trayPreferredSide=\(store.preferences.preferredLandscapeSide) "
                     + "trayEffectiveSide=\(layout.side) reservedRegions=\(reservedRegions) "
                     + "container=\(containerSize) resolvedSafeInsets=\(safe) "
                     + "physicalNotchSide=\(notchSide.map(String.init(describing:)) ?? "none") notchDepthUsed=\(notchDepth) "
                     + "rawMain=\(rawLayout.trayFrame) "
                     + "exclusions=\(ControlTrayGeometry.unsafeRegions(in: CGRect(origin: .zero, size: containerSize), safeInsets: safe, portrait: portrait, notchSide: notchSide)) "
                     + "finalMain=\(layout.trayFrame) renderedControls=\($0)")
            #endif
        }
        .onAppear { onOccupiedFramesChange(occupiedFrames) }
        .onChange(of: occupiedFrames) { onOccupiedFramesChange($0) }
    }

    #if DEBUG
    /// Draws exactly what `ControlTrayGeometry` computed this layout pass —
    /// nothing recomputed or approximated — so a mismatch between this
    /// overlay and the physical notch/home-indicator edge on a real device
    /// says precisely where the runtime path is wrong: red not aligned with
    /// the physical obstruction means the safe-area/notch-side input is bad;
    /// a colored (final) frame still overlapping red means the geometry
    /// math itself isn't consuming its own avoidance result. Main Tray uses
    /// yellow (raw) / green (final); Function Tray uses orange (raw) / cyan
    /// (final) — a distinct pair per tray so it stays obvious which frame
    /// belongs to which control while both are avoiding the same notch.
    @ViewBuilder
    private func notchDebugOverlay(container: CGRect, safeInsets: ControlSafeInsets, portrait: Bool,
                                   notchSide: LandscapeTraySide?,
                                   mainRaw: CGRect, mainFinal: CGRect,
                                   functionRaw: [CGRect], functionFinal: [CGRect]) -> some View {
        ForEach(Array(ControlTrayGeometry.unsafeRegions(in: container, safeInsets: safeInsets, portrait: portrait, notchSide: notchSide).enumerated()),
                id: \.offset) { _, rect in
            Rectangle().fill(Color.red.opacity(0.35))
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
        }
        // Pink: system-reported reserved regions (iOS 27.1+), exactly as
        // the geometry received them.
        ForEach(Array(reservedRegions.enumerated()), id: \.offset) { _, region in
            Rectangle().fill(Color.pink.opacity(region.kind == .division ? 0.35 : 0.2))
                .frame(width: region.frame.width, height: region.frame.height)
                .position(x: region.frame.midX, y: region.frame.midY)
        }
        Rectangle().strokeBorder(Color.yellow, lineWidth: 2)
            .frame(width: mainRaw.width, height: mainRaw.height)
            .position(x: mainRaw.midX, y: mainRaw.midY)
        Rectangle().strokeBorder(Color.green, lineWidth: 2)
            .frame(width: mainFinal.width, height: mainFinal.height)
            .position(x: mainFinal.midX, y: mainFinal.midY)
        ForEach(Array(functionRaw.enumerated()), id: \.offset) { _, rect in
            Rectangle().strokeBorder(Color.orange, lineWidth: 2)
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
        }
        ForEach(Array(functionFinal.enumerated()), id: \.offset) { _, rect in
            Rectangle().strokeBorder(Color.cyan, lineWidth: 2)
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
        }
    }
    #endif

    private func calculatedTraySize(collapsed: Bool, portrait: Bool, count: Int, item: CGFloat) -> CGSize {
        let thickness = item + Metrics.touchSlack
        guard !collapsed else {
            return CGSize(width: Metrics.collapsed + Metrics.touchSlack,
                          height: Metrics.collapsed + Metrics.touchSlack)
        }
        let length = CGFloat(count) * item
            + CGFloat(Swift.max(0, count - 1)) * Metrics.trayGap + Metrics.touchSlack
        return portrait
            ? CGSize(width: length, height: thickness)
            : CGSize(width: thickness, height: length)
    }

    /// Size of ONE Function Tray group's own cluster frame — each group
    /// gets its own independently-positioned frame now (see
    /// `ControlTrayGeometry.functionTrayLayout`), not a shared combined one.
    private func calculatedFunctionGroupSize(_ group: [ShortcutItem], portrait: Bool) -> CGSize {
        let thickness = Metrics.functionTarget
        let length = CGFloat(group.count) * Metrics.functionTarget
        return portrait
            ? CGSize(width: length, height: thickness)
            : CGSize(width: thickness, height: length)
    }

    private func calculatedPaletteSize(actions: [ShortcutItem], portrait: Bool) -> CGSize {
        let count = max(actions.count, 1)
        func span(_ n: Int) -> CGFloat {
            CGFloat(n) * Metrics.paletteKey
                + CGFloat(Swift.max(0, n - 1)) * Metrics.paletteGap + Metrics.touchSlack
        }
        let grid = ControlTrayGeometry.shortcutPaletteGrid(count: count, portrait: portrait)
        return CGSize(width: span(grid.columns), height: span(grid.rows))
    }

    /// The one visual primitive: a translucent circle. Deliberately lighter
    /// than a system material card — it has to read over live video without
    /// frosting the desktop behind it.
    private func chip(selected: Bool) -> some View {
        GlassBackground(shape: Circle(), tint: selected ? .white : .black.opacity(0.55)) {
            classicChip(selected: selected)
        }
    }

    private func classicChip(selected: Bool) -> some View {
        Circle()
            .fill(.ultraThinMaterial)
            .opacity(selected ? 0.9 : 0.45)
            .overlay(Circle().fill(selected ? Color.white.opacity(0.82)
                                            : Color.white.opacity(0.07)))
            .overlay(Circle().strokeBorder(.white.opacity(selected ? 0.55 : 0.28),
                                           lineWidth: 0.5))
            .shadow(color: .black.opacity(0.28), radius: 5, y: 1)
    }

    /// The compact tray's row split around a vertical fold (see
    /// `ControlFoldGeometry.trayRow`); nil when the row keeps its usual
    /// single-piece placement. `baseFrame` is that placement.
    private func foldedTrayRow(baseFrame: CGRect, traySize: CGSize, count: Int,
                               collapsed: Bool, portrait: Bool) -> ControlFoldGeometry.TrayRow? {
        guard portrait, !collapsed else { return nil }
        var visible = CGRect(origin: .zero, size: containerSize)
        if let keyboardVisibleRect { visible = visible.intersection(keyboardVisibleRect) }
        return ControlFoldGeometry.trayRow(
            count: count, item: Metrics.trayItem, gap: Metrics.trayGap, slack: Metrics.touchSlack,
            placed: baseFrame, wantedWidth: traySize.width, container: visible,
            divisions: ControlReservedRegion.frames(of: .division, in: reservedRegions))
    }

    @ViewBuilder
    private func trayControl(_ item: ControlTrayItem, diameter: CGFloat) -> some View {
        if let modifier = item.modifier {
            modifierButton(modifier, diameter: diameter)
        } else {
            actionButton(item, diameter: diameter)
        }
    }

    @ViewBuilder
    private func controlsRow(axis: Axis, item diameter: CGFloat, fold: ControlFoldGeometry.TrayRow?) -> some View {
        if let fold {
            foldedControlsRow(fold)
        } else {
            let stack = axis == .horizontal
                ? AnyLayout(HStackLayout(spacing: Metrics.trayGap))
                : AnyLayout(VStackLayout(spacing: Metrics.trayGap))
            stack {
                ForEach(controls) { item in
                    trayControl(item, diameter: diameter)
                }
            }
        }
    }

    /// The chips in one row with an empty gap where the fold is, so each
    /// group sits where `ControlFoldGeometry.trayRow` put it.
    private func foldedControlsRow(_ fold: ControlFoldGeometry.TrayRow) -> some View {
        let items = controls
        let ranges = fold.itemRanges
        return HStack(spacing: Metrics.trayGap) {
            ForEach(Array(ranges.enumerated()), id: \.offset) { index, range in
                if index > 0 {
                    Color.clear.frame(width: max(0, fold.spacers[index - 1]), height: fold.item)
                }
                ForEach(Array(items[range])) { item in
                    trayControl(item, diameter: fold.item)
                }
            }
        }
    }

    /// Function Tray items fire immediately on tap — no modifier hold, no
    /// palette — so each is a plain button, much simpler than
    /// `controlsRow`'s chord/hold gesture machinery. Renders ONE group's
    /// cluster; each group gets its own independently-positioned frame
    /// (see `ControlTrayGeometry.functionTrayLayout`), which is what keeps
    /// e.g. the default Zoom and Edit clusters visually distinct rather
    /// than one continuous panel — never a single solid tray/card
    /// background.
    private func functionGroupCluster(_ group: [ShortcutItem], axis: Axis, faceDiameter: CGFloat) -> some View {
        // Fill the old gap with hit area while keeping the button centres fixed.
        let stack = axis == .horizontal
            ? AnyLayout(HStackLayout(spacing: 0))
            : AnyLayout(VStackLayout(spacing: 0))
        return stack {
            ForEach(group) { item in functionButton(item, faceDiameter: faceDiameter) }
        }
    }

    private func functionButton(_ item: ShortcutItem, faceDiameter: CGFloat) -> some View {
        // A button, for its pressed state: it still fires on lift, and only
        // when the finger lifts on it.
        Button { performFunctionAction(item) } label: {
            ShortcutButtonFaceView(face: item.face, diameter: faceDiameter)
                .frame(width: Metrics.functionTarget, height: Metrics.functionTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(TrayChipButtonStyle(faceDiameter: faceDiameter, reduceMotion: reduceMotion))
        .accessibilityLabel(item.title)
    }

    /// One plain Return press through the normal keyboard path. Modifiers
    /// latched on the tray are held on the Mac, so they still apply. Gated
    /// like the Function Tray's one-tap actions; the Mac enforces the grant
    /// again on its side.
    fileprivate func sendReturn() {
        guard store.preferences.allowInput else { return }
        receiver.sendKeyboardPress(usage: 40)
        haptics.play(.confirmation)
    }

    private func performFunctionAction(_ item: ShortcutItem) {
        OneTapActionRunner.run(item.action, receiver: receiver, inputAllowed: { store.preferences.allowInput })
        haptics.play(.confirmation)
        store.scheduleAutoHide()
    }

    private func modifierButton(_ modifier: ControlModifier, diameter: CGFloat) -> some View {
        let held = interaction.latchedModifiers.contains(modifier)
            || interaction.temporaryModifiers.contains(modifier)
        // Lit from the moment a finger lands, like the keyboard bar and iPad
        // chips, so the chip never looks inert while tap-or-hold is decided.
        let selected = held || interaction.phase == .pressed(modifier)
        return Text(modifier.symbol)
            .font(.system(size: (21 * diameter / Metrics.trayItem).rounded(), weight: .semibold))
            .foregroundStyle(selected ? Color.black : Color.white)
            .frame(width: diameter, height: diameter)
            .background(frameReader("modifier:\(modifier.rawValue)"))
            .background(chip(selected: selected))
            .accessibilityLabel(modifier.title)
            .accessibilityInputLabels(ControlTrayItem.item(for: modifier).spokenNames)
            .accessibilityValue(held ? "On" : "Off")
            .trayButtonAccessibility { activateForAccessibility(ControlTrayItem.item(for: modifier)) }
    }

    private func actionButton(_ item: ControlTrayItem, diameter: CGFloat) -> some View {
        let scale = diameter / Metrics.trayItem
        return Group {
            if item == .escape || item == .tab {
                Text(item.displayLabel).font(.system(size: (13 * scale).rounded(), weight: .semibold))
            } else {
                Image(systemName: item.displayLabel)
                    .font(.system(size: (18 * scale).rounded(), weight: .semibold))
            }
        }
        .foregroundStyle(.white)
        .frame(width: diameter, height: diameter)
        .background(frameReader("tray:\(item.rawValue)"))
        .background(chip(selected: false))
        .accessibilityLabel(item.title)
        .accessibilityInputLabels(item.spokenNames)
        .accessibilityValue(item == .keyboard ? (keyboardActive ? Text("On") : Text("Off")) : Text(""))
        .trayButtonAccessibility { activateForAccessibility(item) }
        .sessionActionsAccessibility(item == .settings && onSessionActions != nil ? { openSessionActions() } : nil)
    }

    private func shortcutPalette(_ actions: [ShortcutItem], portrait: Bool,
                                 chord: ModifierChord) -> some View {
        Group {
            if actions.isEmpty {
                Text("No shortcuts for \(chord.displayName)")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Capsule().fill(.ultraThinMaterial).opacity(0.45))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.28), radius: 5, y: 1)
            } else {
                let grid = ControlTrayGeometry.shortcutPaletteGrid(count: actions.count, portrait: portrait)
                Grid(horizontalSpacing: Metrics.paletteGap, verticalSpacing: Metrics.paletteGap) {
                    ForEach(0..<grid.rows, id: \.self) { row in
                        GridRow {
                            ForEach(Array(actions.enumerated()).filter { grid.row(for: $0.offset) == row },
                                    id: \.element.id) { _, action in
                                shortcutButton(action, portrait: portrait)
                            }
                        }
                    }
                }
            }
        }
    }

    private func shortcutButton(_ action: ShortcutItem, portrait: Bool,
                                diameter: CGFloat = Metrics.paletteKey) -> some View {
        let selected = interaction.selectedActionID == action.id
        return ShortcutButtonFaceView(face: action.face, diameter: diameter)
        .foregroundStyle(selected ? Color.black : Color.white)
        .frame(width: diameter, height: diameter)
        .background(frameReader("action:\(action.id)"))
        .background(Group {
            if store.isPad {
                PadChip(selected: selected, onRail: false)
            } else {
                chip(selected: selected)
            }
        })
        .scaleEffect(selected ? 1.12 : 1)
        .animation(.snappy(duration: 0.14), value: selected)
        .accessibilityLabel(action.title)
        .trayButtonAccessibility { apply(interaction.finish(with: action)) }
    }

    /// Shows the combination the finger is currently on — the live chord,
    /// not the shortcut's stored one, so a latched modifier reads correctly.
    private func shortcutHUD(_ action: ShortcutItem) -> some View {
        hudCapsule(interaction.activeChord.hudText(for: action.displayKey))
    }

    /// The arrow keypad's label: what the next arrow will carry (subdued,
    /// "⇧ ⌘ ·"), or the arrow just sent ("⇧ ⌘ ↓"). It reports what MEOW
    /// sent, never a Mac acknowledgement (the protocol has none). Repeats of
    /// a held key don't change it, so holding never flickers.
    private func arrowPreviewHUD(_ preview: ArrowKeyPreview) -> some View {
        hudCapsule(preview.text, subdued: !preview.isSent)
            .accessibilityElement()
            .accessibilityLabel(Text(preview.spokenText))
            .accessibilityIdentifier("arrowKeyPreview")
    }

    /// One look for every key preview: the shortcut palettes' and the arrow
    /// keypad's. `subdued`: an intention, not yet sent.
    private func hudCapsule(_ text: String, subdued: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 16, weight: .semibold, design: .rounded))
            .foregroundStyle(.white.opacity(subdued ? 0.7 : 1))
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(Capsule().fill(.ultraThinMaterial).opacity(subdued ? 0.35 : 0.5))
            .overlay(Capsule().strokeBorder(.white.opacity(subdued ? 0.22 : 0.3),
                                            style: StrokeStyle(lineWidth: subdued ? 1 : 0.5,
                                                               dash: subdued ? [3, 3] : [])))
            .shadow(color: .black.opacity(0.3), radius: 6, y: 1)
    }

    private func frameReader(_ id: String) -> some View {
        GeometryReader { proxy in
            Color.clear.preference(key: ControlFramePreference.self,
                                   value: [id: proxy.frame(in: .named("receiverControls"))])
        }
    }

    private func controlGesture() -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("receiverControls"))
            .updating($controlTouchDown) { _, down, _ in down = true }
            .onChanged { value in
                guard !controlTouchAbandoned else { return }
                if !gestureActive {
                    gestureActive = true
                    // A touch is down on the tray: reveal immediately (a
                    // no-op if already visible) and never let a pending
                    // Auto-hide fire out from under it mid-interaction.
                    store.beginAutoHideActivity()
                    initiatingItem = trayItem(at: value.startLocation)
                    initiatingMoveView = initiatingItem == nil
                        && frames["control:moveView"]?.contains(value.startLocation) == true
                    initiatingArrowKeys = initiatingItem == nil
                        && frames["control:arrowKeys"]?.contains(value.startLocation) == true
                    initiatingReturn = initiatingItem == nil
                        && frames["control:return"]?.contains(value.startLocation) == true
                    if let modifier = initiatingItem?.modifier {
                        initiatingModifier = modifier
                        paletteAnchor = modifier
                        interaction.press(modifier)
                        haptics.prepareForModifier()
                        holdTask?.cancel()
                        let hold = store.preferences.modifierHoldResponse.delay
                        holdTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(Int(hold * 1000)))
                            guard !Task.isCancelled, interaction.phase == .pressed(modifier) else { return }
                            apply(interaction.beginPalette(with: modifier))
                        }
                    } else if let actionID = action(at: value.startLocation)?.id {
                        apply(interaction.selectAction(actionID))
                    }
                }

                // A finger already sliding toward the palette doesn't wait
                // out the hold, and its lift is never a latching tap.
                if let modifier = initiatingModifier, interaction.phase == .pressed(modifier),
                   ModifierPressPolicy.slideOpensPalette(translation: value.translation) {
                    holdTask?.cancel()
                    apply(interaction.beginPalette(with: modifier))
                }
                // Sliding onto another modifier only builds a chord during a
                // hold; a latched palette is browsed, not rebuilt.
                if case .palette = interaction.phase {
                    let hovered = modifier(at: value.location)
                    if hovered != lastHoveredModifier {
                        lastHoveredModifier = hovered
                        if let hovered { apply(interaction.addTemporaryModifier(hovered)) }
                    }
                }
                // Highlight tracking runs for any visible palette — including
                // the persistent one a latched modifier leaves on screen —
                // except when the gesture began on a plain tray button.
                if interaction.paletteChord != nil, initiatingItem?.modifier != nil || initiatingItem == nil {
                    apply(interaction.selectAction(action(at: value.location)?.id))
                }
            }
            .onEnded { value in
                holdTask?.cancel()
                guard !controlTouchAbandoned else {
                    controlTouchAbandoned = false
                    return
                }
                let finishedOn = selectedAction(under: value.location)
                if let modifier = initiatingModifier {
                    // A press that never became a hold is a latch toggle;
                    // otherwise the hold ends on whatever key it is over.
                    if interaction.phase == .pressed(modifier) {
                        apply(interaction.tap(modifier))
                    } else {
                        apply(interaction.finish(with: finishedOn))
                    }
                } else if let finishedOn {
                    // Tap on a latched chord's palette: fire it and keep the
                    // latch, so ⌘ then C then V is two shortcuts, not one.
                    apply(interaction.finish(with: finishedOn))
                } else if let item = initiatingItem,
                          frames["tray:\(item.rawValue)"]?.contains(value.location) == true {
                    perform(item)
                } else if initiatingReturn,
                          frames["control:return"]?.contains(value.location) == true {
                    // A latched chord stays latched: ⌘ then ↵ is ⌘↵.
                    sendReturn()
                } else if initiatingMoveView,
                          frames["control:moveView"]?.contains(value.location) == true {
                    store.setMoveViewActive(!store.moveViewActive)
                    haptics.play(.selection)
                } else if initiatingArrowKeys,
                          frames["control:arrowKeys"]?.contains(value.location) == true {
                    toggleArrowKeypad()
                } else if interaction.paletteChord != nil {
                    apply(interaction.finish(with: nil))
                }
                initiatingModifier = nil
                initiatingItem = nil
                initiatingMoveView = false
                initiatingArrowKeys = false
                initiatingReturn = false
                lastHoveredModifier = nil
                gestureActive = false
                // The touch lifted: safe to (re)start counting down again,
                // unless a latched chord is still active (`scheduleAutoHide`
                // itself declines in that case).
                store.scheduleAutoHide(interactionIdle: interaction.phase == .idle)
            }
    }

    /// Clears a control touch the system cancelled: nothing latches, nothing
    /// fires, and anything the hold held goes up.
    private func cancelControlGesture() {
        holdTask?.cancel()
        apply(interaction.cancelPress())
        initiatingModifier = nil
        initiatingItem = nil
        initiatingMoveView = false
        initiatingArrowKeys = false
        initiatingReturn = false
        lastHoveredModifier = nil
        gestureActive = false
        store.scheduleAutoHide(interactionIdle: interaction.phase == .idle)
    }

    private func abandonControlTouch() {
        guard gestureActive else { return }
        cancelControlGesture()
        controlTouchAbandoned = controlTouchDown
    }

    private func trayItem(at point: CGPoint) -> ControlTrayItem? {
        interactiveTrayItems.first { item in
            if let modifier = item.modifier {
                return frames["modifier:\(modifier.rawValue)"]?.contains(point) == true
            }
            return frames["tray:\(item.rawValue)"]?.contains(point) == true
        }
    }

    private func modifier(at point: CGPoint) -> ControlModifier? {
        ControlModifier.allCases.first { frames["modifier:\($0.rawValue)"]?.contains(point) == true }
    }

    private func action(at point: CGPoint) -> ShortcutItem? {
        let actions = profile.actions(for: interaction.activeChord)
        if let wheelHit, wheelHit.actionIDs == actions.map(\.id),
           let index = wheelHit.layout.segmentIndex(at: point) {
            return actions[index]
        }
        return actions.first { frames["action:\($0.id)"]?.contains(point) == true }
    }

    private func selectedAction(in actions: [ShortcutItem]) -> ShortcutItem? {
        actions.first { $0.id == interaction.selectedActionID }
    }

    /// The highlighted shortcut, but only if the finger actually lifted on it
    /// — sliding off a key must cancel it, not fire it.
    private func selectedAction(under point: CGPoint) -> ShortcutItem? {
        guard let under = action(at: point), under.id == interaction.selectedActionID else { return nil }
        return under
    }

    // MARK: Arrow keys (#179)

    /// The arrow keys are on offer: the compact arrow button and keyboard-bar
    /// key, and the roomy Arrow Keys control. Same gates as the keyboard
    /// button, and the one Show Arrow Keys preference for both layouts.
    private var arrowKeysShown: Bool {
        ArrowKeysAvailability.isShown(enabled: store.preferences.arrowKeysEnabled,
                                      allowInput: store.preferences.allowInput,
                                      keyboardAvailable: keyboardAvailable)
    }

    /// The collapsed button's swipe and its named actions: the chord the
    /// tray holds (latched or held) rides along, as with the software
    /// keyboard. The Mac already holds those modifiers down; naming them
    /// again is harmless and lets Demo show ⇧→. Keypad keys never use this:
    /// they carry only the keypad's own ⇧ ⌥ ⌘ (`keypadModifiers`).
    private var arrowModifiers: [String] {
        SoftwareKeyboardChordPolicy.modifiers([], chord: interaction.activeChord.modifiers)
    }

    /// The keypad's ⇧ ⌥ ⌘ can be used: always on a Mac that takes exact
    /// modifiers, and on an older one only while the tray holds none.
    private var keypadModifiersAvailable: Bool {
        ArrowKeypadModifiers.isAvailable(macSupportsExactModifiers: receiver.macSupportsExactKeyModifiers,
                                         trayChord: interaction.activeChord.modifiers)
    }

    /// A tap opens or closes the keypad; a swipe sends one arrow press; the
    /// face previews the arrow a release would send.
    /// `onBar`: the keyboard bar's item, drawn like the bar's other keys.
    private func arrowKeysButton(frame: CGRect, onBar: Bool = false, faceDiameter: CGFloat = Metrics.trayItem) -> some View {
        let preview = arrowButtonDrag.flatMap(ArrowButtonGesture.direction(of:))
        let open = store.arrowKeypadOpen
        let pressed = arrowButtonDrag != nil
        let diameter = onBar ? min(frame.width, frame.height) : faceDiameter
        return Image(systemName: preview?.symbol ?? "arrow.up.and.down.and.arrow.left.and.right")
            .font(.system(size: (preview == nil ? 15 : 18) * diameter / Metrics.trayItem, weight: .semibold))
            .foregroundStyle(open ? Color.black : Color.white)
            .frame(width: diameter, height: diameter)
            .background(Group {
                if onBar {
                    PadChip(selected: open, onRail: true)
                } else {
                    chip(selected: open)
                }
            })
            .scaleEffect(pressed && !reduceMotion ? 0.92 : 1)
            .animation(.snappy(duration: 0.12), value: pressed)
            .frame(width: frame.width, height: frame.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .updating($arrowButtonDrag) { value, state, _ in state = value.translation }
                .onEnded { value in
                    finishArrowButton(ArrowButtonGesture.outcome(translation: value.translation, cancelled: false))
                })
            .onChange(of: pressed) { down in
                if down { store.beginAutoHideActivity() }
            }
            .position(x: frame.midX, y: frame.midY)
            .accessibilityElement()
            .accessibilityLabel(Text("Arrow Keys"))
            .accessibilityValue(open ? Text("Shown") : Text("Hidden"))
            .accessibilityInputLabels([String(localized: "Arrow Keys"), String(localized: "Arrows")])
            .accessibilityHint(Text("Shows or hides the arrow keys."))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { toggleArrowKeypad() }
            // Each arrow is also one named action here, so VoiceOver, Voice
            // Control and Switch Control can send it without a swipe.
            .accessibilityAction(named: Text(ArrowKeyDirection.up.title)) { pressArrowOnce(.up) }
            .accessibilityAction(named: Text(ArrowKeyDirection.down.title)) { pressArrowOnce(.down) }
            .accessibilityAction(named: Text(ArrowKeyDirection.left.title)) { pressArrowOnce(.left) }
            .accessibilityAction(named: Text(ArrowKeyDirection.right.title)) { pressArrowOnce(.right) }
            .accessibilityIdentifier("arrowKeysButton")
    }

    /// The open keypad: a near-miss catcher under the whole block, the T,
    /// the ⇧ ⌥ ⌘ strip and the key preview above them. Nothing while closed.
    @ViewBuilder
    private func arrowKeypadCluster(_ arrows: ArrowKeysLayout, frozen: ArrowKeysLayout?) -> some View {
        if let keypad = arrows.keypad {
            let block = arrows.modifiers.map { keypad.union($0) } ?? keypad
            let key = arrows.key ?? Metrics.arrowKey
            let appear: AnyTransition = reduceMotion ? .opacity
                : .scale(scale: 0.9, anchor: .bottom).combined(with: .opacity)
            arrowKeypadNearMissCatcher(block)
            arrowKeypad(frame: keypad, frozen: frozen, key: key)
                .transition(appear)
            if let strip = arrows.modifiers, let placement = arrows.modifierPlacement {
                arrowKeypadModifierStrip(frame: strip, placement: placement, key: key)
                    .transition(appear)
            }
            if let preview = arrowKeyPreview {
                arrowPreviewHUD(preview)
                    .position(x: min(max(block.midX, 70), containerSize.width - 70),
                              y: max(safeInsets.top + 20, block.minY - 24))
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
    }

    /// Touches inside the keypad's block that miss every key (the T's empty
    /// corners, the gaps) do nothing here, instead of clicking the Mac and
    /// closing the keypad, which would also drop every modifier.
    private func arrowKeypadNearMissCatcher(_ block: CGRect) -> some View {
        Color.clear
            .frame(width: block.width, height: block.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0))
            .position(x: block.midX, y: block.midY)
            .accessibilityHidden(true)
    }

    /// See `ArrowKeyPreview.current`.
    private var arrowKeyPreview: ArrowKeyPreview? {
        ArrowKeyPreview.current(held: arrowHold.held, heldModifiers: arrowHold.heldModifiers,
                                lingering: arrowPreviewLinger,
                                armed: keypadModifiersAvailable ? keypadModifiers.latched : [])
    }

    /// ↑ above ← ↓ →. One drag covers the whole T, so a finger can slide
    /// from key to key; the empty top corners fall to the near-miss catcher.
    /// `frozen` is this pass's layout, kept while a finger is down.
    private func arrowKeypad(frame: CGRect, frozen: ArrowKeysLayout?, key: CGFloat) -> some View {
        let keys = ArrowKeypadGeometry.keyFrames(key: key, gap: Metrics.arrowGap)
        let half = Metrics.arrowGap / 2
        return ZStack(alignment: .topLeading) {
            ForEach(ArrowKeyDirection.allCases) { direction in
                let frame = keys[direction] ?? .zero
                arrowKey(direction, pressed: arrowHold.held == direction, key: key)
                    .position(x: frame.midX, y: frame.midY)
            }
        }
        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
        .contentShape(ControlRegionShape(rects: ArrowKeyDirection.allCases.compactMap {
            keys[$0]?.insetBy(dx: -half, dy: -half)
        }))
        // The key goes down from inside the gesture callback, not from an
        // `onChange` after the next render: a tap whose down and up land
        // before a render (a fast tap, a busy main thread) still sends.
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($keypadFinger) { value, state, _ in
                state = value.location
                if heldArrowLayout == nil { heldArrowLayout = frozen }
                arrowFinger(on: ArrowKeypadGeometry.direction(at: value.location, key: key,
                                                              gap: Metrics.arrowGap))
            }
            .onEnded { _ in releaseArrowKey() })
        // `@GestureState` resets on a cancelled touch too, where `onEnded`
        // never runs. A cancel before the next render shows no change here,
        // so the repeat loop also checks the finger (`ArrowKeyHold.repeatStep`).
        .onChange(of: keypadFinger) { location in
            if location == nil { releaseArrowKey() }
        }
        .position(x: frame.midX, y: frame.midY)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Arrow Keys"))
        .accessibilityIdentifier("arrowKeypad")
    }

    private func arrowKey(_ direction: ArrowKeyDirection, pressed: Bool, key: CGFloat) -> some View {
        // VoiceOver hears which of the keypad's own modifiers the key adds.
        let modifiers = keypadModifiersAvailable
            ? ArrowKeypadModifiers.keys.filter(keypadModifiers.active.contains).map(\.title) : []
        return Image(systemName: direction.symbol)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(pressed ? Color.black : Color.white)
            .frame(width: key, height: key)
            .background(chip(selected: pressed))
            .scaleEffect(pressed && !reduceMotion ? 0.94 : 1)
            .animation(.snappy(duration: 0.1), value: pressed)
            .accessibilityElement()
            .accessibilityLabel(direction.title)
            .accessibilityValue(Text(modifiers.joined(separator: ", ")))
            .accessibilityInputLabels([direction.title])
            .accessibilityIdentifier("arrowKey.\(direction.rawValue)")
            .trayButtonAccessibility { pressKeypadArrowOnce(direction) }
    }

    /// The keypad's own ⇧ ⌥ ⌘: a row over the T (preferred), a 2×2 grid
    /// beside it, or a row under it. A row is one segmented capsule; grid
    /// keys are rounded squares. Every key is the size of an arrow key and
    /// lit (with a dot) while on.
    private func arrowKeypadModifierStrip(frame: CGRect, placement: ArrowKeypadModifierPlacement,
                                          key: CGFloat) -> some View {
        let keys = ArrowKeypadGeometry.modifierKeyFrames(in: CGRect(origin: .zero, size: frame.size),
                                                         placement: placement, key: key, gap: Metrics.arrowGap)
        let hit = ArrowKeypadGeometry.touchSize(key: key, gap: Metrics.arrowGap)
        let available = keypadModifiersAvailable
        // A row is one segmented capsule (the keypad modifiers' capsule look,
        // now full height), so it never reads as three more round tray chips.
        let segmented = !placement.isBeside
        return ZStack(alignment: .topLeading) {
            if segmented {
                GlassBackground(shape: Capsule(), tint: .black.opacity(0.55)) {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .opacity(0.45)
                        .overlay(Capsule().fill(Color.white.opacity(0.07)))
                        .overlay(Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.28), radius: 5, y: 1)
                }
                    .opacity(available ? 1 : 0.38)
                    .frame(width: frame.width, height: frame.height)
                    .accessibilityHidden(true)
                ForEach(1..<ArrowKeypadModifiers.keys.count, id: \.self) { index in
                    let left = keys[ArrowKeypadModifiers.keys[index - 1]] ?? .zero
                    Rectangle()
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 0.5, height: frame.height * 0.5)
                        .position(x: left.maxX + Metrics.arrowGap / 2, y: frame.height / 2)
                        .accessibilityHidden(true)
                }
            }
            ForEach(ArrowKeypadModifiers.keys) { modifier in
                let key = keys[modifier] ?? .zero
                ArrowKeypadModifierKey(
                    modifier: modifier, size: key.size, hitSize: hit, segmented: segmented,
                    latched: keypadModifiers.latched.contains(modifier),
                    available: available, reduceMotion: reduceMotion,
                    onToggle: { toggleKeypadModifier(modifier) })
                    .position(x: key.midX, y: key.midY)
            }
        }
        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
        .position(x: frame.midX, y: frame.midY)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Arrow Key Modifiers",
                                 comment: "The arrow keypad's own Shift, Option and Command keys."))
        .accessibilityIdentifier("arrowKeypadModifiers")
    }

    /// A touch on a keypad modifier (on touch down), or a tap from
    /// VoiceOver, Voice Control or Switch Control: turns it on or off.
    private func toggleKeypadModifier(_ modifier: ControlModifier) {
        guard keypadModifiersAvailable, keypadModifiers.toggle(modifier) else { return }
        store.beginAutoHideActivity()
        haptics.play(.latch)
    }

    /// The tray's chord changed or the Mac told us what it supports.
    private func reconcileKeypadModifiers() {
        keypadModifiers.reconcile(available: keypadModifiersAvailable)
    }

    private func finishArrowButton(_ outcome: ArrowButtonGesture.Outcome) {
        switch outcome {
        case .toggleKeypad: toggleArrowKeypad()
        case .press(let direction): pressArrowOnce(direction)
        case .nothing: break
        }
        store.scheduleAutoHide(interactionIdle: interaction.phase == .idle)
    }

    private func toggleArrowKeypad() {
        store.setArrowKeypadOpen(!store.arrowKeypadOpen)
        haptics.play(.expandCollapse)
    }

    /// One whole press: a swipe on the collapsed button, or one of its named
    /// assistive actions. Carries the tray's chord, as before.
    private func pressArrowOnce(_ direction: ArrowKeyDirection) {
        guard store.preferences.allowInput else { return }
        apply(interaction.promotePressedModifier())
        receiver.sendKeyboardPress(usage: direction.usage, modifiers: arrowModifiers)
        haptics.play(.selection)
    }

    /// An assistive tap on a keypad key: one whole press with the keypad's
    /// own modifiers, never the tray's.
    private func pressKeypadArrowOnce(_ direction: ArrowKeyDirection) {
        guard store.preferences.allowInput else { return }
        let modifiers = keypadModifiers.keyDown(available: keypadModifiersAvailable)
        receiver.sendKeyboardPress(usage: direction.usage, modifiers: ArrowKeypadModifiers.wireNames(modifiers),
                                   exactModifiers: true)
        haptics.play(.selection)
    }

    /// The finger on the keypad is now over `direction`, or over no key.
    /// A key going down takes the keypad's modifiers as they are now; its
    /// repeats and its up keep them (`ArrowKeyHold`).
    private func arrowFinger(on direction: ArrowKeyDirection?) {
        guard direction == nil || store.preferences.allowInput else { return releaseArrowKey() }
        guard direction != arrowHold.held else { return }
        let modifiers = direction == nil ? [] : keypadModifiers.keyDown(available: keypadModifiersAvailable)
        let events = arrowHold.move(to: direction, now: CACurrentMediaTime(), modifiers: modifiers)
        guard !events.isEmpty else { return }
        if let sent = events.lazy.compactMap({ event -> ArrowKeyPreview? in
            if case .down(let d, let m) = event { return .sent(d, m) } else { return nil }
        }).first {
            arrowPreviewLingerTask?.cancel()
            arrowPreviewLinger = sent
        }
        if events.contains(where: { if case .down = $0 { return true } else { return false } }) {
            store.beginAutoHideActivity()
            // One tick per key, never one per repeat.
            haptics.play(.selection)
        }
        sendArrowEvents(events)
        restartArrowRepeat()
    }

    /// Repeats come from here: the Mac never repeats a key on its own. Each
    /// wake also reads the gesture's live finger (`ArrowKeyHold.repeatStep`),
    /// so a touch cancelled before a render still lets the key up, without
    /// `onEnded` or an observed change.
    private func restartArrowRepeat() {
        arrowRepeatTask?.cancel()
        arrowRepeatTask = nil
        guard arrowHold.isHolding else { return }
        arrowRepeatTask = Task { @MainActor in
            while !Task.isCancelled, let due = arrowHold.nextRepeatAt {
                let wait = due - CACurrentMediaTime()
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard !Task.isCancelled else { return }
                guard let event = arrowHold.repeatStep(now: CACurrentMediaTime(), fingerDown: keypadFinger != nil,
                                                       inputAllowed: store.preferences.allowInput) else { continue }
                if case .up = event {
                    arrowRepeatTask = nil
                    return finishArrowRelease(event)
                }
                sendArrowEvents([event])
            }
        }
    }

    /// Lift, cancel or any reset: the held key goes up, exactly once.
    private func releaseArrowKey() {
        arrowRepeatTask?.cancel()
        arrowRepeatTask = nil
        finishArrowRelease(arrowHold.release())
    }

    /// Sends the key up `ArrowKeyHold` gave (nil: nothing was held) and lets
    /// the preview linger.
    private func finishArrowRelease(_ up: ArrowKeyEvent?) {
        if let event = up {
            sendArrowEvents([event])
            arrowPreviewLingerTask?.cancel()
            arrowPreviewLingerTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(ArrowKeyPreview.linger))
                guard !Task.isCancelled else { return }
                arrowPreviewLinger = nil
            }
        }
        heldArrowLayout = nil
    }

    /// A held key goes up and the keypad's own modifiers clear. Nothing of
    /// theirs is held on the Mac (they ride on each key), so nothing else
    /// needs releasing.
    private func resetArrowKeypad() {
        releaseArrowKey()
        keypadModifiers.clear()
        arrowPreviewLingerTask?.cancel()
        arrowPreviewLinger = nil
    }

    private func closeArrowKeys() {
        resetArrowKeypad()
        store.setArrowKeypadOpen(false)
    }

    /// Key down and repeats need input to reach the Mac; a key up is never
    /// held back. Each carries the keypad modifiers its key went down with,
    /// marked exact so the Mac doesn't add the tray's.
    private func sendArrowEvents(_ events: [ArrowKeyEvent]) {
        for event in events {
            switch event {
            case .down(let direction, let modifiers):
                guard store.preferences.allowInput else { continue }
                receiver.sendKeyboardDown(usage: direction.usage, modifiers: ArrowKeypadModifiers.wireNames(modifiers),
                                          isRepeat: false, exactModifiers: true)
            case .repeat(let direction, let modifiers):
                guard store.preferences.allowInput else { continue }
                receiver.sendKeyboardDown(usage: direction.usage, modifiers: ArrowKeypadModifiers.wireNames(modifiers),
                                          isRepeat: true, exactModifiers: true)
            case .up(let direction, let modifiers):
                receiver.sendKeyboardUp(usage: direction.usage, modifiers: ArrowKeypadModifiers.wireNames(modifiers),
                                        exactModifiers: true)
            }
        }
    }

    // MARK: Settings hold → Session Actions

    /// A transparent layer exactly on the drawn Settings control, above
    /// `controlGesture`: a tap still opens Settings; a touch and hold plays a
    /// haptic and opens Session Actions, which ReceiverScreen draws over
    /// everything. VoiceOver and Voice Control get a named action on the chip
    /// instead (`sessionActionsAccessibility`).
    @ViewBuilder
    private func settingsHoldTarget(reachable: Bool) -> some View {
        if ReceiverSessionActionsPolicy.holdOpens(available: onSessionActions != nil,
                                                  paletteOpen: interaction.paletteChord != nil,
                                                  settingsControlVisible: reachable),
           let frame = frames["tray:\(ControlTrayItem.settings.rawValue)"],
           frame.width > 0, frame.height > 0 {
            Color.clear
                .frame(width: frame.width, height: frame.height)
                .contentShape(Rectangle())
                // The hold wins once it reaches its duration (while the finger is
                // still down); lifting earlier is an ordinary tap on Settings.
                .gesture(LongPressGesture(minimumDuration: ReceiverHoldGestures.sessionActions)
                    .onEnded { _ in openSessionActions() }
                    .exclusively(before: TapGesture().onEnded {
                        store.beginAutoHideActivity()
                        perform(.settings)
                        store.scheduleAutoHide(interactionIdle: interaction.phase == .idle)
                    }))
                .position(x: frame.midX, y: frame.midY)
                // No accessibility modifier: a plain clear view adds nothing to the tree, like the
                // control gesture layer under it. `.accessibilityHidden(true)` made a hidden node over
                // the gear that accessibility hit tests found first, so the gear read as covered.
        }
    }

    private func openSessionActions() {
        guard let onSessionActions else { return }
        haptics.play(.sessionActions)
        onSessionActions()
    }

    private func perform(_ item: ControlTrayItem) {
        switch item {
        case .escape:
            receiver.sendKeyboardPress(usage: 41)
            haptics.play(.confirmation)
        case .tab:
            receiver.sendKeyboardPress(usage: 43)
            haptics.play(.confirmation)
        case .dock:
            receiver.sendKeyboardPress(usage: 7,
                                       modifiers: [ControlModifier.option.rawValue,
                                                   ControlModifier.command.rawValue])
            haptics.play(.confirmation)
        case .keyboard:
            keyboardActive.toggle()
            haptics.play(.selection)
        case .settings:
            apply(interaction.resetAll())
            showSettings = true
            haptics.play(.settings)
        default: break
        }
    }

    /// What a tap on a Main control does, for VoiceOver, Voice Control and
    /// Switch Control. The chips are only drawn; taps reach them through
    /// `controlGesture`'s hit-testing, which those technologies don't use.
    /// A modifier latches, exactly like a quick tap.
    fileprivate func activateForAccessibility(_ item: ControlTrayItem) {
        store.beginAutoHideActivity()
        if let modifier = item.modifier {
            apply(interaction.tap(modifier))
        } else {
            perform(item)
        }
        store.scheduleAutoHide(interactionIdle: interaction.phase == .idle)
    }

    private func apply(_ effects: [ControlInteractionEffect]) {
        for effect in effects {
            switch effect {
            case .modifierDown(let modifier): receiver.sendModifier(modifier, down: true)
            case .modifierUp(let modifier): receiver.sendModifier(modifier, down: false)
            case .execute(let item):
                if case .keyboardShortcut(let shortcut) = item.action, shortcut.additionalUsages.isEmpty {
                    receiver.sendKeyboardPress(usage: shortcut.usage,
                                               modifiers: shortcut.modifiers.modifiers.map(\.rawValue))
                } else {
                    // User-made palette actions: chords, sequences, system
                    // actions — the same runner as one-tap buttons.
                    OneTapActionRunner.run(item.action, receiver: receiver,
                                           inputAllowed: { store.preferences.allowInput })
                }
            case .haptic(let event): haptics.play(event)
            }
        }
    }
}

// MARK: - Keyboard accessory bar

extension ReceiverControlOverlay {
    /// The tray items the bar's gesture can start on — see `KeyboardBarItem`.
    fileprivate var keyboardBarTrayItems: [ControlTrayItem] {
        keyboardBarItems.compactMap { item in
            switch item {
            case .modifier(let modifier): return ControlTrayItem.item(for: modifier)
            case .escape: return .escape
            case .tab: return .tab
            // Not a tray item; `controlGesture` tracks it by its frame.
            case .returnKey: return nil
            // Its own button, drawn above the bar's gesture layer.
            case .arrowKeys: return nil
            case .dismissKeyboard: return .keyboard
            }
        }
    }

    private var keyboardBarItems: [KeyboardBarItem] {
        KeyboardBarItem.defaultItems.filter { item in
            if case .modifier = item { return capabilityAllows(.command) }
            if item == .arrowKeys { return arrowKeysShown }
            return true
        }
    }

    /// While the software keyboard is up, a flat bar right above it holds
    /// only keyboard companions — modifiers, Escape, Tab, and a dismiss
    /// key — instead of the whole receiver UI squeezed into what's left.
    /// Modifiers here are the same chord as everywhere else: latch ⌘, type
    /// C, and the Mac gets ⌘C. The normal controls return, unchanged, when
    /// the keyboard closes.
    @ViewBuilder
    var keyboardBarBody: some View {
        let keyboardTop = (keyboardVisibleRect?.maxY ?? containerSize.height) + surfaceOrigin.y
        let items = keyboardBarItems
        let gap = KeyboardBarItem.gap(count: items.count)
        let padding: CGFloat = 6
        let preferredItem: CGFloat = store.isPad ? (PadControlMetrics.baseItem * CGFloat(PadControlScale.clamped(store.preferences.padControlScale))).rounded() : 38
        // Eight keys need a little more than a 375pt iPhone offers at 38pt.
        let fitted = ControlTrayGeometry.fittedChipDiameter(count: items.count, length: containerSize.width,
                                                            preferred: preferredItem, gap: gap, slack: padding * 2)
        let divisions = ControlReservedRegion.frames(of: .division, in: reservedRegions)
        let modifierCount = items.filter { if case .modifier = $0 { return true } else { return false } }.count
        // On a fold (iPhone Duo) the bar splits like the keyboard below it in
        // book pose and sits above the hinge in laptop pose. Without one this
        // is the plain centred bar.
        let layout = ControlFoldGeometry.keyboardBar(
            count: items.count, leadingCount: modifierCount > 0 ? modifierCount : items.count / 2,
            item: fitted, gap: gap, padding: padding, container: CGRect(origin: .zero, size: containerSize),
            keyboardTop: keyboardTop, divisions: divisions)
        let bars = layout.bars
        let cells = layout.cells
        let item = layout.item
        let paletteArea = layout.paletteArea
        let barsTop = bars.map(\.minY).min() ?? keyboardTop
        let paletteChord = interaction.paletteChord
        let actions = paletteChord.map(profile.actions(for:)) ?? []
        let key = item * 0.92
        let perRow = max(1, Int((paletteArea.width - 32 + gap) / (key + gap)))
        let rows = Int(ceil(Double(max(actions.count, 1)) / Double(perRow)))
        let columns = min(max(actions.count, 1), perRow)
        let paletteSize = CGSize(width: CGFloat(columns) * key + CGFloat(columns - 1) * gap + padding * 2,
                                 height: CGFloat(rows) * key + CGFloat(rows - 1) * gap + padding * 2)
        // The palette opens over the half that holds the modifiers.
        let paletteFrame = CGRect(x: paletteArea.midX - paletteSize.width / 2,
                                  y: barsTop - 10 - paletteSize.height,
                                  width: paletteSize.width, height: paletteSize.height)
        let keys: [(action: ShortcutItem, frame: CGRect)] = actions.enumerated().map { index, action in
            let row = index / perRow
            let column = index % perRow
            return (action, CGRect(x: paletteFrame.minX + padding + CGFloat(column) * (key + gap),
                                   y: paletteFrame.minY + padding + CGFloat(row) * (key + gap), width: key, height: key))
        }
        // Arrow keys (#179): the bar item is its own button, above the bar's
        // gesture layer; the keypad and its ⇧ ⌥ ⌘ open above it or beside
        // the bar. On a fold they stay on the arrow key's own half.
        let barArrows: (computed: ArrowKeysLayout, shown: ArrowKeysLayout)? = items.firstIndex(of: .arrowKeys).map { arrowIndex in
            let cell = cells[arrowIndex]
            let centre = CGPoint(x: cell.midX, y: cell.midY)
            let arrowBar = bars.first { $0.contains(centre) } ?? bars[0]
            let safe = safeInsets.safeRect(in: containerSize)
            let piece = ControlFoldGeometry.pieces(of: safe, divisions: divisions).first { $0.contains(centre) } ?? safe
            let computed = store.arrowKeypadOpen
                ? ControlTrayGeometry.keyboardBarArrowKeysLayout(
                    safe: piece, bar: arrowBar, item: cell, key: Metrics.arrowKey, gap: Metrics.arrowGap,
                    palette: paletteChord == nil ? nil : paletteFrame)
                : ArrowKeysLayout(toggle: cell, keypad: nil)
            return (computed, heldArrowLayout ?? computed)
        }
        // Everything this presentation draws over the picture, for Stage Peek
        // and the video-off surface: the bar, and the keypad while it is open.
        let occupied = bars + (barArrows?.shown.occupied ?? [])
        ZStack(alignment: .topLeading) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, bar in
                ControlTray()
                    .frame(width: bar.width, height: bar.height)
                    .position(x: bar.midX, y: bar.midY)
                    .allowsHitTesting(false)
            }
            ForEach(Array(zip(items, cells)), id: \.0) { entry, cell in
                keyboardBarKey(entry, frame: cell)
            }
            if let paletteChord {
                if actions.isEmpty {
                    emptyPaletteLabel(paletteChord)
                        .position(x: paletteFrame.midX, y: paletteFrame.maxY - 18)
                } else {
                    ControlTray()
                        .frame(width: paletteFrame.width, height: paletteFrame.height)
                        .position(x: paletteFrame.midX, y: paletteFrame.midY)
                        .allowsHitTesting(false)
                    ForEach(keys, id: \.action.id) { key in
                        shortcutButton(key.action, portrait: true, diameter: key.frame.width)
                            .position(x: key.frame.midX, y: key.frame.midY)
                    }
                }
            }
            if let selected = selectedAction(in: actions) {
                shortcutHUD(selected)
                    .position(x: paletteArea.midX, y: max(safeInsets.top + 30, paletteFrame.minY - 26))
            }
            Color.clear
                .frame(width: containerSize.width, height: containerSize.height)
                .contentShape(ControlRegionShape(rects: bars + (paletteChord == nil ? [] : [paletteFrame])))
                .gesture(controlGesture())
            if let barArrows {
                let arrows = barArrows.shown
                arrowKeysButton(frame: arrows.toggle, onBar: true)
                arrowKeypadCluster(arrows, frozen: barArrows.computed)
            }
        }
        .coordinateSpace(name: "receiverControls")
        .frame(width: containerSize.width, height: containerSize.height, alignment: .topLeading)
        .animation(reduceMotion ? .easeInOut(duration: 0.12) : .snappy(duration: 0.2), value: store.arrowKeypadOpen)
        .onPreferenceChange(ControlFramePreference.self) { frames = $0 }
        .onAppear { onOccupiedFramesChange(occupied) }
        .onChange(of: occupied) { onOccupiedFramesChange($0) }
    }

    @ViewBuilder
    private func keyboardBarKey(_ entry: KeyboardBarItem, frame: CGRect) -> some View {
        switch entry {
        case .modifier(let modifier):
            let selected = interaction.latchedModifiers.contains(modifier)
                || interaction.temporaryModifiers.contains(modifier)
                || interaction.phase == .pressed(modifier)
            Text(modifier.symbol)
                .font(.system(size: frame.width * 0.46, weight: .semibold))
                .foregroundStyle(selected ? Color.black : Color.white)
                .frame(width: frame.width, height: frame.height)
                .background(frameReader("modifier:\(modifier.rawValue)"))
                .background(PadChip(selected: selected, onRail: true))
                .position(x: frame.midX, y: frame.midY)
                .accessibilityLabel(modifier.title)
                .accessibilityInputLabels(ControlTrayItem.item(for: modifier).spokenNames)
                .accessibilityValue(selected ? "On" : "Off")
                .trayButtonAccessibility { activateForAccessibility(ControlTrayItem.item(for: modifier)) }
        case .escape, .tab:
            let item: ControlTrayItem = entry == .escape ? .escape : .tab
            Text(item.displayLabel)
                .font(.system(size: frame.width * 0.3, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: frame.width, height: frame.height)
                .background(frameReader("tray:\(item.rawValue)"))
                .background(PadChip(selected: false, onRail: true))
                .position(x: frame.midX, y: frame.midY)
                .accessibilityLabel(item.title)
                .accessibilityInputLabels(item.spokenNames)
                .trayButtonAccessibility { activateForAccessibility(item) }
        case .dismissKeyboard:
            Image(systemName: "keyboard.chevron.compact.down")
                .font(.system(size: frame.width * 0.38, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: frame.width, height: frame.height)
                .background(frameReader("tray:\(ControlTrayItem.keyboard.rawValue)"))
                .background(PadChip(selected: false, onRail: true))
                .position(x: frame.midX, y: frame.midY)
                .accessibilityLabel(Text("Hide Keyboard"))
                .trayButtonAccessibility { activateForAccessibility(.keyboard) }
        case .arrowKeys:
            // Drawn in `keyboardBarBody`, above the bar's gesture layer.
            EmptyView()
        case .returnKey:
            Image(systemName: "return")
                .font(.system(size: frame.width * 0.38, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: frame.width, height: frame.height)
                .background(frameReader("control:return"))
                .background(PadChip(selected: false, onRail: true))
                .position(x: frame.midX, y: frame.midY)
                .accessibilityLabel(Text("Return"))
                .trayButtonAccessibility { sendReturn() }
        }
    }
}

// MARK: - Rearrange Controls

extension ReceiverControlOverlay {
    /// What the Rearrange Controls sheet lists in one orientation: the trays
    /// as this overlay draws them there. On iPad only the Main rail's
    /// modifiers take the profile's order (`PadRailComposition`).
    fileprivate func rearrangeContent(landscape: Bool) -> ControlRearrangeContent {
        let trayShown = store.preferences.trayCanBeShown && !store.preferences.trayCollapsed
        var tray = trayShown ? profile.visibleTrayItems(landscape: landscape).filter(capabilityAllows) : []
        if store.isPad { tray = tray.filter { $0.modifier != nil } }
        let function = store.preferences.functionTrayCanBeShown
            ? store.activeFunctionTrayProfile.visibleGroups(landscape: landscape).flatMap { $0 } : []
        return ControlRearrangeContent(tray: tray, function: function)
    }

    fileprivate func rearrangeSheet() -> some View {
        ControlRearrangeSheet(store: store, haptics: haptics, landscapeNow: landscapeOrder,
                              content: { rearrangeContent(landscape: $0) },
                              onDone: {
                                  haptics.play(.confirmation)
                                  rearrangeSheetPresented = false
                              })
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
    }
}

// MARK: - iPad presentation (Strip / Overlay / Custom)

/// One placed iPad control, resolved for this layout pass.
private struct PadPlacedControl: Identifiable {
    let id: String
    let kind: CustomControlKind
    /// The control's circle.
    let frame: CGRect
    /// The circle plus its caption while Strip hints show.
    let cell: CGRect
}

extension ReceiverControlOverlay {
    private var padMetricsScale: Double { store.preferences.padControlScale }
    private var padCollapsed: Bool { store.preferences.trayCollapsed || !store.preferences.trayCanBeShown }

    /// Move View needs live video and Local View Navigation — the button
    /// never bypasses that policy.
    private var padShowsMoveView: Bool {
        !padCollapsed && LocalViewNavigationPolicy.showsMoveView(
            controlVisible: true, localNavigationAllowed: store.preferences.allowLocalViewNavigation,
            videoEnabled: receiver.videoEnabled, windowViewActive: store.windowViewActive)
    }

    @ViewBuilder
    var padBody: some View {
        let preferred = store.effectivePadLayout
        // A divided Duo window needs both sides of the canvas for the display and Trackpad.
        let hasDivision = reservedRegions.contains { $0.kind == .division }
        let mode: PadControlLayoutMode = hasDivision && preferred == .strip ? .overlay : preferred
        let container = CGRect(origin: .zero, size: containerSize)
        ZStack(alignment: .topLeading) {
            if mode == .custom, let layout = store.preferences.activeCustomLayout {
                customLayoutContent(layout, container: container)
            } else {
                edgeLayoutContent(mode: mode, container: container)
            }
            if store.moveViewActive {
                moveViewBanner
                    .position(x: containerSize.width / 2, y: safeInsets.top + 34)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .coordinateSpace(name: "receiverControls")
        .frame(width: containerSize.width, height: containerSize.height, alignment: .topLeading)
        .onPreferenceChange(ControlFramePreference.self) { frames = $0 }
        .animation(.snappy(duration: 0.22), value: store.moveViewActive)
    }

    // MARK: Strip / Overlay

    @ViewBuilder
    private func edgeLayoutContent(mode: PadControlLayoutMode, container: CGRect) -> some View {
        let strip = mode == .strip
        let hints = strip && store.preferences.padShowControlHints
        let metrics = PadControlMetrics(scale: padMetricsScale, showsHints: hints)
        let groups = functionGroups
        let showsCalculator = LocalCalculatorPolicy.showsButton(
            added: store.preferences.showsCalculatorButton, trayCollapsed: store.preferences.trayCollapsed,
            keyboardBarShown: false)
        let mainEdge = store.preferences.padMainEdge
        let functionEdge = store.preferences.padFunctionEdge
        // A fold (iPhone Duo) is skipped over by the rails, never crossed.
        let divisions = ControlReservedRegion.frames(of: .division, in: reservedRegions)
        let railPass: ([[CustomControlKind]], Bool, CGFloat?) -> PadEdgeLayout = { main, calculatorFirst, keyboardTop in
            PadEdgeGeometry.layout(container: container, safeInsets: safeInsets, reservesStrips: strip,
                                   mainEdge: mainEdge, functionEdge: functionEdge,
                                   mainGroupCounts: main.map(\.count),
                                   mainGroupAlignments: PadRailComposition.alignments(for: main),
                                   functionGroupCounts: (calculatorFirst ? [1] : []) + groups.map(\.count),
                                   metrics: metrics, keyboardTop: keyboardTop, divisions: divisions)
        }
        // The local calculator, once added, sits in the Main rail's end group
        // beside Settings (`PadRailComposition`), moving nothing else; if that
        // would take another lane, it leads the Function rail instead. With no
        // Main rail (the tray can't show) it is the Function edge's first
        // group of its own, so it still shows in View Only.
        // With no Main rail, the calculator floats in no rail, like the gear: beside the gear
        // first (its floating pass with one more end group before it, the gear keeping its
        // place), then the other end of that edge, then the opposite edge.
        let floatingPass: (ControlEdge, [Int], [PadGroupAlignment]) -> PadEdgeLayout = { edge, counts, alignments in
            PadEdgeGeometry.layout(
                container: container, safeInsets: safeInsets, reservesStrips: false,
                mainEdge: edge, functionEdge: functionEdge, mainGroupCounts: counts, mainGroupAlignments: alignments,
                functionGroupCounts: [], metrics: PadControlMetrics(scale: padMetricsScale), keyboardTop: nil,
                divisions: divisions)
        }
        let floatingCells: [CGRect] = padCollapsed && showsCalculator ? [
            floatingPass(mainEdge, [1, 1], [.end, .end]).mainCells.first,
            floatingPass(mainEdge, [1, 1], [.start, .end]).mainCells.first,
            floatingPass(mainEdge.opposite, [1], [.end]).mainCells.first,
            floatingPass(mainEdge.opposite, [1], [.start]).mainCells.first,
        ].compactMap { $0 } : []
        let gearCell: [CGRect] = padCollapsed && showsCalculator
            ? floatingPass(mainEdge, [1], [.end]).mainCells.prefix(1).map { $0.insetBy(dx: -4, dy: -4) } : []
        let placement = PadRailComposition.calculatorPlacement(main: padCollapsed ? [] : padMainGroups,
                                                               calculator: showsCalculator, floating: floatingCells,
                                                               keepClear: gearCell,
                                                               bounds: CGRect(x: container.minX + safeInsets.leading,
                                                                              y: container.minY + safeInsets.top,
                                                                              width: container.width - safeInsets.leading - safeInsets.trailing,
                                                                              height: container.height - safeInsets.top - safeInsets.bottom)) {
            railPass($0, $1, nil)
        }
        let mainGroups = placement.main
        let mainKinds = mainGroups.flatMap { $0 }
        let calculatorOnMain = placement.placement == .settingsGroup
        let calculatorOnFunction = placement.placement == .leadsFunction
        let pass: (CGFloat?) -> PadEdgeLayout = { railPass(mainGroups, calculatorOnFunction, $0) }
        let firstPass = pass(nil)
        let keyboardTop = keyboardVisibleRect.map { $0.maxY + firstPass.canvas.minY }
        let layout = keyboardTop == nil ? firstPass : pass(keyboardTop)
        let canvasPublication = PadCanvasPublication(canvas: layout.canvas, containerSize: containerSize)
        // Collapsed (or the tray can't show): only the gear, floating at the
        // Main edge, never a rail.
        let gearFrame: CGRect? = padCollapsed ? PadEdgeGeometry.layout(
            container: container, safeInsets: safeInsets, reservesStrips: false,
            mainEdge: mainEdge, functionEdge: functionEdge, mainGroupCounts: [1], mainGroupAlignments: [.end],
            functionGroupCounts: [],
            metrics: PadControlMetrics(scale: padMetricsScale), keyboardTop: keyboardTop,
            divisions: divisions).mainFrame : nil
        let mainControls: [PadPlacedControl] = zip(mainKinds, layout.mainCells).map { kind, cell in
            PadPlacedControl(id: padID(kind), kind: kind,
                             frame: PadEdgeGeometry.circleFrame(inCell: cell, metrics: metrics), cell: cell)
        }
        let besideGear: CGRect? = placement.placement.floatingCell.map {
            PadEdgeGeometry.circleFrame(inCell: $0, metrics: PadControlMetrics(scale: padMetricsScale))
        }
        let calculatorButton: CGRect? = calculatorOnMain
            ? mainControls.first { $0.kind == .calculator }?.frame
            : calculatorOnFunction
                ? layout.functionCells.first.map { PadEdgeGeometry.circleFrame(inCell: $0, metrics: metrics) }
                : besideGear
        let functionControls: [(item: ShortcutItem, frame: CGRect)] =
            zip(groups.flatMap { $0 }, layout.functionCells.dropFirst(calculatorOnFunction ? 1 : 0)).map { item, cell in
                (item, PadEdgeGeometry.circleFrame(inCell: cell, metrics: metrics))
            }
        let autoHiding = store.autoHidden
        let paletteChord = interaction.paletteChord
        let actions = paletteChord.map(profile.actions(for:)) ?? []
        let keySize = hints
            ? CGSize(width: 132 * metrics.scale, height: 36 * metrics.scale)
            : CGSize(width: metrics.item * 0.92, height: metrics.item * 0.92)
        let paletteBounds = Self.boundsAboveKeyboard(
            layout.canvas.insetBy(dx: PadControlMetrics.edgeMargin, dy: PadControlMetrics.edgeMargin),
            keyboardTop: keyboardTop)
        let wheel: WheelPaletteLayout? = store.preferences.padOverlayPaletteStyle == .wheel && !actions.isEmpty
            ? padWheelAnchor(mainControls: mainControls, gearFrame: gearFrame).flatMap {
                WheelPaletteGeometry.layout(count: actions.count, anchor: $0, keyDiameter: metrics.item * 0.92,
                                            spacing: metrics.gap, bounds: paletteBounds)
            } : nil
        let grid = PadEdgeGeometry.paletteGrid(count: actions.count, key: keySize, gap: metrics.gap,
                                               edge: mainEdge, available: paletteBounds.size)
        let paletteAnchor = PadEdgeGeometry.paletteAnchor(for: layout, mainEdge: mainEdge, functionEdge: functionEdge)
        let paletteFrame: CGRect? = paletteChord.flatMap { _ in
            (paletteAnchor ?? gearFrame).map {
                PadEdgeGeometry.paletteFrame(size: actions.isEmpty ? CGSize(width: 220, height: 36) : grid.size,
                                             anchor: $0, edge: mainEdge, bounds: paletteBounds, gap: metrics.gap * 2)
            }
        }
        let paletteKeys: [(action: ShortcutItem, frame: CGRect)] = wheel != nil ? [] : paletteFrame.map { frame in
            actions.enumerated().map { index, action in
                // Column-major along a vertical edge, row-major along a
                // horizontal one — so keys read outward from the rail.
                let row = mainEdge.stacksVertically ? index % grid.rows : index / grid.columns
                let column = mainEdge.stacksVertically ? index / grid.rows : index % grid.columns
                let origin = CGPoint(x: frame.minX + CGFloat(column) * (keySize.width + metrics.gap),
                                     y: frame.minY + CGFloat(row) * (keySize.height + metrics.gap))
                return (action, CGRect(origin: origin, size: keySize))
            }
        } ?? []
        // The roomy Arrow Keys control opens the existing keypad beyond the rail,
        // centred on the control.
        let arrowControl: CGRect? = mainControls.first { $0.kind == .arrowKeys }?.frame
        let arrowAnchor: CGRect? = arrowControl.flatMap { control in
            paletteAnchor.map { rail in
                mainEdge.stacksVertically
                    ? CGRect(x: rail.minX, y: control.minY, width: rail.width, height: control.height)
                    : CGRect(x: control.minX, y: rail.minY, width: control.width, height: rail.height)
            }
        }
        let arrowsShown: ArrowKeysLayout? = roomyArrowKeysLayout(anchor: arrowAnchor, edge: mainEdge,
                                                                 bounds: paletteBounds)
        let arrowFrames: [CGRect] = [arrowsShown?.keypad, arrowsShown?.modifiers].compactMap { $0 }
        // Overlay groups sit in compact floating trays; the Strip's solid
        // rail already holds its controls.
        let trays: [CGRect] = strip ? [] : (layout.mainSegments + layout.functionSegments)
            .map { PadEdgeGeometry.circleRun(of: $0, metrics: metrics).insetBy(dx: -Self.trayPadding, dy: -Self.trayPadding) }
        let railFrames: [CGRect] = layout.mainSegments.map(\.frame) + layout.functionSegments.map(\.frame)
        // Floating pieces outside the rails, as they take touches: the gear, the palette (or
        // its wheel), and the calculator's button beside the gear.
        let floatingFrames: [CGRect] = [gearFrame, paletteFrame, wheel.map { $0.frame.insetBy(dx: -8, dy: -8) },
                                        besideGear].compactMap { $0 }
        let occupied: [CGRect] = railFrames + floatingFrames + calculatorPanelFrames + calculatorStashFrames + arrowFrames
        // The touch region, built from typed pieces: as one `+`/`??` chain
        // inside the ZStack it exceeded Xcode 26's type-checking budget.
        let mainRegion: [CGRect] = autoHiding ? [] : mainControls.filter { !$0.kind.isOneTapAction && $0.kind != .calculator }
            .map { $0.frame.insetBy(dx: -4, dy: -4) }
        let gearRegion: [CGRect] = gearFrame.map { [$0.insetBy(dx: -4, dy: -4)] } ?? []
        let paletteRegion: [CGRect] = wheel.map { [$0.frame.insetBy(dx: -8, dy: -8)] } ?? paletteFrame.map { [$0] } ?? []

        ZStack(alignment: .topLeading) {
            ForEach(Array(layout.strips.enumerated()), id: \.offset) { _, strip in
                PadStripBackground(edge: strip.edge)
                    .frame(width: strip.frame.width, height: strip.frame.height)
                    .position(x: strip.frame.midX, y: strip.frame.midY)
            }
            ForEach(Array(trays.enumerated()), id: \.offset) { _, tray in
                ControlTray()
                    .frame(width: tray.width, height: tray.height)
                    .position(x: tray.midX, y: tray.midY)
                    .opacity(autoHiding ? 0 : 1)
                    .allowsHitTesting(false)
            }
            if let gearFrame {
                padControlChip(.tray(.settings), frame: gearFrame, onRail: false, hint: nil)
            }
            // Auto-hide takes the rail's chips out of the tree (fading, see the
            // container's `.animation(value: store.autoHidden)`), not only to
            // opacity 0: a mounted chip stays in the accessibility tree and
            // answers its hit tests even with `.accessibilityHidden`, so
            // VoiceOver and UI tests would still find invisible controls.
            if !autoHiding {
                // The calculator's button is drawn by `LocalCalculatorLayer`.
                ForEach(mainControls.filter { $0.kind != .calculator }) { control in
                    Group {
                        if case .function(let id) = control.kind, let item = functionItem(id) {
                            padFunctionChip(item, frame: control.frame, onRail: true,
                                            hint: hints ? item.title.lowercased() : nil)
                        } else {
                            padControlChip(control.kind, frame: control.frame, onRail: true,
                                           hint: hints ? padHint(control.kind) : nil)
                        }
                    }
                    .transition(.opacity)
                }
                ForEach(Array(functionControls.enumerated()), id: \.element.item.id) { _, control in
                    padFunctionChip(control.item, frame: control.frame, onRail: true,
                                    hint: hints ? control.item.title.lowercased() : nil)
                        .transition(.opacity)
                }
            }
            if let paletteChord, let wheel {
                WheelPaletteView(layout: wheel, actions: actions, selectedID: interaction.selectedActionID,
                                 centerLabel: paletteChord.symbols,
                                 onActivate: { apply(interaction.finish(with: $0)) })
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            } else if let paletteChord, let paletteFrame {
                if !actions.isEmpty {
                    ControlTray()
                        .frame(width: paletteFrame.width + Self.trayPadding * 2,
                               height: paletteFrame.height + Self.trayPadding * 2)
                        .position(x: paletteFrame.midX, y: paletteFrame.midY)
                        .allowsHitTesting(false)
                }
                padPalette(actions: actions, keys: paletteKeys, frame: paletteFrame, chord: paletteChord,
                           pills: hints)
            }
            if let selected = selectedAction(in: actions), let hudAnchor = wheel?.frame ?? paletteFrame {
                shortcutHUD(selected)
                    .position(x: hudAnchor.midX,
                              y: max(safeInsets.top + 30, hudAnchor.minY - 28))
                    .transition(.opacity.combined(with: .scale))
            }
            // One-tap Function actions (Show Desktop, Control Center) sit
            // outside this region and take their own taps.
            Color.clear
                .frame(width: containerSize.width, height: containerSize.height)
                .contentShape(ControlRegionShape(rects: mainRegion + gearRegion + paletteRegion))
                .gesture(controlGesture())
            roomyArrowKeypadViews(arrowsShown)
            // Overlay's rail gear fades with Auto-hide like the rest of the rail (a tap
            // there reaches the Mac and reveals it); the collapsed gear and the Strip never hide.
            settingsHoldTarget(reachable: padCollapsed || !autoHiding)
            LocalCalculatorLayer(
                model: store.calculator, containerSize: containerSize, buttonFrame: calculatorButton,
                // Floating beside the gear (no rail): no caption, like the floating gear.
                buttonHint: hints && besideGear == nil
                    ? String(localized: "calculator", comment: "Strip control hint.") : nil,
                panelBounds: Self.boundsAboveKeyboard(
                    layout.canvas.intersection(safeInsets.safeRect(in: containerSize))
                        .insetBy(dx: PadControlMetrics.edgeMargin, dy: PadControlMetrics.edgeMargin),
                    keyboardTop: keyboardTop),
                // Cut at the picture's edge, never over the rail.
                dragClip: layout.canvas,
                obstacles: layout.mainSegments.map(\.frame) + layout.functionSegments.map(\.frame)
                    + ControlTrayGeometry.reservedObstacles(reservedRegions, avoidNotch: store.preferences.avoidNotch),
                stashObstacles: floatingFrames + arrowFrames + (calculatorButton.map { [$0] } ?? []),
                autoHiding: autoHiding, haptics: haptics) { PadChip(selected: $0, onRail: true) }
        }
        .onAppear {
            onCanvasChange(canvasPublication)
            onOccupiedFramesChange(occupied)
        }
        .onChange(of: canvasPublication) { onCanvasChange($0) }
        .onChange(of: occupied) { onOccupiedFramesChange($0) }
    }

    static var trayPadding: CGFloat { 6 }

    /// Where the open keypad goes for the roomy Arrow Keys control at
    /// `anchor`: beyond the control toward the middle, inside `bounds` and
    /// clear of any fold. `nil` while it is closed or the control isn't
    /// placed. While a finger is down the pass that opened it is kept
    /// (`heldArrowLayout`), so nothing moves under the finger.
    private func roomyArrowKeysLayout(anchor: CGRect?, edge: ControlEdge, bounds: CGRect,
                                      obstacles: [CGRect] = []) -> ArrowKeysLayout? {
        guard store.arrowKeypadOpen, arrowKeysShown, let anchor else { return nil }
        let computed = PadEdgeGeometry.arrowKeypadLayout(
            anchor: anchor, edge: edge, bounds: bounds, key: Metrics.arrowKey, gap: Metrics.arrowGap,
            obstacles: obstacles, divisions: ControlReservedRegion.frames(of: .division, in: reservedRegions))
        return heldArrowLayout ?? computed
    }

    /// The keypad and its ⇧ ⌥ ⌘ strip, drawn above the controls' gesture layer.
    @ViewBuilder
    private func roomyArrowKeypadViews(_ arrows: ArrowKeysLayout?) -> some View {
        if let arrows {
            if let keypad = arrows.keypad {
                arrowKeypad(frame: keypad, frozen: arrows, key: Metrics.arrowKey)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity))
            }
            if let strip = arrows.modifiers, let placement = arrows.modifierPlacement {
                arrowKeypadModifierStrip(frame: strip, placement: placement, key: Metrics.arrowKey)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity))
            }
        }
    }

    /// Chord palettes and previews stay above the software keyboard.
    static func boundsAboveKeyboard(_ bounds: CGRect, keyboardTop: CGFloat?) -> CGRect {
        guard let keyboardTop, keyboardTop.isFinite, keyboardTop < bounds.maxY else { return bounds }
        let limit = keyboardTop - PadControlMetrics.edgeMargin
        return CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: max(0, limit - bounds.minY))
    }

    /// The Wheel opens around the modifier that opened it.
    private func padWheelAnchor(mainControls: [PadPlacedControl], gearFrame: CGRect?) -> CGRect? {
        let modifier = paletteAnchor.flatMap { anchor in interaction.activeChord.contains(anchor) ? anchor : nil }
            ?? ControlModifier.allCases.first(where: interaction.activeChord.contains)
        return mainControls.first { $0.kind.modifier == modifier && modifier != nil }?.frame
            ?? mainControls.first { $0.kind.modifier != nil }?.frame ?? gearFrame
    }

    /// The Strip/Overlay Main rail — see `PadRailComposition`: system
    /// actions, then modifiers and keys, then Move View and Settings.
    private var padMainGroups: [[CustomControlKind]] {
        let modifiers = profile.visibleTrayItems(landscape: landscapeOrder).compactMap(\.modifier)
            .filter { _ in capabilityAllows(.command) }
        return PadRailComposition.mainGroups(
            visibility: store.preferences.padStandardControls,
            availability: .init(modifiers: modifiers,
                                keyboardAvailable: capabilityAllows(.keyboard),
                                moveViewAvailable: padShowsMoveView,
                                arrowKeysAvailable: arrowKeysShown),
            calculator: LocalCalculatorPolicy.showsButton(
                added: store.preferences.showsCalculatorButton, trayCollapsed: store.preferences.trayCollapsed,
                keyboardBarShown: false))
    }

    /// Any Function Tray item by id, visible in the tray or not.
    private func functionItem(_ id: String) -> ShortcutItem? {
        store.activeFunctionTrayProfile.allItems.first { $0.id == id }
    }

    // MARK: Custom

    @ViewBuilder
    private func customLayoutContent(_ layout: CustomControlLayout, container: CGRect) -> some View {
        let portrait = containerSize.height > containerSize.width
        let arrangement = customArrangementWithSettings(layout.arrangement(portrait: portrait))
        // Custom controls float over a full-container canvas. Republish it
        // whenever the container changes: a rotation keeps this view's
        // identity, so `onAppear` alone left the previous orientation's
        // canvas in place (issue #129).
        let canvasPublication = PadCanvasPublication(canvas: container, containerSize: containerSize)
        let metrics = PadControlMetrics(scale: padMetricsScale)
        // With the software keyboard up, the whole layout compresses into the
        // space above it, so every control stays reachable, then returns.
        let keyboardTop = keyboardVisibleRect?.maxY
        let area = CustomLayoutGeometry.layoutArea(
            container: Self.boundsAboveKeyboard(container, keyboardTop: keyboardTop.map { $0 + PadControlMetrics.edgeMargin }),
            safeInsets: keyboardTop == nil ? safeInsets
                : ControlSafeInsets(top: safeInsets.top, leading: safeInsets.leading, bottom: 0,
                                    trailing: safeInsets.trailing))
        // A fold (iPhone Duo) never cuts a control: one that would straddle it
        // moves into the piece holding most of it.
        let allFrames = CustomLayoutGeometry.frames(
            for: arrangement, in: area, baseDiameter: metrics.item,
            divisions: ControlReservedRegion.frames(of: .division, in: reservedRegions))
        let functionItems = store.preferences.functionTrayProfile(
            for: layout.functionProfile ?? store.preferences.activeFunctionTrayProfile).allItems
        let item: (String) -> ShortcutItem? = { id in functionItems.first { $0.id == id } }
        let controlsPlaced: [PadPlacedControl] = customPlacements(arrangement).compactMap { placement in
            allFrames[placement.id].map { PadPlacedControl(id: placement.id, kind: placement.kind, frame: $0, cell: $0) }
        }
        let autoHiding = store.autoHidden
        let paletteChord = interaction.paletteChord
        let actions = paletteChord.map(profile.actions(for:)) ?? []
        let keyDiameter = CustomLayoutGeometry.paletteKeyDiameter(baseDiameter: metrics.item)
        let anchorModifier = paletteAnchor.flatMap { arrangement.placement(for: $0) != nil ? $0 : nil }
            ?? ControlModifier.allCases.first { interaction.activeChord.contains($0)
                && arrangement.placement(for: $0) != nil }
        let anchorControl = anchorModifier.flatMap { modifier in
            controlsPlaced.first { $0.kind.modifier == modifier }
        }
        let anchorStyle = anchorControl.flatMap { control in
            arrangement.placements.first { $0.id == control.id }?.palette
        } ?? PalettePresentation()
        let wheel: WheelPaletteLayout? = anchorStyle.shape == .wheel && paletteChord != nil && !actions.isEmpty
            ? anchorControl.flatMap {
                WheelPaletteGeometry.layout(count: actions.count, anchor: $0.frame, keyDiameter: keyDiameter,
                                            spacing: metrics.gap, bounds: area)
            } : nil
        let paletteKeys: [(action: ShortcutItem, frame: CGRect)] = {
            guard paletteChord != nil, wheel == nil, let anchorControl else { return [] }
            let points = CustomLayoutGeometry.palettePoints(
                count: actions.count, anchorID: anchorControl.id, arrangement: arrangement,
                frames: allFrames, area: area, baseDiameter: metrics.item, spacing: metrics.gap)
            return zip(actions, points).map { action, point in
                (action, CGRect(x: point.x - keyDiameter / 2, y: point.y - keyDiameter / 2,
                                width: keyDiameter, height: keyDiameter))
            }
        }()
        let assistState = TwoHandAssist.state(
            enabled: layout.twoHandAssist && !padCollapsed && store.preferences.allowInput,
            interaction: interaction)
        let assistIdleItems = layout.assistActionIDs.compactMap(item)
        let assistCount: Int = {
            switch assistState {
            case .hidden: return 0
            case .idle: return store.preferences.functionTrayCanBeShown ? assistIdleItems.count : 0
            case .helper: return TwoHandAssist.helperModifiers.count
            }
        }()
        let assistPoints = TwoHandAssist.helperPoints(count: assistCount, arrangement: arrangement, frames: allFrames,
                                                      area: area, itemDiameter: metrics.item, spacing: metrics.gap)
        let assistFrames = assistPoints.map {
            CGRect(x: $0.x - metrics.item / 2, y: $0.y - metrics.item / 2, width: metrics.item, height: metrics.item)
        }
        let regionControls = controlsPlaced.filter { !$0.kind.isOneTapAction }
        // The roomy Arrow Keys control opens the existing keypad beside it, on
        // the side facing the middle of the screen and clear of the other controls.
        let arrowControl: CGRect? = controlsPlaced.first { $0.kind == .arrowKeys }?.frame
        let arrowEdge: ControlEdge = (arrowControl?.midX ?? 0) > containerSize.width / 2 ? .trailing : .leading
        let arrowObstacles: [CGRect] = controlsPlaced.filter { $0.kind != .arrowKeys }.map(\.frame) + assistFrames
        let arrowsShown: ArrowKeysLayout? = roomyArrowKeysLayout(anchor: arrowControl, edge: arrowEdge, bounds: area,
                                                                 obstacles: arrowObstacles)
        let arrowFrames: [CGRect] = [arrowsShown?.keypad, arrowsShown?.modifiers].compactMap { $0 }
        let placedFrames: [CGRect] = controlsPlaced.map(\.frame) + paletteKeys.map(\.frame) + assistFrames
        let occupied: [CGRect] = placedFrames + (wheel.map { [$0.frame] } ?? []) + calculatorPanelFrames
            + calculatorStashFrames + arrowFrames
        // Drawn by `LocalCalculatorLayer` (one, even if a shared layout
        // placed more).
        let calculatorButton = controlsPlaced.first { $0.kind == .calculator }?.frame

        ZStack(alignment: .topLeading) {
            ForEach(controlsPlaced) { control in
                Group {
                    switch control.kind {
                    case .function(let id):
                        if let item = item(id) {
                            padFunctionChip(item, frame: control.frame, onRail: false, hint: nil)
                        }
                    case .shortcut(let item):
                        padFunctionChip(item, frame: control.frame, onRail: false, hint: nil)
                    case .tray, .moveView, .arrowKeys:
                        padControlChip(control.kind, frame: control.frame, onRail: false, hint: nil)
                    case .calculator:
                        EmptyView()
                    }
                }
                .opacity(autoHiding && control.kind != .tray(.settings) ? 0 : 1)
                .allowsHitTesting(!autoHiding || control.kind == .tray(.settings))
            }
            if let paletteChord, let wheel {
                WheelPaletteView(layout: wheel, actions: actions, selectedID: interaction.selectedActionID,
                                 centerLabel: paletteChord.symbols,
                                 onActivate: { apply(interaction.finish(with: $0)) })
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            } else if let paletteChord {
                if paletteKeys.isEmpty, let anchorControl {
                    emptyPaletteLabel(paletteChord)
                        .position(x: anchorControl.frame.midX,
                                  y: anchorControl.frame.minY - metrics.item * 0.9)
                } else {
                    ForEach(paletteKeys, id: \.action.id) { key in
                        shortcutButton(key.action, portrait: portrait, diameter: key.frame.width)
                            .position(x: key.frame.midX, y: key.frame.midY)
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                }
            }
            twoHandAssistLayer(state: assistState, idleItems: assistIdleItems, frames: assistFrames)
                .opacity(autoHiding ? 0 : 1)
                .allowsHitTesting(!autoHiding)
            if let selected = selectedAction(in: actions) {
                shortcutHUD(selected)
                    .position(x: containerSize.width / 2, y: safeInsets.top + 44)
                    .transition(.opacity.combined(with: .scale))
            }
            Color.clear
                .frame(width: containerSize.width, height: containerSize.height)
                .contentShape(ControlRegionShape(
                    rects: regionControls.filter { !autoHiding || $0.kind == .tray(.settings) }
                        .map { $0.frame.insetBy(dx: -4, dy: -4) }
                        + paletteKeys.map { $0.frame.insetBy(dx: -3, dy: -3) }
                        + (wheel.map { [$0.frame.insetBy(dx: -8, dy: -8)] } ?? [])))
                .gesture(controlGesture())
            roomyArrowKeypadViews(arrowsShown)
            settingsHoldTarget(reachable: true)   // Custom keeps Settings through Auto-hide
            LocalCalculatorLayer(
                model: store.calculator, containerSize: containerSize, buttonFrame: calculatorButton,
                panelBounds: area.insetBy(dx: PadControlMetrics.edgeMargin, dy: PadControlMetrics.edgeMargin),
                dragClip: CGRect(origin: .zero, size: containerSize),
                obstacles: controlsPlaced.filter { $0.kind != .calculator }.map(\.frame)
                    + ControlTrayGeometry.reservedObstacles(reservedRegions, avoidNotch: store.preferences.avoidNotch),
                stashObstacles: (wheel.map { [$0.frame.insetBy(dx: -8, dy: -8)] } ?? [])
                    + paletteKeys.map { $0.frame.insetBy(dx: -3, dy: -3) } + assistFrames + arrowFrames
                    + (calculatorButton.map { [$0] } ?? []),
                autoHiding: autoHiding, haptics: haptics) { PadChip(selected: $0, onRail: false) }
        }
        .animation(.snappy(duration: 0.22), value: assistState)
        .onAppear {
            onCanvasChange(canvasPublication)
            onOccupiedFramesChange(occupied)
        }
        .onChange(of: canvasPublication) { onCanvasChange($0) }
        .onChange(of: occupied) { onOccupiedFramesChange($0) }
    }

    /// Settings is permanent chrome, so a layout without it still gets one
    /// in its corner.
    private func customArrangementWithSettings(_ arrangement: CustomControlArrangement) -> CustomControlArrangement {
        guard !arrangement.placements.contains(where: { $0.kind == .tray(.settings) }) else { return arrangement }
        var result = arrangement
        let corner = arrangement.corner.unitPoint
        result.placements.append(CustomControlPlacement(id: "settings", kind: .tray(.settings),
                                                        x: Double(corner.x), y: Double(corner.y), size: 0.9))
        return result
    }

    /// The placements to render: those whose control can act right now.
    private func customPlacements(_ arrangement: CustomControlArrangement) -> [CustomControlPlacement] {
        let allowed = Set(interactiveTrayItems)
        return arrangement.placements.filter { placement in
            switch placement.kind {
            case .tray(let item): return allowed.contains(item)
            case .function: return store.preferences.functionTrayCanBeShown && !padCollapsed
            case .shortcut: return store.preferences.trayCanBeShown && !padCollapsed
            case .moveView: return padShowsMoveView
            case .arrowKeys: return arrowKeysShown && !padCollapsed
            // Local: shown in View Only too, never sent to the Mac.
            case .calculator:
                return LocalCalculatorPolicy.showsButton(added: true, trayCollapsed: store.preferences.trayCollapsed,
                                                         keyboardBarShown: false)
            }
        }
    }

    /// The opposite side: idle Function actions, or — while a chord is in
    /// progress — helper modifiers projecting the same chord state.
    @ViewBuilder
    private func twoHandAssistLayer(state: TwoHandAssistState, idleItems: [ShortcutItem],
                                    frames: [CGRect]) -> some View {
        switch state {
        case .hidden:
            EmptyView()
        case .idle:
            ForEach(Array(zip(idleItems, frames)), id: \.0.id) { item, frame in
                padFunctionChip(item, frame: frame, onRail: false, hint: nil)
                    .transition(.opacity)
            }
        case .helper(let active):
            ForEach(Array(zip(TwoHandAssist.helperModifiers, frames)), id: \.0) { modifier, frame in
                let selected = active.contains(modifier)
                Text(modifier.symbol)
                    .font(.system(size: frame.width * 0.46, weight: .semibold))
                    .foregroundStyle(selected ? Color.black : Color.white)
                    .frame(width: frame.width, height: frame.height)
                    .background(PadChip(selected: selected, onRail: false))
                    .contentShape(Circle())
                    .onTapGesture {
                        apply(interaction.toggleAssistModifier(modifier))
                        store.beginAutoHideActivity()
                    }
                    .position(x: frame.midX, y: frame.midY)
                    .accessibilityLabel(modifier.title)
                    .accessibilityInputLabels(ControlTrayItem.item(for: modifier).spokenNames)
                    .accessibilityValue(selected ? "On" : "Off")
                    .trayButtonAccessibility {
                        apply(interaction.toggleAssistModifier(modifier))
                        store.beginAutoHideActivity()
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
            }
        }
    }

    // MARK: Pieces

    private func padID(_ kind: CustomControlKind) -> String {
        switch kind {
        case .tray(let item): return "tray-\(item.rawValue)"
        case .function(let id): return "function-\(id)"
        case .moveView: return "moveView"
        case .arrowKeys: return "arrowKeys"
        case .shortcut(let item): return "shortcut-\(item.id)"
        case .calculator: return "calculator"
        }
    }

    private func padHint(_ kind: CustomControlKind) -> String {
        switch kind {
        case .tray(let item):
            switch item {
            case .command: return String(localized: "command", comment: "Strip control hint under the ⌘ key.")
            case .option: return String(localized: "option", comment: "Strip control hint under the ⌥ key.")
            case .control: return String(localized: "control", comment: "Strip control hint under the ⌃ key.")
            case .shift: return String(localized: "shift", comment: "Strip control hint under the ⇧ key.")
            case .escape: return String(localized: "escape", comment: "Strip control hint.")
            case .tab: return String(localized: "tab", comment: "Strip control hint.")
            case .dock: return String(localized: "dock", comment: "Strip control hint.")
            case .keyboard: return String(localized: "keyboard", comment: "Strip control hint.")
            case .settings: return String(localized: "settings", comment: "Strip control hint.")
            }
        case .function(let id): return id
        case .shortcut(let item): return item.title.lowercased()
        case .moveView: return String(localized: "move view", comment: "Strip control hint.")
        case .arrowKeys: return String(localized: "arrows", comment: "Strip control hint.")
        case .calculator: return String(localized: "calculator", comment: "Strip control hint.")
        }
    }

    /// A Main control: modifier, tray action, or Move View. Taps are handled
    /// by `controlGesture` (via the frames reported here), exactly as on
    /// iPhone.
    @ViewBuilder
    private func padControlChip(_ kind: CustomControlKind, frame: CGRect, onRail: Bool, hint: String?) -> some View {
        let diameter = frame.width
        let selected: Bool = {
            switch kind {
            case .tray(let item):
                guard let modifier = item.modifier else { return false }
                return interaction.latchedModifiers.contains(modifier)
                    || interaction.temporaryModifiers.contains(modifier)
                    || interaction.phase == .pressed(modifier)
            case .moveView: return store.moveViewActive
            case .arrowKeys: return store.arrowKeypadOpen
            case .function, .shortcut, .calculator: return false
            }
        }()
        let frameID: String = {
            switch kind {
            case .tray(let item):
                return item.modifier.map { "modifier:\($0.rawValue)" } ?? "tray:\(item.rawValue)"
            case .moveView: return "control:moveView"
            case .arrowKeys: return "control:arrowKeys"
            case .function(let id): return "function:\(id)"
            case .shortcut(let item): return "shortcut:\(item.id)"
            case .calculator: return "control:calculator"
            }
        }()
        VStack(spacing: 2) {
            Group {
                switch kind {
                case .tray(let item) where item.modifier != nil:
                    Text(item.modifier?.symbol ?? "")
                        .font(.system(size: diameter * 0.46, weight: .semibold))
                case .tray(let item) where item == .escape || item == .tab:
                    Text(item.displayLabel).font(.system(size: diameter * 0.3, weight: .semibold))
                case .tray(let item):
                    Image(systemName: item.displayLabel).font(.system(size: diameter * 0.4, weight: .semibold))
                case .moveView:
                    Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                        .font(.system(size: diameter * 0.38, weight: .semibold))
                case .arrowKeys:
                    Image(systemName: "arrowkeys")
                        .font(.system(size: diameter * 0.4, weight: .semibold))
                case .function, .shortcut, .calculator:
                    EmptyView()
                }
            }
            .foregroundStyle(selected ? Color.black : Color.white)
            .frame(width: diameter, height: diameter)
            .background(frameReader(frameID))
            .background(PadChip(selected: selected, onRail: onRail))
            if let hint {
                Text(hint)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: diameter + PadControlMetrics.hintWidthAllowance,
                           height: PadControlMetrics.hintHeight)
            }
        }
        .position(x: frame.midX, y: frame.minY + (diameter + (hint == nil ? 0 : PadControlMetrics.hintHeight + 2)) / 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(padAccessibilityLabel(kind))
        .accessibilityInputLabels(padSpokenNames(kind))
        .accessibilityValue(padAccessibilityValue(kind, selected: selected))
        .trayButtonAccessibility {
            switch kind {
            case .tray(let item):
                activateForAccessibility(item)
            case .moveView:
                store.setMoveViewActive(!store.moveViewActive)
                haptics.play(.selection)
            case .arrowKeys:
                toggleArrowKeypad()
            case .function, .shortcut, .calculator:
                break
            }
        }
        .sessionActionsAccessibility(kind == .tray(.settings) && onSessionActions != nil ? { openSessionActions() } : nil)
    }

    private func padAccessibilityValue(_ kind: CustomControlKind, selected: Bool) -> LocalizedStringKey {
        if kind.modifier != nil || kind == .moveView { return selected ? "On" : "Off" }
        if kind == .arrowKeys { return selected ? "Shown" : "Hidden" }
        return ""
    }

    private func padSpokenNames(_ kind: CustomControlKind) -> [String] {
        if case .tray(let item) = kind { return item.spokenNames }
        return [padAccessibilityLabel(kind)]
    }

    private func padAccessibilityLabel(_ kind: CustomControlKind) -> String {
        switch kind {
        case .tray(let item): return item.title
        case .moveView: return String(localized: "Move View")
        case .arrowKeys: return String(localized: "Arrow Keys")
        case .function(let id): return id
        case .shortcut(let item): return item.title
        case .calculator: return String(localized: "Calculator", comment: "The local calculator's control and panel.")
        }
    }

    /// A Function control fires on tap, exactly like the iPhone tray.
    private func padFunctionChip(_ item: ShortcutItem, frame: CGRect, onRail: Bool, hint: String?) -> some View {
        let diameter = frame.width
        return VStack(spacing: 2) {
            ShortcutButtonFaceView(face: item.face, diameter: diameter)
            .foregroundStyle(.white)
            .frame(width: diameter, height: diameter)
            .background(PadChip(selected: false, onRail: onRail))
            .contentShape(Circle())
            .onTapGesture { performFunctionAction(item) }
            if let hint {
                Text(hint)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: diameter + PadControlMetrics.hintWidthAllowance,
                           height: PadControlMetrics.hintHeight)
            }
        }
        .position(x: frame.midX, y: frame.minY + (diameter + (hint == nil ? 0 : PadControlMetrics.hintHeight + 2)) / 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
        // `.ignore` drops the face's tap gesture from the element, so the
        // action has to be given to it directly.
        .trayButtonAccessibility { performFunctionAction(item) }
    }

    @ViewBuilder
    private func padPalette(actions: [ShortcutItem], keys: [(action: ShortcutItem, frame: CGRect)],
                            frame: CGRect, chord: ModifierChord, pills: Bool) -> some View {
        if actions.isEmpty {
            emptyPaletteLabel(chord)
                .position(x: frame.midX, y: frame.midY)
        } else {
            ForEach(keys, id: \.action.id) { key in
                Group {
                    if pills {
                        paletteHintKey(key.action, size: key.frame.size)
                    } else {
                        shortcutButton(key.action, portrait: true, diameter: key.frame.width)
                    }
                }
                .position(x: key.frame.midX, y: key.frame.midY)
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
    }

    /// Strip hint key: the key cap beside its action name ("C  Copy").
    private func paletteHintKey(_ action: ShortcutItem, size: CGSize) -> some View {
        let selected = interaction.selectedActionID == action.id
        return HStack(spacing: 8) {
            Text(action.displayKey)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(minWidth: 22)
            Text(action.title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .foregroundStyle(selected ? Color.black : Color.white)
        .frame(width: size.width, height: size.height)
        .background(frameReader("action:\(action.id)"))
        .background(Capsule().fill(selected ? Color.white.opacity(0.92) : Color.black.opacity(0.55)))
        .overlay(Capsule().strokeBorder(.white.opacity(selected ? 0.5 : 0.2), lineWidth: 0.75))
        .scaleEffect(selected ? 1.05 : 1)
        .animation(.snappy(duration: 0.14), value: selected)
        .accessibilityLabel(action.title)
        .trayButtonAccessibility { apply(interaction.finish(with: action)) }
    }

    private func emptyPaletteLabel(_ chord: ModifierChord) -> some View {
        Text("No shortcuts for \(chord.displayName)")
            .font(.caption)
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(Color.black.opacity(0.6)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
    }

    /// Move View is a mode, so it says so while it's on — with a way back.
    private var moveViewBanner: some View {
        HStack(spacing: 12) {
            Label("Move View", systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Divider().frame(height: 18)
            Button("Reset") {
                store.requestViewportReset()
                haptics.play(.reset)
            }
            Button("Done") {
                store.setMoveViewActive(false)
                haptics.play(.selection)
            }
            .fontWeight(.semibold)
        }
        .font(.subheadline)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
    }
}

/// The iPad control face, in the same restrained neutral language as the
/// trackpad surface: a quiet key inside a rail or tray, and a solid neutral
/// disc when floating on its own (Custom) — no glow, no halo.
struct PadChip: View {
    let selected: Bool
    let onRail: Bool

    var body: some View {
        // Liquid Glass: a floating disc is glass. A key on a rail stays quiet (the rail is the
        // surface) and a selected one stays solid white.
        if onRail || selected {
            classicFace
        } else {
            GlassBackground(shape: Circle(), tint: .black.opacity(0.35), interactive: true) { classicFace }
        }
    }

    private var classicFace: some View {
        Circle()
            .fill(selected ? Color.white.opacity(0.92)
                           : (onRail ? Color.white.opacity(0.12) : Color(white: 0.2).opacity(0.88)))
            .overlay(Circle().strokeBorder(.white.opacity(selected ? 0.5 : (onRail ? 0.08 : 0.16)),
                                           lineWidth: 0.75))
            .shadow(color: .black.opacity(onRail ? 0 : 0.22), radius: 3, y: 1)
    }
}

/// One of the arrow keypad's own modifiers (`ArrowKeypadModifiers`). A
/// capsule, so it never reads as one of the round tray modifiers, lit while
/// it applies to the arrows. Touching it applies it at once; the lift
/// toggles its latch unless an arrow went down meanwhile (a hold), and a
/// lift off the key or a touch the system took changes nothing.
private struct ArrowKeypadModifierKey: View {
    let modifier: ControlModifier
    let size: CGSize
    /// The touch area: the key plus half the gap to each neighbour, the
    /// same 46pt as an arrow key.
    let hitSize: CGSize
    /// A segment of the row's shared capsule: no background of its own
    /// while off; a lit capsule inside the row while on.
    let segmented: Bool
    let latched: Bool
    /// False on an older Mac while a tray modifier is on: dimmed, and its
    /// touches do nothing.
    let available: Bool
    let reduceMotion: Bool
    /// Runs once per touch, on touch down.
    let onToggle: () -> Void

    /// True from touch down until the touch ends or is cancelled. Only for
    /// the pressed look: the toggle itself already happened.
    @GestureState private var down = false

    var body: some View {
        let on = available && latched
        Text(modifier.symbol)
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(on ? Color.black : Color.white)
            .frame(width: size.width, height: size.height)
            .background {
                if segmented {
                    Capsule()
                        .fill(Color.white.opacity(on ? 0.9 : 0))
                        .padding(3)
                } else {
                    GlassBackground(shape: RoundedRectangle(cornerRadius: size.height * 0.3, style: .continuous),
                                    tint: on ? .white : .black.opacity(0.55)) {
                        RoundedRectangle(cornerRadius: size.height * 0.3, style: .continuous)
                            .fill(.ultraThinMaterial)
                            .opacity(on ? 0.95 : 0.45)
                            .overlay(RoundedRectangle(cornerRadius: size.height * 0.3, style: .continuous)
                                .fill(on ? Color.white.opacity(0.9) : Color.white.opacity(0.07)))
                            .overlay(RoundedRectangle(cornerRadius: size.height * 0.3, style: .continuous)
                                .strokeBorder(.white.opacity(on ? 0.7 : 0.28), lineWidth: on ? 1 : 0.5))
                            .shadow(color: .black.opacity(0.28), radius: 5, y: 1)
                    }
                }
            }
            // A small dot under the symbol while it's on, so the state reads
            // without relying on the fill alone (Differentiate Without Color,
            // Smart Invert).
            .overlay(alignment: .bottom) {
                if on {
                    Circle().fill(Color.black.opacity(0.75)).frame(width: 4, height: 4).padding(.bottom, 5)
                }
            }
            .scaleEffect(down && !reduceMotion ? 0.94 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.08), value: on)
            .opacity(available ? 1 : 0.38)
            .frame(width: hitSize.width, height: hitSize.height)
            .contentShape(Rectangle())
            // The toggle runs inside the gesture callback on the first touch
            // event, not after a render: no wait for lift, and a fast tap
            // can't slip between renders. `@GestureState` resets on end and
            // on a system cancel, so every touch toggles exactly once.
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .updating($down) { _, state, _ in
                    guard !state else { return }
                    state = true
                    onToggle()
                })
            // Unavailable keys still take their touches (the callback ignores
            // them), so a tap on a dimmed key never lands on the Mac.
            .accessibilityElement()
            .accessibilityLabel(Text("\(modifier.title) for Arrows",
                                     comment: "The arrow keypad's own modifier key, e.g. Shift for Arrows. It applies to the arrow keys only."))
            .accessibilityInputLabels([String(localized: "\(modifier.title) for Arrows",
                                              comment: "The arrow keypad's own modifier key, e.g. Shift for Arrows. It applies to the arrow keys only."),
                                       String(localized: "Arrow \(modifier.title)",
                                              comment: "Short spoken name for the arrow keypad's own modifier key, e.g. Arrow Shift.")])
            .accessibilityValue(available ? (on ? Text("On") : Text("Off"))
                                          : Text("Unavailable"))
            .accessibilityHint(available
                ? Text("Only the arrow keys use it.", comment: "Hint for the arrow keypad's own Shift, Option and Command.")
                : Text("Unavailable while a tray modifier is on. Update MeowDisplay on the Mac to use both.",
                       comment: "Hint for an arrow keypad modifier on a Mac too old to keep it apart from the tray's modifiers."))
            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { if available { onToggle() } }
            .accessibilityIdentifier("arrowKeypadModifier.\(modifier.rawValue)")
    }
}

/// A compact floating tray holding one Overlay control group (or a chord
/// palette): rounded, dark and translucent, with a hairline edge.
struct ControlTray: View {
    var body: some View {
        GeometryReader { proxy in
            let radius = min(proxy.size.width, proxy.size.height) / 2
            GlassBackground(shape: RoundedRectangle(cornerRadius: radius, style: .continuous),
                            tint: .black.opacity(0.32)) {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.black.opacity(0.32)))
                    .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75))
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
            }
            .environment(\.colorScheme, .dark)
        }
    }
}

// MARK: - Wheel palette

/// The Wheel on screen, for hit-testing its wedges in `controlGesture`.
struct WheelHitTarget: Equatable {
    var layout: WheelPaletteLayout
    var actionIDs: [String]
}

struct WheelHitPreference: PreferenceKey {
    static let defaultValue: WheelHitTarget? = nil
    static func reduce(value: inout WheelHitTarget?, nextValue: () -> WheelHitTarget?) {
        value = nextValue() ?? value
    }
}

/// A ring of wedge segments around a center disc showing the held chord —
/// the Wheel palette. Drawn in the overlay's coordinate space.
struct WheelPaletteView: View {
    let layout: WheelPaletteLayout
    let actions: [ShortcutItem]
    let selectedID: String?
    let centerLabel: String
    /// Fires a wedge for VoiceOver, Voice Control and Switch Control; touch
    /// selection goes through the overlay's gesture. `nil` in the editor.
    var onActivate: ((ShortcutItem) -> Void)?

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(zip(layout.segments.indices, actions)), id: \.1.id) { index, action in
                let segment = layout.segments[index]
                let selected = action.id == selectedID
                WheelWedge(center: layout.center, inner: layout.innerRadius, outer: layout.outerRadius,
                           start: segment.startAngle, end: segment.endAngle)
                    .fill(selected ? Color.white.opacity(0.92) : Color(white: 0.18).opacity(0.9))
                WheelWedge(center: layout.center, inner: layout.innerRadius, outer: layout.outerRadius,
                           start: segment.startAngle, end: segment.endAngle)
                    .stroke(selected ? Color.accentColor : Color.white.opacity(0.14), lineWidth: selected ? 2 : 0.75)
                ShortcutButtonFaceView(face: action.face, diameter: min(layout.outerRadius - layout.innerRadius, 52))
                    .foregroundStyle(selected ? Color.black : Color.white)
                    .frame(width: layout.outerRadius - layout.innerRadius,
                           height: layout.outerRadius - layout.innerRadius)
                    .scaleEffect(selected ? 1.12 : 1)
                    .position(segment.labelPoint)
                    .accessibilityLabel(action.title)
                    .accessibilityAddTraits(onActivate == nil ? [] : .isButton)
                    .accessibilityAction { onActivate?(action) }
            }
            Circle()
                .fill(Color(white: 0.12).opacity(0.92))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                .overlay(Text(centerLabel).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white))
                .frame(width: (layout.innerRadius - 4) * 2, height: (layout.innerRadius - 4) * 2)
                .position(layout.center)
                .accessibilityHidden(true)
        }
        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
        .allowsHitTesting(false)
        .preference(key: WheelHitPreference.self, value: WheelHitTarget(layout: layout, actionIDs: actions.map(\.id)))
    }
}

private struct WheelWedge: Shape {
    let center: CGPoint
    let inner: CGFloat
    let outer: CGFloat
    let start: CGFloat
    let end: CGFloat

    func path(in rect: CGRect) -> Path {
        // A hairline of air between wedges.
        let inset = min(0.04, (end - start) * 0.08)
        var path = Path()
        path.addArc(center: center, radius: outer, startAngle: .radians(start + inset),
                    endAngle: .radians(end - inset), clockwise: false)
        path.addArc(center: center, radius: inner, startAngle: .radians(end - inset),
                    endAngle: .radians(start + inset), clockwise: true)
        path.closeSubpath()
        return path
    }
}

/// The Strip rail: solid black, with a hairline where it meets the canvas.
private struct PadStripBackground: View {
    let edge: ControlEdge

    var body: some View {
        Rectangle()
            .fill(Color.black)
            .overlay(alignment: innerAlignment) {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(width: edge.stacksVertically ? 0.5 : nil, height: edge.stacksVertically ? nil : 0.5)
            }
    }

    private var innerAlignment: Alignment {
        switch edge {
        case .leading: return .trailing
        case .trailing: return .leading
        case .top: return .bottom
        case .bottom: return .top
        }
    }
}

private struct ControlRegionShape: Shape {
    var rects: [CGRect]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for region in rects where !region.isEmpty { path.addRect(region) }
        return path
    }
}

struct ControlProfileEditor: View {
    @ObservedObject var store: ReceiverControlStore
    let haptics: ReceiverHaptics

    var body: some View {
        List {
            Section("Control Tray") {
                ForEach(store.activeProfile.trayItems) { configuration in
                    Toggle(configuration.item.title, isOn: Binding(
                        get: { store.activeProfile.trayItems.first(where: { $0.item == configuration.item })?.isVisible ?? false },
                        set: { visible in
                            store.updateActiveProfile { profile in
                                if let index = profile.trayItems.firstIndex(where: { $0.item == configuration.item }) {
                                    profile.trayItems[index].isVisible = visible
                                }
                            }
                        }))
                }
                .onMove { source, destination in
                    store.updateActiveProfile { $0.moveTrayItems(from: source, to: destination) }
                }
            }

            Section("Shortcut Palettes") {
                ForEach(Self.supportedChords) { chord in
                    NavigationLink {
                        ChordPaletteEditor(store: store, chord: chord, haptics: haptics)
                    } label: {
                        LabeledContent(chord.displayName,
                                       value: "\(store.activeProfile.actions(for: chord).count)")
                    }
                }
            }
        }
        .navigationTitle("Edit \(store.preferences.activeControlProfile.title)")
        .toolbar { EditButton() }
    }

    static let supportedChords: [ModifierChord] = (1..<16).map { mask in
        ModifierChord(Set(ControlModifier.allCases.enumerated().compactMap { index, modifier in
            mask & (1 << index) == 0 ? nil : modifier
        }))
    }
}

/// The actions in one modifier chord's palette — the same data the Strip,
/// Overlay, Custom (every palette style, Wheel included) and the editor's
/// Preview all show. Add keyboard chords, sequences, Function actions or
/// system actions; remove, reorder, and change each one's face separately
/// from what it does.
struct ChordPaletteEditor: View {
    @ObservedObject var store: ReceiverControlStore
    let chord: ModifierChord
    let haptics: ReceiverHaptics
    @State private var editing: ShortcutEditorRequest?

    private var actions: [ShortcutItem] { store.activeProfile.actions(for: chord) }

    var body: some View {
        List {
            Section {
                ForEach(actions) { action in
                    Button {
                        editing = ShortcutEditorRequest(placementID: action.id, item: action)
                    } label: {
                        HStack(spacing: 12) {
                            ShortcutButtonFaceView(face: action.face, diameter: 30)
                                .foregroundStyle(.white)
                                .frame(width: 30, height: 30)
                                .background(Circle().fill(Color(white: 0.22)))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(action.title).foregroundStyle(.primary)
                                Text(action.keysDescription).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
                .onMove { source, destination in
                    store.updateActiveProfile { $0.moveActions(for: chord, from: source, to: destination) }
                }
                .onDelete { offsets in
                    store.updateActiveProfile { profile in
                        var actions = profile.actions(for: chord)
                        actions.remove(atOffsets: offsets)
                        profile.setActions(actions, for: chord)
                    }
                }
            } footer: {
                Text("Hold or latch \(chord.symbols) to show these. Tap one to change what it sends or how it looks; drag to reorder.")
            }
            Section {
                Button("Restore This Palette") {
                    let defaults = ControlProfile.canonical().actions(for: chord)
                    store.updateActiveProfile { $0.setActions(defaults, for: chord) }
                    haptics.play(.reset)
                }
            }
        }
        .navigationTitle(chord.displayName)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                addMenu
                EditButton()
            }
        }
        .sheet(item: $editing) { request in
            ShortcutButtonEditor(initial: request.item, defaultModifiers: chord.modifiers) { item in
                store.updateActiveProfile { profile in
                    var actions = profile.actions(for: chord)
                    if let index = actions.firstIndex(where: { $0.id == item.id }) {
                        actions[index] = item
                    } else {
                        actions.append(item)
                    }
                    profile.setActions(actions, for: chord)
                }
            }
        }
    }

    private var addMenu: some View {
        Menu {
            Button { editing = ShortcutEditorRequest(placementID: nil, item: nil) } label: {
                Label("Shortcut or Sequence…", systemImage: "keyboard")
            }
            Menu("Function Action") {
                ForEach(store.activeFunctionTrayProfile.allItems) { item in
                    Button(item.title) { append(copy(of: item)) }
                }
            }
            Menu("System Action") {
                ForEach(ReceiverGesture.oneTapActions, id: \.self) { gesture in
                    Button(gesture.title) {
                        append(ShortcutItem(id: UUID().uuidString, title: gesture.title, gesture: gesture,
                                            systemImage: "sparkles"))
                    }
                }
            }
        } label: {
            Label("Add Action", systemImage: "plus")
        }
    }

    /// Palette entries own their definition; a copied Function action is
    /// independent of the tray it came from.
    private func copy(of item: ShortcutItem) -> ShortcutItem {
        var copy = item
        copy.id = UUID().uuidString
        return copy
    }

    private func append(_ item: ShortcutItem) {
        store.updateActiveProfile { profile in
            profile.setActions(profile.actions(for: chord) + [item], for: chord)
        }
    }
}

/// Submenu listing the four App-mode command bindings (spec section D) —
/// hidden from the main Gestures section entirely unless Pinch/Zoom or
/// Rotation is currently set to App (see `SettingsView`'s conditional
/// `NavigationLink`).
struct AppGestureCommandsView: View {
    @ObservedObject var store: ReceiverControlStore
    @State private var confirmingReset = false

    var body: some View {
        List {
            Section {
                Text("Experimental")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.orange)
                Text("Some Mac apps use different shortcuts for zooming and rotating. Customize the commands MeowDisplay sends when App mode is selected.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section("Zoom") {
                commandRow(.zoomIn)
                commandRow(.zoomOut)
            }
            Section("Rotation") {
                commandRow(.rotateLeft)
                commandRow(.rotateRight)
            }
            Section {
                Button("Reset to Defaults", role: .destructive) {
                    confirmingReset = true
                }
            }
        }
        .navigationTitle("App Gesture Commands")
        .confirmationDialog("Reset App Gesture Commands to their defaults?",
                            isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Reset to Defaults", role: .destructive) {
                store.update { $0.resetAppGestureCommands() }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func commandRow(_ kind: AppGestureCommandKind) -> some View {
        NavigationLink {
            AppGestureCommandEditor(store: store, kind: kind)
        } label: {
            LabeledContent(kind.title,
                           value: appGestureCommandDisplayText(for: store.preferences.appGestureCommands.shortcut(for: kind)))
        }
    }
}

/// Editable, not recordable (spec section E): modifiers are toggles and the
/// key comes from a picker — there is no physical-shortcut recording on
/// iPhone.
struct AppGestureCommandEditor: View {
    @ObservedObject var store: ReceiverControlStore
    let kind: AppGestureCommandKind

    private var shortcut: KeyboardShortcut {
        store.preferences.appGestureCommands.shortcut(for: kind)
    }

    var body: some View {
        Form {
            Section("Modifiers") {
                ForEach(ControlModifier.allCases) { modifier in
                    Toggle(modifier.title, isOn: modifierBinding(modifier))
                }
            }
            Section("Key") {
                Picker("Key", selection: usageBinding) {
                    ForEach(appGestureCommandEditableKeys, id: \.1) { Text($0.0).tag($0.1) }
                }
            }
            Section("Preview") {
                Text(appGestureCommandDisplayText(for: shortcut))
                    .font(.title2.monospaced())
            }
        }
        .navigationTitle(kind.title)
    }

    private func update(_ transform: (inout KeyboardShortcut) -> Void) {
        store.update { preferences in
            var current = preferences.appGestureCommands.shortcut(for: kind)
            transform(&current)
            preferences.appGestureCommands.setShortcut(current, for: kind)
        }
    }

    private func modifierBinding(_ modifier: ControlModifier) -> Binding<Bool> {
        Binding(get: { shortcut.modifiers.contains(modifier) },
                set: { enabled in
                    update {
                        var values = $0.modifiers.modifiers
                        if enabled { values.insert(modifier) } else { values.remove(modifier) }
                        $0.modifiers = ModifierChord(values)
                    }
                })
    }

    private var usageBinding: Binding<Int> {
        Binding(get: { shortcut.usage }, set: { usage in update { $0.usage = usage } })
    }
}

/// A one-tap button's face: its SF Symbol, or its text, emoji or keys.
struct ShortcutButtonFaceView: View {
    let face: ShortcutButtonFace
    let diameter: CGFloat

    var body: some View {
        switch face {
        case .symbol(let name):
            Image(systemName: name).font(.system(size: diameter * 0.4, weight: .semibold))
        case .text(let text):
            Text(text)
                .font(.system(size: diameter * (text.count > 2 ? 0.28 : 0.36), weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, diameter * 0.08)
        }
    }
}

/// The real control source: the live session's state and wire.
extension StreamReceiver: ReceiverControlSource {
    var controlSessionPhase: ReceiverSessionPhase { session.phase }
}

extension ControlTrayItem {
    /// What Voice Control accepts for a tray key whose face is a glyph
    /// (⌘, esc, a symbol): the full name first, then the short spoken form.
    var spokenNames: [String] {
        switch self {
        case .command: return [title, String(localized: "Cmd", comment: "Spoken short name for the Command key.")]
        case .option: return [title, String(localized: "Alt", comment: "Spoken short name for the Option key.")]
        case .control: return [title, String(localized: "Ctrl", comment: "Spoken short name for the Control key.")]
        case .escape: return [title, String(localized: "Esc", comment: "Spoken short name for the Escape key.")]
        case .dock: return [title, String(localized: "Dock")]
        case .settings: return [title, String(localized: "Gear", comment: "Spoken name for the settings gear icon.")]
        case .shift, .tab, .keyboard: return [title]
        }
    }
}

private extension View {
    /// Marks a drawn control as a button and gives assistive technologies
    /// its tap action directly — see `activateForAccessibility`.
    func trayButtonAccessibility(_ action: @escaping () -> Void) -> some View {
        accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

private extension View {
    /// Session Actions as a named accessibility action on the Settings
    /// control, so it never depends on touch and hold.
    @ViewBuilder
    func sessionActionsAccessibility(_ open: (() -> Void)?) -> some View {
        if let open {
            accessibilityAction(named: Text("Session Actions",
                                            comment: "Accessibility action on the Settings control: opens Back to Home and Disconnect from Mac.")) { open() }
        } else {
            self
        }
    }
}

/// The iPhone Function Tray's chips: the same translucent circle, lit while
/// pressed so a tap is visible before it fires on lift.
private struct TrayChipButtonStyle: ButtonStyle {
    let faceDiameter: CGFloat
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .background(
                GlassBackground(shape: Circle(), tint: .black.opacity(configuration.isPressed ? 0.3 : 0.55)) {
                    Circle()
                        .fill(.ultraThinMaterial)
                        .opacity(0.45)
                        .overlay(Circle().fill(Color.white.opacity(configuration.isPressed ? 0.3 : 0.07)))
                        .overlay(Circle().strokeBorder(.white.opacity(0.28), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.28), radius: 5, y: 1)
                }
                .frame(width: faceDiameter, height: faceDiameter))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(.snappy(duration: 0.12), value: configuration.isPressed)
    }
}
