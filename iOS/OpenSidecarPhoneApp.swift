import SwiftUI
import AVFoundation
import UIKit
import Combine

/// "iPad" or "iPhone" — so UI copy names the device the user is holding.
@MainActor let deviceKind = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"

/// Repository — hosts the Mac app download and explains the two-app setup.
/// MeowDisplay does not yet have its own landing-page domain, so this points
/// at the GitHub repo rather than a hosted site.
let macAppURL = ProjectLinks.gitHub

@main
struct OpenSidecarPhoneApp: App {
    init() {
        #if DEBUG
        // QA only: `MEOW_WHATS_NEW_RESET=1` forgets which release's notes were read, so this launch
        // behaves like the first one after an update (the device must have been used before).
        if ProcessInfo.processInfo.environment["MEOW_WHATS_NEW_RESET"] == "1" {
            UserDefaults.standard.removeObject(forKey: WhatsNewStore.lastSeenKey)
        }
        #endif
        _ = WhatsNewLaunch.pending
        // Built-In Tailscale (ADR-003): starts only if the person left it on.
        IntegratedTailnet.launch(services: TailnetService.receiver, deviceName: UIDevice.current.name)
    }

    var body: some Scene {
        WindowGroup { root.modifier(ReceiverAppearanceModifier()) }
    }

    @ViewBuilder private var root: some View {
        #if DEBUG
        // Test fixtures and Duo's fold marker coexist; release path is unchanged.
        if UITestOverviewFixture.isEnabled {
            UITestOverviewFixtureHost()
        } else if UITestStagePeekFixture.isEnabled {
            UITestStagePeekFixtureHost()
        } else if UITestWhatsNewFixture.isEnabled {
            UITestWhatsNewFixtureHost()
        } else if let count = UITestTrackpadFixture.displayCount {
            UITestTrackpadFixture(displayCount: count)
        } else if ReceiverScreen.chromeFixtureLandscapeSide != nil {
            // Some simulator cover displays stay portrait when the device rotates.
            GeometryReader { window in
                ZStack {
                    Color.black
                    ReceiverScreen()
                        .frame(width: window.size.width, height: window.size.width * 0.7)
                }
                .frame(width: window.size.width, height: window.size.height)
            }
            .ignoresSafeArea()
        } else if ReceiverScreen.chromeFixtureRoomy {
            ReceiverScreen()
                .environment(\.horizontalSizeClass, .regular)
                .environment(\.verticalSizeClass, .regular)
        } else {
            ReceiverScreen().uiTestFoldBandMarker().uiTestTouchProbe().qaRouteProbe()
        }
        #else
        ReceiverScreen()
        #endif
    }
}

/// What's New for this launch (`WhatsNewCatalog`), decided once before any view appears, so
/// nothing in the launch (a first connection, closing onboarding) can make a fresh install look
/// like an update.
enum WhatsNewLaunch {
    static let pending: String? = {
        let defaults = UserDefaults.standard
        return WhatsNewStore(defaults: defaults).evaluate(
            marketingVersion: WhatsNewStore.bundleMarketingVersion,
            usedBefore: defaults.bool(forKey: "hasConnectedBefore") || defaults.bool(forKey: "onboardingDismissed"))
    }()
}

// MARK: - Shake to open settings

extension Notification.Name {
    static let deviceDidShake = Notification.Name("deviceDidShake")
}

extension UIWindow {
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake {
            NotificationCenter.default.post(name: .deviceDidShake, object: nil)
        }
        super.motionEnded(motion, with: event)
    }
}

// MARK: - Root screen

struct ReceiverScreen: View {
    @AppStorage(DesignExperience.defaultsKey) private var design = DesignExperience.classic.rawValue
    @AppStorage("journey.controlsIntroduced") private var controlsIntroduced = false
    @Environment(\.usesReceiverGlass) private var usesGlass
    @State private var showControlGuide = false
    @State private var guideViewOnly = false
    private var unified: Bool { design == DesignExperience.unified.rawValue }

    private var offerControls: Bool {
        unified && !controlsIntroduced && model.receiver.hasSessionPicture
            && route == .receiver && model.receiver.videoEnabled && model.receiver.session.allowsLiveInput
            && model.receiver.macLock == nil && !model.receiver.macDisplayAsleep
            && !model.receiver.macNeedsScreenRecording && !model.pictureInPicture.isShowingWindow
            && !sessionActions.isPresented && !showSettings && !keyboardActive && !whatsNewOnScreen
            && !whatsNewMustYield && !sessionPromptWaiting && !controlStore.rearrangingControls
            && !model.workspace.overviewOpen && !model.workspace.launchpadOpen
    }

    @StateObject private var model: ReceiverModel
    @StateObject private var versionGate = VersionGate()
    @StateObject private var controlStore: ReceiverControlStore
    @State private var scrollFeedback = TrackpadScrollFeedback()
    @State private var foregroundScrollRails = EdgeScrollRailLayer()
    #if DEBUG
    @State private var chromeFixturePointerButtons: [String] = []
    #endif
    @State private var trackpadPeekOpen = false
    @State private var showSettings = false
    @State private var showPairedToast = false
    @State private var showOnboarding = false
    /// What's New (`WhatsNewPresentation`): the release whose notes wait to be shown (after an
    /// update), and whether they are asked for.
    @State private var whatsNewPending: String?
    @State private var showWhatsNew = false
    /// The sheet appeared and hasn't finished going away (its onDismiss).
    @State private var whatsNewSheetVisible = false
    /// A pairing, an invitation or an update put them away: closed without counting as seen.
    @State private var whatsNewInterrupted = false
    /// This launch's first offer may cover a session that Auto-Connect started; after an
    /// interruption the notes wait for Home with no session.
    @State private var whatsNewMayCoverSession = true
    @State private var nagDismissed = false
    /// The one-time "Use less data" suggestion (#123).
    @State private var showDataSuggestion = false
    @State private var keyboardVisibleRect: CGRect?
    /// The picture's keyboard-adjusted rect in the video surface's
    /// coordinates while the on-screen keyboard moves it; see
    /// `workspacePicture(canvas:)`.
    @State private var keyboardPictureRect: CGRect?
    @State private var runtimeSafeInsets: ControlSafeInsets?
    // Physical notch side (see `PhysicalNotchSide`) derived from
    // `UIInterfaceOrientation`, not from comparing safe-area depths — a real
    // device can report equal leading/trailing insets despite a genuinely
    // single-sided physical notch (see that type's doc).
    @State private var physicalNotchSide: LandscapeTraySide?
    @State private var occupiedControlFrames: [CGRect] = []
    @State private var occupiedWorkspaceChrome: [CGRect] = []
    /// iPad: where the Mac canvas sits (a Strip rail reserves an edge).
    /// `nil` means the whole screen.
    @State private var padCanvas: PadCanvasPublication?
    /// The on-surface Request Control affordance — see `ReceiverInputPrompt`.
    @State private var inputPrompt = ReceiverInputPrompt()
    @State private var videoOffChoiceDismissed = false
    @State private var privacyNoticeDismissed = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @AppStorage("showAnalytics") private var showAnalytics = false
    @AppStorage("metalRenderer") private var metalRenderer = false
    // First-run onboarding (issue #49): explain the Mac app is required.
    // Shown until either the user dismisses it or the device connects once.
    @AppStorage("hasConnectedBefore") private var hasConnectedBefore = false
    @AppStorage("onboardingDismissed") private var onboardingDismissed = false
    // M4: the native keyboard responder is focused only while this is true.
    @State private var keyboardActive = false
    /// Which keyboard `keyboardActive` opened: the lock screen's (true) or the ordinary one. Fixed
    /// when it opens, so ownership never passes from one to the other while it stays open (the
    /// lock screen ending must not hand the ordinary keyboard a moment of focus).
    @State private var keyboardForLockScreen = false
    /// "Switch to Window view?" answered (either way) for this launch.
    @State private var windowPromptAnswered = false
    /// Mirror or Extend, whichever showed last: where "View Full Screen" returns from Window mode.
    @State private var lastDesktopMode: ReceiverDisplayMode = .mirror
    // M4: "Zoom While Typing" — default ON (see SettingsView).
    @AppStorage("zoomWhileTyping") private var zoomWhileTyping = true
    @AppStorage(ScreenAwakePolicy.preferenceKey) private var keepScreenAwake = ScreenAwakePolicy.defaultEnabled
    // Demo Mode (see DemoMode.swift): a sample session with its own
    // control store. Both are nil outside the demo.
    @State private var demo: DemoSession?
    @State private var demoControlStore: ReceiverControlStore?
    /// The keyboard was open when Home was chosen; Resume reopens it (#121).
    @State private var keyboardBeforeHome = false
    /// Touch and hold Settings: Back to Home or Disconnect, over the session.
    @State private var sessionActions = ReceiverSessionActionsState()
    /// The keyboard was open when Rearrange Controls began; Done reopens it.
    @State private var keyboardBeforeRearrange = false

    init() {
        #if DEBUG
        if Self.chromeFixtureEnabled {
            let defaults = Self.chromeFixtureDefaults
            _model = StateObject(wrappedValue: ReceiverModel(workspace: WorkspaceModel(defaults: defaults)))
            _controlStore = StateObject(wrappedValue: ReceiverControlStore(
                repository: ReceiverControlPreferencesRepository(defaults: defaults)))
            return
        }
        #endif
        _model = StateObject(wrappedValue: ReceiverModel())
        _controlStore = StateObject(wrappedValue: ReceiverControlStore())
    }

    private var haptics: ReceiverHaptics {
        ReceiverHaptics { controlStore.preferences.hapticsEnabled }
    }

    /// Banners slide in from an edge; with Reduce Motion they only fade.
    /// A centred prompt or hint moved wholly to one side of a fold (iPhone
    /// Duo) when it would straddle it; unchanged on every other device.
    /// `size` is the overlay's approximate size.
    private func clearOfFolds(_ centre: CGPoint, size: CGSize, container: CGSize,
                              regions: [ControlReservedRegion]) -> CGPoint {
        let divisions = ControlReservedRegion.frames(of: .division, in: regions)
        guard !divisions.isEmpty else { return centre }
        let frame = CGRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2,
                           width: size.width, height: size.height)
        let moved = ControlFoldGeometry.clearOfFolds(frame, in: CGRect(origin: .zero, size: container),
                                                     divisions: divisions)
        return CGPoint(x: moved.midX, y: moved.midY)
    }

    private func slideTransition(from edge: Edge) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }

    // Streaming = connected and the video format is known.
    private var isStreaming: Bool {
        model.receiver.connected && model.receiver.videoSize != .zero
    }

    /// Whether the receiver surface stays on screen. A temporary interruption
    /// (pause, recovery, a failed recovery awaiting a manual retry) keeps the
    /// user inside the same receiver session instead of flashing back to the
    /// idle/discovery screen between retries — the geometry the surface needs
    /// (`videoSize`) deliberately survives a disconnect.
    private var showsReceiverSurface: Bool {
        model.receiver.session.retainsReceiverSurface && model.receiver.videoSize != .zero
    }

    /// The keyboard's place for the controls and the Mac: what the surface reported, only while
    /// this keyboard is open and that surface is shown (`SoftwareKeyboardPresence`).
    private var shownKeyboardRect: CGRect? {
        SoftwareKeyboardPresence.visibleRect(reported: keyboardVisibleRect, keyboardActive: keyboardActive,
                                             surfaceShown: showsReceiverSurface)
    }

    private var route: ReceiverPresentationRoute {
        .resolve(demoActive: demo != nil, realSurfaceShown: showsReceiverSurface, presentation: model.presentation)
    }

    /// Auto-Lock is held off only while the Mac's picture is watched (ScreenAwakePolicy).
    private var screenAwakeInputs: ScreenAwakePolicy.Inputs {
        .init(enabled: keepScreenAwake, foreground: scenePhase == .active,
              watching: route.watchesMac && !showSettings, streaming: isStreaming)
    }

    /// Full-screen chrome rules apply to the demo surface as well, and to
    /// Home over a kept session: nothing under it changes geometry.
    private var fullScreenSurface: Bool { route != .idle }

    /// Back to Home — Keep Connected (#121). `fromCover`: from the asleep or locked cover, which may
    /// stand for a session that has had no picture yet (`SessionCoverPolicy`, #255).
    private func showHomeKeepingSession(fromCover: Bool = false) {
        keyboardBeforeHome = keyboardActive
        showSettings = false
        model.showHomeKeepingSession(fromCover: fromCover)
    }

    /// The session is what is on screen, so the asleep and locked covers belong over it, also
    /// before its first picture (a session admitted while the Mac sleeps or is locked, #255).
    private var coverSessionOnScreen: Bool {
        SessionCoverPolicy.sessionOnScreen(surfaceShown: route == .receiver, connected: model.receiver.connected,
                                           keptOnHome: model.presentation.keepsSessionOnHome, demoShown: route == .demo)
    }

    /// Back to Home on the asleep or locked cover (#255).
    private var coverHomeAvailable: Bool {
        SessionCoverPolicy.homeAvailable(connected: model.receiver.connected, sessionOnScreen: coverSessionOnScreen,
                                         presentation: model.presentation)
    }

    /// Back to Home from the locked or asleep cover. Nothing of the lock screen keeps playing
    /// behind Home: a shown one is hidden first (the asleep cover can sit on top of it).
    private func leaveCoverForHome() {
        keyboardActive = false
        if model.lockScreenFlow.isShowing { model.hideLockScreen() }
        showHomeKeepingSession(fromCover: true)
    }

    /// Offered in Settings ▸ Connections only while a real session is on screen.
    private var keepSessionOnHomeAction: (@MainActor () -> Void)? {
        guard route == .receiver else { return nil }
        return { showHomeKeepingSession() }
    }

    /// A connected session on screen: the Settings control's hold opens Session Actions.
    private var sessionActionsAvailable: Bool {
        !lockScreenShowing && ReceiverSessionActionsPolicy.available(sessionConnected: model.receiver.connected,
                                                                    sessionOnScreen: route == .receiver)
    }

    /// The Mac's own lock screen is up on this device and playing: only the picture and a small
    /// banner show. Until video is on, the locked cover stays (`MacLockedCoverPolicy`).
    private var lockScreenShowing: Bool {
        MacLockedCoverPolicy.showsLockScreen(notice: model.receiver.macLock, flow: model.lockScreenFlow,
                                             videoEnabled: model.receiver.videoEnabled,
                                        freshFrame: model.receiver.freshFrameSinceVideoReset)
    }

    /// The opaque locked cover is up, including through Show Lock Screen's switch to Full Desktop,
    /// and over the Mac's lock screen whenever the app isn't active (app switcher snapshot,
    /// Control Center, a call), so no picture of it (its password dots) is kept or shown there.
    private var macLockedCoverShowing: Bool {
        if scenePhase != .active, model.receiver.macLock != nil { return true }
        // Home (opaque) covers the kept session; Resume brings the cover back. Kept before its
        // first picture, the route is still idle, so this asks the presentation (#255).
        if model.presentation.keepsSessionOnHome { return false }
        return MacLockedCoverPolicy.showsCover(notice: model.receiver.macLock, flow: model.lockScreenFlow,
                                        videoEnabled: model.receiver.videoEnabled,
                                        freshFrame: model.receiver.freshFrameSinceVideoReset)
    }

    private var sessionActionsAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .easeOut(duration: 0.22)
    }

    /// Nothing reaches the Mac while the overlay is up (see `inputReachesMac`);
    /// anything held is released first, as Home does.
    private func openSessionActions() {
        guard sessionActionsAvailable else { return }
        var next = sessionActions
        guard next.open(keyboardActive: keyboardActive) else { return }
        model.receiver.releaseLocalInput()
        keyboardActive = false
        withAnimation(sessionActionsAnimation) { sessionActions = next }
    }

    /// Cancel, a tap outside or escape: the session exactly as it was.
    private func dismissSessionActions() {
        var next = sessionActions
        let reopenKeyboard = next.dismiss()
        withAnimation(sessionActionsAnimation) { sessionActions = next }
        if reopenKeyboard, keyboardAvailable, inputReachesMac { keyboardActive = true }
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }

    private func endLockMacFlow() {
        model.workspace.cancelLockMac()
        model.workspace.clearLockMacStatus()
    }

    private func chooseSessionAction(_ action: ReceiverSessionAction) {
        var next = sessionActions
        guard let outcome = next.choose(action) else { return }
        withAnimation(sessionActionsAnimation) { sessionActions = next }
        switch outcome {
        case .backToHome(let reopenKeyboard):
            showHomeKeepingSession()
            // The overlay already closed the keyboard; Resume reopens what was open before it.
            if model.presentation.keepsSessionOnHome {
                keyboardBeforeHome = reopenKeyboard
            } else if reopenKeyboard, keyboardAvailable, inputReachesMac {
                keyboardActive = true
            }
        case .lockMac:
            model.workspace.beginLockMac()
        case .rearrangeControls(let reopenKeyboard):
            // The overlay already closed the keyboard; Done reopens it.
            keyboardBeforeRearrange = reopenKeyboard
            controlStore.setRearrangingControls(true)
        case .disconnect:
            // Settings ▸ Connections ▸ Disconnect: a deliberate goodbye, no auto-reconnect.
            model.receiver.disconnect()
        }
    }

    /// What Home shows while the session is kept behind it.
    private var keptSessionHome: KeptSessionHome? {
        guard model.presentation.keepsSessionOnHome else { return nil }
        let host = model.workspace.hostName
        return KeptSessionHome(macName: host.isEmpty ? String(localized: "your Mac") : host,
                               interruption: model.receiver.session.interruption,
                               clipboard: model.workspace.clipboard,
                               onResume: { model.resumeSession() })
    }

    private func enterDemo() {
        // A real session always wins (see `route`); never start a demo behind it.
        guard demo == nil, ReceiverPresentationRoute.canEnterDemo(realSurfaceShown: showsReceiverSurface),
              !model.presentation.keepsSessionOnHome else { return }
        demoControlStore = DemoControlStoreFactory.make(horizontalRegular: horizontalSizeClass == .regular,
                                                        verticalRegular: verticalSizeClass == .regular)
        demo = DemoSession(videoSize: demoVideoSize(), deviceName: String(localized: "Sample \(deviceKind)"))
        Log.info("demo mode entered")
    }

    private func exitDemo() {
        guard demo != nil else { return }
        showSettings = false
        keyboardActive = false
        demo = nil
        demoControlStore = nil
        DemoControlStoreFactory.discard()
        Log.info("demo mode exited")
    }

    /// Input may only leave this device while the session is genuinely live.
    /// Folded into the existing master Allow Input gate rather than added as a
    /// second one, so the established OFF-transition cleanup in `VideoView`
    /// (`clearInputStateForPause`) also runs on every session interruption.
    private var inputReachesMac: Bool {
        BlockedInputAttemptPolicy.inputReachesMac(sessionLive: model.receiver.session.allowsLiveInput,
                                                  localAllow: controlStore.preferences.allowInput,
                                                  macPV: model.receiver.macProtocolVersion,
                                                  macState: controlStore.sessionInputState,
                                                  surfaceInteractive: localInputSurfaceOpen)
    }

    /// A live, unlocked session on a Mac that reports its control decision, settled without
    /// control and without this device having turned input off: Request Control is offered.
    private var viewOnlyOfferPending: Bool {
        ReceiverInputPrompt.offersViewOnly(sessionLive: model.receiver.session.allowsLiveInput,
                                           macPV: model.receiver.macProtocolVersion,
                                           macState: controlStore.sessionInputState,
                                           macLocked: model.receiver.macLock != nil,
                                           userTurnedOff: controlStore.userTurnedOffInput)
            && localInputSurfaceOpen
            && (!unified || controlsIntroduced || videoOffStatusShown)
    }

    /// Video is off on a live, unlocked session (the cover owns a locked Mac).
    private var videoOffStatusShown: Bool {
        !model.receiver.videoEnabled && model.receiver.session.allowsLiveInput
            && model.receiver.macLock == nil && model.receiver.macSupportsVideoControl
    }

    private var showsVideoOffChoice: Bool {
        videoOffStatusShown && !videoOffChoiceDismissed
    }

    private func turnVideoOnToWindow() {
        dismissVideoOffChoice()
        model.receiver.requestVideoEnabled(true, resumeWindow: model.workspace.available)
    }

    /// Whether the Mac's cursor (and display layout) is watched, and for which surface: true for a
    /// Trackpad pane in Window mode (always: the panes' pointer marks follow the real cursor while
    /// it's used; the display guide itself still needs the opt-in, `windowTrackpad`), false for
    /// the video-off desktop trackpad (opt-in), nil for neither.
    private var trackpadGuideContext: Bool? {
        guard route == .receiver, localInputSurfaceOpen, inputReachesMac else { return nil }
        if model.receiver.videoEnabled, model.workspace.windowMode, model.workspace.activeTrackpadID != nil { return true }
        guard controlStore.preferences.trackpadDisplayLayoutOptIn else { return nil }
        if !model.receiver.videoEnabled { return false }
        return nil
    }

    private func windowTrackpad(_ id: String, rect: CGRect) -> AnyView {
        let bounds = CGRect(origin: .zero, size: rect.size)
        let subscribed = inputReachesMac && model.workspace.activeTrackpadID == id && controlStore.preferences.trackpadDisplayLayoutOptIn
        return AnyView(TrackpadSurfaceDecoration(
            showDots: controlStore.preferences.showSurfaceGrid,
            showBorder: controlStore.preferences.showTrackpadBorder,
            touchTrail: controlStore.preferences.trackpadTouchTrail && inputReachesMac
                && model.workspace.activeTrackpadID == id,
            dotAreas: [bounds], guideArea: bounds,
            displays: subscribed ? model.receiver.trackpadDisplayGeometry : [],
            cursor: model.receiver.trackpadCursor, feedback: scrollFeedback)
            .background(Color(white: 0.07))
            .accessibilityHidden(true))
    }

    private func dismissVideoOffChoice() {
        withAnimation(.easeOut(duration: 0.2)) { videoOffChoiceDismissed = true }
    }

    /// Whether the receiver surface can be used at all: the app is active,
    /// Home and Session Actions don't cover it, and the picture isn't in
    /// Picture in Picture (which is view-only). Mirrored into the receiver
    /// (`StreamReceiver.setLocalInputSurfaceOpen`), which releases what's
    /// held, ends delayed actions and lets only releases out while it's false.
    private var localInputSurfaceOpen: Bool {
        scenePhase == .active
            && !showControlGuide
            && sessionActions.surfaceInteractive(model.presentation)
            && !controlStore.rearrangingControls
            // A session that connected behind What's New takes no input until it has gone.
            && !whatsNewOnScreen
            && !model.pictureInPicture.isShowingWindow
    }

    /// Screen edges whose system gestures wait for a second swipe — see
    /// `ReceiverScreenEdgePolicy`.
    private var deferredSystemGestureEdges: Edge.Set {
        ReceiverScreenEdgePolicy.defersScreenEdges(
            surfaceShown: showsReceiverSurface,
            inputAllowed: inputReachesMac,
            preferMeowDisplayGestures: controlStore.preferences.preferMeowDisplayGestures,
            voiceOverRunning: voiceOverEnabled) ? .all : []
    }

    /// What tucked floating windows' edge handles give way to, in global coordinates: the
    /// screen (the system's own edge gestures start at its top and bottom), the controls
    /// (control tray, function tray, shortcut column, keypads, calculator), folds, and Stage
    /// Peek's edge handle, placed from the very values Stage Peek places it with. Stage Peek
    /// itself doesn't dodge the handles, so neither chases the other along an edge.
    private func workspaceEdgeReservations(geo: GeometryProxy, stagePeekHandle: CGRect?,
                                           reservedRegions: [ControlReservedRegion]) -> WorkspaceEdgeReservations {
        let origin = geo.frame(in: .global).origin
        var controls = occupiedControlFrames + ControlReservedRegion.frames(of: .division, in: reservedRegions)
        if let stagePeekHandle { controls.append(stagePeekHandle) }
        return WorkspaceEdgeReservations(
            screen: CGRect(origin: origin, size: geo.size),
            controls: controls.filter { !$0.isNull && !$0.isEmpty }.map { $0.offsetBy(dx: origin.x, dy: origin.y) })
    }

    /// Where Window view's chrome goes, in screen coordinates (issue #92).
    /// `drawn` is where the picture actually is: with the on-screen keyboard
    /// up, the video slides (and with Zoom While Typing, scales) to keep the
    /// caret visible, and pane outlines, title pills and divider grips must
    /// follow it or they sit over the wrong window. `layout` stays the normal
    /// fit, so opening the keyboard never changes the workspace size sent to
    /// the Mac.
    private func workspacePicture(canvas: CGRect) -> (drawn: CGRect, layout: CGRect) {
        let layout = RemoteViewportCalculator.normal(
            viewBounds: CGRect(origin: .zero, size: canvas.size),
            remoteAspectSize: model.receiver.videoSize).displayedRect
            .offsetBy(dx: canvas.minX, dy: canvas.minY)
        // No `keyboardVisibleRect` check: while the picture slides back after
        // the keyboard closes, the surface keeps publishing where it is, and
        // publishes nil once it is home.
        guard let keyboardPictureRect,
              keyboardPictureRect.width > 0, keyboardPictureRect.height > 0 else { return (layout, layout) }
        return (keyboardPictureRect.offsetBy(dx: canvas.minX, dy: canvas.minY), layout)
    }

    /// The Mac canvas in screen coordinates: the iPad Strip's remaining
    /// area, or the whole screen.
    private func canvas(in size: CGSize) -> CGRect {
        guard controlStore.isPad else { return CGRect(origin: .zero, size: size) }
        return PadCanvasPublication.resolved(padCanvas, in: size)
    }

    /// Everything outside AVKit that decides whether Picture in Picture may
    /// run — see `ReceiverPictureInPictureConditions`.
    private var pictureInPictureConditions: ReceiverPictureInPictureConditions {
        ReceiverPictureInPictureConditions(
            preferenceEnabled: controlStore.preferences.pictureInPictureEnabled,
            systemSupported: model.pictureInPicture.systemSupported,
            rendersThroughDisplayLayer: !metalRenderer,
            receiverSurfaceShown: showsReceiverSurface,
            sessionPhase: model.receiver.session.phase,
            // Nothing goes to Picture in Picture while the Mac is locked (its lock screen included).
            videoEnabled: model.receiver.videoEnabled && model.receiver.macLock == nil,
            sessionOnHome: model.presentation.keepsSessionOnHome)
    }

    // The floating keyboard button is offered only while keyboard input can
    // actually reach the Mac: streaming, not paused, and the connected Mac
    // is new enough to understand `keyboard` wire messages. (Allow Input off
    // isn't observable from the receiver today — same as touch/pencil, the
    // Mac silently drops the input instead.)
    private var keyboardAvailable: Bool {
        isStreaming && model.receiver.session.allowsLiveInput && model.receiver.macSupportsKeyboardWire
    }

    // MARK: Software keyboard + chord

    /// Typed text goes to the Mac as text — unless an on-screen chord is
    /// held or latched, when each typed key is sent as that chord (⌘ then C
    /// → ⌘C). The chord itself stays in the overlay's interaction state.
    private func commitKeyboardText(_ text: String) {
        let chord = controlStore.activeChordModifiers
        guard !chord.isEmpty else {
            model.receiver.sendKeyboardText(text)
            return
        }
        var plain = ""
        for character in text {
            if let press = SoftwareKeyboardChordPolicy.press(for: String(character), modifiers: chord) {
                if !plain.isEmpty { model.receiver.sendKeyboardText(plain); plain = "" }
                model.receiver.sendKeyboardPress(usage: press.usage, modifiers: press.modifiers)
            } else {
                plain.append(character)
            }
        }
        if !plain.isEmpty { model.receiver.sendKeyboardText(plain) }
    }

    // MARK: Request Control

    /// Relative UI timing only (the prompt's fade); a wall clock is plenty.
    private var uptime: TimeInterval { Date().timeIntervalSinceReferenceDate }

    /// A touch meant for the Mac was dropped: show (or refresh) the prompt.
    /// It never changes any input preference. Only a Mac explicitly set to
    /// Request Control Automatically (Paired Macs) gets the normal request
    /// sent by itself — the connection Always Allow policy doesn't count —
    /// and the Mac still decides.
    private func noteBlockedInputAttempt() {
        let autoRequest = InputAutoRequestPolicy.shouldAutoRequest(
            peerOptedIn: InputAutoRequestStore.isEnabled(peerID: model.receiver.authenticatedPeerID))
        withAnimation(.easeOut(duration: 0.2)) {
            performPromptEffects(inputPrompt.blockedAttempt(now: uptime, userTurnedOff: controlStore.userTurnedOffInput,
                                                            autoRequest: autoRequest))
        }
    }

    @discardableResult
    private func requestInputFromPrompt() -> Bool {
        withAnimation(.easeOut(duration: 0.2)) {
            performPromptEffects(inputPrompt.requestTapped(now: uptime))
        }
    }

    @discardableResult
    private func performPromptEffects(_ effects: [ReceiverInputPrompt.Effect]) -> Bool {
        guard effects.contains(.sendRequest) else { return false }
        controlStore.noteInputTurnedOffByUser(false)
        model.receiver.requestAllowInput(true)
        return true
    }

    @ViewBuilder
    private var settingsView: some View {
        if let demo, let demoControlStore {
            SettingsView(receiver: model.receiver, controlStore: demoControlStore,
                         pictureInPicture: model.pictureInPicture,
                         haptics: ReceiverHaptics { demoControlStore.preferences.hapticsEnabled }, demo: demo)
        } else {
            SettingsView(receiver: model.receiver, controlStore: controlStore,
                         pictureInPicture: model.pictureInPicture, haptics: haptics, clipboard: model.workspace.clipboard)
            .environment(\.lockMacClient, model.workspace)
            .environment(\.keepSessionOnHome, keepSessionOnHomeAction)
        }
    }

    /// Something that must not wait behind What's New: a pairing, an invitation, an approval or
    /// an update. A session that connects by itself is not one: it starts behind the notes.
    private var whatsNewMustYield: Bool {
        let prompt = model.receiver.pairingPrompt
        return prompt.pending != nil || prompt.confirmedLocally != nil
            || model.receiver.pendingSessionApproval != nil || model.receiver.awaitingSenderApprovalName != nil
            || requiredUpdate != nil || recommendedUpdate != nil
    }

    /// Asked for, up, or still animating away: input to the Mac and the session's own prompts
    /// wait while it is.
    private var whatsNewOnScreen: Bool { showWhatsNew || whatsNewSheetVisible }

    /// The session's own prompts (Mirror unavailable, the mobile-data question): they wait until
    /// What's New has gone, then show.
    private var sessionPromptWaiting: Bool {
        showDataSuggestion || model.receiver.mirrorUnavailable || model.receiver.mirrorRejectedWhileExtending
    }

    private var whatsNewCanShow: Bool {
        WhatsNewPresentation.mayPresent(.init(
            pending: whatsNewPending != nil, attentionNeeded: whatsNewMustYield,
            otherPresentation: showSettings || showOnboarding || sessionPromptWaiting,
            onHome: route == .idle, inDemo: route == .demo, mayCoverSession: whatsNewMayCoverSession))
    }

    /// After the launch settles. A Mac that Auto-Connect reaches meanwhile connects behind it.
    private func presentWhatsNewSoon() {
        guard whatsNewPending != nil, !showWhatsNew else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            // Already read from Settings › About: nothing waits.
            if let version = whatsNewPending, let seen = WhatsNewStore().lastSeen,
               !WhatsNewPolicy.isVersion(seen, olderThan: version) {
                whatsNewPending = nil
                return
            }
            guard whatsNewPending != nil, !showWhatsNew else { return }
            guard whatsNewCanShow else {
                // The first offer passed while a session was already in use (Settings, onboarding,
                // a pairing...): from now on the notes wait for Home, never popping up over that
                // session later. The session's own opening question (mobile data, Mirror
                // unavailable) only delays them: they come once it is answered.
                if route != .idle, !sessionPromptWaiting { whatsNewMayCoverSession = false }
                return
            }
            whatsNewInterrupted = false
            showWhatsNew = true
            // A presentation SwiftUI couldn't make (another one in flight) never appears and never
            // calls onDismiss: give up on it, unread, so input isn't held back.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                if showWhatsNew, !whatsNewSheetVisible {
                    whatsNewInterrupted = true
                    whatsNewMayCoverSession = false
                    showWhatsNew = false
                }
            }
        }
    }

    private func whatsNewDismissed() {
        whatsNewSheetVisible = false
        defer { whatsNewInterrupted = false }
        guard !whatsNewInterrupted, let version = whatsNewPending else { return }
        WhatsNewStore().markSeen(version)
        whatsNewPending = nil
    }

    // Below the force floor → present the blocking gate (issue #135). The
    // fullScreenCover binding's setter is a no-op so the user can't dismiss it.
    private var requiredUpdate: VersionGate.Update? {
        if case let .required(update) = versionGate.status { return update }
        return nil
    }

    // Soft nag: shown once per launch, dismissible.
    private var recommendedUpdate: VersionGate.Update? {
        if case let .recommended(update) = versionGate.status, !nagDismissed { return update }
        return nil
    }

    /// The presentation Settings was opened with, while it is open.
    @State private var settingsStyleLatch: SettingsPresentationStyle?

    private var settingsPresentationStyle: SettingsPresentationStyle {
        SettingsPresentationStyle.resolved(latched: settingsStyleLatch, roomyNow: controlStore.isPad)
    }

    /// Both stores follow the window: the live one and, while Demo Mode is
    /// open, the demo's own (it is a separate store, so a fold would
    /// otherwise leave the demo in the layout it started with).
    private func updateControlLayoutClass() {
        let horizontalRegular = horizontalSizeClass == .regular
        let verticalRegular = verticalSizeClass == .regular
        controlStore.updateLayoutClass(horizontalRegular: horizontalRegular, verticalRegular: verticalRegular)
        demoControlStore?.updateLayoutClass(horizontalRegular: horizontalRegular, verticalRegular: verticalRegular)
        #if DEBUG
        traceWindowLayout("sizeClass")
        #endif
    }

    #if DEBUG
    /// DEBUG only: one line per size-class or window-size change, to see what
    /// each iPhone Duo display and fold state really reports (layout follows
    /// size classes and window bounds, never orientation or idiom).
    private func traceWindowLayout(_ reason: String) {
        let window = ActiveScene.window
        let orientation = window?.windowScene?.interfaceOrientation
        Log.info("layoutTrace: \(reason) interfaceOrientation=\(String(describing: orientation)) "
                 + "horizontalSizeClass=\(String(describing: horizontalSizeClass)) "
                 + "verticalSizeClass=\(String(describing: verticalSizeClass)) "
                 + "window=\(String(describing: window?.bounds.size)) "
                 + "safeArea=\(String(describing: window?.safeAreaInsets)) "
                 + "roomy=\(controlStore.isPad)")
    }
    #endif

    private func receiverVideoSurface(canvas: CGRect, videoEnabled: Bool, workspaceVisible: Bool,
                                      scrollRailFrames: [ScrollStripEdge: CGRect], divisions: [CGRect]) -> some View {
        return VideoLayerView(displayLayer: model.receiver.displayLayer,
                       receiver: model.receiver,
                       useMetal: metalRenderer,
                       zoomWhileTyping: zoomWhileTyping,
                       lockScreenShowing: lockScreenShowing,
                       freshFrame: model.receiver.freshFrameSinceVideoReset,
                       keyboardRequested: keyboardActive,
                       inputMode: videoEnabled ? controlStore.preferences.inputMode : .trackpad,
                       trackpadSensitivity: controlStore.preferences.trackpadSensitivity,
                       smartTouchEnabled: controlStore.preferences.smartTouchEnabled
                           && model.receiver.macSupportsSmartTouch,
                       touchStyle: controlStore.preferences.touchStyle,
                       allowInput: inputReachesMac,
                       videoEnabled: videoEnabled,
                       showCursorLocator: controlStore.preferences.showCursorLocator,
                       cursorFadesWhenResting: workspaceVisible && model.workspace.windowMode && controlStore.autoHidden,
                       autoPansCursor: !(workspaceVisible && model.workspace.windowMode)
                           && (model.receiver.confirmedDisplayMode == .mirror ? controlStore.preferences.autoPan.allows(.mirror)
                               : model.receiver.confirmedDisplayMode == .extend ? controlStore.preferences.autoPan.allows(.extend)
                               : false),
                       keepPointerOnReceiverDisplay: controlStore.preferences.keepPointerOnReceiverDisplay,
                       pinchTarget: controlStore.preferences.pinchTarget,
                       rotateTarget: controlStore.preferences.rotateTarget,
                       snapRotation: controlStore.preferences.snapRotation,
                       appGestureCommands: controlStore.preferences.appGestureCommands,
                       onRotationSnap: { haptics.play(.selection) },
                       smartTouchHapticsEnabled: SmartTouchHapticPolicy.isEnabled(
                           haptics: controlStore.preferences.hapticsEnabled,
                           smartTouchHaptics: controlStore.preferences.smartTouchLongPressHapticEnabled),
                       onKeyboardVisibleRectChange: { keyboardVisibleRect = $0 },
                       onKeyboardPictureRectChange: { keyboardPictureRect = $0 },
                       onActivityBegan: {
                           model.workspace.cancelFloatClose()
                           controlStore.beginAutoHideActivity()
                           // A touch on the Mac closes the arrow keypad; the touch still goes through.
                           controlStore.noteSurfaceTouch()
                       },
                       onActivityEnded: { controlStore.scheduleAutoHide() },
                       onEdgeScrollBegan: {
                           model.workspace.cancelFloatClose()
                           controlStore.beginAutoHideActivity()
                       },
                       preferMeowDisplayGestures: controlStore.preferences.preferMeowDisplayGestures,
                       moveViewActive: videoEnabled && controlStore.moveViewActive,
                       viewportResetGeneration: controlStore.viewportResetGeneration,
                       allowLocalViewNavigation: controlStore.preferences.allowLocalViewNavigation,
                       // Window mode: the picture is every tile at once, so pinch and pan go to
                       // the tile under the fingers instead of zooming the whole picture.
                       onWorkspacePinch: workspaceVisible && model.workspace.windowMode
                           ? { began, ended, pinch, initial, current, scale, turn, snap in
                               model.workspace.pinch(began: began, ended: ended, isPinch: pinch,
                                                     initial: WorkspacePoint(x: initial.x, y: initial.y),
                                                     current: WorkspacePoint(x: current.x, y: current.y),
                                                     scale: Double(scale), turn: Double(turn), snapTurn: snap) }
                           : nil,
                       onWorkspaceTouch: workspaceVisible && model.workspace.windowMode
                           ? { p in
                               model.workspace.noteSurfaceTouch()   // reveals the fullscreen strip; the touch still goes on
                               return model.workspace.selectTile(at: WorkspacePoint(x: p.x, y: p.y))
                           } : nil,
                       workspaceZoomPreview: workspaceVisible && model.workspace.windowMode ? { model.workspace.liveZoom() } : nil,
                       onWorkspaceViewReset: workspaceVisible && model.workspace.windowMode
                           ? { p in model.workspace.resetView(at: WorkspacePoint(x: p.x, y: p.y)) } : nil,
                       workspacePaneKind: workspaceVisible && model.workspace.windowMode
                           ? { p in model.workspace.paneKind(at: WorkspacePoint(x: p.x, y: p.y)) } : nil,
                       workspaceEdgePanPane: workspaceVisible && model.workspace.windowMode
                           ? { p in
                               model.workspace.edgeScrollPane(at: WorkspacePoint(x: p.x, y: p.y)).map {
                                   (id: $0.id, rect: CGRect(x: $0.rect.x, y: $0.rect.y, width: $0.rect.width, height: $0.rect.height))
                               }
                           } : nil,
                       onWorkspaceEdgePan: workspaceVisible && model.workspace.windowMode
                           ? { tile, began, ended, p, step in
                               model.workspace.edgeScroll(tile: tile, began: began, ended: ended, at: WorkspacePoint(x: p.x, y: p.y),
                                                          by: WorkspacePoint(x: step.dx, y: step.dy))
                           } : nil,
                       workspaceOverviewFocused: workspaceVisible && model.workspace.windowMode
                           ? { model.workspace.activeIsOverview } : nil,
                       workspaceTrackpadSelected: workspaceVisible && model.workspace.activeTrackpadID != nil,
                       invertVerticalScroll: controlStore.preferences.invertVerticalScroll,
                       invertHorizontalScroll: controlStore.preferences.invertHorizontalScroll,
                       scrollRailFrames: scrollRailFrames,
                       foregroundScrollRails: foregroundScrollRails,
                       touchDivisions: divisions.map { $0.offsetBy(dx: -canvas.minX, dy: -canvas.minY) },
                       edgeScrollSensitivity: controlStore.preferences.edgeScrollSensitivity,
                       scrollMomentumEnabled: controlStore.preferences.scrollMomentumEnabled,
                       scrollFeedback: (!videoEnabled || model.workspace.activeTrackpadID != nil) && controlStore.preferences.scrollMotionFeedback
                           && controlStore.preferences.showSurfaceGrid ? scrollFeedback : nil,
                       onBlockedInputAttempt: { noteBlockedInputAttempt() },
                       threeFingerHoldEnabled: workspaceVisible && model.workspace.available,
                       onThreeFingerHold: { model.workspace.openOverview() },
                       onHardwarePointer: { point in
                           if workspaceVisible { model.workspace.hover(at: point) }
                       },
                       onBackToHome: { showHomeKeepingSession() })
            .id(metalRenderer)   // rebuild the layer tree on toggle
            .frame(width: canvas.width, height: canvas.height)
            .position(x: canvas.midX, y: canvas.midY)
            .ignoresSafeArea()
            // Allow Input OFF: touches still arrive (for Local
            // View Navigation and the Request Control prompt), but
            // `VideoView` routes nothing to the Mac: pointer/
            // touch/Pencil routing stops at `routeTouches`, the
            // remote-only recognizers are parked by
            // `ReceiverMultiFingerGestureGate`, two-finger routes
            // follow `TwoFingerRoutingPolicy`, and hover is
            // dropped (SETTINGS / ALLOW INPUT INVARIANTS).
            // The surface always takes touches so a blocked one
            // can offer Request Control; what they may do is
            // decided inside `VideoView`.
    }

    var body: some View {
        GeometryReader { geo in
            let proxySafeInsets = ControlSafeInsets(
                top: geo.safeAreaInsets.top,
                leading: geo.safeAreaInsets.leading,
                bottom: geo.safeAreaInsets.bottom,
                trailing: geo.safeAreaInsets.trailing)
            let effectiveSafeInsets = ControlSafeInsets.resolved(
                proxy: proxySafeInsets, runtime: runtimeSafeInsets)
            // Re-read from the proxy on every pass: a fold or resize yields a
            // complete new snapshot, never an update to the previous one.
            let reservedRegions = ControlReservedRegion.active(in: geo)
            let videoEnabled = model.receiver.videoEnabled
            let divisions = ControlReservedRegion.frames(of: .division, in: reservedRegions)
            let canvas = divisions.isEmpty ? canvas(in: geo.size) : CGRect(origin: .zero, size: geo.size)
            let workspaceVisible = videoEnabled && !lockScreenShowing
            let workspaceEditing = workspaceVisible && (model.workspace.drag != nil || model.workspace.arranging)
            let workspaceOverlayOpen = trackpadPeekOpen || (workspaceVisible &&
                (model.workspace.overviewOpen || model.workspace.stagePeekOpen || model.workspace.launchpadOpen))
            let safeCanvas = effectiveSafeInsets.safeRect(in: geo.size).intersection(canvas)
            let visibleCanvas = shownKeyboardRect.map { $0.offsetBy(dx: canvas.minX, dy: canvas.minY) } ?? canvas
            let padArea = canvas.intersection(visibleCanvas)
            let safePadArea = safeCanvas.intersection(visibleCanvas)
            let peekSafe = safeCanvas.offsetBy(dx: -canvas.minX, dy: -canvas.minY)
            let peekAvoiding = (occupiedControlFrames + divisions).map { $0.offsetBy(dx: -canvas.minX, dy: -canvas.minY) }
            let stagePeekHandle = controlStore.preferences.windowSwitcher == .stagePeek && model.workspace.available
                ? StagePeekLayout.strip(edge: controlStore.preferences.stagePeekEdge, safe: peekSafe, avoiding: peekAvoiding)
                    .map { $0.offsetBy(dx: canvas.minX, dy: canvas.minY) } : nil
            let receiverOrigin = geo.frame(in: .global).origin
            let workspaceControls = workspaceVisible ? occupiedWorkspaceChrome.map {
                $0.offsetBy(dx: -receiverOrigin.x, dy: -receiverOrigin.y)
            } : []
            let occlusions = ControlReservedRegion.frames(of: .occlusion, in: reservedRegions)
            let railArea = EdgeScrollStripGeometry.placementArea(canvas: canvas, safeArea: safeCanvas,
                                                                occlusions: occlusions)
            let scrollRailFrames = EdgeScrollStripGeometry.frames(
                edges: model.receiver.macSupportsScrollAtCursor
                    ? controlStore.preferences.activeScrollEdges(trackpad: !videoEnabled) : [],
                in: railArea,
                avoiding: occupiedControlFrames + divisions + occlusions + (stagePeekHandle.map { [$0] } ?? []))
            let railsVisible = inputReachesMac && !lockScreenShowing && !showSettings
                && shownKeyboardRect == nil && !workspaceEditing && !workspaceOverlayOpen
                && !(workspaceVisible && controlStore.workspaceMenuOpen)
                && !controlStore.moveViewActive && !controlStore.autoHidden
            let visibleRailFrames = railsVisible
                ? scrollRailFrames.mapValues { $0.offsetBy(dx: -canvas.minX, dy: -canvas.minY) } : [:]
            let padPieces = VideoOffSurfaceGeometry.usablePieces(of: padArea, removing: divisions)
            let guideArea = VideoOffSurfaceGeometry.usablePiece(of: safePadArea, removing: divisions)
            let choiceArea = VideoOffSurfaceGeometry.choicePiece(of: safePadArea, removing: divisions)
            let showsTrackpadGuide = inputReachesMac && controlStore.preferences.trackpadDisplayLayoutOptIn
            ZStack {
                if showsReceiverSurface {
                    ReceiverSafeAreaProbe { insets, notchSide in
                        #if DEBUG
                        if let side = Self.chromeFixtureLandscapeSide {
                            runtimeSafeInsets = ControlSafeInsets(top: 0,
                                leading: side == .leading ? 48 : 0, bottom: 16,
                                trailing: side == .trailing ? 48 : 0)
                            physicalNotchSide = side
                            return
                        }
                        #endif
                        runtimeSafeInsets = insets
                        physicalNotchSide = notchSide
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    Color.black.ignoresSafeArea()
                    receiverVideoSurface(canvas: canvas, videoEnabled: videoEnabled, workspaceVisible: workspaceVisible,
                                         scrollRailFrames: visibleRailFrames, divisions: divisions)
                    if videoOffStatusShown, !padPieces.isEmpty {
                        TrackpadSurfaceDecoration(
                            showDots: controlStore.preferences.showSurfaceGrid,
                            showBorder: controlStore.preferences.showTrackpadBorder,
                            touchTrail: controlStore.preferences.trackpadTouchTrail && inputReachesMac,
                            dotAreas: padPieces.map { $0.offsetBy(dx: -padArea.minX, dy: -padArea.minY) },
                            guideArea: guideArea.offsetBy(dx: -padArea.minX, dy: -padArea.minY),
                            displays: showsTrackpadGuide ? model.receiver.trackpadDisplayGeometry : [],
                            cursor: model.receiver.trackpadCursor,
                            feedback: scrollFeedback)
                            .frame(width: padArea.width, height: padArea.height)
                            .position(x: padArea.midX, y: padArea.midY)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)

                    }
                    if model.pictureInPicture.isShowingWindow {
                        ReceiverPictureInPicturePlaceholder()
                    }
                    if let interruption = model.receiver.session.interruption {
                        ReceiverInterruptionOverlay(interruption: interruption) {
                            model.receiver.reconnectNow()
                        } onBackToHome: {
                            model.receiver.disconnect()
                        }
                    }
                    if showAnalytics && videoEnabled {
                        VStack {
                            Spacer()
                            PerfOverlay(stats: model.receiver.perf,
                                        videoSize: model.receiver.videoSize)
                                .padding(.bottom, 10)
                        }
                        .allowsHitTesting(false)   // never block touch input
                    }
                    // The ordinary keyboard never types on the Mac's lock screen: that has its own.
                    RemoteKeyboardInputView(
                        isActive: Binding(get: { keyboardActive && !keyboardForLockScreen && !lockScreenShowing },
                                          set: { keyboardActive = $0 }),
                        onCommitText: { commitKeyboardText($0) },
                        onSpecialPress: { usage in
                            model.receiver.sendKeyboardPress(usage: usage, modifiers: SoftwareKeyboardChordPolicy.modifiers(
                                [], chord: controlStore.activeChordModifiers))
                        },
                        onHardwareKeyDown: { usage, modifiers in
                            model.receiver.sendKeyboardDown(usage: usage, modifiers: SoftwareKeyboardChordPolicy.modifiers(
                                modifiers, chord: controlStore.activeChordModifiers))
                        },
                        onHardwareKeyUp: { usage, modifiers in
                            model.receiver.sendKeyboardUp(usage: usage, modifiers: SoftwareKeyboardChordPolicy.modifiers(
                                modifiers, chord: controlStore.activeChordModifiers))
                        },
                        onRequestDismiss: { keyboardActive = false },
                        typingTarget: model.workspace.hostName
                    )
                    .frame(width: 1, height: 1)
                    .opacity(0)
                    .allowsHitTesting(false)
                    // The Mac's lock screen: a bare key input (no predictions, AutoFill or echo),
                    // its keys tagged for the lock screen, no chord modifiers.
                    LockScreenKeyInputView(
                        isActive: keyboardActive && keyboardForLockScreen && lockScreenShowing,
                        onText: { model.receiver.sendKeyboardText($0) },
                        onReturn: { model.receiver.sendKeyboardPress(usage: Int(UIKeyboardHIDUsage.keyboardReturnOrEnter.rawValue)) },
                        onDelete: { model.receiver.sendKeyboardPress(usage: Int(UIKeyboardHIDUsage.keyboardDeleteOrBackspace.rawValue)) },
                        onRequestDismiss: { keyboardActive = false })
                    .frame(width: 1, height: 1)
                    .opacity(0)
                    .allowsHitTesting(false)
                    if !lockScreenShowing {
                    // Window mode: tile chrome and the window rail over the picture,
                    // under the MeowDisplay controls (which stay on top).
                    let picture = workspacePicture(canvas: canvas)
                    // Stage Peek's safe area and what it keeps clear of (overlay coordinates): the
                    // same values place its edge handle and reserve it from tucked floats' handles.
                    let edgeReservations = workspaceEdgeReservations(geo: geo, stagePeekHandle: stagePeekHandle,
                                                                     reservedRegions: reservedRegions)
                    // What a drag's drop bar and Arrange's bar keep clear of: the controls (the gear
                    // too) and a docked keyboard (its visible rect is in the canvas's coordinates).
                    let keyboardCover = shownKeyboardRect.map { visible -> CGRect in
                        let top = canvas.minY + visible.maxY
                        return CGRect(x: canvas.minX, y: top, width: canvas.width, height: max(0, geo.size.height - top))
                    }
                    if workspaceVisible {
                        WorkspaceChromeView(model: model.workspace, picture: picture.drawn,
                                            layoutPicture: picture.layout, inputAllowed: inputReachesMac,
                                            divisions: ControlReservedRegion.frames(of: .division, in: reservedRegions),
                                            safeArea: effectiveSafeInsets.safeRect(in: geo.size),
                                            controls: occupiedControlFrames + (keyboardCover.map { [$0] } ?? []),
                                            railFrames: Array(scrollRailFrames.values),
                                            onSettings: { showSettings = true },
                                            onViewFullScreen: { _ = model.receiver.requestDisplayMode(lastDesktopMode) },
                                            localTrackpad: { id, rect in windowTrackpad(id, rect: rect) },
                                            floatCloseHapticsEnabled: controlStore.preferences.hapticsEnabled,
                                            onMenuVisibilityChange: { controlStore.setWorkspaceMenuOpen($0) },
                                            appMenuBarAutoHidden: controlStore.autoHideIdle,
                                            controlsHidden: controlStore.autoHidden,
                                            onAppMenuBarActivity: { active in
                                                if active { controlStore.beginAutoHideActivity() }
                                                else { controlStore.scheduleAutoHide() }
                                            })
                            .onAppear { model.workspace.edgeReservationsGlobal = edgeReservations }
                            .onChange(of: edgeReservations) { model.workspace.edgeReservationsGlobal = $0 }
                            .onPreferenceChange(WorkspaceRailObstaclePreference.self) { occupiedWorkspaceChrome = $0 }
                            .onDisappear { occupiedWorkspaceChrome = [] }
                            .stepsAside(forAllApps: model.workspace.launchpadOpen)
                        // The Mac's real pointer in Full Desktop panes while the Trackpad drives it.
                        WorkspaceRealPointerOverlay(model: model.workspace, cursor: model.receiver.trackpadCursor,
                                                    displays: model.receiver.trackpadDisplayGeometry,
                                                    picture: picture.drawn, controlsHidden: controlStore.autoHidden,
                                                    echo: model.receiver.cursorEcho)
                    }
                    // The rails are receiver chrome above both Trackpad renderers and floats.
                    // Only the strip hit regions take touches.
                    ReceiverEdgeScrollOverlay(layer: foregroundScrollRails,
                                              touchExclusions: workspaceControls.map {
                                                  $0.offsetBy(dx: -canvas.minX, dy: -canvas.minY)
                                              })
                        .frame(width: canvas.width, height: canvas.height)
                        .position(x: canvas.midX, y: canvas.midY)
                    if workspaceVisible, controlStore.preferences.windowSwitcher == .rail {
                        WindowRailView(model: model.workspace, controlsHidden: controlStore.autoHidden)
                            .padding(effectiveSafeInsets.edgeInsets)
                    }
                    ReceiverControlOverlay(
                        store: controlStore,
                        receiver: model.receiver,
                        keyboardActive: $keyboardActive,
                        showSettings: $showSettings,
                        keyboardAvailable: keyboardAvailable,
                        keyboardVisibleRect: shownKeyboardRect,
                        containerSize: geo.size,
                        safeInsets: effectiveSafeInsets,
                        notchSide: physicalNotchSide,
                        reservedRegions: reservedRegions,
                        haptics: haptics,
                        onOccupiedFramesChange: { occupiedControlFrames = $0 },
                        onCanvasChange: { padCanvas = $0 },
                        surfaceOrigin: canvas.origin,
                        onSessionActions: sessionActionsAvailable ? { openSessionActions() } : nil)
                        // Stage Peek's All Apps covers the controls (`StagePeekAllAppsLayering`).
                        .stepsAside(forAllApps: workspaceVisible && model.workspace.launchpadOpen)
                    // Prompts and Stage Peek sit above the controls; Rearrange Controls takes
                    // every touch, so they step away while it's on (nothing reaches the Mac).
                    Group {
                        if let kind = inputPrompt.kind, !workspaceEditing, !workspaceOverlayOpen, !showsVideoOffChoice,
                           !safeCanvas.isNull, !safeCanvas.isEmpty {
                            // Window mode: inside the selected pane, near its bottom, so it's clear which
                            // window needs control; the pane, its tabs, zoom and pan stay as they are.
                            let paneAnchor = workspaceVisible && model.workspace.windowMode ? model.workspace.activePaneRect.map { r -> CGPoint in
                                let pic = workspacePicture(canvas: canvas).drawn
                                return CGPoint(x: pic.minX + r.midX * pic.width,
                                               y: min(pic.minY + r.maxY * pic.height - 34, geo.size.height - effectiveSafeInsets.bottom - 76))
                            } : nil
                            let promptWidth = min(280, max(44, safeCanvas.width - 24))
                            let halfPromptWidth = promptWidth / 2
                            let promptX = min(max(paneAnchor?.x ?? canvas.midX, safeCanvas.minX + halfPromptWidth),
                                              safeCanvas.maxX - halfPromptWidth)
                            let promptCentre = clearOfFolds(
                                CGPoint(x: promptX,
                                        y: paneAnchor?.y ?? shownKeyboardRect.map { canvas.minY + $0.maxY - 110 }
                                            ?? geo.size.height - effectiveSafeInsets.bottom - 76),
                                size: CGSize(width: promptWidth, height: 44), container: geo.size,
                                regions: reservedRegions)
                            InputPromptButton(kind: kind) { _ = requestInputFromPrompt() }
                                .frame(maxWidth: promptWidth)
                                .position(promptCentre)
                                .transition(slideTransition(from: .bottom))
                        }
                        if showsVideoOffChoice, !choiceArea.isEmpty {
                            VideoOffStatus(onTurnOn: turnVideoOnToWindow, onUseTrackpad: {
                                dismissVideoOffChoice()
                                if !inputReachesMac { requestInputFromPrompt() }
                            }, onDismiss: dismissVideoOffChoice)
                                .frame(maxWidth: min(400, max(0, choiceArea.width - 24)),
                                       maxHeight: choiceArea.height, alignment: .top)
                                .position(x: choiceArea.midX, y: choiceArea.midY)
                                .transition(slideTransition(from: .top))
                        }
                        if !unified, inputReachesMac, !videoOffStatusShown, controlStore.preferences.inputMode == .direct,
                           controlStore.preferences.touchStyle == .natural,
                           !controlStore.preferences.naturalTouchHintShown, !showSettings {
                            // Narrower than a Duo half, so it fits beside the crease.
                            let hintWidth: CGFloat = ControlReservedRegion.frames(of: .division, in: reservedRegions)
                                .isEmpty ? 460 : 400
                            NaturalTouchHint { controlStore.update { $0.naturalTouchHintShown = true } }
                                .padding(.horizontal, 16)
                                .frame(maxWidth: hintWidth)
                                .position(clearOfFolds(CGPoint(x: canvas.midX, y: canvas.minY + effectiveSafeInsets.top + 60),
                                                       size: CGSize(width: min(hintWidth, canvas.width), height: 96),
                                                       container: geo.size, regions: reservedRegions))
                                .transition(.opacity)
                        }
                        if workspaceVisible, controlStore.preferences.windowSwitcher == .stagePeek, model.workspace.available {
                            // Every mode (Mirror, Extend, Window): an overlay over the unchanged picture.
                            // Opening, browsing, searching and expanding never change the mode; only
                            // tapping a window switches (to Window mode, with that window).
                            StagePeekOverlay(
                                model: model.workspace,
                                edge: controlStore.preferences.stagePeekEdge,
                                frame: canvas,
                                safe: peekSafe,
                                avoiding: peekAvoiding,
                                hapticsEnabled: controlStore.preferences.hapticsEnabled,
                                naturalScrolling: controlStore.preferences.stagePeekNaturalScrolling,
                                dock: controlStore.preferences.stagePeekDock,
                                inputAllowed: inputReachesMac,
                                onDisplay: { display in
                                    guard model.receiver.confirmedDisplayMode == .mirror, let display,
                                          let state = model.receiver.mirrorDisplayState,
                                          let entry = WorkspaceModel.mirrorEntry(for: display,
                                              catalog: model.workspace.catalog?.displays ?? [], entries: state.displays)
                                    else { return }
                                    model.receiver.requestMirrorDisplaySelection(entry.uuid)
                                })
                            .environment(\.controlRequest, InlineControlRequest(state: controlStore.sessionInputState, request: { _ = requestInputFromPrompt() }))
                        }
                        if !videoEnabled, controlStore.preferences.windowSwitcher == .stagePeek, model.workspace.available {
                            StagePeekOverlay(model: model.workspace, edge: controlStore.preferences.stagePeekEdge,
                                             frame: canvas, safe: peekSafe, avoiding: peekAvoiding,
                                             hapticsEnabled: controlStore.preferences.hapticsEnabled,
                                             naturalScrolling: controlStore.preferences.stagePeekNaturalScrolling,
                                             dock: controlStore.preferences.stagePeekDock, inputAllowed: inputReachesMac,
                                             onDisplay: { _ in }, trackpad: TrackpadStagePeekConfiguration(
                                                 open: $trackpadPeekOpen, turnVideoOn: turnVideoOnToWindow))
                            .environment(\.controlRequest, InlineControlRequest(state: controlStore.sessionInputState, request: { _ = requestInputFromPrompt() }))
                        }
                        if offerControls, !workspaceOverlayOpen, !workspaceEditing, !controlStore.workspaceMenuOpen,
                           let centre = JourneyControlTip.placement(in: safeCanvas, avoiding: occupiedControlFrames
                                + workspaceControls + divisions + occlusions) {
                            JourneyControlTip(glass: usesGlass, show: {
                                guideViewOnly = !inputReachesMac
                                controlsIntroduced = true
                                showControlGuide = true
                            }, dismiss: { controlsIntroduced = true })
                            .frame(maxWidth: min(340, max(0, safeCanvas.width - 24)))
                            .position(centre)
                        } else if !unified, workspaceVisible, model.workspace.available, !model.workspace.windowMode, !windowPromptAnswered,
                           !showSettings, !model.workspace.overviewOpen, !videoOffStatusShown, !model.workspace.launchpadOpen {
                            // Full-desktop view: offer Window mode once per launch, never forced.
                            WindowModePrompt(
                                extending: model.receiver.confirmedDisplayMode == .extend,
                                onYes: { windowPromptAnswered = true; _ = model.receiver.requestWindowMode() },
                                onNo: { windowPromptAnswered = true })
                                .position(clearOfFolds(CGPoint(x: canvas.midX, y: canvas.minY + effectiveSafeInsets.top + 34),
                                                       size: CGSize(width: 340, height: 44), container: geo.size, regions: reservedRegions))
                                .transition(slideTransition(from: .top))
                        }
                        if workspaceVisible {
                            WindowOverviewView(model: model.workspace, macName: model.workspace.hostName,
                                               inputAllowed: inputReachesMac,
                                               onMirror: { model.receiver.requestDisplayMode(.mirror) },
                                               onExtend: { model.receiver.requestDisplayMode(.extend) },
                                               safeInsets: effectiveSafeInsets.edgeInsets)
                        }
                    }
                    #if DEBUG
                    if Self.chromeFixtureEnabled { chromeFixtureMenu(viewport: geo.size) }
                    #endif
                    }
                } else if route == .demo, let demo, let demoControlStore {
                    DemoReceiverScreen(demo: demo, store: demoControlStore, showSettings: $showSettings,
                                       keyboardActive: $keyboardActive,
                                       haptics: ReceiverHaptics { demoControlStore.preferences.hapticsEnabled },
                                       onExit: { exitDemo() })
                } else {
                    IdleView(receiver: model.receiver, wakeConnect: model.wakeConnect, showSettings: $showSettings,
                             onExploreDemo: { enterDemo() }, keptSession: keptSessionHome)
                }
            }
            // Home over a kept session: the surface stays mounted (zoom,
            // panes, decoder) but takes no touches and is hidden from VoiceOver.
            .allowsHitTesting(route != .sessionHome)
            .accessibilityHidden(route == .sessionHome)
            .background(ReceiverWindowPanelProbe { points, scale in
                #if DEBUG
                traceWindowLayout("windowSize")
                #endif
                model.panelSettler.windowChanged(points: points, scale: scale)
            })
            .onAppear {
                updateControlLayoutClass()
                #if DEBUG
                if Self.chromeFixtureEnabled { updateChromeFixtureViewport(geo.size) }
                #endif
            }
            #if DEBUG
            .onChange(of: geo.size) { size in
                if Self.chromeFixtureEnabled { updateChromeFixtureViewport(size) }
            }
            #endif
            .onChange(of: horizontalSizeClass) { _ in updateControlLayoutClass() }
            .onChange(of: verticalSizeClass) { _ in updateControlLayoutClass() }
            .sheet(isPresented: $showControlGuide) {
                JourneyControlGuide(lesson: controlStore.preferences.inputMode == .trackpad ? .trackpad : .touch,
                                    viewOnly: guideViewOnly, natural: controlStore.preferences.touchStyle == .natural,
                                    done: { showControlGuide = false })
            }
            .onChange(of: whatsNewMustYield) { needed in
                if unified && needed { showControlGuide = false }
            }
            .onChange(of: model.receiver.session.allowsLiveInput) { if !$0 { showControlGuide = false } }
            .sheet(isPresented: $showOnboarding) {
                OnboardingView { onboardingDismissed = true }
            }
            .sheet(isPresented: $showWhatsNew, onDismiss: whatsNewDismissed) {
                if let version = whatsNewPending, let release = WhatsNewCatalog.release(version) {
                    WhatsNewView(release: release, platform: WhatsNewPlatform.current) { showWhatsNew = false }
                        .onAppear { whatsNewSheetVisible = true }
                }
            }
        }
        .ignoresSafeArea(edges: fullScreenSurface ? .all : [])
        .statusBarHidden(fullScreenSurface)
        .overlay(alignment: .bottom) { WorkspaceWindowShowStatus(model: model.workspace) }
        .persistentSystemOverlays(fullScreenSurface ? .hidden : .automatic)
        .overlay {
            if route == .sessionHome {
                ZStack {
                    Color(horizontalSizeClass == .regular ? .systemGroupedBackground : .systemBackground)
                        .ignoresSafeArea()
                    IdleView(receiver: model.receiver, wakeConnect: model.wakeConnect, showSettings: $showSettings,
                             onExploreDemo: { enterDemo() }, keptSession: keptSessionHome)
                }
            }
        }
        .overlay {
            if sessionActions.isPresented {
                let host = model.workspace.hostName
                SessionActionsOverlay(
                    macName: host.isEmpty ? String(localized: "your Mac") : host,
                    workspace: model.workspace,
                    actions: ReceiverSessionActionsPolicy.actions(surfaceRetained: showsReceiverSurface,
                                                                  presentation: model.presentation,
                                                                  canLockMac: model.workspace.canLockMac,
                                                                  canRearrangeControls: controlStore.canRearrangeControls),
                    onAction: { chooseSessionAction($0) },
                    onCancel: { dismissSessionActions() })
                .transition(.opacity)
            }
        }
        // The session ended or left the screen under the overlay: close it, restore nothing.
        .onChange(of: sessionActionsAvailable) { available in
            // Rearrange Controls ends with the session; the order is already saved.
            if !available { controlStore.setRearrangingControls(false) }
            guard !available, sessionActions.isPresented else { return }
            withAnimation(sessionActionsAnimation) { sessionActions.sessionEnded() }
        }
        // Done (or the session ending): the keyboard comes back if it was open and still can.
        .onChange(of: controlStore.rearrangingControls) { on in
            guard !on else { return }
            if keyboardBeforeRearrange, keyboardAvailable, inputReachesMac { keyboardActive = true }
            keyboardBeforeRearrange = false
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
        // Settings (shake) over the overlay: Cancel first, so it isn't still up behind Settings.
        .onChange(of: showSettings) { shown in
            if shown, sessionActions.isPresented { dismissSessionActions() }
            // Settings never opens over the Rearrange Controls sheet (a shake is ignored then).
            if shown, controlStore.rearrangingControls { showSettings = false }
        }
        // Auto-hide waits while the overlay is up and starts over when it closes, however it closes.
        .onChange(of: sessionActions.isPresented) { controlStore.setSessionActionsOpen($0) }
        // Lock Mac: closing or opening the overlay, or leaving Settings, ends any wait and clears an old result.
        .onChange(of: sessionActions.isPresented) { _ in endLockMacFlow() }
        .onChange(of: showSettings) { shown in if !shown { endLockMacFlow() } }
        // The Mac's answer to Request Control, or the session going away, moves the Lock Mac flow on.
        .onChange(of: controlStore.sessionInputState) { _ in model.workspace.lockFlowInputsChanged() }
        .onChange(of: model.receiver.session.allowsLiveInput) { _ in model.workspace.lockFlowInputsChanged() }
        .onReceive(NotificationCenter.default.publisher(for: .meowOpenWindowOverview)) { _ in
            showSettings = false
            model.workspace.openOverview()
        }
        // A real session always wins: a Mac connecting ends the demo.
        .onChange(of: showsReceiverSurface) { shown in
            if shown { exitDemo() }
        }
        // SwiftUI forwards this to the hosting controller's
        // `preferredScreenEdgesDeferringSystemGestures` and invalidates it
        // (`setNeedsUpdateOfScreenEdgesDeferringSystemGestures`) whenever the
        // value changes. Deferral only makes the FIRST edge swipe reach the
        // remote Mac; a second swipe still opens Control Center, the Home
        // indicator etc. Never while input is off or outside the surface.
        .defersSystemGestures(on: deferredSystemGestureEdges)
        // Compact window: a sheet. Roomy window: full screen, so the split view
        // has the width for its sidebar (a form sheet would collapse it). The
        // style is decided once, when Settings opens (`settingsStyleLatch`):
        // a fold while it is open must not dismiss one presentation while
        // presenting the other.
        .sheet(isPresented: settingsPresentationStyle == .sheet ? $showSettings : .constant(false)) {
            settingsView
        }
        .fullScreenCover(isPresented: settingsPresentationStyle == .fullScreen ? $showSettings : .constant(false)) {
            settingsView
        }
        .onChange(of: showSettings) { shown in
            settingsStyleLatch = shown ? SettingsPresentationStyle.style(roomy: controlStore.isPad) : nil
        }
        // One sheet for the whole secure pairing ceremony on every transport
        // (LAN, USB, Remote): SAS → waiting for the other device. The Remote
        // sheet owns the waiting presentation while its own attempt is running.
        .sheet(isPresented: Binding(
            get: {
                let prompt = model.receiver.pairingPrompt
                // After What's New has finished stepping aside for it: never dropped mid-dismissal.
                return !whatsNewSheetVisible && (prompt.pending != nil
                    || (prompt.confirmedLocally != nil && model.receiver.remotePairingState != .connecting))
            },
            set: { _ in }),
               onDismiss: { model.receiver.pairingPrompt.notePresentationDismissed() }) {
            PairingConfirmationSheet(prompt: model.receiver.pairingPrompt)
        }
        .sessionInvitationPrompt(receiver: model.receiver, waits: whatsNewSheetVisible, unified: unified)
        .onChange(of: model.receiver.pairingSuccessCount) { count in
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            if unified {
                UIAccessibility.post(notification: .announcement, argument: String(localized: "Paired."))
                return
            }
            UIAccessibility.post(notification: .announcement,
                                 argument: String(localized: "Paired successfully. You can now connect to this Mac."))
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { showPairedToast = true }
            Task {
                try? await Task.sleep(nanoseconds: 2_800_000_000)
                // A newer success restarts the clock instead of being cut short.
                guard count == model.receiver.pairingSuccessCount else { return }
                withAnimation(.easeInOut(duration: 0.25)) { showPairedToast = false }
            }
        }
        .overlay(alignment: .top) {
            ClipboardBanner(clipboard: model.workspace.clipboard)
                .padding(.top, 8)
                .padding(.horizontal, 16)
        }
        .overlay(alignment: .top) {
            if let on = model.workspace.privacyShieldNotice, !privacyNoticeDismissed {
                let dismissNotice = { withAnimation(.easeOut(duration: 0.2)) { privacyNoticeDismissed = true } }
                HStack(spacing: 8) {
                    Label(on ? "Privacy Shield is on: the Mac's screen is covered" : "Privacy Shield is off: the Mac's screen shows this session",
                          systemImage: on ? "eye.slash.fill" : "eye")
                        .font(.footnote.weight(.semibold))
                    BannerCloseButton(onDismiss: dismissNotice)
                }
                .padding(.leading, 14).padding(.trailing, 4)
                .background(.regularMaterial, in: Capsule())
                .dismissibleSessionNotice(onDismiss: dismissNotice)
                .padding(.top, 52).padding(.horizontal, 16)
                .transition(slideTransition(from: .top))
            }
        }
        .task(id: trackpadGuideContext) {
            guard let inWindow = trackpadGuideContext else { model.receiver.stopTrackpadLayout(); return }
            while !Task.isCancelled {
                model.receiver.requestTrackpadLayout(inWindow: inWindow)
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onDisappear { model.receiver.stopTrackpadLayout() }
        .animation(.easeInOut(duration: 0.25), value: model.workspace.privacyShieldNotice)
        .onChange(of: model.workspace.privacyShieldNotice) { _ in privacyNoticeDismissed = false }
        .onChange(of: model.receiver.videoEnabled) { enabled in
            if enabled { videoOffChoiceDismissed = false }
        }
        .task(id: showsVideoOffChoice && route == .receiver && !showSettings && !whatsNewOnScreen) {
            guard showsVideoOffChoice, route == .receiver, !showSettings, !whatsNewOnScreen else { return }
            try? await Task.sleep(for: .seconds(voiceOverEnabled ? 30 : 12))
            guard !Task.isCancelled else { return }
            dismissVideoOffChoice()
        }
        .modifier(WorkspaceAppDropDialogs(model: model.workspace, onRequestControl: { _ = requestInputFromPrompt() }))
        .modifier(WorkspaceDragGuard(model: model.workspace))
        // The Mac's screen is locked: nothing of it shows, over every mode and pane (SECURITY.md).
        .overlay {
            if macLockedCoverShowing {
                MacLockedCover(notice: MacLockedCoverPolicy.coverNotice(model.receiver.macLock),
                               macName: model.workspace.hostName,
                               lockFlow: model.lockScreenFlow,
                               onSettings: { keyboardActive = false; showSettings = true },
                               onBackToHome: coverHomeAvailable ? { leaveCoverForHome() } : nil,
                               onShowLockScreen: { model.showLockScreen() },
                               onHideLockScreen: { keyboardActive = false; model.hideLockScreen() },
                               onCancelLockScreen: { keyboardActive = false; model.cancelLockScreen() },
                               onDisconnect: { model.receiver.disconnect() })
                    .transition(.opacity)
            }
        }
        // The Mac said its own lock screen is up here: the picture shows (fresh frames), plus this.
        .overlay(alignment: .top) {
            if lockScreenShowing, route != .sessionHome {
                LockScreenBanner(keyboardAvailable: keyboardAvailable && inputReachesMac,
                                 onKeyboard: { if keyboardAvailable, inputReachesMac { keyboardActive.toggle() } },
                                 onHide: { keyboardActive = false; model.hideLockScreen() })
                    .padding(.top, 8)
                    .transition(slideTransition(from: .top))
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.receiver.macLock)
        // Leaving the app: the cover is there at once (no fade), before iOS takes its snapshot.
        .animation(scenePhase == .active ? .easeOut(duration: 0.15) : nil, value: macLockedCoverShowing)
        .modifier(WorkspaceLeaveExtendConfirmation(model: model.workspace))
        .overlay(alignment: .top) {
            if showPairedToast {
                PairedToast()
                    .padding(.top, 12)
                    .padding(.horizontal, 16)
                    .transition(slideTransition(from: .top))
            }
        }
        // The Mac is connected but can't share its screen yet: say why, instead of a silent black screen.
        .modifier(MacPermissionCoverOverlay(
            receiver: model.receiver, macName: model.workspace.hostName, sessionOnScreen: coverSessionOnScreen,
            unified: unified, onBackToHome: coverHomeAvailable ? { leaveCoverForHome() } : nil))
        // The Mac's displays are asleep: no stale picture, and one explicit way to wake it (#255).
        .modifier(MacAsleepCoverOverlay(
            receiver: model.receiver, macName: model.workspace.hostName, sessionOnScreen: coverSessionOnScreen,
            onSettings: { keyboardActive = false; showSettings = true },
            onBackToHome: coverHomeAvailable ? { leaveCoverForHome() } : nil))
        .onChange(of: model.receiver.displayModeConfirmationGeneration) { _ in
            haptics.play(.confirmation)
            if !model.workspace.windowMode, let mode = model.receiver.confirmedDisplayMode { lastDesktopMode = mode }
        }
        // The lock screen going away (Hide, or the Mac unlocking) closes the keyboard it opened.
        .onChange(of: lockScreenShowing) { showing in
            // Either way the open keyboard closes: the ordinary one never types on the lock
            // screen, and the lock screen's never types on the desktop.
            keyboardActive = false
            _ = showing
        }
        .onChange(of: keyboardActive) { active in
            keyboardForLockScreen = active && lockScreenShowing
        }
        // The Mac locked: whatever keyboard was open closes (the cover is up).
        .onChange(of: model.receiver.macLock != nil) { locked in
            if locked { keyboardActive = false }
        }
        // Keystrokes the Mac refused (typed for the lock screen after it unlocked, for example):
        // said in one line, never silently lost.
        .overlay(alignment: .top) {
            if let notice = model.lockScreenInputNotice {
                Label(notice, systemImage: "keyboard.badge.exclamationmark")
                    .font(.footnote.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.horizontal, 16)
                    .padding(.top, 60)
                    .transition(slideTransition(from: .top))
                    .accessibilityAddTraits(.isStaticText)
                    .accessibilityIdentifier("lockScreenInputNotice")
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.lockScreenInputNotice)
        // Below the force floor → blocking gate. Setter is a no-op: the user
        // cannot dismiss it, only update.
        .fullScreenCover(item: Binding(get: { whatsNewSheetVisible ? nil : requiredUpdate }, set: { _ in })) { update in
            UpdateRequiredView(update: update)
        }
        // At/above the floor but behind the recommended version → soft nag.
        .alert("Update available",
               isPresented: Binding(get: { recommendedUpdate != nil && !whatsNewSheetVisible },
                                    set: { if !$0 { nagDismissed = true } })) {
            Button("Update") {
                if let update = recommendedUpdate { UIApplication.shared.open(update.url) }
            }
            Button("Later", role: .cancel) { nagDismissed = true }
        } message: {
            if let update = recommendedUpdate { Text(update.message) }
        }
        // Presentable before video ever starts — a headless Mac has no
        // physical display for the receiver to fall back on, so this is
        // the only place the choice can be made. "Use Extend" sends the
        // EXISTING `displayModeRequest`; the Mac remains authoritative for
        // the actual mode change.
        .alert("Mirror isn't available yet",
               isPresented: Binding(get: { model.receiver.mirrorUnavailable && !whatsNewOnScreen }, set: { _ in })) {
            Button("Use Extend") {
                model.receiver.acceptMirrorUnavailableOffer()
            }
            // Keeps the session: the Mac goes on watching for its display and
            // starts Mirror by itself when one is back (#255).
            Button("Wait", role: .cancel) {
                model.receiver.waitForMirrorDisplay()
            }
            Button("Disconnect", role: .destructive) {
                model.receiver.declineMirrorUnavailableOffer()
            }
        } message: {
            // Says only what the Mac reported: no usable display. It can be asleep,
            // still waking or switched off, not only a closed lid (#255).
            Text("The Mac hasn't reported a usable display. You can wait for it to become available or use Extend.")
        }
        // Distinct from the offer above: this fires when Mirror was
        // requested while ALREADY confirmed extending — the user is
        // already using Extend, so there is nothing to offer, only to
        // explain. Purely informational (one dismiss button, no wire
        // reply) — the Mac already stayed on Extend on its own.
        .alert("Mirror isn't available",
               isPresented: Binding(get: { model.receiver.mirrorRejectedWhileExtending && !whatsNewOnScreen }, set: { _ in })) {
            Button("OK") { model.receiver.dismissMirrorRejection() }
        } message: {
            Text("Mirror requires an active physical display.")
        }
        // Asked once per mobile-data episode, never blocking: the stream
        // keeps running whatever the answer, and the answer stays
        // changeable in Settings ▸ Display ▸ Use Less Data.
        .alert("This connection may use mobile data. Save data automatically?",
               isPresented: Binding(get: { showDataSuggestion && !whatsNewOnScreen }, set: { showDataSuggestion = $0 })) {
            Button("Yes") { ReceiverAdaptiveState.shared.recordSuggestion(answer: .saveData).save() }
            Button("No", role: .cancel) { ReceiverAdaptiveState.shared.recordSuggestion(answer: .keepQuality).save() }
        } message: {
            Text("You can change this later in Settings ▸ Display ▸ Use Less Data.")
        }
        .onReceive(NotificationCenter.default.publisher(for: ReceiverAdaptiveState.suggestionNotification)) { _ in
            showDataSuggestion = true
        }
        .task { await versionGate.check() }
        // Merge the connected Mac's compatibility signal into the same gate.
        .onReceive(model.receiver.$peerSignal) { versionGate.applyPeer($0) }
        .onReceive(NotificationCenter.default.publisher(for: .deviceDidShake)) { _ in
            // Not over the Rearrange Controls sheet, which keeps input from the Mac until it has gone,
            // nor over What's New (a second sheet would wait behind it, or be dropped).
            guard !controlStore.rearrangingControls, !whatsNewOnScreen else { return }
            haptics.play(.settings)
            showSettings = true
        }
        .onChange(of: scenePhase) { phase in
            Log.info("scenePhase -> \(String(describing: phase))")
            switch phase {
            case .active:
                model.sceneDidActivate()
                ReceiverModel.publishEffectiveRefresh()
                // Copied in another app meanwhile? (Reading may make iOS ask; see Settings ▸ Clipboard.)
                model.workspace.clipboard.checkLocal(automatic: true)
            case .background:
                // The Mac's lock screen isn't left live behind the app: it ends (the cover is
                // already up while inactive), and the Mac sends no more of its frames.
                if lockScreenShowing || model.lockScreenFlow.isShowing { model.hideLockScreen() }
                model.sceneDidBackground()
            default: break
            }
            // M4: never hold the keyboard responder while backgrounded.
            if phase != .active { keyboardActive = false }
        }
        // Input stops while the surface can't be used: the app inactive or in
        // the background, Home or Session Actions over it, or Picture in Picture.
        .onAppear { model.receiver.setLocalInputSurfaceOpen(localInputSurfaceOpen) }
        .onChange(of: localInputSurfaceOpen) { model.receiver.setLocalInputSurfaceOpen($0) }
        .onAppear { model.pictureInPicture.update(pictureInPictureConditions) }
        .onChange(of: pictureInPictureConditions) { model.pictureInPicture.update($0) }
        // The receiver surface is covered while the picture is in the
        // floating window; typing into it blind makes no sense.
        .onChange(of: model.pictureInPicture.isShowingWindow) { showing in
            if showing { keyboardActive = false }
        }
        // M4: close the keyboard the moment it stops being usable — peer too
        // old, capture paused, or the session ended.
        .onChange(of: keyboardAvailable) { available in
            if !available { keyboardActive = false }
        }
        // Caret-following Zoom While Typing: the Mac reads the focused text
        // caret only while the keyboard is up (a Mac that predates it never
        // gets this message).
        .onChange(of: shownKeyboardRect != nil) { open in
            model.receiver.sendKeyboardState(open: open)
        }
        // A closed keyboard leaves no place behind, even if the surface that reported it was
        // rebuilt meanwhile and couldn't say it closed (unlocking from the lock screen).
        .onChange(of: keyboardActive) { active in
            if !active { keyboardVisibleRect = nil }
        }
        // Resume reopens the keyboard that was open when Home was chosen.
        .onChange(of: model.presentation.surfaceInteractive) { interactive in
            guard interactive else { return }
            if keyboardBeforeHome, keyboardAvailable, inputReachesMac { keyboardActive = true }
            keyboardBeforeHome = false
        }
        // Allow Input OFF must close the keyboard responder too — it's the
        // one interactive element the video-layer hit-testing gate above
        // doesn't cover (it's activated programmatically, not by a touch
        // that gate would have blocked).
        .onChange(of: inputReachesMac) { allowed in
            #if DEBUG
            // Checkpoint A (SwiftUI side) — remove once root-caused.
            Log.info("inputTrace: controlStore.preferences.allowInput -> \(allowed) "
                     + "displayState=\(model.receiver.displayState)")
            #endif
            if !allowed { keyboardActive = false }
            if !allowed { model.workspace.clearTrackpadPeek() }
        }
        .onAppear {
            inputPrompt.setSessionLive(model.receiver.session.allowsLiveInput)
            // Actions the Mac carries out (Stage Manager, Lock Mac) follow its confirmed decision.
            model.workspace.controlState = { [weak controlStore] in controlStore?.sessionInputState ?? .off }
            model.workspace.requestControl = { _ = requestInputFromPrompt() }
            model.workspace.requestControlForWindowShow = { requestInputFromPrompt() }
            model.workspace.withdrawControlForWindowShow = { [weak receiver = model.receiver] in
                receiver?.requestAllowInput(false)
            }
            model.workspace.autoPan = WorkspaceAutoPanWire(controlStore.preferences.autoPan)
        }
        .onChange(of: controlStore.preferences.autoPan) { model.workspace.autoPan = WorkspaceAutoPanWire($0) }
        .onChange(of: model.receiver.session.allowsLiveInput) { live in
            withAnimation { inputPrompt.setSessionLive(live) }
        }
        .onChange(of: controlStore.sessionInputState) { state in
            withAnimation { inputPrompt.inputStateChanged(state, now: uptime) }
        }
        // A live session that settles view only offers Request Control once, without waiting
        // for a blocked touch (#255). The pause lets an Always Allow grant arrive first.
        .task(id: viewOnlyOfferPending) {
            guard viewOnlyOfferPending else { return }
            try? await Task.sleep(nanoseconds: UInt64(ReceiverInputPrompt.viewOnlyOfferDelay * 1_000_000_000))
            guard !Task.isCancelled, viewOnlyOfferPending else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                _ = inputPrompt.offerForViewOnlySession(userTurnedOff: controlStore.userTurnedOffInput)
            }
        }
        // Fades the prompt once its time is up; each new attempt moves the
        // deadline and restarts this. An offer that waits for an answer has no deadline.
        .task(id: inputPrompt.visibleUntil) {
            let delay = inputPrompt.visibleUntil - uptime
            guard inputPrompt.kind != nil, delay.isFinite else { return }
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64((delay + 0.05) * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) { inputPrompt.tick(now: uptime) }
        }
        .onChange(of: controlStore.preferences.allowLocalViewNavigation) { allowed in
            if !allowed { controlStore.setMoveViewActive(false) }
        }
        // Window view and Move View are exclusive: Move View's zoom would pull the pane chrome off the picture (#92).
        .onChange(of: model.workspace.windowMode) { active in
            controlStore.setWindowViewActive(active)
        }
        .onAppear { controlStore.setWindowViewActive(model.workspace.windowMode) }
        #if DEBUG
        .onAppear {
            Log.info("inputTrace: ReceiverScreen onAppear allowInput=\(controlStore.preferences.allowInput) "
                     + "displayState=\(model.receiver.displayState) connected=\(model.receiver.connected)")
        }
        #endif
        // The deliberate "screen off" signal: locking the device makes
        // protected data unavailable (a plain app switch doesn't). This is
        // what separates "put the iPhone to sleep — end the session now"
        // from "peeked at a message — keep the session alive".
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            Log.info("protected data will become unavailable (device locking)")
            model.deviceWillLock()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            Log.info("protected data available again (device unlocked)")
            model.deviceDidUnlock()
        }
        // Swiping the app away in the switcher (while we're still running)
        // grants a ~5s notice — enough for a clean goodbye so the Mac ends
        // the session at once. A kill without notice is covered Mac-side:
        // dead apps stop accepting redials, so the silence grace fires.
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.willTerminateNotification)) { _ in
            model.appWillTerminate()
        }
        .onChange(of: model.receiver.connected) { isConnected in
            // The first valid connection retires the onboarding hint for good.
            if isConnected {
                hasConnectedBefore = true
                showOnboarding = false
                // The picture appears without any action here: say so.
                let host = model.workspace.hostName
                UIAccessibility.post(notification: .announcement,
                                     argument: host.isEmpty ? String(localized: "Connected")
                                                            : String(localized: "Connected to \(host)"))
            }
        }
        .onChange(of: screenAwakeInputs) { ScreenAwakeController.shared.update($0) }
        .onAppear {
            ScreenAwakeController.shared.update(screenAwakeInputs)
            model.receiver.onReceiverUIPreferences = { update in
                controlStore.applyRemote(update)
            }
            controlStore.onInputResetRequested = {
                model.receiver.sendCancelActiveInput()
            }
            // The connected Mac is authoritative for input consent (a
            // security-relevant, Mac-owned decision) — its confirmed state
            // always wins over whatever this receiver had stored, so there
            // is exactly one source of truth once connected. See
            // `ReceiverControlStore.applySessionInputState`.
            model.receiver.onAllowInputStateChange = { [weak workspace = model.workspace] state in
                controlStore.applySessionInputState(state)
                workspace?.windowShowControlChanged(state)
                if state != .allowed { workspace?.clearTrackpadPeek() }
            }
            #if DEBUG
            if Self.chromeFixtureEnabled {
                // The inner geometry can prepare the simulated session before this
                // callback is installed. Publish its grant again once it can be observed.
                model.receiver.applyAllowInputStateChangeUpdate(.allowed)
                return
            }
            #endif
            // Control is the Mac's decision for one session: never restored from a previous
            // launch (the stored preference said Allowed while the Mac would drop the input).
            controlStore.applySessionInputState(.off)
            model.receiver.setReceiverUIPreferencesForHello(
                trayEnabled: controlStore.preferences.trayEnabled,
                keyboardButtonEnabled: controlStore.preferences.keyboardButtonEnabled)
            model.receiver.announceReceiverPreferences(controlStore.preferences)
            model.receiver.primeAudioPreference(controlStore.preferences.audioPreferred)
            model.start()
            // Show the first-run hint unless the device has connected before
            // or the user already dismissed it.
            if !unified && !hasConnectedBefore && !onboardingDismissed {
                showOnboarding = true
            }
            // Decided at launch, before anything marked this device as used (`WhatsNewLaunch`).
            whatsNewPending = WhatsNewLaunch.pending
            presentWhatsNewSoon()
        }
        .onChange(of: route) { _ in presentWhatsNewSoon() }
        .onChange(of: showSettings) { _ in presentWhatsNewSoon() }
        .onChange(of: showOnboarding) { _ in presentWhatsNewSoon() }
        .onChange(of: sessionPromptWaiting) { _ in presentWhatsNewSoon() }
        .onChange(of: whatsNewMustYield) { mustYield in
            if WhatsNewPresentation.mustStepAside(attentionNeeded: mustYield), showWhatsNew {
                // Never in front of a pairing, an invitation or an update: unread, it comes back
                // on Home with no session (or at the next launch).
                whatsNewInterrupted = true
                whatsNewMayCoverSession = false
                showWhatsNew = false
            } else {
                presentWhatsNewSoon()
            }
        }
        // Nor kept after the session ends: the next Mac says for itself.
        .onChange(of: model.receiver.connected) { connected in
            if !connected {
                controlStore.applySessionInputState(.off)
                videoOffChoiceDismissed = false
            }
        }
        .onChange(of: controlStore.preferences) { preferences in
            model.receiver.setReceiverUIPreferencesForHello(
                trayEnabled: preferences.trayEnabled,
                keyboardButtonEnabled: preferences.keyboardButtonEnabled)
            model.receiver.announceReceiverPreferences(preferences)
        }
    }
}

#if DEBUG
extension ReceiverScreen {
    fileprivate static let chromeFixtureEnabled =
        ProcessInfo.processInfo.environment["MEOW_UITEST_RECEIVER_CHROME"] == "1"
    private static let chromeFixtureTracesPointerButtons = chromeFixtureEnabled
        && ProcessInfo.processInfo.environment["MEOW_UITEST_POINTER_BUTTONS"] == "1"
    fileprivate static let chromeFixtureRoomy = chromeFixtureEnabled
        && ProcessInfo.processInfo.environment["MEOW_UITEST_RECEIVER_ROOMY"] == "1"
    fileprivate static let chromeFixtureLandscapeSide: LandscapeTraySide? = chromeFixtureEnabled
        ? ProcessInfo.processInfo.environment["MEOW_UITEST_RECEIVER_LANDSCAPE"].flatMap(LandscapeTraySide.init(rawValue:))
        : nil
    private static let chromeFixtureWindow = CatalogWindowItem(
        id: 310, generation: 1, bundleID: "com.google.Chrome", app: "Google Chrome",
        title: "Google Chrome", width: 1120, height: 690, minimized: false, active: true)
    private static let chromeFixtureDefaults = {
        let suite = "uitest.receiverChrome"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }()

    private func updateChromeFixtureViewport(_ size: CGSize) {
        guard size.width >= 1, size.height >= 1 else { return }
        if !model.receiver.session.allowsLiveInput {
            prepareChromeFixture(viewport: size)
        } else if model.receiver.videoEnabled {
            setChromeFixtureVideo(true, viewport: size)
        }
    }

    /// Feed the real receiver and workspace UI a session without opening a listener.
    private func prepareChromeFixture(viewport: CGSize) {
        let workspace = model.workspace
        let receiver = model.receiver
        let features: Set<String> = [WindowWorkspaceWire.welcomeFeature, WindowWorkspaceWire.floatFeature,
                                     WorkspaceTrackpadWire.feature, WireMessage.scrollAtCursor,
                                     AppMenuWire.welcomeFeature]
        workspace.menus.send = { [weak menus = workspace.menus] request in
            guard request["type"] as? String == WireMessage.menuRequest,
                  let path = request["path"] as? [Int] else { return false }
            let items = path.isEmpty ? [AppMenuEntry(index: 1, title: "File"), AppMenuEntry(index: 2, title: "Edit")]
                : [AppMenuEntry(index: 1, title: "New Window")]
            let reply = AppMenuReply(tile: request["tile"] as? String, path: path, app: "Google Chrome",
                                    items: items, ok: true, error: nil, req: request["req"] as? Int)
            Task { @MainActor in menus?.apply(reply) }
            return true
        }
        workspace.apply(.connected(peerID: "uitest-chrome-mac"))
        workspace.apply(.features(features))
        workspace.apply(.catalog(WorkspaceCatalogMessage(host: nil, windows: [Self.chromeFixtureWindow], apps: [], installed: [],
                                                         unavailable: false, displays: UITestOverviewFixture.displays)))
        workspace.apply(.mode(window: true))
        workspace.choose(workspace.displayWindow(UITestOverviewFixture.displays[0]), asNewTile: false)
        if let desktop = workspace.layout.orderedTileIDs.first { publishChromeFixtureFocus(desktop) }
        receiver.noteWorkspaceEvent(.features(features))
        receiver.noteWorkspaceEvent(.mode(window: true))
        receiver.applyMacProtocolVersionUpdate(WireProtocol.version)
        receiver.applyAllowInputStateChangeUpdate(.allowed)
        if Self.chromeFixtureTracesPointerButtons {
            receiver.onFixturePointerButton = { button in
                DispatchQueue.main.async { chromeFixturePointerButtons.append(button) }
            }
        }
        setChromeFixtureVideo(true, viewport: viewport)
        var session = ReceiverSessionState()
        _ = session.connectionEstablished()
        receiver.applyUISessionSnapshot(session)
        receiver.applyConnectedUIMirrorFields(true)
        controlStore.update {
            $0.autoHideEnabled = false
            $0.arrowKeysEnabled = true
            $0.naturalTouchHintShown = true
            $0.edgeScrolling = .off
            if Self.chromeFixtureTracesPointerButtons {
                $0.inputMode = .direct
                $0.touchStyle = .natural
            }
            if Self.chromeFixtureRoomy {
                $0.padControlLayout = .strip
                $0.padMainEdge = .trailing
                $0.padFunctionEdge = .trailing
            }
        }
    }

    // The Mac's Window stream is composed to the receiver viewport. A fixed
    // desktop aspect ratio would letterbox the workspace and its Trackpad tab.
    private func setChromeFixtureVideo(_ enabled: Bool, viewport: CGSize) {
        model.receiver.applyVideoStateUpdate(width: enabled ? Int(viewport.width.rounded()) : nil,
                                             height: enabled ? Int(viewport.height.rounded()) : nil,
                                             enabled: enabled)
    }

    private func chromeFixtureMenu(viewport: CGSize) -> some View {
        let workspace = model.workspace
        return VStack {
            Menu {
                Menu("Panes") {
                    Button("Add Trackpad Tab") { workspace.addTrackpadTab() }
                    Button("Show Trackpad Tab") { selectChromeFixtureTab(trackpad: true) }
                    Button("Show Full Desktop") { selectChromeFixtureTab(trackpad: false) }
                    Button("Add Google Chrome Pane") {
                        workspace.choose(Self.chromeFixtureWindow, asNewTile: true)
                        if let tile = workspace.layout.orderedTileIDs.first(where: {
                            workspace.layout.tiles[$0]?.source?.windowID == Self.chromeFixtureWindow.id
                        }) {
                            publishChromeFixtureFocus(tile)
                        }
                    }
                    Button("Float Display Pane") {
                        if let pane = workspace.layout.orderedTileIDs.last { workspace.floatPane(pane) }
                    }
                }
                Menu("Controls") {
                    Button("Set Rail Left") { setChromeFixtureRail(.left) }
                    Button("Set Rail Right") { setChromeFixtureRail(.right) }
                    Button("Toggle Controls") { controlStore.update { $0.trayCollapsed.toggle() } }
                    Button("Enable Auto-hide") { controlStore.update { $0.autoHideEnabled = true } }
                    if Self.chromeFixtureTracesPointerButtons {
                        Button("Revoke Control") { model.receiver.applyAllowInputStateChangeUpdate(.off) }
                    }
                }
                Button("Toggle Video") {
                    let enabled = !model.receiver.videoEnabled
                    videoOffChoiceDismissed = !enabled
                    setChromeFixtureVideo(enabled, viewport: viewport)
                }
            } label: {
                Image(systemName: "testtube.2")
                    .padding(12)
                    .background(.regularMaterial, in: Capsule())
                    .accessibilityLabel("Receiver QA")
            }
            .accessibilityIdentifier("receiverChromeFixtureMenu")
            if Self.chromeFixtureTracesPointerButtons {
                Text("Pointer button events")
                    .accessibilityIdentifier("receiverChromeFixturePointerButtons")
                    .accessibilityValue(chromeFixturePointerButtons.joined(separator: ";"))
                    .allowsHitTesting(false)
            }
            // What decides the tray's Auto-hide, for UI-test logs (Xcode Cloud keeps no screenshots).
            Text("Auto-hide state")
                .font(.system(size: 4))
                .accessibilityIdentifier("receiverChromeFixtureAutoHide")
                .accessibilityValue(controlStore.autoHideDebugState)
                .allowsHitTesting(false)
            Spacer()
        }
        .padding(.top, 68)
    }

    private func selectChromeFixtureTab(trackpad: Bool) {
        let workspace = model.workspace
        guard let tile = workspace.layout.tiles.values.first(where: { $0.tabs.contains(where: \.isTrackpad) }),
              let index = tile.tabs.firstIndex(where: { $0.isTrackpad == trackpad }) else { return }
        workspace.switchTab(tile.id, to: index)
        publishChromeFixtureFocus(tile.id)
    }

    private func publishChromeFixtureFocus(_ tile: String) {
        model.workspace.apply(.state(WorkspaceStateMessage(host: nil, tiles: [], active: tile,
                                                          hostFocus: .deliver, rejected: [:])))
    }

    private func setChromeFixtureRail(_ side: VerticalScrollEdge) {
        controlStore.update {
            $0.edgeScrolling = .manual
            $0.verticalScrollEdge = side
            $0.horizontalEdgeScrolling = true
        }
    }
}
#endif

/// UIKit remains authoritative for physical window safe-area insets even
/// while the streaming SwiftUI tree deliberately renders edge-to-edge.
/// `safeAreaInsetsDidChange` makes rotation updates immediate.
/// Reports this window's size and pixel scale whenever either changes: rotation, folding or
/// unfolding iPhone Duo, or resizing in Stage Manager or Split View. Reads the window itself,
/// not the screen, and never the device type.
private struct ReceiverWindowPanelProbe: UIViewRepresentable {
    let onChange: (CGSize, CGFloat) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.onChange = onChange
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.onChange = onChange
        view.publishIfNeeded()
    }

    final class ProbeView: UIView {
        var onChange: ((CGSize, CGFloat) -> Void)?
        private var lastSize: CGSize?
        private var lastScale: CGFloat?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            publishIfNeeded()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            publishIfNeeded()
        }

        func publishIfNeeded() {
            guard let window else { return }
            let size = window.bounds.size
            // Native pixels per point of the screen this window is on (its scene's screen, never
            // `UIScreen.main`), so a full-screen window announces exactly the screen's native size.
            let scale = window.windowScene?.screen.nativeScale ?? window.traitCollection.displayScale
            guard size != lastSize || scale != lastScale else { return }
            lastSize = size
            lastScale = scale
            // Avoid mutating SwiftUI state during representable updates.
            DispatchQueue.main.async { [weak self] in self?.onChange?(size, scale) }
        }
    }
}

private struct ReceiverSafeAreaProbe: UIViewRepresentable {
    let onChange: (ControlSafeInsets, LandscapeTraySide?) -> Void

    func makeUIView(context: Context) -> SafeAreaProbeView {
        let view = SafeAreaProbeView()
        view.isUserInteractionEnabled = false
        view.onChange = onChange
        return view
    }

    func updateUIView(_ view: SafeAreaProbeView, context: Context) {
        view.onChange = onChange
        view.publishIfNeeded()
    }

    final class SafeAreaProbeView: UIView {
        var onChange: ((ControlSafeInsets, LandscapeTraySide?) -> Void)?
        private var lastPublished: UIEdgeInsets?
        private var lastOrientation: UIInterfaceOrientation?

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            publishIfNeeded()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            publishIfNeeded()
        }

        func publishIfNeeded() {
            // The probe itself may be hosted in a zero/inset SwiftUI
            // representable. The window is the authoritative public source
            // for physical screen exclusions in current interface
            // coordinates, especially after landscape-side rotation.
            let insets = window?.safeAreaInsets ?? safeAreaInsets
            let orientation = window?.windowScene?.interfaceOrientation
            guard insets != lastPublished || orientation != lastOrientation else { return }
            lastPublished = insets
            lastOrientation = orientation
            let value = ControlSafeInsets(top: insets.top,
                                          leading: insets.left,
                                          bottom: insets.bottom,
                                          trailing: insets.right)
            let landscape: LandscapeInterfaceOrientation?
            switch orientation {
            case .landscapeLeft: landscape = .landscapeLeft
            case .landscapeRight: landscape = .landscapeRight
            default: landscape = nil
            }
            let notchSide = PhysicalNotchSide.forLandscape(landscape)
            // Avoid mutating SwiftUI state during representable updates.
            DispatchQueue.main.async { [weak self] in self?.onChange?(value, notchSide) }
            #if DEBUG
            Log.info("safeAreaTrace: window=\(String(describing: window?.bounds)) "
                     + "interfaceOrientation=\(String(describing: orientation)) insets=\(insets) "
                     + "notchSide=\(notchSide.map(String.init(describing:)) ?? "none")")
            #endif
        }
    }
}

extension ControlReservedRegion {
    /// The system's currently active reserved regions for `proxy`'s view,
    /// in that view's coordinate space (mirrored for right-to-left like the
    /// rest of the SwiftUI layout, which is the default the controls are
    /// positioned in). iOS 27.1 introduced them; earlier systems report none,
    /// which leaves the safe-area/notch fallback as the only input.
    static func active(in proxy: GeometryProxy) -> [ControlReservedRegion] {
        #if DEBUG
        // UI-test seam: a synthetic fold while `MEOW_UITEST_FOLD` is set (iOS/UITestFoldSeam.swift).
        if let fold = UITestFoldSeam.region(in: proxy) { return system(in: proxy) + [fold] }
        #endif
        return system(in: proxy)
    }

    private static func system(in proxy: GeometryProxy) -> [ControlReservedRegion] {
        // `#available` alone cannot keep older SDKs building: the compiler
        // must still resolve `reservedRegions`, which first ships in the
        // iOS 27.1 SDK. The compiler version cannot tell that SDK apart
        // either — Swift 6.4 is needed (Xcode 26.6 has 6.3.3), but Xcode
        // 27.0 also has Swift 6.4 with an iOS 27.0 SDK that lacks the API —
        // so the SwiftUI module version of the iOS 27.1 SDK (8.0.85.27)
        // decides. Any other toolchain compiles the empty fallback.
        #if compiler(>=6.4) && canImport(SwiftUI, _version: 8.0.85.27)
        guard #available(iOS 27.1, *) else { return [] }
        // The default query already omits inactive regions (a fold while
        // the device lies flat); filtering again keeps that explicit.
        let divisions = proxy.reservedRegions(kind: .division)
            .filter(\.isActive)
            .map { ControlReservedRegion(kind: .division, frame: $0.frame) }
        let occlusions = proxy.reservedRegions(kind: .occlusion)
            .filter(\.isActive)
            .map { ControlReservedRegion(kind: .occlusion, frame: $0.frame) }
        return divisions + occlusions
        #else
        return []
        #endif
    }
}

// MARK: - Session interruption overlay

/// The one interruption presentation, shared by Pause, Reconnecting and
/// Connection Lost. Same card mechanics as the original Pause overlay — the
/// receiver context stays visible underneath, the user is never thrown back
/// to the idle screen, and two overlays can never stack because the session
/// state exposes at most one interruption at a time.
struct ReceiverInterruptionOverlay: View {
    let interruption: ReceiverSessionInterruption
    let onReconnect: () -> Void
    let onBackToHome: () -> Void

    private func announce() {
        UIAccessibility.post(notification: .announcement, argument: "\(interruption.title). \(interruption.message)")
    }

    var body: some View {
        VStack(spacing: 8) {
            if interruption == .reconnecting {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .padding(.bottom, 2)
            }
            Text(interruption.title)
                .font(.headline)
            Text(interruption.message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
            if interruption.offersManualReconnect {
                Button("Reconnect", action: onReconnect)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 6)
            }
            // A stuck/failed/incompatible peer must not trap the user on
            // this screen forever — this cancels recovery for the current
            // target and returns to device selection without touching
            // pairing/trust (StreamReceiver.disconnect() below).
            if interruption.offersBackToHome {
                Button(interruption == .unrecoverable ? "Choose Another Mac" : "Back to Home", action: onBackToHome)
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .padding(.top, interruption.offersManualReconnect ? 0 : 6)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .foregroundStyle(.white)
        // Failed/incompatible states now have something to tap too; only
        // pause and active reconnection must not swallow touches the
        // receiver surface below might still want.
        .allowsHitTesting(interruption.offersManualReconnect || interruption.offersBackToHome)
        .animation(.snappy(duration: 0.2), value: interruption)
        .accessibilityElement(children: .contain)
        // Connection lost / reconnecting appears on its own: say it once per change.
        .onAppear { announce() }
        .onChange(of: interruption) { _ in announce() }
    }
}

// MARK: - Overflow marquee

/// One-line text that only animates when it doesn't fit: it clips, pauses,
/// slowly scrolls to reveal the end, pauses, and scrolls back. Fitting text
/// is static. With Reduce Motion, overflowing text is shrunk slightly and
/// tail-truncated instead of animating. Non-interactive, so taps pass through
/// to the enclosing Button.
struct OverflowMarqueeText: View {
    private struct WidthKey: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }

    let text: LocalizedStringKey
    var font: Font = .subheadline.weight(.semibold)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    init(_ text: LocalizedStringKey) { self.text = text }

    private static let fadeWidth: CGFloat = 12

    /// Masks only the text (the button's own background is untouched). While
    /// scrolling, each edge fades in proportion to how far the text has moved
    /// off it, so the resting position stays fully opaque; otherwise the mask
    /// is a plain clip.
    @ViewBuilder
    private var edgeFadeMask: some View {
        if animates {
            let fade = Self.fadeWidth
            let left = Double(min(1, max(0, -offset / fade)))
            let right = Double(min(1, max(0, (overflow + offset) / fade)))
            HStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(1 - left), .black],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: fade)
                Rectangle()
                LinearGradient(colors: [.black, .black.opacity(1 - right)],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: fade)
            }
        } else {
            Rectangle()
        }
    }

    private var overflow: CGFloat { max(0, textWidth - containerWidth) }
    private var animates: Bool { overflow > 1 && !reduceMotion }

    var body: some View {
        // Flexible base: takes the space offered, one line tall.
        Text(text)
            .font(font)
            .lineLimit(1)
            .minimumScaleFactor(reduceMotion ? 0.75 : 1)
            .opacity(reduceMotion ? 1 : 0)
            .background(GeometryReader { proxy in
                Color.clear.preference(key: WidthKey.self, value: proxy.size.width)
            }.hidden())
            .onPreferenceChange(WidthKey.self) { containerWidth = $0 }
            .overlay(alignment: .leading) {
                if !reduceMotion {
                    Text(text)
                        .font(font)
                        .lineLimit(1)
                        .fixedSize()
                        .offset(x: offset)
                        .background(GeometryReader { proxy in
                            Color.clear.preference(key: TextWidthKey.self, value: proxy.size.width)
                        })
                        .onPreferenceChange(TextWidthKey.self) { textWidth = $0 }
                }
            }
            .mask { edgeFadeMask }
            .accessibilityLabel(text)
            .task(id: animates ? overflow : 0) {
                offset = 0
                guard animates else { return }
                let duration = Double(overflow) / 24
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    guard !Task.isCancelled else { break }
                    withAnimation(.linear(duration: duration)) { offset = -overflow }
                    try? await Task.sleep(nanoseconds: UInt64((duration + 1.0) * 1_000_000_000))
                    guard !Task.isCancelled else { break }
                    withAnimation(.linear(duration: duration)) { offset = 0 }
                    try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
                }
            }
    }

    private struct TextWidthKey: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }
}

// MARK: - Idle view (no Mac connected) — regular iOS look, follows light/dark

/// What Home shows and does while a session is kept behind it (#121).
struct KeptSessionHome {
    let macName: String
    /// The session's interruption, if any, titles the card instead.
    let interruption: ReceiverSessionInterruption?
    /// Its clipboard sharing, for the card's note (`KeptSessionClipboardNote`).
    let clipboard: ClipboardModel
    let onResume: () -> Void
}

/// One line under the kept-session card's title while copies still go to the Mac on their own.
private struct KeptSessionClipboardNoteView: View {
    @ObservedObject var clipboard: ClipboardModel
    let macName: String

    var body: some View {
        if let text = KeptSessionClipboardNote.text(keptSession: true, canSendToMac: clipboard.canSendToMac,
                                                    autoSend: clipboard.autoSend, macName: macName) {
            Label(text, systemImage: "doc.on.clipboard")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("keptSessionClipboardNote")
        }
    }
}

/// Home adapts the same discovery, pairing, wake and kept-session state for
/// both interfaces. Sheets and destructive confirmations have a single owner.
struct IdleView: View {
    @AppStorage(DesignExperience.defaultsKey) private var design = DesignExperience.classic.rawValue
    @State private var previewMode = DisplayPreviewMode.mirror
    @State private var pairingStarted = false
    @State private var pairingInterrupted = false
    @State private var pairingRowID: String?
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast
    private var unified: Bool { design == DesignExperience.unified.rawValue }

    @Environment(\.usesReceiverGlass) private var usesGlass
    @ObservedObject var receiver: StreamReceiver
    @ObservedObject var wakeConnect: WakeConnectCoordinator
    @Binding var showSettings: Bool
    let onExploreDemo: () -> Void
    /// Home over a kept session: a card to go back to it, and one session at a time.
    var keptSession: KeptSessionHome?
    @State private var showRemoteAccessSetup = false
    @State private var showRemotePairing = false
    @State private var homeSheet: HomeSheet?
    @State private var remoteEditPeerID: String?
    /// Bumped when remote details change so the (non-observable) store is re-read.
    @State private var remoteRefresh = 0
    /// How each Mac's last Remote Access knock ended: the row's reason after a failed Connect.
    @ObservedObject private var knockOutcomes = RemoteKnockOutcomes.shared
    @State private var forgetConfirmation = PeerForgetPrompt()
    // Cat Mode's only effect here: a purely decorative paw accent next to
    // the MeowDisplay wordmark. Reads straight from storage rather than
    // going through `CatMode.resolveEnabled` — this value is only ever
    // written by SettingsView's already-gated toggle, so it can't be true
    // while locked.
    @AppStorage(CatMode.enabledDefaultsKey) private var catModeEnabled = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Paired Macs, read from the trust store's in-memory pin snapshot (no
    /// Keychain or network I/O). Re-read whenever pairing can have changed.
    @State private var pairedMacCount = TrustStore.shared.allPinnedPeerSPKIs().count

    /// The two sheets the footer links open.
    private enum HomeSheet: String, Identifiable {
        case howToConnect, thisDevice, findMac
        var id: String { rawValue }
    }

    private var demoPresentation: ExploreDemoPresentation {
        .resolve(pairedMacCount: pairedMacCount)
    }

    /// With no Mac paired the demo is offered inside the Macs card, where the
    /// empty state is; once one is paired it is just a footer link.
    private var demoLivesInCard: Bool { demoPresentation.leadsConnectionSetup }

    private func refreshPairedMacCount() {
        pairedMacCount = TrustStore.shared.allPinnedPeerSPKIs().count
    }

    var body: some View {
        GeometryReader { proxy in
            Group {
                // Horizontal class alone on purpose (standard split-view
                // behaviour); `ReceiverLayoutClass.isRoomy` is for the controls.
                if unified {
                    journeyHome
                } else if horizontalSizeClass == .regular {
                    regularLayout(size: proxy.size)
                } else if proxy.size.width > proxy.size.height {
                    landscapeLayout
                } else {
                    portraitLayout(minHeight: proxy.size.height)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let keptSession { keptSessionCard(keptSession) }
        }
        .background(horizontalSizeClass == .regular ? Color(.systemGroupedBackground) : Color(.systemBackground))
        .sheet(isPresented: Binding(
            get: { showRemotePairing && receiver.pairingPrompt.pending == nil },
            set: { presented in
                guard !presented else { return }
                // Swipe-down while connecting cancels the real attempt. A sheet
                // hidden only because the SAS sheet took over (pending != nil)
                // must not cancel anything.
                guard receiver.pairingPrompt.pending == nil else { return }
                if receiver.remotePairingState == .connecting { receiver.cancelRemotePairing() }
                else { receiver.acknowledgeRemotePairingResult() }
                showRemotePairing = false
            }), onDismiss: { remoteRefresh += 1 }) {
            NavigationStack { RemotePairingView(receiver: receiver) }
                .presentationDetents([.medium, .large])
        }
        .onChange(of: receiver.remotePairingState) { new in
            // Success feedback is transport-independent (see the root view);
            // this only closes the Remote sheet once pairing truly finished.
            if new == .succeeded {
                showRemotePairing = false
                receiver.acknowledgeRemotePairingResult()
            }
        }
        .sheet(isPresented: $showRemoteAccessSetup, onDismiss: { remoteRefresh += 1 }) {
            NavigationStack {
                RemoteAccessSettingsView(receiver: receiver, initialPeerID: remoteEditPeerID)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showRemoteAccessSetup = false }
                        }
                    }
            }
        }
        .sheet(item: $homeSheet) { sheet in
            switch sheet {
            case .findMac:
                NavigationStack {
                    JourneyConnectionHelp {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { homeSheet = nil } }
                    }
                }
            case .howToConnect: HowToConnectSheet()
            case .thisDevice: ThisDeviceSheet(receiver: receiver)
            }
        }
        .alert("Forget \u{201C}\(forgetConfirmation.candidate?.name ?? "This Mac")\u{201D}?",
               isPresented: Binding(get: { forgetConfirmation.isPresented },
                                    set: { if !$0 { forgetConfirmation.cancel() } })) {
            Button("Forget", role: .destructive) {
                forgetConfirmation.confirm { peerID in
                    receiver.forgetPeer(peerID)
                    receiver.pairingPrompt.cancel()
                    remoteRefresh += 1
                }
            }
            Button("Cancel", role: .cancel) { forgetConfirmation.cancel() }
        } message: {
            Text("You'll need to pair with this Mac again before connecting.")
        }
        // Pairing can change through a pairing ceremony, Forget (here, in
        // Settings or Remote Access) or a reset in Settings; re-read after each.
        .onAppear(perform: refreshPairedMacCount)
        .onChange(of: receiver.pairingSuccessCount) { _ in
            refreshPairedMacCount()
            pairingStarted = false
            pairingInterrupted = false
            pairingRowID = nil
        }
        .onChange(of: receiver.pairingPrompt.pending) { pending in
            guard unified, pending != nil else { return }
            pairingStarted = true
            pairingInterrupted = false
            closeJourneySheets()
        }
        .onReceive(receiver.pairingPrompt.$status.dropFirst()) { status in
            // A success also publishes a status, followed by pairingSuccessCount.
            // Never classify an outcome by matching a localized error string.
            guard unified, status != nil, pairingStarted else { return }
            pairingStarted = false
            pairingRowID = nil
            pairingInterrupted = true
        }
        .onChange(of: receiver.pendingSessionApproval) { if unified, $0 != nil { closeJourneySheets() } }
        .onChange(of: receiver.connected) { if unified, $0 { closeJourneySheets() } }
        .onChange(of: receiver.lastForgottenPeerID) { _ in refreshPairedMacCount() }
        .onChange(of: remoteRefresh) { _ in refreshPairedMacCount() }
        .onReceive(NotificationCenter.default.publisher(for: PairedNodeVerifier.didVerify).receive(on: RunLoop.main)) { _ in
            remoteRefresh += 1
        }
        .onChange(of: showSettings) { shown in if !shown { refreshPairedMacCount() } }
    }

    private func closeJourneySheets() {
        homeSheet = nil
        showRemoteAccessSetup = false
    }

    private var journeyHome: some View {
        let macs = homeMacs()
        let state = JourneyHomeState(
            deviceName: receiver.serviceName, macs: macs.map(journeyRow),
            pairingInterrupted: pairingInterrupted, demoAvailable: keptSession == nil,
            remoteAvailable: TailnetRoute.current != nil, sessionKept: keptSession != nil,
            glass: usesGlass && !solid && contrast != .increased)
        let actions = JourneyHomeActions(
            select: performJourneyAction,
            forget: { id in
                guard let mac = homeMacs().first(where: { $0.id == id }), let peer = mac.peerID else { return }
                forgetConfirmation.request(peerID: peer, name: mac.name)
            },
            settings: { showSettings = true }, device: { homeSheet = .thisDevice },
            demo: onExploreDemo, remote: { presentRemoteSettings(peerID: nil) },
            help: { homeSheet = .findMac }, dismissIssue: { pairingInterrupted = false })
        return JourneyHome(state: state, actions: actions, mode: $previewMode)
    }

    private func journeyRow(_ mac: HomeMac) -> JourneyHomeState.Mac {
        let role = sessionRole(mac)
        var detail = macSubtitle(mac) ?? String(localized: "Nearby")
        var action = JourneyHomeState.Mac.Action.none
        var issue: String?
        if role == .current, keptSession != nil {
            action = .resume
        } else if mac.switchedOut {
            detail = String(localized: "Switch to your account on this Mac.")
        } else if let peer = mac.peerID {
            if role == .available {
                if wakeConnect.isRunning(forPeerID: peer) {
                    action = .cancel
                } else if !wakeConnect.isActive && !pairingStarted {
                    let wake = WakeMetadataStore.metadata(forPeerID: peer, role: .receiverRole)?.broadcastAddress != nil
                    action = wakeConnect.failed(forPeerID: peer) ? .retry : (wake ? .wake : .connect)
                    if mac.localNetworkBlocked {
                        detail = String(localized: "Check Local Network on the Mac")
                        issue = String(localized: "In System Settings, open Privacy & Security, then Local Network. Turn on MeowDisplay.")
                    } else if action == .retry, let problem = remoteProblem(mac, peerID: peer) {
                        switch problem {
                        case .differentMac:
                            detail = String(localized: "A different Mac answered")
                            issue = String(localized: "Nothing connected. Check the Mac nearby before trying again.")
                            action = .none
                        case .notAccepted:
                            detail = String(localized: "This Mac didn’t recognize this device")
                            issue = String(localized: "Check the pairing on your Mac. If it was removed, pair again nearby.")
                            action = .none
                        default:
                            detail = String(localized: "Couldn’t reach your Mac")
                            issue = String(localized: "Keep your Mac awake and check that Tailscale is on for both devices.")
                        }
                    } else if action == .retry && wakeConnect.failureReason(forPeerID: peer) != "cancelled" {
                        issue = String(localized: "Wake your Mac and open MeowDisplay. Check Wi-Fi or try a USB cable.")
                    } else if mac.nearby == nil && !mac.hasRemote {
                        detail = String(localized: "Not nearby")
                    }
                }
            }
            if let short = TrustStore.shared.shortID(peerID: peer) {
                detail = String(localized: "\(detail) · ID \(short)")
            }
        } else if pairingRowID == mac.id {
            detail = String(localized: "Starting pairing…")
        } else if role == .available && !wakeConnect.isActive && !pairingStarted {
            action = .pair
        }
        return .init(id: mac.id, name: mac.name, paired: mac.isPaired, detail: detail, action: action, issue: issue)
    }

    private func performJourneyAction(_ row: JourneyHomeState.Mac, mode: DisplayPreviewMode) {
        guard let mac = homeMacs().first(where: { $0.id == row.id }),
              journeyRow(mac).action == row.action else { return }
        switch row.action {
        case .pair:
            guard let result = mac.nearby else { return }
            pairingInterrupted = false
            pairingStarted = true
            pairingRowID = row.id
            receiver.pairWithMac(result)
        case .connect, .retry, .wake:
            guard let peer = mac.peerID else { return }
            knockOutcomes.reset(peerID: peer)
            wakeConnect.begin(peerID: peer, mode: mode == .mirror ? .mirror : .extend)
        case .cancel: wakeConnect.cancel()
        case .resume: keptSession?.onResume()
        case .none: break
        }
    }

    // MARK: Layouts

    /// Scrolls only when the content is taller than the screen; when it fits,
    /// `minHeight` lets the Spacers centre the header and card and keep the
    /// links and Settings & Help at the bottom.
    @ViewBuilder private func portraitLayout(minHeight: CGFloat) -> some View {
        if usesGlass {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    homeHeader(titleFont: .largeTitle.bold())
                    macsCard
                    Spacer(minLength: 12)
                    homeFooter.frame(maxWidth: .infinity)
                }
                .padding(20)
                .frame(maxWidth: 560, minHeight: minHeight, alignment: .topLeading)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        } else {
            classicPortraitLayout(minHeight: minHeight)
        }
    }

    private func classicPortraitLayout(minHeight: CGFloat) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 24) {
                Spacer(minLength: 0)
                homeHeader(titleFont: .largeTitle.bold())
                macsCard.frame(maxWidth: 420)
                Spacer(minLength: 8)
                homeFooter
            }
            .padding()
            .frame(minHeight: minHeight)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    /// Two columns for landscape: who this is and the links on the left, the
    /// Macs card on the right. Each column scrolls on its own when its
    /// content is taller than the screen (small phones, large text).
    private var landscapeLayout: some View {
        HStack(alignment: .top, spacing: 24) {
            scrollingColumn {
                Spacer(minLength: 0)
                homeHeader(titleFont: .title.bold())
                Spacer(minLength: 8)
                homeFooter
            }
            scrollingColumn {
                Spacer(minLength: 0)
                macsCard
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    private func scrollingColumn<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let stack = VStack(spacing: 16) { content() }
        return GeometryReader { column in
            ScrollView(showsIndicators: false) {
                stack.frame(maxWidth: .infinity, minHeight: column.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    /// iPad: the same page as the phone's, as one centred column on the
    /// grouped background instead of a phone column stretched across the screen.
    private func regularLayout(size: CGSize) -> some View {
        ScrollView {
            VStack(spacing: 28) {
                Spacer(minLength: 0)
                homeHeader(titleFont: .largeTitle.bold())
                macsCard
                Spacer(minLength: 8)
                homeFooter
            }
            .frame(maxWidth: 560)
            .padding(.horizontal, 32)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity, minHeight: size.height)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: Header

    private static let logoWidth: CGFloat = 72

    /// The icon, laid out by its visible edge (the artwork's squircle spans
    /// ~89% of the PNG; a transparent margin and soft glow surround it).
    private func visibleLogo(width: CGFloat) -> some View {
        Image("MeowLogo")
            .resizable()
            .scaledToFit()
            .frame(width: width * Self.logoArtworkScale, height: width * Self.logoArtworkScale)
            .frame(width: width, height: width)
            .accessibilityHidden(true)
    }

    private static let logoArtworkScale: CGFloat = 1254.0 / 1118.0

    /// Icon, name and one short status line, centred.
    @ViewBuilder private func homeHeader(titleFont: Font) -> some View {
        if usesGlass {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    visibleLogo(width: 42)
                    brandTitle(font: titleFont)
                        .accessibilityAddTraits(.isHeader)
                }
                statusLine
                if let status = receiver.pairingPrompt.status {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("glassHomeHeader")
        } else {
            classicHomeHeader(titleFont: titleFont)
        }
    }

    private func classicHomeHeader(titleFont: Font) -> some View {
        VStack(spacing: 8) {
            visibleLogo(width: Self.logoWidth)
                .padding(.bottom, 4)
            brandTitle(font: titleFont)
                .accessibilityAddTraits(.isHeader)
            statusLine
            if let pairingStatus = receiver.pairingPrompt.status {
                Text(pairingStatus)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func brandTitle(font: Font) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: "MeowDisplay").font(font)
            if catModeEnabled {
                Image(systemName: "pawprint.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
    }

    /// One short line. The how-to guidance that used to live in the status
    /// text is in How to Connect.
    private var statusText: String {
        switch receiver.session.phase {
        case .disconnected:
            switch receiver.session.lossReason {
            case .transportLost, .listenerFailed: return String(localized: "Connection lost")
            default: return String(localized: "Ready to connect")
            }
        case .connecting: return String(localized: "Connecting…")
        case .connected:
            // Connected, but Mirror has no display yet and the user chose to wait (#255).
            return receiver.awaitingMirrorDisplay
                ? String(localized: "Waiting for the Mac's display…") : String(localized: "Connected")
        case .paused: return String(localized: "Paused")
        case .reconnecting: return String(localized: "Reconnecting…")
        case .reconnectFailed: return String(localized: "Connection lost")
        case .unrecoverable: return String(localized: "Can't connect")
        case .peerDisconnected: return String(localized: "Mac disconnected")
        }
    }

    private var statusIsHealthy: Bool {
        switch receiver.session.phase {
        case .connected: return true
        case .disconnected:
            switch receiver.session.lossReason {
            case .transportLost, .listenerFailed: return false
            default: return true
            }
        default: return false
        }
    }

    private var statusLine: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusIsHealthy ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(statusText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Macs card

    /// One row of the Macs card: a paired Mac (it may be nearby, reachable
    /// over Remote, or neither) or a nearby Mac that isn't paired yet.
    /// Paired Macs first (by name), then nearby ones to pair (`HomeMacList`).
    private func homeMacs() -> [HomeMac] {
        _ = remoteRefresh
        return HomeMacList.build(receiver: receiver)
    }

    @ViewBuilder private var macsCard: some View {
        if usesGlass { glassMacCards } else { classicMacsCard }
    }

    /// Liquid Glass: one card per Mac (a status glyph, its name and its one action), then a card
    /// for the Demo and Remote Access. Content stays on opaque cards; glass is for the controls.
    private var glassMacCards: some View {
        let macs = homeMacs()
        return VStack(alignment: .leading, spacing: 10) {
            Text("Macs")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if macs.isEmpty {
                lookingForMacsRow
                    .padding(.horizontal, 16)
                    .background(homeCardBackground)
            } else {
                ForEach(macs) { mac in
                    HStack(spacing: 12) {
                        macGlyph(mac)
                        macRow(mac)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                    .background(homeCardBackground)
                }
            }
            if let keptSession, macs.contains(where: { sessionRole($0) == .otherMacInSession }) {
                Text("Disconnect from \(keptSession.macName) to connect to another.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            remoteMenu(hasRemoteMacs: macs.contains { $0.hasRemote })
                .padding(.horizontal, 16)
                .background(homeCardBackground)
            // Glass reads over the background, not on an opaque card.
            if demoLivesInCard, keptSession == nil {
                demoButton
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var homeCardBackground: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .fill(horizontalSizeClass == .regular ? Color(.secondarySystemGroupedBackground)
                                                  : Color(.secondarySystemBackground))
    }

    /// Where a Mac is, at a glance; the row's subtitle says it in words for VoiceOver.
    private func macGlyph(_ mac: HomeMac) -> some View {
        let tint: Color = {
            if sessionRole(mac) == .current { return .green }
            if mac.nearby != nil, !mac.switchedOut { return .accentColor }
            if mac.hasRemote { return .indigo }
            return .secondary
        }()
        return Image(systemName: "laptopcomputer")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 38, height: 38)
            .background(Circle().fill(tint.opacity(0.14)))
            .accessibilityHidden(true)
    }

    private var demoButton: some View {
        Button(action: onExploreDemo) {
            Label("Try the Demo", systemImage: "play.rectangle")
                .frame(maxWidth: .infinity)
        }
        .receiverButtonStyle()
        .padding(.vertical, 12)
        .accessibilityIdentifier("exploreDemo")
        .accessibilityHint(Text("Opens a sample session. Nothing connects to another device."))
    }

    private var classicMacsCard: some View {
        let macs = homeMacs()
        return VStack(alignment: .leading, spacing: 0) {
            Text("Macs")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 8)
            if macs.isEmpty {
                Divider()
                lookingForMacsRow
            } else {
                ForEach(macs) { mac in
                    Divider()
                    macRow(mac)
                }
            }
            if let keptSession, macs.contains(where: { sessionRole($0) == .otherMacInSession }) {
                Text("Disconnect from \(keptSession.macName) to connect to another.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 8)
            }
            if demoLivesInCard, keptSession == nil {
                Divider()
                demoButton
            }
            Divider()
            remoteMenu(hasRemoteMacs: macs.contains { $0.hasRemote })
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(horizontalSizeClass == .regular ? Color(.secondarySystemGroupedBackground)
                                                    : Color(.secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: usesGlass ? 26 : 20, style: .continuous))
    }

    private var lookingForMacsRow: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Looking for Macs on this Wi-Fi…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
    }

    /// Pair over Remote and Remote Access setup: the card's last row.
    private func remoteMenu(hasRemoteMacs: Bool) -> some View {
        Menu {
            Button {
                showRemotePairing = true
            } label: {
                Label("Pair over Remote", systemImage: "network")
            }
            Button {
                presentRemoteSettings(peerID: nil)
            } label: {
                Label(hasRemoteMacs ? "Remote Access Settings…" : "Set Up Remote Access", systemImage: "gearshape")
            }
        } label: {
            HStack {
                Label("Remote Access", systemImage: "network")
                Spacer(minLength: 8)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .font(.subheadline)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
    }

    private func presentRemoteSettings(peerID: String?) {
        remoteEditPeerID = peerID
        showRemoteAccessSetup = true
    }

    // MARK: Mac rows

    /// Name and subtitle beside the buttons; when the name doesn't fit on
    /// one line next to them (long names, large text), the buttons go
    /// under it instead of squeezing it.
    private func macRow(_ mac: HomeMac) -> some View {
        // A paired Mac's short ID ("Nearby · ID 4F2A") tells same-named Macs apart.
        let shortID = mac.peerID.flatMap { TrustStore.shared.shortID(peerID: $0) }
        let user = PairedMacUserName.name(peerID: mac.peerID)
        let subtitle = [macSubtitle(mac), user, shortID.map { String(localized: "ID \($0)") }].compactMap { $0 }
            .joined(separator: " · ").nilIfEmpty
        let remoteHint = remoteProblemHint(mac)
        func label(lines: Int?) -> some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: mac.name)
                    .font(.body)
                    .lineLimit(lines)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // What to check after a Connect over Remote failed, under the reason.
                if let remoteHint {
                    Text(verbatim: remoteHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
        func controls() -> some View {
            HStack(spacing: 4) {
                macPrimaryControl(mac)
                if mac.isPaired { macMenu(mac) }
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                label(lines: 1).frame(maxWidth: .infinity, alignment: .leading)
                controls()
            }
            VStack(alignment: .leading, spacing: 4) {
                label(lines: nil).frame(maxWidth: .infinity, alignment: .leading)
                controls()
            }
        }
        .padding(.vertical, 8)
    }

    /// One word on where the Mac is, or the state of the current attempt.
    private func macSubtitle(_ mac: HomeMac) -> String? {
        guard let peerID = mac.peerID else {
            return mac.switchedOut ? String(localized: "Switched Out") : String(localized: "Not paired")
        }
        if sessionRole(mac) == .current { return String(localized: "Connected") }
        // The Mac can see this iPhone but macOS won't let it connect back: say where to fix it.
        if mac.localNetworkBlocked {
            return String(localized: "The Mac can't connect: on the Mac, turn on MeowDisplay in System Settings ▸ Privacy & Security ▸ Local Network")
        }
        if wakeConnect.isRunning(forPeerID: peerID) {
            return remoteProgress(mac, peerID: peerID)?.text ?? wakeConnect.statusLabel
        }
        if wakeConnect.failed(forPeerID: peerID) {
            return remoteProblem(mac, peerID: peerID)?.summary(deviceKind: deviceKind) ?? remoteStatusText(peerID: peerID)
        }
        if mac.switchedOut { return String(localized: "Switched Out") }
        if mac.nearby != nil { return String(localized: "Nearby") }
        if mac.hasRemote { return String(localized: "Remote") }
        return String(localized: "Not found")
    }

    /// Contacting your Mac / Waiting for your Mac to connect while a Connect
    /// over Remote runs, from this device's knock (`RemoteConnectRowStatus`).
    private func remoteProgress(_ mac: HomeMac, peerID: String) -> RemoteConnectRowStatus.Progress? {
        RemoteConnectRowStatus.progress(stage: wakeConnect.attempt.stage,
                                        wakePacketsSent: wakeConnect.attempt.wolBurstsSent,
                                        hasSavedAddress: mac.hasRemote,
                                        lastKnock: knockOutcomes.outcome(forPeerID: peerID)?.result)
    }

    /// Why the last Connect over Remote to this Mac failed, when its knock tells.
    private func remoteProblem(_ mac: HomeMac, peerID: String) -> RemoteAccessProblem? {
        RemoteConnectRowStatus.problem(failureReason: wakeConnect.failureReason(forPeerID: peerID),
                                       macConnected: wakeConnect.attempt.promoteGeneration != nil,
                                       hasSavedAddress: mac.hasRemote,
                                       lastKnock: knockOutcomes.outcome(forPeerID: peerID)?.result)
    }

    /// The line under the reason: what to check next. Only where the row shows that reason.
    private func remoteProblemHint(_ mac: HomeMac) -> String? {
        guard let peerID = mac.peerID, sessionRole(mac) != .current, !mac.localNetworkBlocked,
              !wakeConnect.isRunning(forPeerID: peerID), wakeConnect.failed(forPeerID: peerID),
              let problem = remoteProblem(mac, peerID: peerID) else { return nil }
        var otherMacName: String?
        if case .some(.identityMismatch(let otherPeerID?)) = knockOutcomes.outcome(forPeerID: peerID)?.result {
            otherMacName = TrustStore.shared.pinnedPeers().first { $0.peerID == otherPeerID }?.displayName
        }
        return problem.hint(deviceKind: deviceKind, otherMacName: otherMacName)
    }

    /// One session at a time: only the session's own Mac is Connected.
    private func sessionRole(_ mac: HomeMac) -> HomeMacSessionRole {
        .resolve(rowPeerID: mac.peerID, sessionMacPeerID: receiver.connectedMacPeerID,
                 sessionActive: receiver.connected || keptSession != nil)
    }

    @ViewBuilder
    private func macPrimaryControl(_ mac: HomeMac) -> some View {
        let role = sessionRole(mac)
        if let peerID = mac.peerID {
            if role == .current, let keptSession {
                Button("Resume", action: keptSession.onResume)
                    .receiverButtonStyle(prominent: true)
                    .fixedSize()
                    .accessibilityLabel(Text("Resume session with \(mac.name)"))
                    .accessibilityInputLabels([Text("Resume session with \(mac.name)"), Text("Resume")])
                    .accessibilityIdentifier("resumeSessionRow")
            } else if role != .available || mac.switchedOut {
                // Connected (or another Mac's session holds this device):
                // nothing to do. Switched out: it can't share, so there is
                // nothing to connect to until it is in front.
                EmptyView()
            } else if wakeConnect.isRunning(forPeerID: peerID) {
                ProgressView().controlSize(.small)
                Button("Cancel") { wakeConnect.cancel() }
                    .font(.subheadline)
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
            } else {
                connectButton(for: mac, peerID: peerID)
            }
        } else if let result = mac.nearby, !mac.switchedOut, role == .available {
            Button("Pair") { receiver.pairWithMac(result) }
                .receiverButtonStyle(prominent: true)
                .accessibilityLabel(Text("Pair with \(mac.name)"))
                .accessibilityInputLabels([Text("Pair with \(mac.name)"), Text("Pair")])
        }
    }

    /// One-tap Wake & Connect when this specific paired Mac has a usable
    /// saved LAN wake hint (see `WakeConnectCoordinator`), or when it isn't
    /// visible on this network (the Mac is asked, and woken if it can be).
    /// A Mac visible right now without a wake hint keeps the plain Connect
    /// with Mirror/Extend on a long press — it asks the Mac, which is always
    /// the dialer, to start a session (`requestConnect`).
    @ViewBuilder
    private func connectButton(for mac: HomeMac, peerID: String) -> some View {
        let hasWakeHint = WakeMetadataStore.metadata(forPeerID: peerID, role: .receiverRole)?.broadcastAddress != nil
        if hasWakeHint || mac.nearby == nil {
            let failed = wakeConnect.failed(forPeerID: peerID)
            Button {
                // A new attempt: an earlier knock's result no longer describes it.
                knockOutcomes.reset(peerID: peerID)
                wakeConnect.begin(peerID: peerID)
            } label: {
                // Full label, never truncated: the row stacks the buttons
                // under the name when they don't fit beside it.
                Text(failed ? "Try Again" : (hasWakeHint ? "Wake & Connect" : "Connect"))
                    .lineLimit(1)
                    .frame(minWidth: 72)
            }
            .receiverButtonStyle(prominent: true)
            .fixedSize()   // its own width, so the row stacks instead of squeezing it
            .accessibilityLabel(failed ? Text("Try again with \(mac.name)")
                                       : hasWakeHint ? Text("Wake and connect to \(mac.name)")
                                                     : Text("Connect to \(mac.name)"))
            // Voice Control: the visible words work too ("Tap Wake & Connect").
            .accessibilityInputLabels(failed ? [Text("Try again with \(mac.name)"), Text("Try Again")]
                                      : hasWakeHint ? [Text("Wake and connect to \(mac.name)"), Text("Wake & Connect"),
                                                       Text("Wake and Connect")]
                                                    : [Text("Connect to \(mac.name)"), Text("Connect")])
        } else {
            Menu {
                Button("Connect with Mirror") { receiver.connectPrimary(peerID: peerID, mode: .mirror) }
                Button("Connect with Extend") { receiver.connectPrimary(peerID: peerID, mode: .extend) }
            } label: {
                Text("Connect").lineLimit(1).frame(minWidth: 72)
            } primaryAction: {
                receiver.requestConnect()
            }
            .receiverButtonStyle(prominent: true)
            .fixedSize()
            .accessibilityLabel(Text("Connect to \(mac.name)"))
            .accessibilityInputLabels([Text("Connect to \(mac.name)"), Text("Connect")])
            // The long-press menu isn't reachable by every assistive technology: offer its choices as actions.
            .accessibilityAction(named: Text("Connect with Mirror")) { receiver.connectPrimary(peerID: peerID, mode: .mirror) }
            .accessibilityAction(named: Text("Connect with Extend")) { receiver.connectPrimary(peerID: peerID, mode: .extend) }
        }
    }

    /// Everything else you can do with a paired Mac.
    private func macMenu(_ mac: HomeMac) -> some View {
        Menu {
            if let peerID = mac.peerID {
                // The Mac's Remote Access address (TERMINOLOGY.md: Address).
                if RemoteEndpointStore.endpoint(forPeerID: peerID, role: .receiverRole) != nil {
                    Button("Edit Address…") { presentRemoteSettings(peerID: peerID) }
                    Button("Remove Address", role: .destructive) {
                        RemoteEndpointStore.removeEndpoint(forPeerID: peerID, role: .receiverRole)
                        remoteRefresh += 1
                    }
                } else {
                    Button("Add Address…") { presentRemoteSettings(peerID: peerID) }
                }
                Button("Forget…", role: .destructive) {
                    forgetConfirmation.request(peerID: peerID, name: mac.name)
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title3)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)   // a plain icon, not a filled bubble
        .fixedSize()
        .accessibilityLabel(Text("More for \(mac.name)"))
        .accessibilityInputLabels([Text("More for \(mac.name)"), Text("More")])
    }

    private func remoteStatusText(peerID: String) -> String {
        if let reason = wakeConnect.failureReason(forPeerID: peerID) {
            switch reason {
            case "timedOut": return String(localized: "Connection timed out")
            case "cancelled": return String(localized: "Cancelled")
            case "protocolIncompatible": return String(localized: "Mac requires app update")
            case "peerForgotten": return String(localized: "Mac pairing removed")
            default: return String(localized: "Connection failed")
            }
        }
        return String(localized: "Not connected")
    }

    // MARK: Kept session

    /// Pinned above Home while the session is kept: back to it, or end it.
    private func keptSessionCard(_ kept: KeptSessionHome) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: kept.interruption == nil ? "display" : "exclamationmark.triangle")
                    .font(.title2)
                    .foregroundStyle(kept.interruption == nil ? Color.accentColor : Color.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(kept.interruption?.title ?? String(localized: "Connected to \(kept.macName)"))
                        .font(.headline)
                    Text(kept.interruption == nil ? String(localized: "The Mac keeps this display. Resume to see and control it.")
                                                  : kept.macName)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
            KeptSessionClipboardNoteView(clipboard: kept.clipboard, macName: kept.macName)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { keptSessionButtons(kept) }
                VStack(spacing: 8) { keptSessionButtons(kept) }
            }
        }
        .padding(14)
        .frame(maxWidth: 560, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func keptSessionButtons(_ kept: KeptSessionHome) -> some View {
        Button(action: kept.onResume) {
            Text("Resume").frame(maxWidth: .infinity, minHeight: 32)
        }
        .receiverButtonStyle(prominent: true)
        .accessibilityLabel(Text("Resume session with \(kept.macName)"))
        .accessibilityInputLabels([Text("Resume session with \(kept.macName)"), Text("Resume")])
        .accessibilityIdentifier("resumeSession")
        Button(role: .destructive) {
            receiver.disconnect()
        } label: {
            Text("Disconnect").frame(maxWidth: .infinity, minHeight: 32)
        }
        .receiverButtonStyle()
        .accessibilityLabel(Text("Disconnect from \(kept.macName)"))
        .accessibilityInputLabels([Text("Disconnect from \(kept.macName)"), Text("Disconnect")])
        .accessibilityIdentifier("homeDisconnect")
    }

    // MARK: Footer

    private var homeFooter: some View {
        VStack(spacing: 8) {
            footerLinks
            settingsButton
        }
    }

    /// How to Connect · Try the Demo · This Device. Wraps to a column when
    /// the three don't fit on one line (small screens, large text).
    private var footerLinks: some View {
        let demoInFooter = !demoLivesInCard && keptSession == nil
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) {
                howToConnectLink
                if demoInFooter { footerDot; demoLink }
                footerDot
                thisDeviceLink
            }
            VStack(spacing: 0) {
                howToConnectLink
                if demoInFooter { demoLink }
                thisDeviceLink
            }
        }
        .font(.footnote)
    }

    private var footerDot: some View {
        Text(verbatim: "·")
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }

    private func footerLink(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .multilineTextAlignment(.center)
                .foregroundStyle(.tint)
                .padding(.horizontal, 6)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var howToConnectLink: some View {
        footerLink("How to Connect") { homeSheet = .howToConnect }
    }

    private var demoLink: some View {
        footerLink("Try the Demo", action: onExploreDemo)
            .accessibilityIdentifier("exploreDemo")
            .accessibilityHint(Text("Opens a sample session. Nothing connects to another device."))
    }

    private var thisDeviceLink: some View {
        footerLink("This Device") { homeSheet = .thisDevice }
    }

    private var settingsButton: some View {
        Button {
            showSettings = true
        } label: {
            Label("Settings & Help", systemImage: "gearshape")
        }
        .receiverButtonStyle()
    }
}

/// The steps for getting connected, one tap from the home screen's links.
private struct HowToConnectSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    instructionRow("cable.connector", "Plug in the USB cable and open the Mac app")
                    instructionRow("wifi", "Or, on the same Wi-Fi, choose this \(deviceKind) in the Mac app")
                    instructionRow("hand.tap", "Or tap Connect next to a paired Mac")
                    instructionRow("network", "Away from your Mac's Wi-Fi? Turn on Tailscale on both devices, then choose Remote Access at the bottom of the Macs card.")
                    instructionRow("play.circle", "Keep this app open. The picture appears on its own.")
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("How to Connect")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// Fixed-width icon column so every row's text starts at the same x.
    private func instructionRow(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .frame(width: 28, alignment: .center)
                .accessibilityHidden(true)
            Text(text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// This device's name, as Macs list it, one tap from the home screen's links.
private struct ThisDeviceSheet: View {
    let receiver: StreamReceiver
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // The same field Settings uses; it owns its focus and does
                    // not observe the receiver, so it can't lose it mid-edit.
                    DeviceNameField { receiver.setServiceName($0) }
                } header: {
                    Text("Name")
                } footer: {
                    Text("Shown in the Mac app's Wi-Fi connection menu. iOS hides this \(deviceKind)'s real name from apps, so set it here once.")
                }
            }
            .navigationTitle("This Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - First-run onboarding (the Mac app is required to connect)

/// Shown on first launch / while the device has never connected: MeowDisplay
/// is two apps, and the iOS side is useless without the Mac app running.
struct OnboardingView: View {
    @Environment(\.dismiss) private var dismiss
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.system(size: 56, weight: .light))
                        .foregroundStyle(.tint)
                        .padding(.top, 24)
                        .accessibilityHidden(true)

                    VStack(spacing: 10) {
                        Text("One more app to go")
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                            .accessibilityAddTraits(.isHeader)
                        Text("You also need the **MeowDisplay Mac app**, open on your Mac.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: 14) {
                        Label("Install the MeowDisplay Mac app on your Mac", systemImage: "1.circle.fill")
                        Label("Connect the \(deviceKind) by USB, or join the same Wi-Fi", systemImage: "2.circle.fill")
                        Label("Keep this app open — streaming starts on its own", systemImage: "3.circle.fill")
                    }
                    .font(.subheadline)
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 16))

                    Link(destination: macAppURL) {
                        Label("Get the Mac app", systemImage: "arrow.down.circle")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)

                    Text("You can find this link again anytime in Settings — shake the \(deviceKind) to open it.")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .padding()
            }
            .navigationTitle("Welcome")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") {
                        onClose()
                        dismiss()
                    }
                }
            }
        }
    }
}

/// The receiver decode ceiling this build advertises via
/// `hello.maxEncodeWide/High` (PROTOCOL.md 6.5). iOS has no public API that
/// reports the VideoToolbox H.264 hardware decoder's actual pixel ceiling,
/// so this is a conservative, well-documented number rather than a measured
/// one — the same value `MacReceiver` already advertises for the same
/// reason. Every A9-or-later Apple Silicon chip (iPhone 6s onward, the
/// floor for this app's iOS 16.4 deployment target) decodes H.264 up to 4K
/// (4096x2304) reliably; this deliberately does NOT report a panel's own
/// physical resolution, which says nothing about decode headroom. Isolated
/// here so a future measured-per-device capability can replace it without
/// touching call sites.
enum iOSDecodeCeiling {
    static let maxEncodeWide = 4096
    static let maxEncodeHigh = 2304
}

// MARK: - Model

@MainActor
final class ReceiverModel: ObservableObject {
    /// The screen's current effective refresh (Low Power Mode holds
    /// ProMotion at 60), for hello's `effHz` (#123).
    static func publishEffectiveRefresh() {
        ReceiverAdaptiveState.shared.setEffectiveRefresh(ReceiverEffectiveRefresh.resolve(
            maximumFramesPerSecond: ActiveScene.screen.maximumFramesPerSecond,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled))
    }

    let receiver: StreamReceiver
    /// Window mode: this device's arrangement of Mac windows (PROTOCOL.md 6.10).
    let workspace: WorkspaceModel
    let wakeConnect: WakeConnectCoordinator
    let pictureInPicture: ReceiverPictureInPictureController
    /// Turns this window's size into the panel the Mac's Extend display takes (iPhone Duo,
    /// Stage Manager, Split View): see `ReceiverPanelGeometry`.
    let panelSettler: ReceiverPanelSettler
    /// In the session, or on Home with the session kept behind it (#121).
    @Published private(set) var presentation = ReceiverSessionPresentation.session {
        didSet { if presentation != oldValue { presentationChanged() } }
    }
    private var started = false
    private var cancellables = Set<AnyCancellable>()

    // MARK: Show Lock Screen (PROTOCOL.md 6.19)
    // Lives here, not in the view or the receiver, so it outlives the receiver rebuild a mode
    // switch to Full Desktop causes. The Mac decides everything; this only asks and shows.
    @Published private(set) var lockScreenFlow = LockScreenFlow() {
        didSet {
            syncLockScreenInputTag()
            scheduleLockScreenTimeoutCheck()
        }
    }
    /// While a step waits, the flow's clock is checked once a second, so its timeout runs out even
    /// when the Mac never answers (#255: no lock state after the switch to Full Desktop left
    /// "Switching to Full Desktop…" up until the app was closed). Nothing runs while nothing waits.
    private var lockScreenTimeoutCheck: DispatchWorkItem?
    /// The flow switched from Extend (not Window view) to Mirror: the unlock goes back to Extend.
    private var lockScreenReturnsToExtend = false
    /// Going back to Extend waits for video (the receiver can't ask for Extend while the locked
    /// Mac says video is off): retried once it's on.
    private var lockScreenExtendReturnPending = false
    /// The Mac Show Lock Screen started on. Another Mac on the connection stops the flow (fail
    /// closed): nothing is asked of, or switched on, a Mac the user didn't start it with.
    private var lockScreenMacID: String?
    /// "N keystrokes weren't sent: …" (`lockScreenInputRefused`), shown briefly.
    @Published private(set) var lockScreenInputNotice: String?
    private var lockScreenRefusalTotal: (refusal: LockScreenInputRefusal, at: Date)?
    private var lockScreenNoticeGeneration = 0

    func showLockScreen() {
        lockScreenMacID = receiver.connectedMacPeerID
        perform(lockScreenFlow.begin(notice: receiver.macLock, now: Date()))
    }

    func hideLockScreen() {
        perform(lockScreenFlow.hide(now: Date()))
    }

    /// Cancel on the locked cover while a step waits.
    func cancelLockScreen() {
        Log.info("lockScreen: cancelled while waiting phase=\(lockScreenFlow.phase)")
        perform(lockScreenFlow.cancel(now: Date()))
    }

    private func scheduleLockScreenTimeoutCheck() {
        guard lockScreenFlow.isWaiting else {
            lockScreenTimeoutCheck?.cancel()
            lockScreenTimeoutCheck = nil
            return
        }
        guard lockScreenTimeoutCheck == nil else { return }
        let check = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lockScreenTimeoutCheck = nil
            let waiting = self.lockScreenFlow.phase
            let action = self.lockScreenFlow.tick(now: Date(), connected: self.receiver.connected)
            if !self.lockScreenFlow.isWaiting { Log.info("lockScreen: timed out waiting phase=\(waiting)") }
            self.perform(action)
        }
        lockScreenTimeoutCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: check)
    }

    private func lockScreenInputsChanged() {
        if receiver.connected, let current = receiver.connectedMacPeerID, lockScreenFlow.phase != .idle {
            if let started = lockScreenMacID, started != current {
                Log.info("lockScreen: another Mac on the connection — stopped")
                lockScreenFlow.abandon()
                lockScreenReturnsToExtend = false
                lockScreenExtendReturnPending = false
                lockScreenMacID = nil
                return
            }
            if lockScreenMacID == nil { lockScreenMacID = current }
        }
        perform(lockScreenFlow.update(notice: receiver.macLock, connected: receiver.connected, now: Date()))
        if lockScreenExtendReturnPending, receiver.connected, receiver.videoEnabled, receiver.macLock == nil {
            lockScreenExtendReturnPending = !receiver.requestDisplayMode(.extend)
        }
        syncLockScreenInputTag()
    }

    /// Input leaves tagged with the lock screen view exactly while this device shows it (asked
    /// here, and the Mac says `active` with that view's number): the Mac then takes it on that
    /// view only, never on the desktop or another view. While the Mac is locked otherwise, the
    /// receiver tags it without a view (never delivered).
    private func syncLockScreenInputTag() {
        let shown = (receiver.macLock?.showsMacLockScreen ?? false) && lockScreenFlow.isShowing
        receiver.setLockScreenInputView(shown ? receiver.macLock?.lockScreenView : nil)
    }

    private func lockScreenInputRefused(_ refusal: LockScreenInputRefusal) {
        let now = Date()
        var total = refusal
        if let last = lockScreenRefusalTotal, now.timeIntervalSince(last.at) < 3 { total = last.refusal.adding(refusal) }
        lockScreenRefusalTotal = (total, now)
        lockScreenInputNotice = total.notice
        lockScreenNoticeGeneration &+= 1
        let generation = lockScreenNoticeGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.lockScreenNoticeGeneration == generation else { return }
            self.lockScreenInputNotice = nil
        }
    }

    private func perform(_ action: LockScreenAction) {
        switch action {
        case .none: break
        case .requestControl: receiver.requestAllowInput(true)
        case .switchToFullDesktop:
            // Mirror: the main display, where macOS shows its login window (Extend's display
            // would show only its wallpaper).
            lockScreenReturnsToExtend = !workspace.windowMode && receiver.confirmedDisplayMode == .extend
            if !receiver.requestDisplayMode(.mirror) { lockScreenFlow.couldNotPerform() }
        case .show(let show): receiver.requestLockScreen(show: show)
        case .returnToWindowView:
            // Back to where Show Lock Screen started: Window view, or Extend (after an unlock, or
            // after a failed or refused attempt). Never on another Mac (`lockScreenInputsChanged`).
            if lockScreenReturnsToExtend {
                lockScreenExtendReturnPending = !receiver.requestDisplayMode(.extend)
            } else {
                _ = receiver.requestWindowMode()
            }
            lockScreenReturnsToExtend = false
        }
    }

    init(workspace: WorkspaceModel = WorkspaceModel()) {
        self.workspace = workspace
        // maximumFramesPerSecond reports this specific screen's real
        // hardware ceiling (60 on a standard panel, up to 120 on ProMotion)
        // — never assume every iPhone is 120Hz (high-refresh milestone).
        receiver = StreamReceiver(displayLayer: AVSampleBufferDisplayLayer(),
                                  deviceKind: deviceKind,
                                  fallbackServiceName: UIDevice.current.name,
                                  maxEncodeWide: iOSDecodeCeiling.maxEncodeWide,
                                  maxEncodeHigh: iOSDecodeCeiling.maxEncodeHigh,
                                  maxFPS: ActiveScene.screen.maximumFramesPerSecond)
        // Adaptive streaming (#123): "Use less data" and this screen's
        // effective refresh ride on hello; Low Power Mode changes re-send it.
        ReceiverAdaptiveState.shared.setSettings(UseLessDataSettings.load(), suggestionsEnabled: true)
        Self.publishEffectiveRefresh()
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil,
                                               queue: .main) { _ in
            Task { @MainActor in ReceiverModel.publishEffectiveRefresh() }
        }
        wakeConnect = WakeConnectCoordinator(receiver: receiver)
        pictureInPicture = ReceiverPictureInPictureController(displayLayer: receiver.displayLayer)
        // A one-tap step due while the app resigns active stops at once, before SwiftUI's
        // scenePhase closes the input surface (`StreamReceiver.applicationIsActive`).
        receiver.applicationIsActive = { UIApplication.shared.applicationState == .active }
        // Announce the native panel size to the Mac.
        let native = ActiveScene.screen.nativeBounds.size   // portrait pixels
        receiver.setNativePanel(long: Int(max(native.width, native.height)),
                                short: Int(min(native.width, native.height)),
                                scale: Double(ActiveScene.screen.nativeScale))
        let panelReceiver = receiver
        panelSettler = ReceiverPanelSettler(
            isConnected: { panelReceiver.connected },
            apply: { panelReceiver.setPanel(pixelsWide: $0.wide, pixelsHigh: $0.high, scale: $0.scale) })
        let savedName = UserDefaults.standard.string(forKey: "deviceName")
        receiver.serviceName = (savedName?.isEmpty == false) ? savedName! : UIDevice.current.name
        receiver.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        pictureInPicture.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        let workspace = self.workspace
        receiver.workspaceEvents.set { [weak receiver] event in
            workspace.apply(event)
            receiver?.noteWorkspaceEvent(event)
        }
        workspace.send = { [weak receiver] message in receiver?.sendWorkspace(message) ?? false }
        workspace.clipboard.platform = IOSClipboardPlatform.shared
        workspace.requestWindowMode = { [weak receiver] in receiver?.requestWindowMode() ?? false }
        workspace.requestDisplayMode = { [weak receiver] mode in receiver?.requestDisplayMode(mode) ?? false }
        workspace.inputAllowed = { [weak receiver] in receiver?.session.allowsLiveInput ?? false }
        workspace.trackpadPeekAllowed = { [weak receiver] in receiver?.canBrowseTrackpadStagePeek ?? false }
        workspace.mirroring = { [weak receiver] in receiver?.confirmedDisplayMode == .mirror }
        workspace.extending = { [weak receiver] in receiver?.confirmedDisplayMode == .extend }
        workspace.mirrorChoice = { [weak receiver] in
            guard let state = receiver?.mirrorDisplayState, let chosen = state.selectedUUID else { return nil }
            return state.displays.first { $0.uuid == chosen }
        }
        receiver.$macLock
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.lockScreenInputsChanged() }
            .store(in: &cancellables)
        receiver.$connected
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.lockScreenInputsChanged() }
            .store(in: &cancellables)
        receiver.$videoEnabled
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.lockScreenInputsChanged() }
            .store(in: &cancellables)
        receiver.$lockScreenInputRefusal
            .compactMap { $0?.refusal }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] refusal in self?.lockScreenInputRefused(refusal) }
            .store(in: &cancellables)
        Timer.publish(every: 1, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in
                guard let self else { return }
                // Waiting: time out. Failed while switching: an unlock still takes it back.
                if self.lockScreenFlow.isWaiting || self.lockScreenFlow.returnToWindowView { self.lockScreenInputsChanged() }
            }
            .store(in: &cancellables)
        receiver.$connected
            .removeDuplicates()
            .filter { !$0 }
            .sink { [weak receiver] _ in
                workspace.apply(.disconnected)
                receiver?.noteWorkspaceEvent(.disconnected)
            }
            .store(in: &cancellables)
        workspace.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        pictureInPicture.onStartedAfterLinger = { [weak self] in self?.resumeFromLinger() }
        pictureInPicture.onEndedInBackground = { [weak self] in self?.lingerInBackground() }
        pictureInPicture.onRestoreUserInterface = { [weak self] in self?.resumeSession() }
        // A window opening or closing over Home changes what plays locally;
        // in the background the callbacks above own that.
        pictureInPicture.$lifecycle
            .removeDuplicates { $0.isEngaged == $1.isEngaged }
            .dropFirst()
            .sink { [weak self] lifecycle in
                guard lifecycle.presence == .foreground else { return }
                self?.applyLocalMediaPolicy(lifecycle)
            }
            .store(in: &cancellables)
        // A kept session ends with its surface, so a later one never starts hidden behind Home.
        receiver.$session
            .map(\.retainsReceiverSurface)
            .removeDuplicates()
            .sink { [weak self] retains in self?.followSession(retainsSurface: retains) }
            .store(in: &cancellables)
        receiver.$connected
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.followSession(retainsSurface: self.receiver.session.retainsReceiverSurface)
            }
            .store(in: &cancellables)
    }

    func start() {
        guard !started else { return }
        started = true
        receiver.start()
    }

    // MARK: - Lock vs app switch vs app quit

    // A plain app switch keeps the session (and the Mac's virtual display,
    // and therefore the user's window arrangement) alive INDEFINITELY. The
    // assertion buys ~30s of live pings; after iOS suspends us the kernel
    // still accepts the Mac's redials, so the session survives untouched
    // until we return. Only a device lock (deliberate "screen off") or the
    // app being quit ends the session. Known hole: a lock that happens
    // after we're already suspended is undetectable — no code runs and the
    // kernel behaves identically — so the display stays up until the user
    // returns or the app dies.
    private var backgroundToken: UIBackgroundTaskIdentifier = .invalid

    func sceneDidBackground() {
        // Known limitation: lock detection rides the protected-data signal,
        // which only fires when a passcode is set AND "Require Passcode" is
        // Immediately (the Face ID default). Other configurations make a
        // lock indistinguishable from an app switch, so those keep the
        // session like a backgrounded app would.
        let deviceLocked = !UIApplication.shared.isProtectedDataAvailable
        switch pictureInPicture.sceneDidBackground(deviceLocked: deviceLocked) {
        case .sleep:
            // Backgrounded because the device locked, not an app switch.
            Log.info("backgrounded by device lock — sleeping now")
            goToSleep()
        case .keepLive:
            // Picture in Picture keeps the app running and showing the
            // stream; the linger waits until the window closes.
            Log.info("app switched away — Picture in Picture keeps the session live")
        case .linger:
            Log.info("app switched away — keeping the session, rendering paused")
            lingerInBackground()
        }
    }

    func sceneDidActivate() {
        pictureInPicture.sceneDidActivate()
        endBackgroundAssertion()
        // Home over a kept session stays paused in front too.
        let media = applyLocalMediaPolicy()
        receiver.resumeAudioAfterInterruption(reason: "back in the app")
        receiver.ensureListening()
        // Resume a parked recovery run from where it stopped. If the session
        // is healthy this is a no-op; if it is beyond recovery the session
        // state already settled into its failed/disconnected phase.
        receiver.setAppActive(!media.recoveryParked)
    }

    func deviceWillLock() {
        Log.info("device locking — sleeping now")
        pictureInPicture.deviceWillLock()
        goToSleep()
    }

    /// Unlock arrives via the protected-data notification, which also fires
    /// when the user unlocks into ANOTHER app while we sit in the background
    /// — don't re-arm the listener or unpause rendering off-screen there;
    /// the real return still comes through scenePhase.
    func deviceDidUnlock() {
        guard UIApplication.shared.applicationState == .active else {
            Log.info("unlocked while backgrounded — staying dormant")
            return
        }
        sceneDidActivate()
    }

    /// User swiped the app away (or iOS terminates us while still running):
    /// ~5s of runtime remain, plenty for the "closing" goodbye that lets the
    /// Mac end the session immediately instead of after its silence grace.
    func appWillTerminate() {
        Log.info("app terminating — closing session")
        receiver.shutDown()
    }

    private func lingerInBackground() {
        beginBackgroundAssertion()
        receiver.setRenderingPaused(true)
        // The audio background mode (required for Picture in Picture) would
        // otherwise keep Mac audio playing after a plain app switch.
        receiver.setLocalAudioSuspended(true)
        // iOS will suspend us shortly; an automatic recovery run cannot make
        // progress there, so park it rather than let it burn its budget and
        // land in Connection Lost while the phone was simply in a pocket.
        receiver.setAppActive(false)
    }

    /// Picture in Picture started after the linger was already applied: it
    /// keeps the app running, so undo the pause and let recovery continue.
    private func resumeFromLinger() {
        endBackgroundAssertion()
        let media = applyLocalMediaPolicy()
        receiver.setAppActive(!media.recoveryParked)
    }

    // MARK: - Back to Home, Keep Connected (#121)

    /// Home in front, the session kept behind it: the Mac keeps its display
    /// and keeps encoding, this device stops showing, playing and sending.
    func showHomeKeepingSession(fromCover: Bool = false) {
        let surfaceRetained = SessionCoverPolicy.surfaceRetainedForHome(
            retainsSurface: receiver.session.retainsReceiverSurface, hasPicture: receiver.videoSize != .zero,
            fromCover: fromCover)
        var next = presentation
        guard next.showHome(surfaceRetained: surfaceRetained, macPeerID: receiver.connectedMacPeerID) else { return }
        // Nothing stays pressed on the Mac while nobody can see it.
        receiver.releaseLocalInput()
        presentation = next
        Log.info("session: Home, session kept")
    }

    func resumeSession() {
        var next = presentation
        guard next.resume() else { return }
        presentation = next
        Log.info("session: resumed from Home")
    }

    private func followSession(retainsSurface: Bool) {
        var next = presentation
        guard next.sessionChanged(retainsSurface: retainsSurface, macPeerID: receiver.connectedMacPeerID) else { return }
        presentation = next
        if !next.keepsSessionOnHome { Log.info("session: kept session ended or replaced, leaving Home") }
    }

    private func presentationChanged() {
        // Rotating or resizing on Home doesn't reshape the Mac's display;
        // the latest size goes out on Resume.
        panelSettler.setHeld(presentation.keepsSessionOnHome)
        applyLocalMediaPolicy()
    }

    /// Rendering and local audio for where the app is, what's in front and
    /// whether a Picture in Picture window shows the picture. Resuming
    /// rendering flushes and asks for a keyframe; nothing else reaches the Mac.
    @discardableResult
    private func applyLocalMediaPolicy(_ lifecycle: ReceiverPictureInPictureLifecycle? = nil) -> ReceiverLocalMediaPolicy {
        let lifecycle = lifecycle ?? pictureInPicture.lifecycle
        let media = ReceiverLocalMediaPolicy.resolve(presence: lifecycle.presence, presentation: presentation,
                                                     pictureInPictureEngaged: lifecycle.isEngaged)
        receiver.setRenderingPaused(media.renderingPaused)
        receiver.setLocalAudioSuspended(media.audioSuspended)
        return media
    }

    private func goToSleep() {
        receiver.enterSleep { [weak self] in
            DispatchQueue.main.async { self?.endBackgroundAssertion() }
        }
    }

    private func beginBackgroundAssertion() {
        guard backgroundToken == .invalid else { return }
        backgroundToken = UIApplication.shared.beginBackgroundTask { [weak self] in
            // Suspension takes us now; the session stays up by design (the
            // kernel keeps accepting for us) — just release the assertion.
            self?.endBackgroundAssertion()
        }
    }

    private func endBackgroundAssertion() {
        guard backgroundToken != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundToken)
        backgroundToken = .invalid
    }
}

// MARK: - Touch sampling

extension UIEvent {
    /// Every position UIKit recorded for `touch` in this update, oldest first.
    ///
    /// The panel samples faster than UIKit delivers, so a single `touchesMoved`
    /// stands for several real positions. This batch is that whole history and
    /// its *last* entry is `touch` itself, so forward the list as it comes:
    /// sending `touch` alongside it puts the newest sample ahead of its own
    /// history and emits it twice, which reads as backtracking on fast strokes.
    /// Falls back to the touch alone when UIKit coalesced nothing.
    func samples(for touch: UITouch) -> [UITouch] {
        let batch = coalescedTouches(for: touch) ?? []
        return batch.isEmpty ? [touch] : batch
    }
}

// MARK: - Video layer host view

/// UIView whose backing layer is the AVSampleBufferDisplayLayer.
/// Forwards touches as normalized video-space coordinates (touchscreen mode).
struct VideoLayerView: UIViewRepresentable {
    let displayLayer: AVSampleBufferDisplayLayer
    let receiver: StreamReceiver
    let useMetal: Bool
    /// M4: the "Zoom While Typing" preference — always enlarges around the
    /// last touch when the keyboard opens if true; pans (never zooms) if
    /// false. Either way the typing area still ends up visible.
    let zoomWhileTyping: Bool
    var lockScreenShowing = false
    /// `StreamReceiver.freshFrameSinceVideoReset`: false clears the Metal renderer's last picture.
    var freshFrame = true
    /// M4: mirrors `ReceiverScreen`'s `keyboardActive` — VideoView only
    /// reacts to keyboard-frame notifications while this is true, so a
    /// keyboard opened for an unrelated text field elsewhere in the app
    /// (e.g. the Settings sheet's device name field, presented over the
    /// still-live stream) can never zoom/pan the remote display.
    let keyboardRequested: Bool
    /// The primary one-finger pointer model — see `PointerInputMode`.
    let inputMode: PointerInputMode
    /// Linear multiplier on Trackpad's primary one-finger relative delta —
    /// see `PointerGestureConfig.trackpadSensitivityRange`.
    let trackpadSensitivity: Double
    /// Smart Touch (Experimental), already ANDed with the Mac's support for
    /// it — see `PointerGestureEngine.smartTouchEnabled`.
    let smartTouchEnabled: Bool
    /// Direct Touch style — see `DirectTouchStyle`.
    let touchStyle: DirectTouchStyle
    /// Master remote-input gate (SETTINGS / ALLOW INPUT INVARIANTS). Belt-
    /// and-suspenders alongside the `.allowsHitTesting` gate `ReceiverScreen`
    /// applies to this whole view: that gate stops new touches from ever
    /// reaching here, but can't retroactively silence a timer already
    /// scheduled (e.g. a buffered tap-chain flush) — only an explicit
    /// cancellation on the OFF transition (see `setAllowInput`) does that.
    let allowInput: Bool
    /// Mac-confirmed capture/encode/transmit state. The UIKit host stays live
    /// while this is false because it is also the mapped input surface.
    let videoEnabled: Bool
    /// An arrow at the picture's edge pointing at a Mac pointer that is out of view.
    let showCursorLocator: Bool
    /// Window mode with the controls auto-hidden: the drawn pointer fades once it rests too.
    var cursorFadesWhenResting = false
    /// Auto-Pan for this mode's zoomed picture (Mirror or Extend; Window mode panes follow on the Mac).
    var autoPansCursor = false
    let keepPointerOnReceiverDisplay: Bool
    let pinchTarget: ReceiverGestureTarget
    let rotateTarget: ReceiverGestureTarget
    let snapRotation: Bool
    let appGestureCommands: AppGestureCommands
    let onRotationSnap: () -> Void
    /// Whether Smart Touch hold feedback plays — see `SmartTouchHapticPolicy`.
    let smartTouchHapticsEnabled: Bool
    let onKeyboardVisibleRectChange: (CGRect?) -> Void
    /// See `VideoView.onKeyboardPictureRectChange`.
    var onKeyboardPictureRectChange: (CGRect?) -> Void = { _ in }
    /// See `VideoView.onActivityBegan`/`onActivityEnded` — lets Auto-hide
    /// reveal from any receiver-surface interaction, not only a tray touch.
    let onActivityBegan: () -> Void
    let onActivityEnded: () -> Void
    var onEdgeScrollBegan: (() -> Void)?
    /// Prefer MeowDisplay Gestures — see `ReceiverEditingInteractionPolicy`.
    var preferMeowDisplayGestures = true
    /// Move View: the surface navigates the local viewport instead of
    /// controlling the Mac — see `ViewportNavigationSession`.
    var moveViewActive = false
    /// Bumped to reset the local viewport (Move View's Reset).
    var viewportResetGeneration = 0
    /// Local View Navigation — see `LocalViewNavigationPolicy`.
    var allowLocalViewNavigation = true
    /// Window mode's per-tile pinch/pan: (began, ended, isPinch, initial, current, scale) with
    /// points normalized to the picture; returns whether a tile took the gesture.
    var onWorkspacePinch: ((Bool, Bool, Bool, CGPoint, CGPoint, CGFloat, CGFloat, Bool) -> Bool)?
    /// Window mode: the first touch in a tile selects it (typing and zoom go there), with or without input.
    /// Window mode: a touch landed here; true when it only selected another pane.
    var onWorkspaceTouch: ((CGPoint) -> Bool)?
    /// Window mode: the instant local zoom of the pane under the fingers, read after each pinch step.
    var workspaceZoomPreview: (() -> WorkspaceLiveZoom?)?
    /// Window mode: a two-finger double-tap resets the pane at this point (normalized to the picture).
    var onWorkspaceViewReset: ((CGPoint) -> Void)?
    /// Window mode: what the pane at this point (normalized to the picture) shows, for the pointer
    /// model of a touch starting there (an Overview pane is always a trackpad).
    var workspacePaneKind: ((CGPoint) -> WorkspaceSource.Kind?)?
    /// Window mode: Auto-Pan for a finger or mouse held at a pane's edge — the pane under a point
    /// that may scroll (normalized rect), and the step that scrolls it. See `VideoView.noteEdgePan`.
    var workspaceEdgePanPane: ((CGPoint) -> (id: String, rect: CGRect)?)?
    var onWorkspaceEdgePan: ((String, Bool, Bool, CGPoint, CGVector) -> WorkspaceEdgeScrollResult)?
    /// Window mode: the focused pane is an Overview pane (the Mac's cursor is drawn there, larger).
    var workspaceOverviewFocused: (() -> Bool)?
    var workspaceTrackpadSelected = false
    var invertVerticalScroll = true
    var invertHorizontalScroll = true
    var scrollRailFrames: [ScrollStripEdge: CGRect] = [:]
    fileprivate var foregroundScrollRails: EdgeScrollRailLayer?
    var touchDivisions: [CGRect] = []
    var edgeScrollSensitivity = EdgeScrollSensitivity.defaultValue
    var scrollMomentumEnabled = true
    var scrollFeedback: TrackpadScrollFeedback?
    /// See `VideoView.onBlockedInputAttempt`.
    var onBlockedInputAttempt: @MainActor () -> Void = {}
    /// Window mode: three fingers held still open the window overview.
    var threeFingerHoldEnabled = false
    var onThreeFingerHold: () -> Void = {}
    /// The hardware pointer over the picture (normalized), for tile hover.
    var onHardwarePointer: (CGPoint?) -> Void = { _ in }
    /// The picture's "Back to Home" accessibility action (keeps the session, #121).
    var onBackToHome: (() -> Void)?

    func makeUIView(context: Context) -> VideoView {
        let view = VideoView(foregroundScrollRails: foregroundScrollRails)
        view.backgroundColor = .black
        view.isMultipleTouchEnabled = true
        view.receiver = receiver
        view.observeLockScreenInputBoundary(receiver)
        view.threeFingerHoldEnabled = threeFingerHoldEnabled
        view.onThreeFingerHold = onThreeFingerHold
        view.onHardwarePointer = onHardwarePointer
        view.onBackToHome = onBackToHome
        view.setZoomWhileTyping(zoomWhileTyping)
        view.setKeyboardRequested(keyboardRequested)
        view.setInputMode(inputMode)
        view.setTrackpadSensitivity(trackpadSensitivity)
        view.setSmartTouchEnabled(smartTouchEnabled)
        view.setTouchStyle(touchStyle)
        view.setAllowInput(allowInput)
        view.setLocalNavigationAllowed(allowLocalViewNavigation)
        view.setWorkspacePinch(onWorkspacePinch)
        view.workspaceTouch = onWorkspaceTouch
        view.workspaceZoomPreview = workspaceZoomPreview
        view.workspaceViewReset = onWorkspaceViewReset
        view.workspacePaneKind = workspacePaneKind
        view.workspaceEdgePanPane = workspaceEdgePanPane
        view.workspaceEdgePan = onWorkspaceEdgePan
        view.workspaceOverviewFocused = workspaceOverviewFocused
        view.setWorkspaceTrackpadSelected(workspaceTrackpadSelected)
        view.setVideoEnabled(videoEnabled)
        view.setCursorLocatorEnabled(showCursorLocator)
        view.setCursorFadesWhenResting(cursorFadesWhenResting)
        view.setAutoPanEnabled(autoPansCursor)
        view.keepPointerOnReceiverDisplay = keepPointerOnReceiverDisplay
        view.setScrollRailFrames(scrollRailFrames)
        view.touchDivisions = touchDivisions
        view.setScrollOptions(momentum: scrollMomentumEnabled, sensitivity: edgeScrollSensitivity, feedback: scrollFeedback)
        view.setGesturePreferences(pinchTarget: pinchTarget, rotateTarget: rotateTarget,
                                   snapRotation: snapRotation, appGestureCommands: appGestureCommands,
                                   onRotationSnap: onRotationSnap)
        view.onKeyboardVisibleRectChange = onKeyboardVisibleRectChange
        view.onKeyboardPictureRectChange = onKeyboardPictureRectChange
        view.onActivityBegan = onActivityBegan
        view.onActivityEnded = onActivityEnded
        view.onEdgeScrollBegan = onEdgeScrollBegan
        view.smartTouchHaptics.isEnabled = smartTouchHapticsEnabled
        view.preferMeowDisplayGestures = preferMeowDisplayGestures
        view.onBlockedInputAttempt = onBlockedInputAttempt
        view.setScrollDirection(invertVertical: invertVerticalScroll, invertHorizontal: invertHorizontalScroll)
        view.setViewportResetGeneration(viewportResetGeneration)
        receiver.onSmartTouchProbeResult = { [weak view] id, target in
            view?.resolveSmartTouchProbe(id: id, target: target)
        }
        receiver.onDisplayStateChange = { [weak view] state in
            if state == .paused { view?.clearInputStateForPause() }
        }
        if receiver.displayState == .paused { view.clearInputStateForPause() }

        Log.info("video view: metal=\(useMetal)")
        if useMetal, let renderer = MetalVideoRenderer() {
            Log.info("metal renderer active")
            view.metalRenderer = renderer
            view.installVideoLayer(renderer.metalLayer)
            renderer.onPresented = { [weak receiver] presentedTime, generation, captureMs in
                receiver?.recordPresented(presentedTime: presentedTime, generation: generation, captureMs: captureMs)
            }
            receiver.onDecodedFrame = { [weak renderer] pixelBuffer, generation, captureMs in
                renderer?.render(pixelBuffer, generation: generation, captureMs: captureMs)
            }
        } else {
            receiver.onDecodedFrame = nil   // route frames back to AVSBDL
            view.installVideoLayer(displayLayer)
        }

        view.inputEngine.normalize = { [weak view] point in view?.normalized(point) }
        view.inputEngine.onPencil = { [weak receiver, weak view] phase, x, y, pressure, azimuth, altitude in
            guard view?.remoteInputAllowed == true else { return }
            view?.endAutoPanEligibility()   // Pencil points where it is: nothing to follow
            // M4 typing-focus anchor: a real pencil touch-down counts as a
            // meaningful primary interaction; hover does not (PRODUCT RULE).
            if phase == "down" { view?.noteAnchorFromNormalized(x: x, y: y) }
            receiver?.sendPencil(phase: phase, x: x, y: y,
                                 pressure: pressure, azimuth: azimuth,
                                 altitude: altitude)
        }
        view.inputEngine.onProximity = { [weak receiver, weak view] entering, x, y in
            guard view?.remoteInputAllowed == true else { return }
            view?.endAutoPanEligibility()
            receiver?.sendProximity(entering: entering, x: x, y: y)
        }
        view.inputEngine.install(on: view)

        let threeFingerPan = UIPanGestureRecognizer(
            target: view, action: #selector(VideoView.didThreeFingerSystemPan(_:)))
        threeFingerPan.minimumNumberOfTouches = 3
        threeFingerPan.maximumNumberOfTouches = 3
        threeFingerPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        threeFingerPan.cancelsTouchesInView = false
        threeFingerPan.delegate = view
        view.threeFingerPanRecognizer = threeFingerPan
        view.addGestureRecognizer(threeFingerPan)

        let threeFingerTap = ThreeFingerTapGestureRecognizer(
            target: view, action: #selector(VideoView.didThreeFingerSystemTap(_:)))
        threeFingerTap.delegate = view
        view.threeFingerTapRecognizer = threeFingerTap
        view.addGestureRecognizer(threeFingerTap)

        let pinchSpreadGesture = PinchSpreadSystemGestureRecognizer(
            target: view, action: #selector(VideoView.didPinchSpreadSystemGesture(_:)))
        pinchSpreadGesture.delegate = view
        view.pinchSpreadGestureRecognizer = pinchSpreadGesture
        view.addGestureRecognizer(pinchSpreadGesture)

        // The single owner of every two-finger gesture: remote scroll,
        // local viewport pinch-zoom, and (once a pinch/zoom session is
        // under way) local viewport pan — see the type doc for why this
        // is one recognizer rather than two racing ones.
        let twoFinger = TwoFingerViewportGestureRecognizer(
            target: view, action: #selector(VideoView.didTwoFingerGesture(_:)))
        twoFinger.delegate = view
        view.twoFingerRecognizer = twoFinger
        view.addGestureRecognizer(twoFinger)

        // Two-finger double-tap resets manual zoom/pan. `require(toFail:)`
        // isn't needed against the pan/pinch recognizer above — it needs
        // real movement to begin, which a tap by definition doesn't have.
        // Two-finger right-click comes from the pointer engine, not a
        // recognizer; its claim on a fast second tap is arbitrated in
        // `gestureRecognizerShouldBegin` (`ViewportDoubleTapArbitration`).
        let viewportDoubleTap = UITapGestureRecognizer(
            target: view, action: #selector(VideoView.didViewportDoubleTap(_:)))
        viewportDoubleTap.numberOfTapsRequired = 2
        viewportDoubleTap.numberOfTouchesRequired = 2
        viewportDoubleTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        viewportDoubleTap.cancelsTouchesInView = false
        viewportDoubleTap.delegate = view
        view.viewportDoubleTapRecognizer = viewportDoubleTap
        view.addGestureRecognizer(viewportDoubleTap)
        view.applyMultiFingerGate()
        view.setMoveViewActive(moveViewActive)

        // Local cursor echo: position updates ride the ~2ms control path
        // instead of the ~30ms video path, so the pointer feels native.
        receiver.onCursor = { [weak view] x, y, visible in
            view?.moveCursor(x: x, y: y, visible: visible)
        }
        receiver.onCursorImage = { [weak view] image, anchor, normSize in
            view?.setCursorSprite(image, anchor: anchor, normSize: normSize)
        }
        receiver.onCursorPaneSize = { [weak view] size in
            view?.setCursorPaneSize(size)
        }
        receiver.onCursorOffDisplay = { [weak view] point in
            view?.setCursorOffDisplay(point)
        }
        // The Mac's focused text caret steers Zoom While Typing while the
        // keyboard is open. Not replayed: a new view starts with the
        // keyboard closed, and the Mac sends the caret as it opens.
        receiver.onTextCaret = { [weak view] caret in
            view?.setTextCaret(caret)
        }
        // Replay the sprite/position that arrived before this view existed
        // (first frames land after the connect-time sprite) or that the
        // previous view held (metal-renderer toggle rebuilds the view tree).
        if let sprite = receiver.cursorSprite {
            view.setCursorSprite(sprite.image, anchor: sprite.anchor, normSize: sprite.normSize)
        }
        view.setCursorPaneSize(receiver.cursorPaneSize)
        view.setCursorOffDisplay(receiver.cursorOffDisplay)
        let state = receiver.cursorState
        view.moveCursor(x: state.x, y: state.y, visible: state.visible)
        return view
    }

    func updateUIView(_ uiView: VideoView, context: Context) {
        uiView.setZoomWhileTyping(zoomWhileTyping)
        uiView.setLockScreenShowing(lockScreenShowing)
        if !freshFrame { uiView.metalRenderer?.clear() }
        uiView.setKeyboardRequested(keyboardRequested)
        uiView.setInputMode(inputMode)
        uiView.setTrackpadSensitivity(trackpadSensitivity)
        uiView.setSmartTouchEnabled(smartTouchEnabled)
        uiView.setTouchStyle(touchStyle)
        uiView.setAllowInput(allowInput)
        uiView.setLocalNavigationAllowed(allowLocalViewNavigation)
        uiView.setVideoEnabled(videoEnabled)
        uiView.setWorkspacePinch(onWorkspacePinch)
        uiView.workspaceTouch = onWorkspaceTouch
        uiView.workspaceZoomPreview = workspaceZoomPreview
        uiView.workspaceViewReset = onWorkspaceViewReset
        uiView.workspacePaneKind = workspacePaneKind
        uiView.workspaceEdgePanPane = workspaceEdgePanPane
        uiView.workspaceEdgePan = onWorkspaceEdgePan
        uiView.workspaceOverviewFocused = workspaceOverviewFocused
        uiView.setWorkspaceTrackpadSelected(workspaceTrackpadSelected)
        uiView.setCursorLocatorEnabled(showCursorLocator)
        uiView.setCursorFadesWhenResting(cursorFadesWhenResting)
        uiView.setAutoPanEnabled(autoPansCursor)
        uiView.keepPointerOnReceiverDisplay = keepPointerOnReceiverDisplay
        uiView.setScrollRailFrames(scrollRailFrames)
        uiView.touchDivisions = touchDivisions
        uiView.setScrollOptions(momentum: scrollMomentumEnabled, sensitivity: edgeScrollSensitivity, feedback: scrollFeedback)
        uiView.setGesturePreferences(pinchTarget: pinchTarget, rotateTarget: rotateTarget,
                                     snapRotation: snapRotation, appGestureCommands: appGestureCommands,
                                     onRotationSnap: onRotationSnap)
        uiView.onKeyboardVisibleRectChange = onKeyboardVisibleRectChange
        uiView.onKeyboardPictureRectChange = onKeyboardPictureRectChange
        uiView.onActivityBegan = onActivityBegan
        uiView.onActivityEnded = onActivityEnded
        uiView.onEdgeScrollBegan = onEdgeScrollBegan
        uiView.smartTouchHaptics.isEnabled = smartTouchHapticsEnabled
        uiView.preferMeowDisplayGestures = preferMeowDisplayGestures
        uiView.onBlockedInputAttempt = onBlockedInputAttempt
        uiView.setScrollDirection(invertVertical: invertVerticalScroll, invertHorizontal: invertHorizontalScroll)
        uiView.threeFingerHoldEnabled = threeFingerHoldEnabled
        uiView.onThreeFingerHold = onThreeFingerHold
        uiView.onHardwarePointer = onHardwarePointer
        uiView.onBackToHome = onBackToHome
        uiView.setMoveViewActive(moveViewActive)
        uiView.setViewportResetGeneration(viewportResetGeneration)
        // videoSize arrives after the format description — re-fit the layers.
        uiView.setNeedsLayout()
    }

    /// The view can be torn down without an explicit pause/disconnect
    /// notification ever reaching it first (e.g. `isStreaming` itself
    /// flips false and SwiftUI removes the whole subtree). A `CADisplayLink`
    /// retains its target and keeps firing every frame until invalidated —
    /// unlike the pointer engine's one-shot `DispatchWorkItem` timers, a
    /// live momentum session left running here would leak the view AND
    /// keep sending scroll deltas into a connection nobody is using
    /// anymore, so this MUST invalidate it directly rather than rely on
    /// deinit.
    static func dismantleUIView(_ uiView: VideoView, coordinator: ()) {
        uiView.clearInputStateForPause()
    }

    final class VideoView: UIView, UIGestureRecognizerDelegate {
        weak var receiver: StreamReceiver?
        private var lockScreenInputBoundary: AnyCancellable?

        /// A new lock episode (PROTOCOL.md 6.19): every touch, drag, scroll and its momentum,
        /// Pencil stroke, gesture and held hardware key or button ends here, synchronously, while
        /// the old tag still applies, so nothing started on the lock screen goes on on the desktop
        /// after an unlock (or the other way round).
        func observeLockScreenInputBoundary(_ receiver: StreamReceiver) {
            lockScreenInputBoundary = receiver.lockScreenInputBoundary.sink { [weak self] in
                self?.clearInputStateForPause()
            }
        }

        // MARK: Window mode and hardware pointer/keyboard (HID-B)

        /// Window mode: a stationary three-finger hold opens the window overview.
        var onThreeFingerHold: (() -> Void)?
        /// The hardware pointer, normalized to the picture (nil outside it): the workspace's hover.
        var onHardwarePointer: ((CGPoint?) -> Void)?
        var onBackToHome: (() -> Void)? {
            didSet { if (oldValue == nil) != (onBackToHome == nil) { refreshPictureAccessibility() } }
        }
        var threeFingerHoldEnabled = false {
            didSet { threeFingerHoldRecognizer.isEnabled = threeFingerHoldEnabled && !UIAccessibility.isVoiceOverRunning }
        }
        private lazy var threeFingerHoldRecognizer: UILongPressGestureRecognizer = {
            let r = UILongPressGestureRecognizer(target: self, action: #selector(threeFingerHeld(_:)))
            r.numberOfTouchesRequired = 3
            r.minimumPressDuration = 0.5
            r.delegate = self
            r.allowableMovement = 12
            // The held touches are cancelled, so they never become a Mac gesture.
            r.cancelsTouchesInView = true
            r.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            r.isEnabled = false
            return r
        }()
        private lazy var pointerHoverRecognizer: UIHoverGestureRecognizer = {
            let r = UIHoverGestureRecognizer(target: self, action: #selector(pointerHovered(_:)))
            r.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
            return r
        }()
        private lazy var pointerScrollRecognizer: UIPanGestureRecognizer = {
            let r = UIPanGestureRecognizer(target: self, action: #selector(pointerScrolled(_:)))
            r.allowedScrollTypesMask = .all
            r.allowedTouchTypes = []   // wheel and trackpad scrolls only, never touches
            return r
        }()
        private var heldPointerButtons: [ObjectIdentifier: (button: PointerButton, windowTrackpad: Bool)] = [:]
        private var relativeHardwarePointerLocation: CGPoint?
        private var lastPointerScroll = CGPoint.zero
        private var hardwareScrollOnTrackpad: Bool?
        let hardwareKeyboard = HardwareKeyboardForwarder()

        private func normalizedPicturePoint(_ p: CGPoint) -> CGPoint? {
            guard let n = presentedTransform().remotePoint(forView: p), (0...1).contains(n.x), (0...1).contains(n.y) else { return nil }
            return n
        }

        @objc private func threeFingerHeld(_ r: UILongPressGestureRecognizer) {
            guard r.state == .began else { return }
            clearInputStateForPause()
            onThreeFingerHold?()
        }

        @objc private func pointerHovered(_ r: UIHoverGestureRecognizer) {
            let location = r.location(in: self)
            if r.state == .ended || r.state == .cancelled { endEdgePan() }
            let n = (r.state == .ended || r.state == .cancelled) ? nil : normalizedPicturePoint(location)
            let windowTrackpad = n.map { workspacePaneKind?($0) == .trackpad } ?? false
            if !videoEnabled || windowTrackpad {
                onHardwarePointer?(n)
                guard allowsInput, heldPointerButtons.isEmpty, r.state == .began || r.state == .changed else {
                    relativeHardwarePointerLocation = nil
                    return
                }
                moveRelativeHardwarePointer(to: location, windowTrackpad: windowTrackpad)
                return
            }
            relativeHardwarePointerLocation = nil
            onHardwarePointer?(n)
            guard allowsInput, let n else { endEdgePan(); return }
            endAutoPanEligibility()
            receiver?.sendPointerMove(x: n.x, y: n.y)
            // Auto-Pan: a mouse or trackpad pointer held at the edge of a zoomed view.
            noteEdgePan(location) { [weak self] in self?.aimPointer(at: $0) }
        }

        @objc private func pointerScrolled(_ r: UIPanGestureRecognizer) {
            guard allowsInput else { hardwareScrollOnTrackpad = nil; return }
            if r.state == .began {
                lastPointerScroll = .zero
                let n = normalizedPicturePoint(r.location(in: self))
                let windowTrackpad = videoEnabled && (n.map { workspacePaneKind?($0) == .trackpad } ?? false)
                hardwareScrollOnTrackpad = windowTrackpad
                if videoEnabled, let n, !windowTrackpad {
                    endAutoPanEligibility()
                    receiver?.sendPointerMove(x: n.x, y: n.y)
                }
            }
            defer {
                if r.state == .ended || r.state == .cancelled || r.state == .failed { hardwareScrollOnTrackpad = nil }
            }
            guard let windowTrackpad = hardwareScrollOnTrackpad,
                  let scale = windowTrackpad ? 1 : ordinaryRemoteScrollScale else { return }
            let t = r.translation(in: self)
            let d = CGPoint(x: t.x - lastPointerScroll.x, y: t.y - lastPointerScroll.y)
            lastPointerScroll = t
            if d != .zero { sendRemoteScroll(dx: d.x / scale, dy: d.y / scale, hardwareTrackpad: windowTrackpad) }
        }

        private func moveRelativeHardwarePointer(to location: CGPoint, windowTrackpad: Bool) {
            let previous = relativeHardwarePointerLocation
            relativeHardwarePointerLocation = location
            guard let previous, previous != location, let receiver else { return }
            let dx = location.x - previous.x
            let dy = location.y - previous.y
            if receiver.macProtocolVersion >= WireProtocol.trackpadPointsWireVersion {
                receiver.sendPointerMoveRelative(dx: dx, dy: dy, trackpad: true, workspaceTrackpad: windowTrackpad)
            } else if let scale = ordinaryRemoteScrollScale, !windowTrackpad {
                receiver.sendPointerMoveRelative(dx: dx / scale, dy: dy / scale)
            }
        }

        /// Native mouse/trackpad presses have their own route, latched at button down.
        private func handlePointerTouches(_ touches: Set<UITouch>, _ event: UIEvent?) {
            guard let receiver else { return }
            for t in touches {
                let key = ObjectIdentifier(t)
                let location = t.location(in: self)
                switch t.phase {
                case .began:
                    let button: PointerButton = event?.buttonMask.contains(.secondary) == true ? .right : .left
                    let n = normalizedPicturePoint(location)
                    let windowTrackpad = videoEnabled && (n.map { workspacePaneKind?($0) == .trackpad } ?? false)
                    onActivityBegan?()
                    if videoEnabled, !windowTrackpad {
                        onHardwarePointer?(n)
                        guard let n else { continue }
                        guard allowsInput else {
                            _ = workspaceTouch?(n)
                            continue
                        }
                        endAutoPanEligibility()
                        receiver.sendPointerMove(x: n.x, y: n.y)
                        receiver.sendPointerDown(button: button, clickCount: max(t.tapCount, 1),
                                                 workspacePoint: workspaceTouch == nil ? nil : n)
                    } else {
                        if let n, windowTrackpad { _ = workspaceTouch?(n) }
                        guard allowsInput else { continue }
                        relativeHardwarePointerLocation = location
                        receiver.sendPointerDown(button: button, clickCount: max(t.tapCount, 1),
                                                 trackpad: receiver.macProtocolVersion >= WireProtocol.trackpadPointsWireVersion,
                                                 workspaceTrackpad: windowTrackpad)
                    }
                    heldPointerButtons[key] = (button, windowTrackpad)
                case .moved:
                    guard allowsInput, let held = heldPointerButtons[key] else { continue }
                    if !videoEnabled || held.windowTrackpad {
                        moveRelativeHardwarePointer(to: location, windowTrackpad: held.windowTrackpad)
                    } else if let n = currentTransform.remotePoint(forView: location) {
                        endAutoPanEligibility()
                        receiver.sendPointerMove(x: min(max(n.x, 0), 1), y: min(max(n.y, 0), 1))
                        // Auto-Pan: a mouse drag held at the edge of a zoomed view.
                        noteEdgePan(location) { [weak self] in self?.aimPointer(at: $0) }
                    }
                default:
                    endEdgePan()
                    if let held = heldPointerButtons.removeValue(forKey: key) {
                        relativeHardwarePointerLocation = nil
                        receiver.sendPointerUp(button: held.button, clickCount: max(t.tapCount, 1))
                    }
                    onActivityEnded?()
                }
            }
        }

        private func releaseHardwareInput() {
            for held in heldPointerButtons.values { receiver?.sendPointerUp(button: held.button, clickCount: 1) }
            heldPointerButtons.removeAll()
            relativeHardwarePointerLocation = nil
            hardwareScrollOnTrackpad = nil
            hardwareKeyboard.releaseAll()
        }
        var metalRenderer: MetalVideoRenderer?
        let inputEngine = InputCaptureEngine()
        fileprivate var twoFingerRecognizer: TwoFingerViewportGestureRecognizer?
        fileprivate var threeFingerPanRecognizer: UIPanGestureRecognizer?
        fileprivate var threeFingerTapRecognizer: ThreeFingerTapGestureRecognizer?
        fileprivate var pinchSpreadGestureRecognizer: PinchSpreadSystemGestureRecognizer?
        fileprivate var viewportDoubleTapRecognizer: UITapGestureRecognizer?

        // Hosts the presentation layer so zoom/pan geometry is applied in one
        // place. Whatever the remote aspect ratio does not fill stays the
        // view's black background — no mirrored, blurred letterbox fill.
        private let videoContentView = UIView()
        private var videoLayer: CALayer?
        private let scrollStrips = [ScrollStripEdge.left, .right, .top, .bottom].map { EdgeScrollStrip(edge: $0) }
        private weak var scrollFeedback: TrackpadScrollFeedback?
        private var scrollMomentumEnabled = true
        private var edgeScrollSensitivity = EdgeScrollSensitivity.defaultValue
        private var momentumEdge: ScrollStripEdge?
        private var touchesBlockedByStrip: Set<ObjectIdentifier> = []
        private var videoEnabled = true
        private var scrollRailFrames: [ScrollStripEdge: CGRect] = [:]
        private var surfaceAdmission = SurfaceTouchAdmission<ObjectIdentifier>()
        private var pinchTarget = ReceiverGestureTarget.viewport
        private var rotateTarget = ReceiverGestureTarget.viewport
        private var snapRotation = true
        private var onRotationSnap: (() -> Void)?
        private var engagedSnapQuarter: Int?
        private var appGestureCommands = AppGestureCommands.defaults
        private var appMagnifyActive = false
        private var appRotateActive = false
        private var lastAppScaleRatio: CGFloat = 1
        private var lastAppRotation: CGFloat = 0
        // Discrete App Gesture Command routing (spec H/I) — one deterministic
        // path, never alongside continuous native gesture injection. Separate
        // accumulators so pinch and rotation repeat independently.
        private var pinchCommandAccumulator = AppGestureCommandRouting.makePinchAccumulator()
        private var rotationCommandAccumulator = AppGestureCommandRouting.makeRotationAccumulator()

        private let cursorLayer: CALayer = {
            let layer = CALayer()
            layer.isHidden = true
            layer.zPosition = 10
            // Position updates arrive at 120Hz — implicit animations would
            // smear the cursor behind every move.
            layer.actions = ["position": NSNull(), "contents": NSNull(),
                             "bounds": NSNull(), "hidden": NSNull()]
            return layer
        }()
        /// Off-screen locator (`OffscreenCursorLocator`): an arrow at the edge of the visible
        /// picture pointing at the Mac pointer while it is out of view: on another display
        /// (`cursorOffDisplay`, from hidden reports) or zoomed/panned off the visible picture.
        /// It is not a pointer: a different shape from the Mac's sprite, never drawn together
        /// with the sprite in view, and it never affects input.
        private let locatorLayer: CAShapeLayer = {
            let layer = CAShapeLayer()
            let s = VideoView.locatorSize.width / 2
            let path = CGMutablePath()   // points along +x, centred on the origin
            path.move(to: CGPoint(x: s, y: 0))
            path.addLine(to: CGPoint(x: -0.8 * s, y: -0.8 * s))
            path.addLine(to: CGPoint(x: -0.35 * s, y: 0))
            path.addLine(to: CGPoint(x: -0.8 * s, y: 0.8 * s))
            path.closeSubpath()
            layer.path = path
            layer.fillColor = UIColor.white.cgColor
            layer.strokeColor = UIColor.black.withAlphaComponent(0.85).cgColor
            layer.lineWidth = 1.5
            layer.lineJoin = .round
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.35
            layer.shadowRadius = 2
            layer.shadowOffset = .zero
            layer.isHidden = true
            layer.zPosition = 11
            layer.actions = ["position": NSNull(), "transform": NSNull(), "hidden": NSNull()]
            return layer
        }()
        static let locatorSize = CGSize(width: 24, height: 24)
        /// Re-entry marker (`CursorLocatorTarget.resume`): a hollow ring where this receiver's
        /// input takes over while the Mac pointer is on another display. A ring, not a sprite
        /// or an arrow, so it reads as "your touch lands here" and not as the Mac pointer. The
        /// dark ring under the white one keeps it visible on light and dark pictures; the
        /// container carries the 60% opacity so the two rings fade together.
        private let resumeMarkerLayer: CALayer = {
            let size = VideoView.resumeMarkerSize
            let container = CALayer()
            container.bounds = CGRect(origin: .zero, size: size)
            let path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: size.width, height: size.height)
                                .insetBy(dx: 2, dy: 2), transform: nil)
            for (color, width) in [(UIColor.black.withAlphaComponent(0.85), CGFloat(4)), (UIColor.white, CGFloat(2))] {
                let ring = CAShapeLayer()
                ring.frame = container.bounds
                ring.path = path
                ring.fillColor = nil
                ring.strokeColor = color.cgColor
                ring.lineWidth = width
                container.addSublayer(ring)
            }
            container.allowsGroupOpacity = true
            container.opacity = 0.6
            container.isHidden = true
            container.zPosition = 11
            container.actions = ["position": NSNull(), "hidden": NSNull()]
            return container
        }()
        /// The ring is 14 pt across; the extra 4 pt holds the outline's outer half.
        static let resumeMarkerSize = CGSize(width: 18, height: 18)
        private var cursorOffDisplay: CursorLocatorTarget?
        private var cursorLocatorEnabled = false
        var keepPointerOnReceiverDisplay = false
        private var cursorNormSize = CGSize.zero
        /// Window mode: the sprite's size from the pane under it (nil: Mirror/Extend).
        private var cursorPaneSize: CursorPaneSize?
        /// Where the pointer is drawn: the newest Mac report, or a point on the path between
        /// two consecutive reports while `cursorPacer` paces it (see `moveCursor`).
        private var cursorNorm = CGPoint(x: 0.5, y: 0.5)
        private var cursorVisible = false
        /// See `setCursorFadesWhenResting`.
        private var cursorFadesWhenResting = false
        private var cursorLastMoved: CFTimeInterval = 0
        private var cursorRestCheck: DispatchWorkItem?
        /// How long the pointer stays after its last move while the controls are hidden.
        private static let cursorRestDelay: CFTimeInterval = 1.5
        private var cursorPacer = CursorPresentationPacer()
        private var cursorLink: CADisplayLink?
        /// On by default. Launching with `-cursorPacing NO` draws each report on arrival, as
        /// before, for side-by-side comparison on a device.
        private let pacesCursor = UserDefaults.standard.object(forKey: "cursorPacing") == nil
            || UserDefaults.standard.bool(forKey: "cursorPacing")
        #if DEBUG
        private var cursorPacingTicks = 0
        private var cursorPacingHeldTicks = 0
        private var cursorPacingReports = 0
        private var lastCursorPacingLogAt = Date.distantPast
        #endif

        private var lastLoggedLayout = ""

        // MARK: - M4 keyboard presentation

        // The authoritative transform for this layout pass — rendering
        // (content layer geometry, cursor position) and input mapping
        // (normalized()) both derive from this single value so they can
        // never independently drift out of sync.
        private var currentTransform = RemoteViewportTransform.invalid
        // The "Zoom While Typing" preference; set from SwiftUI.
        private var zoomWhileTypingEnabled = true
        // Whether *our* keyboard is the one that might be open — gates
        // keyboardWillChangeFrame so an unrelated keyboard elsewhere in the
        // app (e.g. the Settings sheet's device name field, presented over
        // the still-live stream) can never zoom/pan the remote display.
        private var keyboardRequested = false
        // Non-nil sub-rect of `bounds`, above the keyboard (including its
        // accessory view), while our keyboard is open and docked at the
        // bottom; nil whenever the keyboard is closed or not ours.
        private var keyboardVisibleRect: CGRect? {
            didSet {
                // A closed keyboard forgets the caret: the next session starts
                // from the Mac's first reading, not a stale one. It also drops
                // the typing reveal, so the picture returns to exactly the
                // zoom and pan the user had.
                if keyboardVisibleRect == nil {
                    typingFocus.keyboardClosed()
                    lastCaretBase = nil
                    typingReveal = .zero
                } else {
                    typingRevealNeedsUpdate = true
                }
            }
        }
        var onKeyboardVisibleRectChange: ((CGRect?) -> Void)?
        /// The keyboard-adjusted picture rect (this view's coordinates), or
        /// nil when the normal presentation applies. SwiftUI draws Window
        /// view's pane chrome over the picture and can't recompute this
        /// itself: the caret and anchor live here (issue #92).
        var onKeyboardPictureRectChange: ((CGRect?) -> Void)?
        private var publishedKeyboardPictureRect: CGRect?
        private var keyboardPicturePublishedOnce = false
        /// Runs only while the content layer animates in Window view: the
        /// chrome follows the picture's presentation frame by frame instead
        /// of jumping to where the animation will end.
        private var keyboardPictureLink: CADisplayLink?
        /// Where Window view's chrome belongs once the picture settles: the
        /// keyboard-adjusted rect before manual zoom (Window view drops
        /// whole-picture zoom), or nil for the normal fit.
        private var keyboardPictureTarget: CGRect?
        /// Fired on every new touch beginning on the receiver surface —
        /// Direct Touch, Trackpad (delivered as indirect-pointer touches),
        /// multi-finger/system gestures, and Pencil all route through
        /// `touchesBegan` — so Auto-hide can reveal from ANY receiver-surface
        /// interaction, not only a touch on the tray itself. Purely a
        /// notification: it never consumes or alters the touch.
        var onActivityBegan: (() -> Void)?
        /// Fired once every touch has lifted (see `activeFingerTouchIDs`),
        /// so Auto-hide's countdown only restarts once the interaction is
        /// actually over, not after each individual finger in a multi-touch
        /// gesture.
        var onActivityEnded: (() -> Void)?
        var onEdgeScrollBegan: (() -> Void)?
        // Most recent meaningful primary interaction, in normalized
        // remote-display coordinates — the typing-focus anchor. Never
        // updated from multi-finger/system gestures, Pencil hover, the
        // keyboard button, or a touch outside the rendered video (those
        // simply never call the note*Anchor* methods below).
        private var lastAnchor: CGPoint?
        // The Mac's focused text caret, normalized to the remote display
        // (`textCaret` wire message), and which of it or the last touch steers
        // the view (`TypingFocus`). While it steers, the caret replaces the
        // touch anchor on both axes; `lastCaretBase` is the picture placement
        // it produced, so it only moves once the caret leaves the comfortable
        // inner region (`RemoteViewportCalculator.keyboardOpen`).
        private var typingFocus = TypingFocus()
        private var lastCaretBase: CGRect?
        // With the keyboard open over a picture the user zoomed or panned by
        // hand: how far it is moved so the typing location shows above the
        // keyboard (`RemoteViewportCalculator.typingRevealOffset`). Added on
        // top of `manualZoom`, never folded into it, and zero again once the
        // keyboard closes. Recomputed only when the typing location, the
        // keyboard or the view's size changes — never while a pinch or Move
        // View gesture is under way, so it can't pull the picture from under
        // the fingers.
        private var typingReveal = CGVector.zero
        private var typingRevealNeedsUpdate = false
        private var typingRevealBoundsSize = CGSize.zero
        // True only while layoutSubviews is running inside the UIView.animate
        // block a keyboard-frame change (or a live preference toggle) drives
        // — lets the content layer's geometry inherit that animation instead
        // of snapping, while ordinary layout (rotation, initial layout)
        // keeps disabling implicit actions as before.
        private var animatingKeyboardTransition = false

        // MARK: - Local manual viewport zoom/pan

        // The user's own local pinch-to-zoom/pan of the displayed remote
        // video — never sent to the Mac. Composed *on top of* whichever
        // base presentation `updateCurrentTransform` computed (normal or
        // keyboard-adjusted) each layout pass, so it automatically stays
        // valid across rotation/keyboard changes without its own geometry
        // recalculation — see `ManualViewportState.clamped(against:)`.
        fileprivate var manualZoom = ManualViewportState.identity
        // The manual state and *unzoomed* base rect captured at the start
        // of the current pinch/pan gesture — the fixed reference frame
        // `ManualViewportState.pinching(from:...)` computes from for every
        // `.changed` update in that same gesture.
        private var manualZoomGestureStart = ManualViewportState.identity
        private var manualZoomGestureBase = CGRect.zero
        // Most recent meaningful non-1x manual viewport state, remembered
        // across a two-finger-double-tap reset so a second double tap can
        // restore it — see `didViewportDoubleTap`. Instance-only, never
        // persisted across launches.
        private var manualZoomMemory: ManualViewportState?

        // MARK: - M7 pointer/click gestures

        // Pure touch-intent/session policy — see its type doc. Only driven
        // when the connected Mac speaks the pv5 `pointer` wire (checked at
        // each touch); older Macs keep the legacy click-drag `send()` path
        // below untouched.
        private let pointerEngine = PointerGestureEngine()
        private var pointerPollTimer: DispatchWorkItem?

        fileprivate init(foregroundScrollRails: EdgeScrollRailLayer? = nil) {
            super.init(frame: .zero)
            // Keyboard notifications fire globally regardless of which
            // responder triggered them — `keyboardRequested` (above) is
            // what keeps this from reacting to somebody else's keyboard.
            NotificationCenter.default.addObserver(
                self, selector: #selector(keyboardWillChangeFrame(_:)),
                name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
            NotificationCenter.default.addObserver(
                self, selector: #selector(voiceOverStatusDidChange(_:)),
                name: UIAccessibility.voiceOverStatusDidChangeNotification, object: nil)
            // The zoomed/panned content layer can extend beyond `bounds` —
            // clip it so it never bleeds into sibling SwiftUI content.
            clipsToBounds = true
            // VoiceOver: the picture is one element. It takes no touches while
            // VoiceOver runs unless the user turns on Direct Touch from its
            // actions — see `ScreenReaderPictureTouch`.
            isAccessibilityElement = true
            accessibilityLabel = String(localized: "Mac screen")
            refreshPictureAccessibility()
            videoContentView.backgroundColor = .clear
            videoContentView.isUserInteractionEnabled = false
            addSubview(videoContentView)
            foregroundScrollRails?.install(scrollStrips, over: self)
            for strip in scrollStrips {
                let edge = strip.edge
                if foregroundScrollRails == nil { addSubview(strip) }
                strip.isHidden = true
                strip.surface = self
                strip.mayBegin = { [weak self] in
                    guard let self else { return false }
                    return self.allowsInput && self.scrollRailFrames[edge] != nil && self.activeFingerTouchIDs.isEmpty
                        && !self.inputEngine.hasActivePen && !self.scrollStrips.contains(where: \.isTracking)
                }
                strip.onBegan = { [weak self] in
                    guard let self else { return }
                    self.cancelScrollMomentum()
                    self.scrollVelocityTracker.reset()
                    self.scrollVelocityTracker.record(dx: 0, dy: 0, at: CACurrentMediaTime())
                    (self.onEdgeScrollBegan ?? self.onActivityBegan)?()
                }
                strip.onDelta = { [weak self] delta in
                    guard let self, self.allowsInput, self.scrollRailFrames[edge] != nil else { return }
                    let dx = edge.isVertical ? 0 : delta
                    let dy = edge.isVertical ? delta : 0
                    self.sendRemoteScroll(dx: dx, dy: dy, atCurrentCursor: true)
                    self.recordScroll(dx: dx, dy: dy)
                }
                strip.onEnded = { [weak self] released in
                    guard let self else { return false }
                    if released { self.beginScrollMomentum(edge: edge) }
                    if self.scrollMomentumSession == nil { self.scrollFeedback?.stop() }
                    self.onActivityEnded?()
                    return self.momentumEdge == edge
                }
            }
            addGestureRecognizer(threeFingerHoldRecognizer)
            addGestureRecognizer(pointerHoverRecognizer)
            addGestureRecognizer(pointerScrollRecognizer)
            hardwareKeyboard.receiver = { [weak self] in self?.receiver }
            hardwareKeyboard.isActive = { [weak self] in
                guard let self else { return false }
                // Typing into the local calculator's notes stays on this device.
                return self.allowsInput && !self.keyboardRequested && self.window != nil
                    && !LocalCalculatorTextFocus.isEditing
                    && UIApplication.shared.applicationState == .active
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("unsupported") }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        /// The remote surface is not text: opt it out of the iPadOS
        /// three-finger undo/redo/copy/paste editing gestures (and their
        /// HUD), which otherwise compete with the three-finger Mac-system
        /// recognizers below. Scoped to this view only, never app-wide.
        ///
        /// Only while Prefer MeowDisplay Gestures is on; off restores UIKit's
        /// default behavior.
        override var editingInteractionConfiguration: UIEditingInteractionConfiguration {
            ReceiverEditingInteractionPolicy.suppressesEditingInteractions(
                preferMeowDisplayGestures: preferMeowDisplayGestures) ? .none : super.editingInteractionConfiguration
        }

        var preferMeowDisplayGestures = true

        // MARK: - Move View

        private var moveViewActive = false
        private var navigationSession = ViewportNavigationSession()
        private var navigationTouches: [ObjectIdentifier: UITouch] = [:]
        private var lastViewportResetGeneration: Int?

        /// Entering Move View cancels whatever input was in flight — the
        /// surface is about to stop talking to the Mac — and parks every
        /// multi-finger recognizer (see `ReceiverMultiFingerGestureGate`).
        func setMoveViewActive(_ active: Bool) {
            guard active != moveViewActive else { return }
            moveViewActive = active
            navigationTouches.removeAll()
            navigationSession.end()
            if active { clearInputStateForPause() }
            if multiFingerGate.update(viewportNavigationActive: active) { applyMultiFingerGate() }
        }

        /// Move View's Reset: back to exactly the normal presentation,
        /// remembering the moved view for a two-finger double-tap restore.
        func setViewportResetGeneration(_ generation: Int) {
            defer { lastViewportResetGeneration = generation }
            guard let last = lastViewportResetGeneration, last != generation, !manualZoom.isIdentity else { return }
            manualZoomMemory = manualZoom
            manualZoom = .identity
            navigationSession.end()
            animateTransformChange(duration: 0.25, options: .curveEaseInOut)
        }

        /// While Move View is on, every touch drives the local viewport and
        /// nothing reaches the Mac.
        private func routeNavigationTouches(_ touches: Set<UITouch>, ended: Bool) {
            for touch in touches {
                let id = ObjectIdentifier(touch)
                if ended { navigationTouches.removeValue(forKey: id) } else { navigationTouches[id] = touch }
            }
            guard videoEnabled, localNavigationAllowed, !navigationTouches.isEmpty else {
                navigationSession.end()
                return
            }
            let points = navigationTouches.values
                .sorted { ObjectIdentifier($0).hashValue < ObjectIdentifier($1).hashValue }
                .map { $0.location(in: self) }
            let base = presentationBase().displayedRect
            var next = navigationSession.update(points: points, current: manualZoom, base: base,
                                                allowsZoom: true,
                                                allowsRotation: rotateTarget == .viewport)
            if rotateTarget == .viewport {
                next.rotationRadians = ViewportRotationSnap.snappedAngle(next.rotationRadians,
                                                                        enabled: snapRotation).angle
            }
            guard next != manualZoom else { return }
            manualZoom = next
            setNeedsLayout()
            layoutIfNeeded()
        }

        // MARK: - Blocked input attempts

        /// A touch sequence that was meant for the Mac but couldn't be sent
        /// (input not allowed) — see `BlockedInputAttemptPolicy`. Local
        /// two-finger navigation never counts.
        var onBlockedInputAttempt: (@MainActor () -> Void)?
        private var blockedSequenceMaxTouches = 0
        private var blockedSequenceTouchIDs = Set<ObjectIdentifier>()

        private func trackBlockedSequence(_ touches: Set<UITouch>, began: Bool, ended: Bool) {
            guard !allowsInput else {
                blockedSequenceTouchIDs.removeAll()
                blockedSequenceMaxTouches = 0
                blockedSequenceSelectedPane = false
                return
            }
            let fingers = touches.filter { $0.type == .direct || $0.type == .pencil }
            if began {
                blockedSequenceTouchIDs.formUnion(fingers.map(ObjectIdentifier.init))
                blockedSequenceMaxTouches = max(blockedSequenceMaxTouches, blockedSequenceTouchIDs.count)
            }
            guard ended else { return }
            for touch in fingers { blockedSequenceTouchIDs.remove(ObjectIdentifier(touch)) }
            guard blockedSequenceTouchIDs.isEmpty else { return }
            if BlockedInputAttemptPolicy.isRemoteIntent(maximumTouchCount: blockedSequenceMaxTouches,
                                                        moveViewActive: moveViewActive,
                                                        selectedPane: blockedSequenceSelectedPane) {
                onBlockedInputAttempt?()
            }
            blockedSequenceMaxTouches = 0
            blockedSequenceSelectedPane = false
        }

        // MARK: - Scroll direction

        private var invertVerticalScroll = true
        private var invertHorizontalScroll = true

        func setScrollDirection(invertVertical: Bool, invertHorizontal: Bool) {
            invertVerticalScroll = invertVertical
            invertHorizontalScroll = invertHorizontal
        }

        /// Every remote scroll (two-finger, momentum, Smart Touch/Trackpad)
        /// goes through here, so the per-axis direction applies everywhere
        /// and local viewport panning never does.
        private func sendRemoteScroll(dx: CGFloat, dy: CGFloat, atCurrentCursor: Bool = false, hardwareTrackpad: Bool? = nil) {
            // Scale output alone. Sampling and decay stay in touch points,
            // so raising sensitivity changes distance without extending the coast.
            let delta = CGVector(dx: dx, dy: dy)
            let output = atCurrentCursor ? EdgeScrollSensitivity.output(for: delta, gain: edgeScrollSensitivity) : delta
            let directed = ScrollDirectionPolicy.apply(dx: Double(output.dx), dy: Double(output.dy),
                                                       invertVertical: invertVerticalScroll,
                                                       invertHorizontal: invertHorizontalScroll)
            guard let receiver else { return }
            let inWindowTrackpad = atCurrentCursor ? workspaceTrackpadSelected : (hardwareTrackpad ?? (sequencePaneKind == .trackpad))
            let trackpadPoints = hardwareTrackpad.map { $0 || (!receiver.windowModeActive && usesTrackpadPoints(receiver)) }
                ?? usesTrackpadPoints(receiver)
            receiver.sendScroll(dx: directed.dx, dy: directed.dy,
                                trackpad: !atCurrentCursor && trackpadPoints,
                                confined: keepPointerOnReceiverDisplay, atCurrentCursor: atCurrentCursor,
                                workspaceTrackpad: inWindowTrackpad)
        }

        private func usesTrackpadPoints(_ receiver: StreamReceiver) -> Bool {
            pointerEngine.inputMode == .trackpad && receiver.macProtocolVersion >= WireProtocol.trackpadPointsWireVersion
                && (!videoEnabled || !receiver.windowModeActive || sequencePaneKind == .trackpad)
        }

        private var remoteScrollScale: CGFloat? {
            sequencePaneKind == .trackpad ? 1 : ordinaryRemoteScrollScale
        }

        private var ordinaryRemoteScrollScale: CGFloat? {
            guard let receiver else { return nil }
            return pointsPerRemotePixel(video: receiver.videoSize) ?? (videoEnabled ? nil : 1)
        }

        // MARK: - Local View Navigation

        /// Pan/zoom/rotate/reset of the local view — independent of
        /// `allowsInput`, which gates only what reaches the Mac. See
        /// `LocalViewNavigationPolicy`.
        private var localNavigationAllowed = true

        fileprivate var remoteInputAllowed: Bool { allowsInput }

        private var workspacePinch: ((Bool, Bool, Bool, CGPoint, CGPoint, CGFloat, CGFloat, Bool) -> Bool)?
        var workspaceTouch: ((CGPoint) -> Bool)?
        /// This touch sequence selected a pane: not an attempt at the Mac (no Request Control).
        private var blockedSequenceSelectedPane = false
        var workspaceZoomPreview: (() -> WorkspaceLiveZoom?)?
        var workspaceViewReset: ((CGPoint) -> Void)?
        /// What the pane at a point (normalized to the picture) shows. Leaving Window mode
        /// (nil) puts the person's own pointer model back.
        var workspacePaneKind: ((CGPoint) -> WorkspaceSource.Kind?)? {
            didSet { if workspacePaneKind == nil, sequencePaneKind != nil { sequencePaneKind = nil; applyInputMode() } }
        }
        /// The focused pane is an Overview pane: the cursor drawn there has a larger minimum size.
        var workspaceOverviewFocused: (() -> Bool)?
        /// The pointer model the person chose (Settings); `pointerEngine` runs the one for the pane
        /// the current touch sequence started in (`OverviewPaneInput.pointerMode`).
        private var preferredInputMode: PointerInputMode = .direct
        /// What the pane the current touch sequence started in shows (nil outside Window mode).
        private var sequencePaneKind: WorkspaceSource.Kind?
        private var workspaceTrackpadSelected = false

        func setWorkspaceTrackpadSelected(_ selected: Bool) {
            guard selected != workspaceTrackpadSelected else { return }
            workspaceTrackpadSelected = selected
            cancelScrollMomentum()
            scrollStrips.forEach { $0.cancelScroll() }
            if !selected, hardwareScrollOnTrackpad == true || heldPointerButtons.values.contains(where: \.windowTrackpad) {
                releaseHardwareInput()
            }
            if !selected, sequencePaneKind == .trackpad {
                twoFingerActive = false
                cancelRecognizer(.twoFingerViewport)
                scrollVelocityTracker.reset()
                cancelPointerAndLegacyTouchState()
                sequencePaneKind = nil
                applyInputMode()
            }
        }
        /// The current two-finger gesture belongs to a tile (decided when it begins).
        private var workspaceGestureOwned = false
        /// Hybrid zoom: a still of the picture, clipped to the pane and scaled by the fingers,
        /// shown until the Mac's sharp frame has arrived.
        private var zoomPreviewClip: UIView?
        private var zoomPreviewStill: UIView?
        private var zoomPreviewBackdrop: UIImageView?
        private var zoomPreviewFade: DispatchWorkItem?
        /// Window mode: a two-finger tap's right-click waits this long, so a two-finger
        /// double-tap resets the pane instead of right-clicking the Mac twice.
        private static let workspaceRightTapHold: TimeInterval = 0.25
        private var heldRightTaps: [PointerCommand] = []
        private var heldRightTapWork: DispatchWorkItem?
        private var suppressRightTapsUntil: CFTimeInterval = 0

        func setWorkspacePinch(_ handler: ((Bool, Bool, Bool, CGPoint, CGPoint, CGFloat, CGFloat, Bool) -> Bool)?) {
            let entering = workspacePinch == nil && handler != nil
            workspacePinch = handler
            if handler == nil {
                endEdgePan()
                workspaceGestureOwned = false
                removeZoomPreview(animated: false)
                flushHeldRightTaps()
            }
            if multiFingerGate.update(workspacePanes: handler != nil) { applyMultiFingerGate() }
            // Entering Window mode: drop any whole-picture zoom so the picture lines up with its tiles.
            if entering, !manualZoom.isIdentity {
                manualZoom = .identity
                navigationSession.end()
                animateTransformChange(duration: 0.25, options: .curveEaseInOut)
            }
        }

        /// Window mode: a pinch (or a two-finger pan over a zoomed tile) goes to that tile.
        /// Returns true when the tile owns this gesture and nothing else may act on it.
        private func routeWorkspaceGesture(_ recognizer: TwoFingerViewportGestureRecognizer) -> Bool {
            guard let workspacePinch, videoEnabled else { return false }
            let base = unzoomedBaseTransform().displayedRect
            guard base.width > 0, base.height > 0 else { return false }
            func norm(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - base.minX) / base.width, y: (p.y - base.minY) / base.height) }
            let pinch = recognizer.intent == .viewportZoomPan
            // A twist turns the pane freely (degrees, clockwise), unless rotating is turned off.
            let turn = pinch && rotateTarget != .disabled ? recognizer.rotationDelta * 180 / .pi : 0
            switch recognizer.state {
            case .began:
                endEdgePan()   // two fingers take over from a finger held at a pane's edge
                // An Overview drag may pan from its empty canvas even with control.
                let start = norm(recognizer.initialMidpoint)
                if workspacePaneKind?(start) != .overview,
                   WorkspaceTwoFingerPolicy.scrollsMac(isPinch: pinch, inputReachesMac: allowsInput, moveViewActive: moveViewActive) {
                    workspaceGestureOwned = false
                    return false
                }
                workspaceGestureOwned = workspacePinch(true, false, pinch, start, norm(recognizer.midpoint),
                                                       pinch ? recognizer.scaleRatio : 1, turn, snapRotation)
                if workspaceGestureOwned { updateZoomPreview(base: base, began: true, ended: false) }
                return workspaceGestureOwned || pinch   // a pinch never zooms the whole picture in Window mode
            case .changed:
                guard workspaceGestureOwned else { return pinch }
                _ = workspacePinch(false, false, pinch, norm(recognizer.initialMidpoint), norm(recognizer.midpoint),
                                   pinch ? recognizer.scaleRatio : 1, turn, snapRotation)
                updateZoomPreview(base: base, began: false, ended: false)
                return true
            default:
                guard workspaceGestureOwned else { return pinch }
                workspaceGestureOwned = false
                _ = workspacePinch(false, true, pinch, norm(recognizer.initialMidpoint), norm(recognizer.midpoint),
                                   pinch ? recognizer.scaleRatio : 1, turn, snapRotation)
                updateZoomPreview(base: base, began: false, ended: true)
                return true
            }
        }

        /// Instant zoom: the pane follows the fingers at once. The picture it showed when the gesture
        /// began moves with them; where that picture doesn't reach (zooming out, panning past it) the
        /// pane's whole-source still from the Mac shows instead of black. The live video takes over
        /// once the Mac says a frame with this view is out.
        private func updateZoomPreview(base: CGRect, began: Bool, ended: Bool) {
            zoomPreviewFade?.cancel()
            zoomPreviewFade = nil
            if began { removeZoomPreview(animated: false) }
            guard let live = workspaceZoomPreview?() else {
                if ended { removeZoomPreview(animated: true) }
                return
            }
            let p = live.preview
            func view(_ r: WorkspaceRect) -> CGRect {
                CGRect(x: base.minX + r.x * base.width, y: base.minY + r.y * base.height, width: r.width * base.width, height: r.height * base.height)
            }
            let pane = view(p.pane)
            if zoomPreviewClip == nil {
                // The still is taken before the Mac has had time to change the picture, and holds
                // only this pane's source (zooming back out never shows a neighbour's picture).
                guard let snapshot = snapshotView(afterScreenUpdates: false) else { return }
                let clip = UIView(frame: pane)
                clip.clipsToBounds = true
                clip.backgroundColor = UIColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1)   // the Mac's pane background
                clip.isUserInteractionEnabled = false
                let backdrop = UIImageView()
                backdrop.isUserInteractionEnabled = false
                backdrop.contentMode = .scaleToFill
                clip.addSubview(backdrop)
                let still = UIView()
                still.clipsToBounds = true
                still.isUserInteractionEnabled = false
                still.layer.anchorPoint = .zero
                still.bounds = CGRect(origin: .zero, size: pane.size)
                snapshot.frame = CGRect(origin: CGPoint(x: -pane.minX, y: -pane.minY), size: bounds.size)
                // Only the part that showed the window: letterbox bars, and a turned picture's empty
                // corners, never cover the still below.
                if let quad = p.fromQuad, quad.count == 4 {
                    let mask = CAShapeLayer()
                    let path = UIBezierPath()
                    for (i, q) in quad.enumerated() {
                        let v = CGPoint(x: base.minX + q.x * base.width - pane.minX, y: base.minY + q.y * base.height - pane.minY)
                        if i == 0 { path.move(to: v) } else { path.addLine(to: v) }
                    }
                    path.close()
                    mask.path = path.cgPath
                    mask.fillColor = UIColor.black.cgColor
                    mask.frame = CGRect(origin: .zero, size: pane.size)
                    still.layer.mask = mask
                } else {
                    let shown = view(p.from).intersection(pane).offsetBy(dx: -pane.minX, dy: -pane.minY)
                    let mask = CALayer()
                    mask.backgroundColor = UIColor.black.cgColor
                    mask.frame = shown.isNull ? .zero : shown
                    still.layer.mask = mask
                }
                still.addSubview(snapshot)
                clip.addSubview(still)
                addSubview(clip)
                zoomPreviewClip = clip
                zoomPreviewStill = still
                zoomPreviewBackdrop = backdrop
            }
            guard let clip = zoomPreviewClip, let still = zoomPreviewStill else { return }
            // In view points the picture moves by P' = L·P + m (a turn included); the still's (0,0) is
            // the pane's corner. The picture's own axes differ in length, so the shear terms are rescaled.
            let la = CGFloat(p.scaleX), ld = CGFloat(p.scaleY)
            let lb = CGFloat(p.shearB) * base.height / base.width, lc = CGFloat(p.shearC) * base.width / base.height
            let mx = base.minX + CGFloat(p.offsetX) * base.width - (la * base.minX + lc * base.minY)
            let my = base.minY + CGFloat(p.offsetY) * base.height - (lb * base.minX + ld * base.minY)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            clip.alpha = 1
            clip.frame = pane
            if let backdrop = zoomPreviewBackdrop {
                if let image = live.backdrop {
                    if backdrop.image?.cgImage !== image { backdrop.image = UIImage(cgImage: image) }
                    // The whole source where it is drawn now, turned like the pane.
                    let target = view(p.source).offsetBy(dx: -pane.minX, dy: -pane.minY)
                    let turned = p.rotation.isQuarterTurn
                    backdrop.transform = .identity
                    if let d = p.drawnSource {
                        backdrop.bounds = CGRect(x: 0, y: 0, width: d.width * base.width, height: d.height * base.height)
                    } else {
                        backdrop.bounds = CGRect(x: 0, y: 0, width: turned ? target.height : target.width, height: turned ? target.width : target.height)
                    }
                    backdrop.center = CGPoint(x: target.midX, y: target.midY)
                    backdrop.transform = CGAffineTransform(rotationAngle: CGFloat(p.rotation.rawValue) * .pi / 180)
                    backdrop.isHidden = false
                } else {
                    backdrop.isHidden = true
                }
            }
            still.transform = CGAffineTransform(a: la, b: lb, c: lc, d: ld, tx: 0, ty: 0)
            still.layer.position = CGPoint(x: la * pane.minX + lc * pane.minY + mx - pane.minX,
                                           y: lb * pane.minX + ld * pane.minY + my - pane.minY)
            CATransaction.commit()
            if ended { awaitComposedFrame(base: base, deadline: CACurrentMediaTime() + 1.5) }
        }

        /// After the fingers lift: keep the preview until the Mac's frame with the final view is out
        /// (plus a frame or two for it to arrive and decode), then fade to the live video. Bounded.
        private func awaitComposedFrame(base: CGRect, deadline: CFTimeInterval) {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.zoomPreviewClip != nil else { return }
                let live = self.workspaceZoomPreview?()
                if live?.composed ?? true || CACurrentMediaTime() > deadline {
                    // Sharp catch-up after the fingers lift (the gesture itself is drawn locally at once).
                    let waited = Int((CACurrentMediaTime() - (deadline - 1.5)) * 1000)
                    Log.info("workspace: zoom sharp after \(waited) ms\(live?.composed ?? true ? "" : " (timed out)") backdrop=\(live?.backdrop != nil)")
                    let settle = DispatchWorkItem { [weak self] in self?.removeZoomPreview(animated: true) }
                    self.zoomPreviewFade = settle
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.07, execute: settle)
                } else {
                    // A late still still fills in while waiting.
                    if live?.backdrop != nil, self.zoomPreviewBackdrop?.isHidden == true { self.updateZoomPreview(base: base, began: false, ended: false) }
                    self.awaitComposedFrame(base: base, deadline: deadline)
                }
            }
            zoomPreviewFade = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.033, execute: work)
        }

        private func removeZoomPreview(animated: Bool) {
            zoomPreviewFade?.cancel()
            zoomPreviewFade = nil
            guard let clip = zoomPreviewClip else { return }
            zoomPreviewClip = nil
            zoomPreviewStill = nil
            zoomPreviewBackdrop = nil
            guard animated, !UIAccessibility.isReduceMotionEnabled else { clip.removeFromSuperview(); return }
            UIView.animate(withDuration: 0.12, animations: { clip.alpha = 0 }, completion: { _ in clip.removeFromSuperview() })
        }

        func setLocalNavigationAllowed(_ allowed: Bool) {
            guard allowed != localNavigationAllowed else { return }
            localNavigationAllowed = allowed
            if !allowed {
                navigationTouches.removeAll()
                navigationSession.end()
                if !manualZoom.isIdentity {
                    manualZoom = .identity
                    animateTransformChange(duration: 0.25, options: .curveEaseInOut)
                }
            }
            updateInputGate()
        }

        private func updateInputGate() {
            if multiFingerGate.update(remoteInputAllowed: allowsInput, localNavigationAllowed: localNavigationAllowed) {
                applyMultiFingerGate()
            }
        }

        // VoiceOver gate for every multi-finger recognizer — see
        // `ReceiverMultiFingerGestureGate`.
        private var multiFingerGate = ReceiverMultiFingerGestureGate(voiceOverRunning: false)

        private func recognizer(for kind: ReceiverMultiFingerRecognizer) -> UIGestureRecognizer? {
            switch kind {
            case .twoFingerViewport: return twoFingerRecognizer
            case .viewportDoubleTap: return viewportDoubleTapRecognizer
            case .threeFingerSwipe: return threeFingerPanRecognizer
            case .threeFingerTap: return threeFingerTapRecognizer
            case .pinchSpread: return pinchSpreadGestureRecognizer
            }
        }

        /// Called once the multi-finger recognizers are attached, and again
        /// whenever VoiceOver starts or stops. Disabling a recognizer
        /// mid-gesture cancels it, which its action already handles.
        func applyMultiFingerGate() {
            _ = multiFingerGate.update(voiceOverRunning: UIAccessibility.isVoiceOverRunning)
            for kind in ReceiverMultiFingerRecognizer.allCases {
                recognizer(for: kind)?.isEnabled = multiFingerGate.isEnabled(kind)
            }
        }

        /// Forces `kind`'s recognizer to `.cancelled` (UIKit's `isEnabled`
        /// toggle) and leaves it enabled only if the VoiceOver gate allows.
        private func cancelRecognizer(_ kind: ReceiverMultiFingerRecognizer) {
            guard let target = recognizer(for: kind) else { return }
            target.isEnabled = false
            target.isEnabled = multiFingerGate.isEnabled(kind)
        }

        @objc private func voiceOverStatusDidChange(_ note: Notification) {
            if pictureTouch.update(screenReaderRunning: UIAccessibility.isVoiceOverRunning) {
                if !pictureTouch.picturePassesTouches { clearInputStateForPause() }
                refreshPictureAccessibility()
            }
            guard multiFingerGate.update(voiceOverRunning: UIAccessibility.isVoiceOverRunning) else { return }
            applyMultiFingerGate()
        }

        // MARK: - Screen reader and the picture

        private var pictureTouch = ScreenReaderPictureTouch(screenReaderRunning: UIAccessibility.isVoiceOverRunning)

        fileprivate func allowsPictureTouch(at point: CGPoint) -> Bool {
            pictureTouch.picturePassesTouches && !touchDivisions.contains(where: { $0.contains(point) })
        }

        /// While VoiceOver runs without Direct Touch, touches pass through
        /// this view (nothing here sees them, so nothing reaches the Mac).
        var touchDivisions: [CGRect] = []

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard allowsPictureTouch(at: point) else { return nil }
            return super.hitTest(point, with: event)
        }

        /// A VoiceOver double tap must never become a tap at the picture's
        /// centre (UIKit's fallback when this returns false).
        override func accessibilityActivate() -> Bool {
            UIAccessibility.post(notification: .announcement, argument: pictureTouch.directTouch
                ? String(localized: "Direct Touch is on. Touch the picture to control the Mac.")
                : String(localized: "To control the Mac by touch, choose Turn On Direct Touch from the actions. The keyboard and controls work without it."))
            return true
        }

        private func setPictureDirectTouch(_ on: Bool) -> Bool {
            guard pictureTouch.setDirectTouch(on) else { return false }
            if !on { clearInputStateForPause() }
            refreshPictureAccessibility()
            UIAccessibility.post(notification: .announcement, argument: on
                ? String(localized: "Direct Touch on. Touches on the picture go to the Mac. To stop, find Mac screen again and choose Turn Off Direct Touch.")
                : String(localized: "Direct Touch off."))
            return true
        }

        private func refreshPictureAccessibility() {
            accessibilityTraits = pictureTouch.allowsDirectInteraction ? [.allowsDirectInteraction] : []
            var value: [String] = []
            if !allowsInput { value.append(String(localized: "Viewing only. Control is off.")) }
            if pictureTouch.allowsDirectInteraction { value.append(String(localized: "Direct Touch on")) }
            accessibilityValue = value.isEmpty ? nil : value.joined(separator: ". ")
            accessibilityHint = pictureTouch.screenReaderRunning && !pictureTouch.directTouch
                ? String(localized: "Touches here don't reach the Mac. Use the actions to turn on Direct Touch.")
                : nil
            var actions: [UIAccessibilityCustomAction] = []
            if let turnsOn = pictureTouch.directTouchActionTurnsOn {
                let name = turnsOn ? String(localized: "Turn On Direct Touch") : String(localized: "Turn Off Direct Touch")
                actions.append(UIAccessibilityCustomAction(name: name) { [weak self] _ in
                    self?.setPictureDirectTouch(turnsOn) ?? false
                })
            }
            if onBackToHome != nil {
                // Keeps the session: Home's Resume comes back to it.
                actions.append(UIAccessibilityCustomAction(name: String(localized: "Back to Home")) { [weak self] _ in
                    guard let back = self?.onBackToHome else { return false }
                    back()
                    return true
                })
            }
            if allowsInput {
                if let strip = scrollStrips.first(where: { $0.edge.isVertical && !$0.isHidden }) {
                    actions.append(UIAccessibilityCustomAction(name: String(localized: "Scroll Up")) { _ in
                        strip.accessibilityDecrement()
                        return true
                    })
                    actions.append(UIAccessibilityCustomAction(name: String(localized: "Scroll Down")) { _ in
                        strip.accessibilityIncrement()
                        return true
                    })
                }
                if let strip = scrollStrips.first(where: { !$0.edge.isVertical && !$0.isHidden }) {
                    actions.append(UIAccessibilityCustomAction(name: String(localized: "Scroll Left")) { _ in
                        strip.accessibilityDecrement()
                        return true
                    })
                    actions.append(UIAccessibilityCustomAction(name: String(localized: "Scroll Right")) { _ in
                        strip.accessibilityIncrement()
                        return true
                    })
                }
            }
            accessibilityCustomActions = actions.isEmpty ? nil : actions
        }

        func installVideoLayer(_ layer: CALayer) {
            videoLayer?.removeFromSuperlayer()
            videoLayer = layer
            videoContentView.layer.addSublayer(layer)
            setNeedsLayout()
        }

        /// The Mac's text caret changed (nil: none known). Re-targets the
        /// open keyboard's viewport with the same short ease as an anchor change.
        func setTextCaret(_ caret: CGRect?) {
            retargetTyping { $0.caretReported(caret) }
        }

        /// Applies a change to the typing focus and, with the keyboard open,
        /// eases the picture to it. Most caret moves stay inside the
        /// comfortable region and leave the picture where it is: only a real
        /// change animates.
        private func retargetTyping(_ change: (inout TypingFocus) -> Void) {
            var next = typingFocus
            change(&next)
            guard next != typingFocus else { return }
            guard keyboardVisibleRect != nil else {
                typingFocus = next
                return
            }
            let before = presentationBase().displayedRect
            typingFocus = next
            typingRevealNeedsUpdate = true
            guard presentationBase().displayedRect != before else { return }
            animateTransformChange(duration: 0.25, options: .curveEaseInOut)
        }

        /// The Mac's own lock screen is what this surface shows: with the keyboard open, all of it
        /// is fitted above the keyboard (`RemoteViewportCalculator.lockScreenKeyboardOpen`).
        private var lockScreenShowing = false

        func setLockScreenShowing(_ showing: Bool) {
            guard showing != lockScreenShowing else { return }
            lockScreenShowing = showing
            guard keyboardVisibleRect != nil else { return }   // only matters while open
            animateTransformChange(duration: 0.25, options: .curveEaseInOut)
        }

        func setZoomWhileTyping(_ enabled: Bool) {
            guard enabled != zoomWhileTypingEnabled else { return }
            zoomWhileTypingEnabled = enabled
            guard keyboardVisibleRect != nil else { return }   // only matters while open
            typingRevealNeedsUpdate = true
            animateTransformChange(duration: 0.25, options: .curveEaseInOut)
        }

        /// Applies a change to the primary one-finger pointer model.
        /// Guarded exactly like `setZoomWhileTyping`/`setKeyboardRequested`
        /// below — `updateUIView` calls this on EVERY SwiftUI re-render of
        /// this view (which happens at up to frame rate, e.g. on every
        /// `receiver.perf`/`fps` publish), and unlike those two cheap
        /// property assignments, the unguarded body here cancelled and
        /// rescheduled `pointerPollTimer` on every single call — main-
        /// thread timer churn dozens of times a second, competing with the
        /// two-finger scroll/pinch recognizer for touch delivery and, under
        /// load, plausibly delaying frame/socket processing far enough to
        /// trip the receiver's 5s liveness watchdog. Only do real work when
        /// the mode actually changed.
        func setInputMode(_ mode: PointerInputMode) {
            preferredInputMode = mode
            applyInputMode()
        }

        /// Runs the pointer model for the pane the touch sequence starts in: the person's own,
        /// except in an Overview pane, which is always a trackpad. Only does work on a change.
        private func applyInputMode() {
            let mode = OverviewPaneInput.pointerMode(preferred: preferredInputMode, kind: sequencePaneKind)
            guard mode != pointerEngine.inputMode else { return }
            endAutoPanEligibility()
            dispatchPointerCommands(pointerEngine.setInputModeKeepingTap(mode))
            schedulePointerPoll()
        }

        /// Applies a change to the Trackpad sensitivity multiplier. Guarded
        /// like `setInputMode` for the same reason (`updateUIView` runs at
        /// up to frame rate) — cheap regardless since this only assigns a
        /// stored property with no session to cancel, but there is no
        /// reason to write it redundantly every frame either.
        func setTrackpadSensitivity(_ sensitivity: Double) {
            guard sensitivity != pointerEngine.trackpadSensitivity else { return }
            pointerEngine.trackpadSensitivity = sensitivity
        }

        /// Smart Touch (Experimental). A plain stored flag on the engine —
        /// only read at the next touch-down/commit, so no session to cancel.
        func setSmartTouchEnabled(_ enabled: Bool) {
            guard enabled != pointerEngine.smartTouchEnabled else { return }
            pointerEngine.smartTouchEnabled = enabled
        }

        /// Natural Touch or Classic. Like `setInputMode`, cancels only the
        /// gesture in flight (any held button is released); the session,
        /// capture, input grant and workspace are untouched.
        func setTouchStyle(_ style: DirectTouchStyle) {
            guard style != pointerEngine.touchStyle else { return }
            dispatchPointerCommands(pointerEngine.setTouchStyle(style))
        }

        /// Plays Smart Touch hold feedback; the owner sets `isEnabled`.
        let smartTouchHaptics = SmartTouchHaptics()

        /// The Mac's classification of a Smart Touch touch-down target.
        func resolveSmartTouchProbe(id: Int, target: SmartTouchTarget?) {
            dispatchPointerCommands(pointerEngine.resolveSmartTouchProbe(id: id, target: target))
            schedulePointerPoll()
        }

        private var allowsInput = true

        /// Applies a change to the master remote-input gate. Only acts on
        /// the OFF transition — that's the one direction with stale state to
        /// clean up; turning input back on has nothing to undo (the next
        /// touch simply starts a fresh session normally).
        func setAllowInput(_ allowed: Bool) {
            guard allowed != allowsInput else { return }
            allowsInput = allowed
            refreshPictureAccessibility()
            updateInputGate()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            updateResumeMarker()
            CATransaction.commit()
            guard !allowed else { return }
            clearInputStateForPause()
        }

        func setVideoEnabled(_ enabled: Bool) {
            guard enabled != videoEnabled else { return }
            clearInputStateForPause()
            videoEnabled = enabled
            videoContentView.isHidden = !enabled
            backgroundColor = enabled ? .black : UIColor(white: 0.07, alpha: 1)
            cursorLayer.isHidden = !enabled || !cursorVisible || cursorLayer.contents == nil
            setNeedsLayout()
        }

        func setScrollRailFrames(_ frames: [ScrollStripEdge: CGRect]) {
            guard frames != scrollRailFrames else { return }
            scrollRailFrames = frames
            if let momentumEdge, frames[momentumEdge] == nil { cancelScrollMomentum() }
            for strip in scrollStrips where frames[strip.edge] == nil { strip.cancelScroll() }
            setNeedsLayout()
        }

        func setScrollOptions(momentum: Bool, sensitivity: Double, feedback: TrackpadScrollFeedback?) {
            edgeScrollSensitivity = sensitivity
            scrollMomentumEnabled = momentum
            if !momentum, scrollMomentumSession != nil { cancelScrollMomentum() }
            if scrollFeedback !== feedback { scrollFeedback?.stop(immediately: true) }
            scrollFeedback = feedback
        }

        func setGesturePreferences(pinchTarget: ReceiverGestureTarget,
                                   rotateTarget: ReceiverGestureTarget,
                                   snapRotation: Bool,
                                   appGestureCommands: AppGestureCommands,
                                   onRotationSnap: @escaping () -> Void) {
            self.pinchTarget = pinchTarget
            self.rotateTarget = rotateTarget
            self.snapRotation = snapRotation
            self.appGestureCommands = appGestureCommands
            self.onRotationSnap = onRotationSnap
        }

        func setKeyboardRequested(_ requested: Bool) {
            guard requested != keyboardRequested else { return }
            keyboardRequested = requested
            guard !requested, keyboardVisibleRect != nil else { return }
            // Explicit close (Done / the floating button) restores normal
            // presentation immediately rather than waiting on the system's
            // hide notification, which this view now ignores anyway.
            keyboardVisibleRect = nil
            onKeyboardVisibleRectChange?(nil)
            animateTransformChange(duration: 0.25, options: .curveEaseInOut)
        }

        @objc private func keyboardWillChangeFrame(_ note: Notification) {
            guard keyboardRequested,
                  let info = note.userInfo,
                  let endFrameValue = info[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
            let duration = (info[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval) ?? 0.25
            let curveRaw = (info[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int)
                ?? UIView.AnimationCurve.easeInOut.rawValue
            let curveOption = UIView.AnimationOptions(rawValue: UInt(curveRaw << 16))
            let localFrame = convert(endFrameValue.cgRectValue, from: nil)
            // The system keyboard docks at the bottom edge; an undocked/
            // floating iPad keyboard doesn't cover our bottom edge and
            // needs no protection.
            let dockedAtBottom = localFrame.maxY >= bounds.maxY - 1 && localFrame.minY < bounds.maxY
            keyboardVisibleRect = dockedAtBottom
                ? CGRect(x: 0, y: 0, width: bounds.width, height: min(bounds.height, max(0, localFrame.minY)))
                : nil
            onKeyboardVisibleRectChange?(keyboardVisibleRect)
            // Diagnostic breadcrumb for a real-device-only first-activation
            // keyboard crash under investigation — cheap, no behavior
            // change. Remove once root-caused.
            Log.info("keyboard: willChangeFrame bounds=\(bounds) localFrame=\(localFrame) docked=\(dockedAtBottom)")
            animateTransformChange(duration: duration, options: curveOption)
        }

        private func animateTransformChange(duration: TimeInterval, options: UIView.AnimationOptions) {
            setNeedsLayout()
            animatingKeyboardTransition = true
            UIView.animate(withDuration: duration, delay: 0, options: [options, .beginFromCurrentState], animations: {
                self.layoutIfNeeded()
            }, completion: { [weak self] _ in self?.animatingKeyboardTransition = false })
        }

        /// Finger-primary-touch anchor updates: only from a touch that
        /// actually landed on the rendered video, never a letterbox bar.
        private func noteAnchorIfOnDisplay(viewPoint: CGPoint, normalized: CGPoint) {
            guard currentTransform.containsViewPoint(viewPoint) else { return }
            setAnchor(normalized)
        }

        /// Pencil-down anchor updates. Already-normalized coordinates come
        /// from a real touch on the glass, so no extra bounds check.
        fileprivate func noteAnchorFromNormalized(x: Double, y: Double) {
            setAnchor(CGPoint(x: x, y: y))
        }

        /// Updates the typing-focus anchor and, if the keyboard is already
        /// open, smoothly re-targets the viewport to it (tapping a
        /// different Mac field mid-session must not snap — a short,
        /// non-bouncy ease, same family as the keyboard-frame transition).
        /// While the keyboard is closed this only records the anchor for
        /// whenever it next opens; no animation is needed since nothing is
        /// visibly changing yet.
        private func setAnchor(_ normalized: CGPoint) {
            lastAnchor = normalized
            typingFocus.touched()
            guard keyboardVisibleRect != nil else { return }
            typingRevealNeedsUpdate = true
            animateTransformChange(duration: 0.25, options: .curveEaseInOut)
        }

        func clearInputStateForPause() {
            endEdgePan()
            releaseHardwareInput()
            for strip in scrollStrips { strip.cancelScroll() }
            twoFingerActive = false
            discardPendingDown()
            inputEngine.cancelForDisplayPause()
            lastAnchor = nil
            // A whole right-click still waiting for a possible second tap
            // (Window view) is dropped, not sent: input is stopping. This
            // must come before `resetPointerEngine`, whose releases would
            // otherwise flush it to the Mac first.
            heldRightTapWork?.cancel()
            heldRightTapWork = nil
            heldRightTaps.removeAll()
            resetPointerEngine()
            cancelScrollMomentum()
            activeFingerTouchIDs.removeAll()
            systemGestureOwnedTouchIDs.removeAll()
            surfaceAdmission.reset()
            endAppGestures(cancelled: true)
            recognizerResetPending = false
            // Force the two-finger recognizer to give up whatever it was
            // mid-deciding or already committed to — toggling `isEnabled`
            // is UIKit's standard way to force a recognizer to `.cancelled`
            // (same trick used elsewhere for gesture-ownership hand-off).
            cancelRecognizer(.twoFingerViewport)
        }

        /// Releases any pointer-engine-held mouse button and forgets every
        /// tracked touch. MUST run on pause, disconnect/input-disable, and
        /// gesture-ownership takeover by the existing system/scroll/pinch
        /// recognizers — the stuck-button safety net for the M7 pointer
        /// model, mirroring `InputInjector.cancelActiveInputLocked` on the
        /// Mac side.
        private func resetPointerEngine() {
            pointerPollTimer?.cancel()
            pointerPollTimer = nil
            dispatchPointerCommands(pointerEngine.reset())
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateCurrentTransform()
            let normalRect = RemoteViewportCalculator.normal(
                viewBounds: bounds, remoteAspectSize: receiver?.videoSize ?? .zero).displayedRect
            let applyContent = {
                self.applyContentGeometry(self.videoContentView.layer,
                                          normalRect: normalRect, transform: self.currentTransform)
                self.videoLayer?.frame = self.videoContentView.bounds
            }
            if animatingKeyboardTransition {
                applyContent()
            } else {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                applyContent()
                CATransaction.commit()
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if cursorLayer.superlayer == nil { layer.addSublayer(cursorLayer) }
            if locatorLayer.superlayer == nil { layer.addSublayer(locatorLayer) }
            if resumeMarkerLayer.superlayer == nil { layer.addSublayer(resumeMarkerLayer) }
            updateCursorLayout()
            CATransaction.commit()
            layoutScrollStrips()
            // Rotation diagnostics — one line per layout change.
            let video = receiver?.videoSize ?? .zero
            let displayed = currentTransform.displayedRect
            let line = "layout: bounds=\(Int(bounds.width))x\(Int(bounds.height))"
                + " video=\(Int(video.width))x\(Int(video.height))"
                + " layer=\(Int(displayed.width))x\(Int(displayed.height))"
            if line != lastLoggedLayout {
                lastLoggedLayout = line
                Log.info(line)
            }
        }

        private func layoutScrollStrips() {
            var visibilityChanged = false
            for strip in scrollStrips {
                let clipped = scrollRailFrames[strip.edge]?.intersection(bounds) ?? .zero
                let frame = clipped.isNull ? .zero : clipped
                if frame != strip.frame {
                    if momentumEdge == strip.edge { cancelScrollMomentum() }
                    strip.cancelScroll()
                    strip.frame = frame
                }
                if strip.isHidden != frame.isEmpty {
                    strip.isHidden = frame.isEmpty
                    visibilityChanged = true
                }
            }
            if visibilityChanged { refreshPictureAccessibility() }
        }

        private func updateCurrentTransform() {
            let base = presentationBase()
            currentTransform = VideoInteractionPolicy.viewportTransform(
                base: base, state: manualZoom, videoEnabled: videoEnabled)
            keyboardPictureTarget = keyboardVisibleRect != nil && videoEnabled && base.isValid
                ? base.displayedRect : nil
            // Inside `animateTransformChange` the content layer is about to
            // animate: in Window view, follow it frame by frame (the first
            // tick runs after this transaction commits its animations).
            if animatingKeyboardTransition, workspacePinch != nil, keyboardPictureTarget != publishedKeyboardPictureRect {
                startKeyboardPictureLink()
            } else if keyboardPictureLink == nil {
                publishKeyboardPicture(keyboardPictureTarget)
            }
        }

        private func publishKeyboardPicture(_ rect: CGRect?) {
            guard !keyboardPicturePublishedOnce || rect != publishedKeyboardPictureRect else { return }
            keyboardPicturePublishedOnce = true
            publishedKeyboardPictureRect = rect
            // Layout can run inside a SwiftUI update; publish after it.
            let publish = onKeyboardPictureRectChange
            DispatchQueue.main.async { publish?(rect) }
        }

        private var contentIsAnimating: Bool {
            !(videoContentView.layer.animationKeys() ?? []).isEmpty
        }

        private func startKeyboardPictureLink() {
            guard keyboardPictureLink == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(tickKeyboardPicture))
            link.add(to: .main, forMode: .common)
            keyboardPictureLink = link
        }

        @objc private func tickKeyboardPicture() {
            guard contentIsAnimating, manualZoom.isIdentity, workspacePinch != nil else {
                keyboardPictureLink?.invalidate()
                keyboardPictureLink = nil
                publishKeyboardPicture(keyboardPictureTarget)
                return
            }
            publishKeyboardPicture(presentedTransform().displayedRect)
        }

        /// The picture as it is on screen right now: while the content layer
        /// animates, rebuilt from its presentation layer (the inverse of
        /// `applyContentGeometry`); otherwise `currentTransform`.
        private func presentedTransform() -> RemoteViewportTransform {
            guard videoEnabled, currentTransform.isValid, contentIsAnimating,
                  let layer = videoContentView.layer.presentation() else { return currentTransform }
            return RemoteViewportTransform.presented(
                position: layer.position, boundsSize: layer.bounds.size,
                transform: layer.affineTransform(), remoteCrop: currentTransform.remoteCrop) ?? currentTransform
        }

        /// `unzoomedBaseTransform` moved by `typingReveal`: what manual zoom
        /// is composed on, in `updateCurrentTransform` and in the pinch and
        /// Move View gestures alike, so a touch maps to where the picture is
        /// drawn. Moving the base moves the zoomed picture by the same amount
        /// (manual zoom's clamp depends only on the base's size).
        private func presentationBase() -> RemoteViewportTransform {
            let base = unzoomedBaseTransform()
            guard base.isValid, let keyboardVisibleRect, videoEnabled, !lockScreenShowing,
                  workspacePinch == nil, !manualZoom.isIdentity else {
                // Nothing to reveal: the keyboard-open base already shows the
                // typing location. A zoom the user pinches in from here is
                // theirs until the typing location or the keyboard changes.
                typingReveal = .zero
                typingRevealNeedsUpdate = false
                return base
            }
            if bounds.size != typingRevealBoundsSize {
                typingRevealBoundsSize = bounds.size
                typingRevealNeedsUpdate = true
            }
            if typingRevealNeedsUpdate, !manualViewportGestureActive {
                typingRevealNeedsUpdate = false
                if let focus = typingFocusRect {
                    typingReveal = RemoteViewportCalculator.typingRevealOffset(
                        of: RemoteViewportCalculator.applyManualZoom(to: base, state: manualZoom),
                        focus: focus, visibleRect: keyboardVisibleRect, current: typingReveal)
                }
            }
            return base.offsetBy(typingReveal)
        }

        /// The typing location for `typingReveal`: the caret that steers, or
        /// the last touch as a point.
        private var typingFocusRect: CGRect? {
            if let caret = typingFocus.steeringCaret { return caret }
            return lastAnchor.map { CGRect(origin: $0, size: .zero) }
        }

        /// A pinch or Move View gesture is moving the picture right now.
        private var manualViewportGestureActive: Bool {
            if navigationSession.touchCount > 0 { return true }
            guard let recognizer = twoFingerRecognizer, recognizer.intent == .viewportZoomPan else { return false }
            return recognizer.state == .began || recognizer.state == .changed
        }

        /// The normal or keyboard-adjusted presentation, *before* manual
        /// zoom/pan and the typing reveal — the fixed reference frame
        /// `presentationBase` moves, so there is exactly one place that
        /// decides between `.normal`/`.keyboardOpen`.
        private func unzoomedBaseTransform() -> RemoteViewportTransform {
            guard !bounds.isEmpty else { return .invalid }
            if !videoEnabled {
                let visible = bounds.intersection(keyboardVisibleRect ?? bounds)
                guard !visible.isNull, !visible.isEmpty else { return .invalid }
                return RemoteViewportTransform(
                    remoteCrop: CGRect(x: 0, y: 0, width: 1, height: 1),
                    displayedRect: visible)
            }
            guard let video = receiver?.videoSize, video != .zero else { return .invalid }
            if let keyboardVisibleRect, lockScreenShowing {
                lastCaretBase = nil
                return RemoteViewportCalculator.lockScreenKeyboardOpen(
                    viewBounds: bounds, remoteAspectSize: video, visibleRect: keyboardVisibleRect)
            }
            if let keyboardVisibleRect {
                let base = RemoteViewportCalculator.keyboardOpen(
                    viewBounds: bounds, remoteAspectSize: video,
                    visibleRect: keyboardVisibleRect, anchor: lastAnchor,
                    zoomEnabled: zoomWhileTypingEnabled,
                    caret: typingFocus.steeringCaret, previous: lastCaretBase)
                lastCaretBase = typingFocus.steeringCaret == nil ? nil : base.displayedRect
                return base
            }
            lastCaretBase = nil
            return RemoteViewportCalculator.normal(viewBounds: bounds, remoteAspectSize: video)
        }

        /// Positions a content layer (the AVSBDL sublayer or the Metal
        /// layer) using `bounds`/`anchorPoint`/`position`/`transform`
        /// rather than `frame`, because neither renderer supports drawing a
        /// cropped sub-region on its own (AVSBDL's `videoGravity` and the
        /// Metal shader's fullscreen-quad UV both always show the *whole*
        /// frame). Instead, the layer is always sized at its natural,
        /// un-zoomed (`normalRect`) size, and a `CGAffineTransform` scales
        /// it — around whatever point in its own bounds corresponds to
        /// `remoteCrop`'s origin — so only that cropped fraction ends up
        /// visible, at `displayedRect`. A pure compositing trick: neither
        /// renderer's actual drawing changes.
        private func applyContentGeometry(_ layer: CALayer, normalRect: CGRect, transform: RemoteViewportTransform) {
            guard transform.isValid, normalRect.width > 0, normalRect.height > 0 else {
                layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                layer.bounds = CGRect(origin: .zero, size: bounds.size)
                layer.position = CGPoint(x: bounds.midX, y: bounds.midY)
                layer.setAffineTransform(.identity)
                return
            }
            let scale = transform.displayedRect.width / max(transform.remoteCrop.width * normalRect.width, 0.0001)
            layer.bounds = CGRect(origin: .zero, size: normalRect.size)
            layer.anchorPoint = CGPoint(x: transform.remoteCrop.midX, y: transform.remoteCrop.midY)
            layer.position = transform.viewPoint(forRemote: CGPoint(x: transform.remoteCrop.midX,
                                                                     y: transform.remoteCrop.midY))
            layer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale)
                .rotated(by: transform.rotationRadians))
        }

        /// View points per Mac pixel under the current transform — used to
        /// convert a finger-pan drag into `sendScroll`'s pixel deltas. `nil`
        /// when there's nothing valid to scroll against.
        private func pointsPerRemotePixel(video: CGSize) -> CGFloat? {
            guard currentTransform.isValid, video.width > 0, currentTransform.remoteCrop.width > 0 else { return nil }
            return currentTransform.displayedRect.width / (currentTransform.remoteCrop.width * video.width)
        }

        /// One confirmed Mac cursor report. Showing, hiding and jumps are drawn now. Moves are
        /// drawn on the display's refreshes by `cursorPacer`, about one report interval behind
        /// and only ever on the path between two reports, so the pointer advances evenly
        /// however the reports were bunched on the way here.
        func moveCursor(x: Double, y: Double, visible: Bool) {
            #if DEBUG
            defer { logCursorTraceIfDue(reason: "moveCursor") }
            #endif
            cursorVisible = visible
            let report = CGPoint(x: x, y: y)
            guard pacesCursor else {
                drawCursor(at: report)
                return
            }
            cursorPacer.receive(report, visible: visible, at: CACurrentMediaTime())
            #if DEBUG
            cursorPacingReports += 1
            #endif
            if cursorPacer.isSettled {
                stopCursorLink()
                drawCursor(at: cursorPacer.newest ?? report)
            } else {
                startCursorLink()
            }
        }

        private func drawCursor(at point: CGPoint) {
            let moved = point != cursorNorm
            if moved { noteCursorMoved() }
            cursorNorm = point
            // The view moves first (when it follows), so the pointer is laid out once, where it lands.
            if moved { followCursorIfNeeded() }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cursorLayer.isHidden = !videoEnabled || !cursorVisible || cursorLayer.contents == nil
            updateCursorLayout()
            CATransaction.commit()
        }

        // MARK: Auto-Pan (Mirror, Extend)

        private var autoPanEnabled = false
        /// When this device last moved the Mac pointer relatively (Trackpad mode, or Direct
        /// Touch's precision move). The picture follows the pointer only then: never for a
        /// pointer someone moves at the Mac. A finger or hardware pointer that points where it
        /// is scrolls the picture at the edge instead (`noteEdgePan`).
        private var lastRelativePointerMove: CFTimeInterval = -.infinity
        /// Covers the reports still on their way after the fingers stop.
        private static let autoPanFollowWindow: CFTimeInterval = 0.75

        func setAutoPanEnabled(_ enabled: Bool) { autoPanEnabled = enabled }

        private static func isRightAngle(_ radians: CGFloat) -> Bool {
            guard radians.isFinite else { return false }
            let quarters = radians / (.pi / 2)
            return abs(quarters - quarters.rounded()) < 1e-3
        }

        /// Absolute input (a finger, a pointer over the picture, a scroll that places the
        /// pointer) puts the pointer where it points: nothing for the view to follow.
        func endAutoPanEligibility() { lastRelativePointerMove = -.infinity }

        // MARK: Auto-Pan for a finger or mouse (Mirror, Extend, Window mode)

        /// Window mode: the pane under a point (normalized to the picture) whose view may scroll
        /// (zoomed in or filled, and allowed by the Auto-Pan setting): its id and normalized rect.
        var workspaceEdgePanPane: ((CGPoint) -> (id: String, rect: CGRect)?)?
        /// Window mode: moves that pane's view (pane, began, ended, point, step), normalized to the
        /// picture.
        var workspaceEdgePan: ((String, Bool, Bool, CGPoint, CGVector) -> WorkspaceEdgeScrollResult)?
        private var edgePan = EdgeAutoScroll()
        private var edgePanLink: CADisplayLink?
        private var edgePanLastTick: CFTimeInterval?
        /// Puts the Mac pointer back under the held point once the picture has moved under it.
        private var edgePanAim: ((CGPoint) -> Void)?
        /// Window mode: the pane being scrolled (normalized rect), and whether its scroll began.
        private var edgePanPane: CGRect?
        private var edgePanPaneID: String?
        private var edgePanPaneBegan = false

        /// A finger or mouse pointer that points where it is moved the Mac pointer to `viewPoint`.
        /// Held in the edge band of a zoomed view it moved toward, the picture scrolls
        /// (`EdgeAutoScroll`) and `aim` puts the Mac pointer back under it, so a drag carries on
        /// onto what scrolls into view. A tap, a press that stays put, local controls (they never
        /// reach this view) and fitted pictures never scroll.
        private func noteEdgePan(_ viewPoint: CGPoint, aim: @escaping (CGPoint) -> Void) {
            guard edgePanInputAllowed else { endEdgePan(); return }
            // A pointer that left the pane it was scrolling (a mouse moving on) starts over in
            // whatever pane it is over now.
            if edgePan.isTracking, edgePanPane != nil,
               let area = edgePanRegion()?.area, !area.insetBy(dx: -1, dy: -1).contains(viewPoint) {
                endEdgePan()
            }
            if !edgePan.isTracking {
                if let pick = workspaceEdgePanPane {
                    let base = unzoomedBaseTransform().displayedRect
                    guard base.width > 0, base.height > 0,
                          let pane = pick(CGPoint(x: (viewPoint.x - base.minX) / base.width,
                                                  y: (viewPoint.y - base.minY) / base.height)) else { return }
                    edgePanPane = pane.rect
                    edgePanPaneID = pane.id
                } else {
                    guard localEdgePanAllowed else { return }
                    edgePanPane = nil
                }
            }
            edgePan.note(viewPoint)
            edgePanAim = aim
            if let region = edgePanRegion(), edgePan.velocity(in: region.visible, within: region.area) != nil {
                startEdgePanLink()
            }
        }

        /// The finger lifted, the mouse left, or input stopped: the scroll ends where it is.
        func endEdgePan() {
            stopEdgePanLink()
            if edgePanPaneBegan, let id = edgePanPaneID, let p = edgePan.point, let n = edgePanPicturePoint(p) {
                _ = workspaceEdgePan?(id, false, true, n, .zero)
            }
            edgePan.end()
            edgePanAim = nil
            edgePanPane = nil
            edgePanPaneID = nil
            edgePanPaneBegan = false
        }

        private var edgePanInputAllowed: Bool {
            allowsInput && videoEnabled && !moveViewActive && !twoFingerActive && !workspaceGestureOwned
                && !manualViewportGestureActive
        }

        /// Mirror and Extend: this mode's Auto-Pan is on and the picture is zoomed in by hand at
        /// a right angle (a free angle leaves empty corners inside its box).
        private var localEdgePanAllowed: Bool {
            autoPanEnabled && workspacePinch == nil && manualZoom.scale > ManualViewportState.minScale + 1e-3
                && Self.isRightAngle(manualZoom.rotationRadians) && currentTransform.isValid
        }

        private func edgePanPicturePoint(_ p: CGPoint) -> CGPoint? {
            let base = unzoomedBaseTransform().displayedRect
            guard base.width > 0, base.height > 0 else { return nil }
            return CGPoint(x: (p.x - base.minX) / base.width, y: (p.y - base.minY) / base.height)
        }

        /// Where the band is measured (`visible`) and where the pointer may be (`area`): the
        /// screen inside its safe area (above an open keyboard) in Mirror and Extend; the pane in
        /// Window mode.
        private func edgePanRegion() -> (visible: CGRect, area: CGRect)? {
            var visible = bounds.inset(by: safeAreaInsets)
            if let keyboard = keyboardVisibleRect { visible = visible.intersection(keyboard) }
            if let pane = edgePanPane {
                let base = unzoomedBaseTransform().displayedRect
                let rect = CGRect(x: base.minX + pane.minX * base.width, y: base.minY + pane.minY * base.height,
                                  width: pane.width * base.width, height: pane.height * base.height)
                let shown = rect.intersection(visible)
                guard !shown.isNull, !shown.isEmpty else { return nil }
                return (shown, rect)
            }
            guard !visible.isNull, !visible.isEmpty else { return nil }
            return (visible, bounds)
        }

        private func startEdgePanLink() {
            guard edgePanLink == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(tickEdgePan(_:)))
            let maximum = Float(window?.windowScene?.screen.maximumFramesPerSecond ?? 60)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maximum), maximum: maximum, preferred: maximum)
            link.add(to: .main, forMode: .common)
            edgePanLink = link
            edgePanLastTick = nil
        }

        private func stopEdgePanLink() {
            edgePanLink?.invalidate()
            edgePanLink = nil
            edgePanLastTick = nil
        }

        @objc private func tickEdgePan(_ link: CADisplayLink) {
            let now = link.timestamp
            // A stalled frame never jumps the picture.
            let dt = CGFloat(min(max(now - (edgePanLastTick ?? now), 0), 1.0 / 20))
            edgePanLastTick = now
            guard edgePanInputAllowed, edgePanPane != nil || localEdgePanAllowed,
                  let p = edgePan.point, let region = edgePanRegion(),
                  let v = edgePan.velocity(in: region.visible, within: region.area) else {
                // Out of the band: wait for the pointer to come back (the gesture goes on).
                stopEdgePanLink()
                return
            }
            guard dt > 0 else { return }
            let step = CGVector(dx: v.dx * dt, dy: v.dy * dt)
            if edgePanPane != nil {
                let base = unzoomedBaseTransform().displayedRect
                guard let id = edgePanPaneID, let n = edgePanPicturePoint(p), base.width > 0, base.height > 0 else {
                    endEdgePan()
                    return
                }
                let result = workspaceEdgePan?(id, !edgePanPaneBegan, false, n,
                                               CGVector(dx: step.dx / base.width, dy: step.dy / base.height)) ?? .refused
                switch result {
                case .refused:
                    endEdgePan()
                    return
                case .unchanged:
                    // The picture's end: rest until the pointer moves again (`noteEdgePan`).
                    edgePanPaneBegan = true
                    stopEdgePanLink()
                    return
                case .moved:
                    edgePanPaneBegan = true
                }
            } else {
                let base = presentationBase()
                guard base.isValid else { return }
                var next = manualZoom
                next.panX += step.dx
                next.panY += step.dy
                next = next.clamped(against: base.displayedRect)
                // The picture's end: rest until the pointer moves again (`noteEdgePan`).
                guard next != manualZoom else { stopEdgePanLink(); return }
                manualZoom = next
                setNeedsLayout()
                layoutIfNeeded()
            }
            edgePanAim?(p)
        }

        /// The Mac pointer to the picture under `viewPoint` (a finger or mouse held there).
        private func aimPointer(at viewPoint: CGPoint) {
            guard allowsInput, videoEnabled, let n = normalized(viewPoint) else { return }
            receiver?.sendPointerMove(x: min(max(n.x, 0), 1), y: min(max(n.y, 0), 1))
        }

        /// Auto-Pan (`EdgeAutoPan`): keeps the drawn Mac pointer inside the screen's edges while
        /// this device moves it across a picture zoomed in by hand, as the Overview pane does.
        /// Moves only the local view (nothing goes to the Mac), only while more of the picture
        /// lies past that edge, and never during a pinch or Move View.
        private func followCursorIfNeeded() {
            guard autoPanEnabled, videoEnabled, workspacePinch == nil, cursorOffDisplay == nil, cursorVisible,
                  manualZoom.scale > ManualViewportState.minScale + 1e-3,
                  // A picture turned to a free angle has empty corners inside its box.
                  Self.isRightAngle(manualZoom.rotationRadians),
                  CACurrentMediaTime() - lastRelativePointerMove < Self.autoPanFollowWindow,
                  !manualViewportGestureActive, currentTransform.isValid else { return }
            let base = presentationBase()
            guard base.isValid else { return }
            var visible = bounds.inset(by: safeAreaInsets)
            // Above the docked keyboard while it is open.
            if let keyboard = keyboardVisibleRect { visible = visible.intersection(keyboard) }
            guard !visible.isNull, !visible.isEmpty else { return }
            let content = EdgeAutoPan.boundingBox(of: currentTransform.displayedRect,
                                                  radians: currentTransform.rotationRadians)
            let cursor = currentTransform.viewPoint(forRemote: cursorNorm)
            guard let move = EdgeAutoPan.shift(cursor: cursor, visible: visible, content: content) else { return }
            var next = manualZoom
            next.panX += move.dx
            next.panY += move.dy
            next = next.clamped(against: base.displayedRect)
            guard next != manualZoom else { return }
            manualZoom = next
            setNeedsLayout()
            layoutIfNeeded()
        }

        private func startCursorLink() {
            guard cursorLink == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(tickCursor(_:)))
            // The screen's full rate while the pointer moves: 120 Hz on ProMotion (on iPhone
            // only with CADisableMinimumFrameDurationOnPhone in Info.plist).
            let maximum = Float(window?.windowScene?.screen.maximumFramesPerSecond ?? 60)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maximum), maximum: maximum,
                                                            preferred: maximum)
            link.add(to: .main, forMode: .common)
            cursorLink = link
        }

        private func stopCursorLink() {
            cursorLink?.invalidate()
            cursorLink = nil
        }

        /// Runs only while the pointer is catching up with a report; stops once the newest
        /// report is drawn, so a resting pointer costs nothing.
        @objc private func tickCursor(_ link: CADisplayLink) {
            guard let point = cursorPacer.frame(at: link.timestamp) else {
                stopCursorLink()
                return
            }
            #if DEBUG
            noteCursorPacingTick(moved: point != cursorNorm)
            #endif
            if point != cursorNorm { drawCursor(at: point) }
            if cursorPacer.isSettled { stopCursorLink() }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Off screen: stop pacing and show the newest report when the view returns.
            guard window == nil else { return }
            for strip in scrollStrips { strip.cancelScroll() }
            cancelScrollMomentum()
            endEdgePan()   // its display link holds this view
            guard cursorLink != nil else { return }
            stopCursorLink()
            cursorPacer.settle()
            if let newest = cursorPacer.newest { drawCursor(at: newest) }
        }

        #if DEBUG
        /// Every 2 s while the pointer moves: refreshes drawn, how many held because the next
        /// report had not arrived yet, and the pacing delay. The on-device check for pacing.
        private func noteCursorPacingTick(moved: Bool) {
            cursorPacingTicks += 1
            if !moved { cursorPacingHeldTicks += 1 }
            let now = Date()
            guard now.timeIntervalSince(lastCursorPacingLogAt) >= 2 else { return }
            lastCursorPacingLogAt = now
            Log.info("cursorPacing: refreshes=\(cursorPacingTicks) held=\(cursorPacingHeldTicks) "
                + "reports=\(cursorPacingReports) delayMs=\(String(format: "%.1f", cursorPacer.delay * 1000))")
            cursorPacingTicks = 0
            cursorPacingHeldTicks = 0
            cursorPacingReports = 0
        }
        #endif

        func setCursorSprite(_ image: CGImage, anchor: CGPoint, normSize: CGSize) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cursorLayer.contents = image
            cursorLayer.anchorPoint = anchor
            cursorNormSize = normSize
            cursorLayer.isHidden = !videoEnabled || !cursorVisible
            updateCursorLayout()
            CATransaction.commit()
            #if DEBUG
            Log.info("cursorTrace: setCursorSprite image=\(image.width)x\(image.height) "
                + "anchor=\(anchor) normSize=\(normSize) isHidden=\(cursorLayer.isHidden)")
            #endif
        }

        #if DEBUG
        private var lastCursorTraceAt = Date.distantPast
        /// Throttled to once every 2s — `moveCursor` can arrive at up to
        /// 120Hz over the cursor side channel.
        private func logCursorTraceIfDue(reason: String) {
            let now = Date()
            guard now.timeIntervalSince(lastCursorTraceAt) > 2 else { return }
            lastCursorTraceAt = now
            Log.info("cursorTrace: \(reason) norm=\(cursorNorm) visible=\(cursorVisible) "
                + "isHidden=\(cursorLayer.isHidden) hasContents=\(cursorLayer.contents != nil) "
                + "normSize=\(cursorNormSize) bounds=\(cursorLayer.bounds) position=\(cursorLayer.position) "
                + "transformValid=\(currentTransform.isValid)")
        }
        #endif

        /// Places the cursor sprite via the same `currentTransform` that
        /// positions the content layer and maps touches, so it stays
        /// correctly aligned whether the remote display is zoomed, panned,
        /// or shown normally — including scaling up while zoomed in, and
        /// (correctly) landing outside the clipped view when the Mac
        /// cursor itself is currently outside the visible crop.
        private func updateCursorLayout() {
            layoutCursorSprite()
            updateCursorLocator()
        }

        func setCursorOffDisplay(_ point: CursorLocatorTarget?) {
            guard point != cursorOffDisplay else { return }
            cursorOffDisplay = point
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            updateCursorLocator()
            CATransaction.commit()
        }

        /// Window mode: when the controls tray fades, the drawn pointer fades with it once it has
        /// rested for `cursorRestDelay`, and comes back as soon as the Mac reports a move.
        func setCursorFadesWhenResting(_ fades: Bool) {
            guard fades != cursorFadesWhenResting else { return }
            cursorFadesWhenResting = fades
            updateCursorRestingOpacity()
        }

        private func noteCursorMoved() {
            cursorLastMoved = CACurrentMediaTime()
            guard cursorFadesWhenResting else { return }
            updateCursorRestingOpacity()
        }

        private func updateCursorRestingOpacity() {
            cursorRestCheck?.cancel()
            cursorRestCheck = nil
            let rested = CACurrentMediaTime() - cursorLastMoved
            let fade = cursorFadesWhenResting && rested >= Self.cursorRestDelay
            let target: Float = fade ? 0 : 1
            if cursorLayer.opacity != target {
                let animation = CABasicAnimation(keyPath: "opacity")
                animation.fromValue = cursorLayer.presentation()?.opacity ?? cursorLayer.opacity
                animation.toValue = target
                animation.duration = fade ? 0.28 : 0.12
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                cursorLayer.opacity = target
                cursorLayer.add(animation, forKey: "restingOpacity")
            }
            if cursorFadesWhenResting, !fade {
                let check = DispatchWorkItem { [weak self] in self?.updateCursorRestingOpacity() }
                cursorRestCheck = check
                DispatchQueue.main.asyncAfter(deadline: .now() + (Self.cursorRestDelay - rested) + 0.02, execute: check)
            }
        }

        func setCursorLocatorEnabled(_ enabled: Bool) {
            guard enabled != cursorLocatorEnabled else { return }
            cursorLocatorEnabled = enabled
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            updateCursorLocator()
            CATransaction.commit()
        }

        /// Shows the locator while the Mac pointer is known and out of the visible picture.
        /// No animation, so it never pulses or slides (Reduce Motion needs nothing extra).
        private func updateCursorLocator() {
            updateLocatorArrow()
            updateResumeMarker()
        }

        /// Shows the re-entry ring while the Mac pointer is on another display and a touch
        /// would take over at a known spot: only when the locator is on and input reaches the
        /// Mac (view-only has no spot to take over). It goes with the report, so it is gone
        /// once the pointer is back.
        private func updateResumeMarker() {
            guard videoEnabled, cursorLocatorEnabled, allowsInput, currentTransform.isValid,
                  let resume = cursorOffDisplay?.resume else {
                resumeMarkerLayer.isHidden = true
                return
            }
            let p = currentTransform.viewPoint(forRemote: resume)
            guard p.x.isFinite, p.y.isFinite else {
                resumeMarkerLayer.isHidden = true
                return
            }
            resumeMarkerLayer.position = p
            resumeMarkerLayer.isHidden = false
        }

        private func updateLocatorArrow() {
            // Where the pointer is: on another display, or the drawn one (maybe out of view).
            let target = cursorOffDisplay?.point ?? (cursorVisible && cursorLayer.contents != nil ? cursorNorm : nil)
            guard videoEnabled, cursorLocatorEnabled, currentTransform.isValid, let target else {
                locatorLayer.isHidden = true
                return
            }
            var visible = currentTransform.displayedRect.intersection(bounds.inset(by: safeAreaInsets))
            if let pane = cursorOffDisplay?.pane {
                // Window mode, over no pane: point from the active pane's picture.
                let a = currentTransform.viewPoint(forRemote: pane.origin)
                let b = currentTransform.viewPoint(forRemote: CGPoint(x: pane.maxX, y: pane.maxY))
                visible = visible.intersection(CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                                                      width: abs(b.x - a.x), height: abs(b.y - a.y)))
            }
            visible = visible.insetBy(dx: 4, dy: 4)
            guard !visible.isNull, !visible.isEmpty,
                  let placement = OffscreenCursorLocator.placement(
                      cursor: currentTransform.viewPoint(forRemote: target), content: visible,
                      indicatorSize: Self.locatorSize) else {
                locatorLayer.isHidden = true
                return
            }
            locatorLayer.position = placement.center
            locatorLayer.setAffineTransform(CGAffineTransform(rotationAngle: placement.angle)
                .scaledBy(x: placement.scale, y: placement.scale))
            locatorLayer.isHidden = false
        }

        private func layoutCursorSprite() {
            guard currentTransform.isValid else { return }
            let displayedRect = currentTransform.displayedRect
            let crop = currentTransform.remoteCrop
            let scaleX = displayedRect.width / crop.width
            let scaleY = displayedRect.height / crop.height
            var size: CGSize
            var paneTurn: CGFloat = 0
            if let pane = cursorPaneSize {
                // Window mode: sized by the pane under it (its Fit/Fill and zoom), so it keeps its
                // shape in a pane of any shape; bounded so it stays visible in a small pane and
                // doesn't swamp a zoomed one. Turned with the pane.
                size = CGSize(width: pane.normSize.width * scaleX, height: pane.normSize.height * scaleY)
                // In the focused Overview pane (where the Mac puts its cursor) at least a real pointer's size.
                size = PaneCursorSizing.bounded(size, inOverview: workspaceOverviewFocused?() ?? false)
                paneTurn = CGFloat(pane.rotation) * .pi / 180
            } else {
                guard cursorNormSize != .zero else { return }
                size = CGSize(width: cursorNormSize.width * scaleX, height: cursorNormSize.height * scaleY)
            }
            cursorLayer.bounds = CGRect(origin: .zero, size: size)
            cursorLayer.position = currentTransform.viewPoint(forRemote: cursorNorm)
            cursorLayer.setAffineTransform(CGAffineTransform(rotationAngle: currentTransform.rotationRadians + paneTurn))
        }

        func setCursorPaneSize(_ size: CursorPaneSize?) {
            guard size != cursorPaneSize else { return }
            cursorPaneSize = size
            // Another pane: the report that follows is drawn where it is, not glided to.
            cursorPacer.jumpAtNextReport()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            updateCursorLayout()
            CATransaction.commit()
        }

        // Maps a view-local point into normalized remote-display space
        // through `currentTransform` — the exact inverse of how the
        // content layer and cursor are placed, so a visible Mac control
        // tapped while zoomed/panned still receives input at that precise
        // Mac location.
        fileprivate func normalized(_ point: CGPoint) -> (x: Double, y: Double)? {
            // Mid-animation (keyboard, caret or anchor re-target, zoom reset)
            // the model value is already the end state while the picture is
            // still sliding: map through what the finger is actually on.
            guard let remote = presentedTransform().remotePoint(forView: point) else { return nil }
            return (Double(remote.x), Double(remote.y))
        }

        private func isFinger(_ touch: UITouch) -> Bool {
            switch touch.type {
            case .direct, .indirectPointer: return true
            default: return false
            }
        }

        private func isPencil(_ touch: UITouch) -> Bool {
            touch.type == .pencil
        }

        private var twoFingerActive = false
        private var lastPan = CGPoint.zero
        private var gestureEmissionGate = GestureEmissionGate()
        private var lastNorm: (x: Double, y: Double) = (0.5, 0.5)

        // MARK: - System-gesture touch ownership
        //
        // Every finger touch currently down on this view, tracked
        // independently of which recognizer(s) also see it — the source of
        // truth `cancelTouchForGestureOwnership` snapshots from.
        private var activeFingerTouchIDs: Set<ObjectIdentifier> = []
        // The touches a system gesture (Mission Control, Spaces, App
        // Exposé, pinch/spread, viewport pinch-zoom) has claimed. The
        // three-finger and pinch/spread recognizers set `cancelsTouchesInView
        // = false` (so they can coexist with `twoFingerRecognizer` while
        // undecided — see its delegate doc), which means UIKit keeps delivering these
        // exact touches' `moved`/`ended` samples to this view for the rest
        // of their physical lifetime, well past the moment ownership was
        // taken (typically mid-swipe, long before all fingers have lifted).
        // Routing those leftover samples into `pointerEngine`/the legacy
        // touch path would let a still-lifting 3-finger sequence's
        // intermediate 2-then-1-touch states be reinterpreted as a fresh
        // right-click chord or pointer session — once a system gesture
        // claims a touch sequence, every touch in it stays consumed until
        // the whole sequence reaches zero, never returned to pointer/chord
        // recognition. `routeTouches` filters exactly this set out; only a
        // touch that begins after its own id is gone (or was never in this
        // set to begin with) may create new pointer/click state.
        private var systemGestureOwnedTouchIDs: Set<ObjectIdentifier> = []

        /// True from the moment a system gesture claims a touch sequence
        /// until every touch in it has physically ended — i.e. exactly
        /// `!systemGestureOwnedTouchIDs.isEmpty`, named for readability at
        /// its call sites. `twoFingerRecognizer`/`viewportDoubleTapRecognizer`
        /// stay attached and receive these touches like any other UIKit
        /// recognizer (see `cancelTouchForGestureOwnership`'s doc for why
        /// detaching them via `isEnabled` toggling was reverted); their
        /// *output* — `didTwoFingerGesture`/`didViewportDoubleTap` — is what
        /// this gates, at the very top of each action method.
        private var systemGestureSequenceOwned: Bool { !systemGestureOwnedTouchIDs.isEmpty }
        /// Set the instant the last owned touch ends; consumed (and the
        /// recognizers actually reset) only once `activeFingerTouchIDs` is
        /// ALSO empty — see the `ended` branch of `routeTouches` for why an
        /// overlapping fresh touch must delay this rather than let it fire
        /// while that touch is still physically down.
        private var recognizerResetPending = false

        // MARK: - Remote-scroll momentum

        // Recent velocity samples for the LIVE scroll only — reset every
        // time a fresh scroll begins, fed on every `continueScroll` tick.
        // Pure/testable estimation logic lives in `Shared/ScrollMomentum.swift`;
        // this is just the UIKit-side glue driving it off real touch/frame
        // timing, mirroring how `pointerEngine`/`schedulePointerPoll` split
        // pure policy from UIKit glue.
        private var scrollVelocityTracker = ScrollVelocityTracker()
        private var scrollMomentumSession: ScrollMomentumSession?
        private var scrollMomentumDisplayLink: CADisplayLink?

        @objc func didThreeFingerSystemPan(_ recognizer: UIPanGestureRecognizer) {
            switch recognizer.state {
            case .began, .changed:
                guard recognizer.numberOfTouches == 3 else { return }
                let translation = recognizer.translation(in: self)
                guard let gesture = ReceiverGesture.swipe(translationX: Double(translation.x),
                                                          translationY: Double(translation.y)),
                      gestureEmissionGate.claim() else { return }
                takeGestureOwnershipAndSend(gesture)
            default:
                gestureEmissionGate.reset()
            }
        }

        @objc func didThreeFingerSystemTap(_ recognizer: ThreeFingerTapGestureRecognizer) {
            guard recognizer.state == .recognized,
                  let gesture = ReceiverGesture.threeFingerTap(
                    touchCount: recognizer.recognizedTouchCount,
                    maximumMovement: recognizer.maximumMovement) else { return }
            takeGestureOwnershipAndSend(gesture)
        }

        @objc func didPinchSpreadSystemGesture(_ recognizer: PinchSpreadSystemGestureRecognizer) {
            switch recognizer.state {
            case .began:
                guard let gesture = recognizer.recognizedGesture else { return }
                guard gestureEmissionGate.claim() else { return }
                takeGestureOwnershipAndSend(gesture)
            case .ended, .cancelled, .failed:
                gestureEmissionGate.reset()
            default:
                break
            }
        }

        private func takeGestureOwnershipAndSend(_ gesture: ReceiverGesture) {
            guard allowsInput else { return }
            twoFingerActive = false
            cancelTouchForGestureOwnership()
            receiver?.sendGesture(name: gesture.rawValue)
        }

        // MARK: - Two-finger gesture: remote scroll / local viewport zoom+pan

        /// The single action for `twoFingerRecognizer` — see its type doc
        /// for the full three-way arbitration model. `recognizer.intent` is
        /// fixed for the lifetime of one gesture once it leaves `.undecided`
        /// (the recognizer's own contract), so this only ever needs to
        /// branch on it, never re-decide.
        @objc func didTwoFingerGesture(_ recognizer: TwoFingerViewportGestureRecognizer) {
            // The recognizer stays attached to and receives every touch
            // normally — including a system gesture's remaining fingers as
            // they lift — so its OWN state may reflect leftovers from an
            // already-claimed sequence. Ignore its output entirely for as
            // long as that sequence hasn't fully drained; see
            // `cancelTouchForGestureOwnership`'s doc for why the touches
            // themselves are never detached from it anymore.
            #if DEBUG
            // Checkpoint F — remove once root-caused.
            Log.info("inputTrace: didTwoFingerGesture state=\(recognizer.state.rawValue) intent=\(recognizer.intent) "
                     + "systemGestureSequenceOwned=\(systemGestureSequenceOwned)")
            #endif
            guard !systemGestureSequenceOwned else { return }
            if routeWorkspaceGesture(recognizer) { return }
            // Remote scroll and App Gesture Commands need Allow Input; the
            // local viewport needs Local View Navigation.
            let routes = TwoFingerRoutingPolicy.routes(
                intent: recognizer.intent, remoteInputAllowed: allowsInput,
                localNavigationAllowed: localNavigationAllowed, videoEnabled: videoEnabled,
                pinchTarget: pinchTarget, rotateTarget: rotateTarget)
            switch recognizer.state {
            case .began:
                switch recognizer.intent {
                case .scroll:
                    if routes.contains(.remoteScroll) { beginScroll(at: recognizer.midpoint) }
                case .viewportZoomPan:
                    beginViewportManipulation()
                    if routes.contains(.viewport) { applyViewportPinchUpdate(recognizer) }
                    if routes.contains(.appCommands) { beginAppGesturesIfNeeded(recognizer) }
                case .undecided:
                    break   // never begins while undecided — see the recognizer.
                }
            case .changed:
                switch recognizer.intent {
                case .scroll:
                    if routes.contains(.remoteScroll) { continueScroll(recognizer) }
                case .viewportZoomPan:
                    if routes.contains(.viewport) { applyViewportPinchUpdate(recognizer) }
                    if routes.contains(.appCommands) { updateAppGestures(recognizer) }
                case .undecided:
                    break
                }
            default:
                // `.ended`/`.cancelled`/`.failed`. Only a real `.ended`
                // scroll release (not a cancellation — another gesture or
                // system takeover already calls `cancelScrollMomentum()`
                // itself) can start momentum.
                let wasScrolling = twoFingerActive && recognizer.intent == .scroll
                twoFingerActive = false
                if recognizer.state == .ended, wasScrolling {
                    beginScrollMomentum()
                } else {
                    cancelScrollMomentum()
                }
                endAppGestures(cancelled: recognizer.state != .ended)
            }
        }

        /// Ownership hand-off for the `.viewportZoomPan` intent, mirroring
        /// the existing system gestures' `takeGestureOwnershipAndSend` —
        /// this is the *only* place remote scroll/touch gets suppressed for
        /// a viewport gesture, and it happens once, at commitment, not on
        /// every frame — there is no second recognizer racing this one to
        /// coordinate against any more.
        ///
        /// Deliberately calls `cancelPointerAndLegacyTouchState()`, NOT
        /// `cancelTouchForGestureOwnership()` — a viewport pinch/pan is a
        /// LOCAL takeover from `pointerEngine`/the legacy click path, never
        /// an external system gesture, so its own two fingers must never
        /// join `systemGestureOwnedTouchIDs`. Doing so used to silence
        /// `didTwoFingerGesture`'s own subsequent `.changed` callbacks for
        /// the rest of THIS SAME gesture (its top-level guard checks
        /// exactly that set) — a real-device trace caught pinch/pan
        /// updating once at `.began` and then going dead until the fingers
        /// lifted. `twoFingerRecognizer` keeps tracking these touches
        /// completely normally throughout — see the type doc.
        private func beginViewportManipulation() {
            twoFingerActive = false
            cancelPointerAndLegacyTouchState()   // also cancels any remote-scroll momentum — see its doc
            manualZoomGestureStart = manualZoom
            manualZoomGestureBase = presentationBase().displayedRect
            engagedSnapQuarter = nil
        }

        private func applyViewportPinchUpdate(_ recognizer: TwoFingerViewportGestureRecognizer) {
            guard videoEnabled else { return }
            guard manualZoomGestureBase.width > 0, manualZoomGestureBase.height > 0 else { return }
            let scaleRatio = pinchTarget == .viewport ? recognizer.scaleRatio : 1
            let rotationDelta = rotateTarget == .viewport ? recognizer.rotationDelta : 0
            var next = ManualViewportState.pinching(
                from: manualZoomGestureStart,
                initialBase: manualZoomGestureBase,
                initialMidpoint: recognizer.initialMidpoint,
                currentMidpoint: recognizer.midpoint,
                scaleRatio: scaleRatio,
                rotationDelta: rotationDelta)
            if rotateTarget == .viewport {
                let snap = ViewportRotationSnap.snappedAngle(next.rotationRadians, enabled: snapRotation)
                next.rotationRadians = snap.angle
                if let quarter = snap.targetQuarter, quarter != engagedSnapQuarter {
                    engagedSnapQuarter = quarter
                    onRotationSnap?()
                } else if snap.targetQuarter == nil {
                    engagedSnapQuarter = nil
                }
            }
            manualZoom = next
            setNeedsLayout()
            layoutIfNeeded()
        }

        private var effectivePinchTarget: ReceiverGestureTarget {
            VideoInteractionPolicy.effectiveTarget(stored: pinchTarget, videoEnabled: videoEnabled)
        }

        private var effectiveRotateTarget: ReceiverGestureTarget {
            VideoInteractionPolicy.effectiveTarget(stored: rotateTarget, videoEnabled: videoEnabled)
        }

        /// App mode is EXPERIMENTAL command routing only (spec H/I): pinch/
        /// rotation magnitude accumulates locally and fires discrete
        /// Zoom In/Out / Rotate Left/Right keyboard chords — it never
        /// mutates the local viewport, and never also injects a continuous
        /// native gesture at the same time (see
        /// `AppGestureCommandAccumulator`'s doc for why only one path runs).
        private func beginAppGesturesIfNeeded(_ recognizer: TwoFingerViewportGestureRecognizer) {
            lastAppScaleRatio = recognizer.scaleRatio
            lastAppRotation = recognizer.rotationDelta
            if effectivePinchTarget == .app {
                appMagnifyActive = true
                pinchCommandAccumulator.reset()
            }
            if effectiveRotateTarget == .app {
                appRotateActive = true
                rotationCommandAccumulator.reset()
            }
        }

        private func updateAppGestures(_ recognizer: TwoFingerViewportGestureRecognizer) {
            if appMagnifyActive {
                let previous = max(lastAppScaleRatio, 0.0001)
                let logDelta = log(Double(recognizer.scaleRatio / previous))
                lastAppScaleRatio = recognizer.scaleRatio
                let fires = pinchCommandAccumulator.advance(by: logDelta)
                fireAppGestureCommands(fires > 0 ? .zoomIn : .zoomOut, count: abs(fires))
            }
            if appRotateActive {
                let delta = ManualViewportState.normalizedAngle(recognizer.rotationDelta - lastAppRotation)
                lastAppRotation = recognizer.rotationDelta
                let fires = rotationCommandAccumulator.advance(by: Double(delta))
                fireAppGestureCommands(fires > 0 ? .rotateRight : .rotateLeft, count: abs(fires))
            }
        }

        private func endAppGestures(cancelled: Bool) {
            if appMagnifyActive { pinchCommandAccumulator.reset() }
            if appRotateActive { rotationCommandAccumulator.reset() }
            appMagnifyActive = false
            appRotateActive = false
        }

        private func fireAppGestureCommands(_ kind: AppGestureCommandKind, count: Int) {
            guard count > 0 else { return }
            let shortcut = appGestureCommands.shortcut(for: kind)
            for _ in 0..<count {
                receiver?.sendKeyboardPress(usage: shortcut.usage,
                                            modifiers: shortcut.modifiers.modifiers.map(\.rawValue))
            }
        }

        private func beginScroll(at midpoint: CGPoint) {
            guard remoteScrollScale != nil else { return }
            cancelScrollMomentum()   // touching again immediately cancels any active momentum
            scrollVelocityTracker.reset()
            scrollVelocityTracker.record(dx: 0, dy: 0, at: CACurrentMediaTime())
            twoFingerActive = true
            lastPan = .zero
            // macOS delivers scroll to whatever sits under the cursor, and
            // the cursor no longer follows the fingers now that a press is
            // withheld until it commits. Put it on the gesture once, up
            // front, so the scroll lands on the window being touched. Once
            // only: a real trackpad does not drag the cursor while
            // scrolling, and moving it mid-gesture would change the target.
            // Direct Touch intentionally targets the scroll under the
            // fingers. Trackpad must never teleport the Mac cursor: this
            // legacy absolute touch message can race a right-click chord
            // and arrive immediately before its right mouseDown.
            if pointerEngine.inputMode.seedsAbsoluteScrollTarget, let n = normalized(midpoint) {
                lastNorm = n
                receiver?.sendTouch(phase: "moved", x: n.x, y: n.y)
            }
        }

        private func continueScroll(_ recognizer: TwoFingerViewportGestureRecognizer) {
            guard twoFingerActive, let scale = remoteScrollScale else { return }
            // Cumulative translation since the gesture started, matching
            // `UIPanGestureRecognizer.translation(in:)`'s convention (this
            // recognizer isn't one, so it's derived from the midpoint here
            // instead of read off the recognizer directly).
            let t = CGPoint(x: recognizer.midpoint.x - recognizer.initialMidpoint.x,
                            y: recognizer.midpoint.y - recognizer.initialMidpoint.y)
            // Deltas in video pixels, natural-scrolling direction.
            let stepX = t.x - lastPan.x
            let stepY = t.y - lastPan.y
            sendRemoteScroll(dx: stepX / scale, dy: stepY / scale)
            // Recorded in view points (pre-scale), matching the domain
            // `cancelScrollMomentum`/`beginScrollMomentum` convert from —
            // see `tickScrollMomentum`.
            recordScroll(dx: stepX, dy: stepY)
            lastPan = t
        }

        /// Starts a decaying momentum phase from the velocity estimated
        /// over the just-ended scroll's recent samples — a no-op if the
        /// release was too slow to clear `ScrollMomentumConfig.minReleaseVelocity`.
        private func recordScroll(dx: CGFloat, dy: CGFloat) {
            let time = CACurrentMediaTime()
            scrollVelocityTracker.record(dx: dx, dy: dy, at: time)
            if let scrollFeedback {
                scrollFeedback.update(scrollVelocityTracker.releaseVelocity(at: time) ?? .zero)
            }
        }

        private func beginScrollMomentum(edge: ScrollStripEdge? = nil) {
            let releaseTime = CACurrentMediaTime()
            defer { scrollVelocityTracker.reset() }
            guard scrollMomentumEnabled, allowsInput,
                  edge.map({ scrollRailFrames[$0] != nil }) ?? true,
                  let velocity = scrollVelocityTracker.releaseVelocity(at: releaseTime),
                  let session = ScrollMomentumSession(initialVelocity: velocity, at: releaseTime) else {
                scrollFeedback?.stop()
                return
            }
            momentumEdge = edge
            scrollMomentumSession = session
            scrollMomentumDisplayLink?.invalidate()
            let link = CADisplayLink(target: self, selector: #selector(tickScrollMomentum))
            // Remote input needs no more packets than the standard UIKit refresh cadence.
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            scrollMomentumDisplayLink = link
        }

        @objc private func tickScrollMomentum() {
            let scale: CGFloat? = momentumEdge == nil ? remoteScrollScale : 1
            guard allowsInput, let session = scrollMomentumSession, let scale else {
                cancelScrollMomentum()
                return
            }
            let (delta, alive) = session.tick(now: CACurrentMediaTime())
            if delta.dx != 0 || delta.dy != 0 {
                sendRemoteScroll(dx: delta.dx / scale, dy: delta.dy / scale, atCurrentCursor: momentumEdge != nil)
            }
            scrollFeedback?.update(session.velocity, tracking: false)
            if !alive { cancelScrollMomentum() }
        }

        /// Stops any active/pending remote-scroll momentum immediately and
        /// forgets its velocity history. MUST be called on every ownership
        /// transition away from remote scroll (a new touch, pinch/pan,
        /// pointer interaction, system gesture, input-disable, pause, or
        /// disconnect) — see call sites.
        private func cancelScrollMomentum() {
            scrollMomentumDisplayLink?.invalidate()
            scrollMomentumDisplayLink = nil
            scrollMomentumSession = nil
            let finishedEdge = momentumEdge
            momentumEdge = nil
            if let finishedEdge {
                scrollStrips.first { $0.edge == finishedEdge }?.momentumEnded()
            }
            scrollFeedback?.stop()
        }

        /// Toggles between the normal 1x viewport and the most recent
        /// meaningful manually-zoomed/panned state: zoomed -> stores it and
        /// resets to exactly 1x; already at 1x with a remembered state ->
        /// restores it, clamped against the *current* geometry (rotation,
        /// keyboard, or receiver-size changes since it was stored). Never
        /// persisted across launches — a plain instance property.
        @objc func didViewportDoubleTap(_ recognizer: UITapGestureRecognizer) {
            // See `didTwoFingerGesture`'s matching guard doc — this
            // recognizer stays attached to a system gesture's leftover
            // touches too.
            guard !systemGestureSequenceOwned else { return }
            if workspacePinch != nil {
                // Window mode: reset the pane under the fingers; never a click on the Mac.
                guard recognizer.state == .ended, videoEnabled, let workspaceViewReset else { return }
                let base = unzoomedBaseTransform().displayedRect
                guard base.width > 0, base.height > 0 else { return }
                heldRightTapWork?.cancel()
                heldRightTapWork = nil
                heldRightTaps.removeAll()
                // The engine may still be holding the second tap's right-click for its chain window.
                suppressRightTapsUntil = CACurrentMediaTime() + PointerGestureConfig.tapChainWindow + 0.15
                removeZoomPreview(animated: false)
                let p = recognizer.location(in: self)
                workspaceViewReset(CGPoint(x: (p.x - base.minX) / base.width, y: (p.y - base.minY) / base.height))
                return
            }
            guard recognizer.state == .ended, videoEnabled, localNavigationAllowed else { return }
            let base = presentationBase().displayedRect
            guard let toggled = ViewportResetRestorePolicy.toggled(
                current: manualZoom, memory: manualZoomMemory, base: base) else { return }
            manualZoom = toggled.current
            manualZoomMemory = toggled.memory
            typingRevealNeedsUpdate = true
            animateTransformChange(duration: 0.25, options: .curveEaseInOut)
        }

        /// True whenever the M7 pointer engine already owns this touch
        /// sequence via a *committed* anchor (an absolute-pointer/relative
        /// session, or a later chord/drag on one) — the existing
        /// system-gesture and scroll/pinch recognizers must never also
        /// claim these same touches (see GOAL: "existing pointer session +
        /// two extra fingers" must not become a fresh 3-finger system
        /// gesture).
        ///
        /// `.firstTouchPending`/`.tapBuffered` are deliberately excluded —
        /// those are still mere *arbitration*, not commitment (GOAL:
        /// "fresh 2-finger gestures can actually form before finger 1 is
        /// irrevocably claimed"): the engine hasn't decided anything yet,
        /// so the legacy recognizers must stay free to receive these same
        /// touches and race normally, exactly as before this touch
        /// sequence started. A fresh two-finger candidate not yet
        /// recognized as continuing a buffered right tap
        /// (`.twoFingerPending` without `isChordContinuation`) is excluded
        /// for the same reason.
        private var pointerEngineOwnsAnchor: Bool {
            switch pointerEngine.mode {
            case .absolutePointer, .relativePointerSession, .leftDragHeld, .chordPending, .rightDragHeld,
                 .smartScroll, .touchConsumed:
                return true
            case .twoFingerPending:
                return pointerEngine.isChordContinuation
            case .idle, .firstTouchPending, .tapBuffered, .deferredSystemGesture:
                return false
            }
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === viewportDoubleTapRecognizer,
               ViewportDoubleTapArbitration.mayBeginOverEngine(
                   engineMode: pointerEngine.mode, isChordContinuation: pointerEngine.isChordContinuation,
                   windowMode: workspacePinch != nil) {
                return true
            }
            if pointerEngineOwnsAnchor { return false }
            if gestureRecognizer === threeFingerPanRecognizer {
                return gestureRecognizer.numberOfTouches == 3
            }
            if gestureRecognizer === threeFingerTapRecognizer {
                return threeFingerTapRecognizer?.recognizedTouchCount == 3
            }
            if gestureRecognizer === pinchSpreadGestureRecognizer {
                return (4...5).contains(gestureRecognizer.numberOfTouches)
            }
            // `twoFingerRecognizer` needs no case here: it decides its own
            // intent internally (`TwoFingerGestureClassifier`) and is
            // eligible to begin regardless of `manualZoom` — remote scroll
            // must stay available while manually zoomed (PRODUCT RULE), not
            // just at 1x.
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldReceive touch: UITouch) -> Bool {
            if (touch.type == .direct && (touch.view is EdgeScrollStrip || scrollStrips.contains(where: \.isTracking))) ||
                (!videoEnabled && !currentTransform.containsViewPoint(touch.location(in: self))) {
                return false
            }
            if gestureRecognizer === threeFingerPanRecognizer
                || gestureRecognizer === threeFingerTapRecognizer
                || gestureRecognizer === pinchSpreadGestureRecognizer {
                return touch.type == .direct && !pointerEngineOwnsAnchor
            }
            if gestureRecognizer === twoFingerRecognizer {
                return !pointerEngineOwnsAnchor
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // Let a three-finger swipe take ownership if the two-finger
            // gesture (scroll or viewport) already began before the third
            // finger landed.
            (gestureRecognizer === twoFingerRecognizer
                && otherGestureRecognizer === threeFingerPanRecognizer)
                || (gestureRecognizer === threeFingerPanRecognizer
                    && otherGestureRecognizer === twoFingerRecognizer)
                // The double-tap recognizer needs to observe the same
                // two-finger touch stream as `twoFingerRecognizer` — see its
                // doc comment on why no `require(toFail:)` is needed here.
                || gestureRecognizer === viewportDoubleTapRecognizer
                || otherGestureRecognizer === viewportDoubleTapRecognizer
        }

        /// A system gesture takes ownership from a pending or active touch press.
        /// Release a posted down; discard one that has not reached the Mac.
        /// Also claims every finger currently down for `systemGestureOwnedTouchIDs`
        /// (see its doc) — the whole point being that ownership, once taken,
        /// is never handed back to pointer/chord recognition for these same
        /// touches, no matter how many more `moved`/`ended` samples UIKit
        /// keeps delivering for them.
        ///
        /// An earlier version of this also force-detached `twoFingerRecognizer`/
        /// `viewportDoubleTapRecognizer` by toggling `isEnabled` right here,
        /// mid-sequence, on the theory that UIKit's own touch-recognizer
        /// association would otherwise let them still see these touches. A
        /// real-device trace showed that toggle is what broke drainage: the
        /// bookkeeping below got stuck holding 2 "owned" touches forever
        /// after a later gesture, with `SYSTEM DRAIN` never reaching 0 —
        /// exactly the touches whose `touchesEnded` this view stopped
        /// receiving once their recognizer had been disabled and
        /// re-enabled out from under them mid-flight. Disabling/re-enabling
        /// a recognizer while it still has physically-down touches is not
        /// something UIKit contracts to leave the VIEW's own touch delivery
        /// untouched, and evidently doesn't here.
        ///
        /// So the recognizers now stay attached and continue receiving
        /// these touches completely normally, like any other UIKit
        /// recognizer — `routeTouches`'s raw `touchesEnded`/`touchesCancelled`
        /// (never anything this function touches) is the ONLY thing that
        /// drains `activeFingerTouchIDs`/`systemGestureOwnedTouchIDs`, so it
        /// can never be starved by a recognizer-state side effect again.
        /// What's suppressed instead is their *output*:
        /// `didTwoFingerGesture`/`didViewportDoubleTap` both check
        /// `systemGestureSequenceOwned` first and no-op while it's true —
        /// whatever the recognizer privately thinks it recognized from
        /// leftover touches never reaches scroll/viewport-zoom/right-click
        /// behavior. Their own internal session state (`TwoFingerGestureSession`
        /// et al.) is reset once ownership actually ends — see the
        /// `SYSTEM RELEASE` branch in `routeTouches`.
        ///
        /// ONLY for a genuine EXTERNAL/system takeover (3/4/5-finger
        /// Mission Control/Spaces/App Exposé/Spotlight, pinch-spread) —
        /// see `cancelPointerAndLegacyTouchState()` for the shared
        /// cancellation work this also does, which a LOCAL two-finger
        /// viewport pinch/pan needs too but must reach WITHOUT marking its
        /// own fingers `systemGestureOwnedTouchIDs` (that would silence its
        /// own subsequent `didTwoFingerGesture` callbacks for the rest of
        /// the same gesture — the exact bug a real-device trace caught:
        /// `beginViewportManipulation` used to call this directly).
        private func cancelTouchForGestureOwnership() {
            systemGestureOwnedTouchIDs.formUnion(activeFingerTouchIDs)
            cancelPointerAndLegacyTouchState()
        }

        /// The shared cleanup a touch-sequence takeover needs regardless of
        /// who's taking it over: releases whatever the legacy (non-pointer-
        /// wire) click path had pending, resets `pointerEngine` (any held
        /// button, any tracked touch), and cancels remote-scroll momentum —
        /// so the outgoing owner can never keep acting on a touch stream
        /// that's no longer theirs. Deliberately does NOT touch
        /// `systemGestureOwnedTouchIDs`/`activeFingerTouchIDs` — that
        /// decision (is this an external system gesture, or a still-local
        /// viewport pinch/pan?) belongs entirely to the caller; see
        /// `cancelTouchForGestureOwnership` (external) vs
        /// `beginViewportManipulation` (local).
        private func cancelPointerAndLegacyTouchState() {
            for action in ReceiverTouchOwnership.cancellationActions(downWasSent: downSent) {
                switch action {
                case .sendCancellation:
                    receiver?.sendTouch(phase: "cancelled", x: lastNorm.x, y: lastNorm.y)
                case .discardPendingPress:
                    discardPendingDown()
                }
            }
            // A fresh scroll/pinch (or system gesture) winning ownership of
            // touches the M7 pointer engine may also have been tracking —
            // release any button it already committed and forget its
            // state, so the two systems can never both act on the same
            // touch stream.
            resetPointerEngine()
            // ...and any remote-scroll momentum from a still-coasting
            // PREVIOUS scroll — a system gesture or pointer chord taking
            // ownership now must not leave stale momentum ticking.
            cancelScrollMomentum()
        }

        // A press is only a click once we know a second finger is not coming.
        // Sending `began` on contact posted a mouse-down we then had to take
        // back, and taking it back only works when UIKit happens to deliver
        // `cancelled`; when the pan recognizer misses and we get a plain
        // `ended` instead, that down/up pair *is* a click, which is why every
        // other two-finger scroll opened whatever sat under the first finger.
        // So hold the down until the gesture commits to being one.
        private var pendingDown: (x: Double, y: Double)?
        private var downSent = false
        private var holdTimer: DispatchWorkItem?

        /// Movement (in points) that turns a held press into a drag.
        private let dragSlop: CGFloat = 10
        /// A press this long with no second finger is a deliberate hold, so
        /// commit it: press-and-hold menus and drag handles need the button.
        private let holdDelay: TimeInterval = 0.12
        private var pendingDownPoint: CGPoint = .zero

        /// Emit the withheld `began`, at the point the finger first landed so a
        /// drag starts where the user touched rather than where slop was crossed.
        private func commitPendingDown() {
            guard let p = pendingDown, !downSent else { return }
            downSent = true
            holdTimer?.cancel()
            holdTimer = nil
            // M4 typing-focus anchor: the primary single-finger press is
            // the "meaningful primary interaction" (PRODUCT/FOCUS rules).
            noteAnchorIfOnDisplay(viewPoint: pendingDownPoint, normalized: CGPoint(x: p.x, y: p.y))
            endAutoPanEligibility()
            receiver?.sendTouch(phase: "began", x: p.x, y: p.y)
        }

        /// Drop the press without a trace. Nothing reached the Mac, so there is
        /// no button to release and no click to suppress.
        private func discardPendingDown() {
            pendingDown = nil
            downSent = false
            holdTimer?.cancel()
            holdTimer = nil
        }

        private func send(_ phase: String, _ touches: Set<UITouch>, _ event: UIEvent?) {
            let fingers = touches.filter { isFinger($0) }
            guard !fingers.isEmpty else { return }
            // Ignore single-finger events while a two-finger gesture runs,
            // and end the click if a second finger joins mid-press.
            if twoFingerActive || (event?.allTouches?.filter { isFinger($0) }.count ?? 1) > 1 {
                if downSent {
                    receiver?.sendTouch(phase: "cancelled", x: lastNorm.x, y: lastNorm.y)
                }
                discardPendingDown()
                return
            }
            guard let touch = fingers.first,
                  let norm = normalized(touch.location(in: self)) else { return }
            lastNorm = norm

            switch phase {
            case "began":
                let location = touch.location(in: self)
                pendingDown = norm
                pendingDownPoint = location
                downSent = false
                let work = DispatchWorkItem { [weak self] in self?.commitPendingDown() }
                holdTimer = work
                DispatchQueue.main.asyncAfter(deadline: .now() + holdDelay, execute: work)
                return
            case "ended":
                // A tap: nothing was posted yet, so post the whole click now.
                if pendingDown != nil, !downSent { commitPendingDown() }
                // No down means the press was already discarded (a second
                // finger took it), so there is nothing to release.
                if downSent { receiver?.sendTouch(phase: "ended", x: norm.x, y: norm.y) }
                discardPendingDown()
                return
            case "cancelled":
                if downSent {
                    receiver?.sendTouch(phase: "cancelled", x: norm.x, y: norm.y)
                }
                discardPendingDown()
                return
            case "moved":
                if pendingDown != nil, !downSent {
                    let moved = hypot(touch.location(in: self).x - pendingDownPoint.x,
                                      touch.location(in: self).y - pendingDownPoint.y)
                    // Below slop the finger is still deciding: track the cursor
                    // (the Mac turns a move without a down into mouseMoved) but
                    // keep the button up so a second finger can still cancel.
                    if moved > dragSlop { commitPendingDown() }
                }
            default:
                break
            }

            if phase == "moved", let event {
                // Forward every coalesced sample so the Mac gets the full-rate
                // drag, then UIKit's predicted touch so the cursor leads toward
                // where the finger will be (~1 frame of perceived latency back;
                // corrected by the next real sample).
                for t in event.samples(for: touch) {
                    if let n = normalized(t.location(in: self)) {
                        lastNorm = n
                        receiver?.sendTouch(phase: "moved", x: n.x, y: n.y)
                    }
                }
                if let predicted = event.predictedTouches(for: touch)?.last,
                   let n = normalized(predicted.location(in: self)) {
                    receiver?.sendTouch(phase: "moved", x: n.x, y: n.y)
                }
                return
            }
            receiver?.sendTouch(phase: phase, x: norm.x, y: norm.y)
        }

        // MARK: - M7 pointer/click gestures

        /// Feeds every finger touch in this batch to `pointerEngine` and
        /// dispatches whatever commands come back. Only called when the
        /// connected Mac speaks the pv5 `pointer` wire — see
        /// `routeTouches`.
        private func handlePointerFingerTouches(_ phase: String, _ touches: Set<UITouch>, _ event: UIEvent?) {
            #if DEBUG
            // Checkpoint C — remove once root-caused.
            Log.info("inputTrace: handlePointerFingerTouches phase=\(phase) touches=\(touches.count) "
                     + "engineMode=\(pointerEngine.mode) inputMode=\(pointerEngine.inputMode)")
            #endif
            for touch in touches {
                let viewPoint = touch.location(in: self)
                let norm = normalized(viewPoint).map { CGPoint(x: $0.x, y: $0.y) }
                let enginePhase: PointerTouchSample.Phase
                switch phase {
                case "began": enginePhase = .began
                case "moved": enginePhase = .moved
                case "ended": enginePhase = .ended
                case "cancelled": enginePhase = .cancelled
                default: return
                }
                let sample = PointerTouchSample(id: AnyHashable(ObjectIdentifier(touch)), phase: enginePhase,
                                                viewPoint: viewPoint, normalized: norm, time: touch.timestamp)
                // Natural Touch scrolls without a Smart Touch probe, so its
                // velocity history starts clean at each fresh touch-down.
                if sample.phase == .began, pointerEngine.mode == .idle { scrollVelocityTracker.reset() }
                let commands = pointerEngine.handle(sample)
                dispatchPointerCommands(commands)
                followFingerToEdge(enginePhase, viewPoint: viewPoint, normalized: norm, commands: commands,
                                   fingers: event?.allTouches?.filter { isFinger($0) }.count ?? 1)
                // The single-finger primary press is the M4 typing-focus
                // anchor, same as the legacy path's `commitPendingDown`.
                if (phase == "began" || phase == "moved"), let n = norm,
                   (event?.allTouches?.filter { isFinger($0) }.count ?? 1) == 1 {
                    noteAnchorIfOnDisplay(viewPoint: viewPoint, normalized: n)
                }
            }
            schedulePointerPoll()
        }

        /// Auto-Pan for a finger that drags the pointer or places it under itself (Classic and
        /// Natural Touch, press-and-hold, click-and-drag): `noteEdgePan`. Only while the pointer
        /// is under the finger; a scroll, a precision (relative) move or a second finger ends it.
        private func followFingerToEdge(_ phase: PointerTouchSample.Phase, viewPoint: CGPoint, normalized: CGPoint?,
                                        commands: [PointerCommand], fingers: Int) {
            switch phase {
            case .ended, .cancelled:
                endEdgePan()
                return
            default: break
            }
            guard fingers == 1 else { endEdgePan(); return }
            var placed: CGPoint?
            var other = false
            for command in commands {
                switch command {
                case .moveAbsolute(let x, let y): placed = CGPoint(x: x, y: y)
                case .moveRelative, .scroll, .probeScrollTarget: other = true
                default: break
                }
            }
            if other { endEdgePan(); return }
            guard let placed else { return }
            // The pointer went somewhere other than under the finger (an edge hold, a clamp past
            // the picture): nothing to keep under it.
            guard let normalized, abs(placed.x - normalized.x) < 1e-3, abs(placed.y - normalized.y) < 1e-3
            else { endEdgePan(); return }
            noteEdgePan(viewPoint) { [weak self] in self?.aimPointer(at: $0) }
        }

        private func flushHeldRightTaps() {
            heldRightTapWork?.cancel()
            heldRightTapWork = nil
            guard !heldRightTaps.isEmpty else { return }
            let held = heldRightTaps
            heldRightTaps.removeAll()
            dispatchPointerCommands(held, holdingRightTaps: false)
        }

        /// A whole right-click (down and up), as a two-finger tap produces it.
        private static func isRightTap(_ commands: [PointerCommand]) -> Bool {
            guard let down = commands.firstIndex(where: {
                if case .mouseDown(button: .right, clickCount: _) = $0 { return true } else { return false }
            }) else { return false }
            return commands[down...].contains {
                if case .mouseUp(button: .right, clickCount: _) = $0 { return true } else { return false }
            }
        }

        private func dispatchPointerCommands(_ commands: [PointerCommand], holdingRightTaps: Bool = true) {
            if holdingRightTaps, workspacePinch != nil, Self.isRightTap(commands) {
                guard CACurrentMediaTime() >= suppressRightTapsUntil else { return }
                heldRightTaps += commands
                heldRightTapWork?.cancel()
                let work = DispatchWorkItem { [weak self] in self?.flushHeldRightTaps() }
                heldRightTapWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.workspaceRightTapHold, execute: work)
                return
            }
            // Anything else keeps its order after a right-click still waiting.
            if holdingRightTaps, !commands.isEmpty, !heldRightTaps.isEmpty { flushHeldRightTaps() }
            #if DEBUG
            // Checkpoint D — remove once root-caused.
            if !commands.isEmpty {
                Log.info("inputTrace: dispatchPointerCommands count=\(commands.count) hasReceiver=\(receiver != nil)")
            }
            #endif
            guard !commands.isEmpty, let receiver else { return }
            let trackpad = usesTrackpadPoints(receiver)
            for command in commands {
                switch command {
                case .moveAbsolute(let x, let y):
                    endAutoPanEligibility()
                    if videoEnabled { receiver.sendPointerMove(x: x, y: y) }
                case .moveRelative(let dx, let dy):
                    // Auto-Pan follows every relative move this device makes: Trackpad mode's
                    // pointer and Direct Touch's precision move alike.
                    lastRelativePointerMove = CACurrentMediaTime()
                    if trackpad {
                        receiver.sendPointerMoveRelative(dx: dx, dy: dy, trackpad: true,
                                                         confined: keepPointerOnReceiverDisplay,
                                                         workspaceTrackpad: sequencePaneKind == .trackpad)
                    } else if let scale = remoteScrollScale {
                        // Over a Window-mode pane a relative move goes in canvas pixels (no
                        // trackpadPoints); `autoPan` lets that pane's view follow it.
                        receiver.sendPointerMoveRelative(dx: dx / scale, dy: dy / scale,
                                                         autoPan: receiver.windowModeActive)
                    }
                case .mouseDown(let button, let clickCount):
                    receiver.sendPointerDown(button: button, clickCount: clickCount, trackpad: trackpad,
                                             confined: keepPointerOnReceiverDisplay,
                                             workspaceTrackpad: sequencePaneKind == .trackpad)
                    if button == .right {
                        // Preempt the legacy scroll/pinch recognizer from
                        // also claiming these same two touches — see
                        // `PointerGestureEngine.isChordContinuation`'s doc.
                        cancelRecognizer(.twoFingerViewport)
                    }
                case .mouseUp(let button, let clickCount):
                    receiver.sendPointerUp(button: button, clickCount: clickCount)
                case .probeScrollTarget(let id, let x, let y):
                    // Every Smart Touch candidate starts here, so this is
                    // also where its velocity history starts clean.
                    scrollVelocityTracker.reset()
                    receiver.sendSmartTouchProbe(id: id, x: x, y: y)
                case .scroll(let dx, let dy):
                    // Same units, direction, and momentum sampling as the
                    // two-finger scroll path (`continueScroll`).
                    guard let scale = remoteScrollScale else { continue }
                    sendRemoteScroll(dx: CGFloat(dx) / scale, dy: CGFloat(dy) / scale)
                    recordScroll(dx: CGFloat(dx), dy: CGFloat(dy))
                case .scrollEnded(let momentum):
                    if momentum {
                        beginScrollMomentum()
                    } else {
                        cancelScrollMomentum()
                        scrollVelocityTracker.reset()
                    }
                case .smartTouchFeedback(let feedback):
                    smartTouchHaptics.play(feedback)
                }
            }
        }

        /// Re-polls for the next engine deadline. The engine reports pending
        /// work independently from pointer-session ownership, so click
        /// chains still resolve while their anchor remains on screen and
        /// right taps still resolve after the chord returns to idle.
        private func schedulePointerPoll() {
            pointerPollTimer?.cancel()
            guard let delay = pointerEngine.pollDelay(now: CACurrentMediaTime()) else {
                pointerPollTimer = nil
                return
            }
            let work = DispatchWorkItem { [weak self] in self?.runPointerPoll() }
            pointerPollTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }

        private func runPointerPoll() {
            dispatchPointerCommands(pointerEngine.poll(now: CACurrentMediaTime()))
            schedulePointerPoll()
        }

        private func sendPencilAsTouch(_ phase: String, _ touches: Set<UITouch>, _ event: UIEvent?) {
            guard let touch = touches.first,
                  let norm = normalized(touch.location(in: self)) else { return }
            lastNorm = norm
            endAutoPanEligibility()
            // Pre-pv3-pencil-wire fallback: "began" is this path's down.
            if phase == "began" { noteAnchorFromNormalized(x: norm.x, y: norm.y) }
            if phase == "moved", let event {
                for t in event.samples(for: touch) {
                    if let n = normalized(t.location(in: self)) {
                        lastNorm = n
                        receiver?.sendTouch(phase: "moved", x: n.x, y: n.y)
                    }
                }
                if let predicted = event.predictedTouches(for: touch)?.last,
                   let n = normalized(predicted.location(in: self)) {
                    receiver?.sendTouch(phase: "moved", x: n.x, y: n.y)
                }
                return
            }
            receiver?.sendTouch(phase: phase, x: norm.x, y: norm.y)
        }

        private func routeTouches(_ phase: String, _ touches: Set<UITouch>, _ event: UIEvent?, ended: Bool) {
            // With Allow Input off the surface may still receive touches for
            // Local View Navigation (the two-finger and double-tap
            // recognizers see them independently), but nothing from here
            // on — pointer, touch, Pencil — may reach the Mac.
            guard allowsInput else { return }
            #if DEBUG
            // TEMP diagnostic for the "all input dead" regression report —
            // remove once root-caused. Checkpoint A/B: confirms touches are
            // physically reaching VideoView and being routed, plus the
            // gating state that decides whether anything downstream can
            // act on them.
            Log.info("inputTrace: routeTouches phase=\(phase) touches=\(touches.count) "
                     + "allowsInput=\(allowsInput) macSupportsPointerWire=\(receiver?.macSupportsPointerWire ?? false) "
                     + "displayState=\(String(describing: receiver?.displayState)) connected=\(receiver?.connected ?? false)")
            #endif
            if phase == "began" {
                let admitted = touches.filter {
                    (videoEnabled && pointerEngine.inputMode != .direct)
                        || currentTransform.containsViewPoint($0.location(in: self))
                }
                for touch in touches {
                    surfaceAdmission.begin(ObjectIdentifier(touch), inside: admitted.contains(touch))
                }
            }
            let routedTouches = touches.filter {
                surfaceAdmission.contains(ObjectIdentifier($0))
            }
            let pencil = routedTouches.filter { isPencil($0) }
            let allFingers = routedTouches.filter { isFinger($0) }
            let usePencilWire = receiver?.macSupportsPencilWire ?? false

            if videoEnabled, !pencil.isEmpty {
                if usePencilWire {
                    inputEngine.handle(pencil, event: event, ended: ended)
                } else {
                    sendPencilAsTouch(phase, pencil, event)
                }
            }

            if phase == "began" {
                activeFingerTouchIDs.formUnion(allFingers.map(ObjectIdentifier.init))
            }
            // A touch a system gesture already claimed stays consumed for
            // the rest of its physical lifetime, including this final
            // `ended`/`cancelled` sample — see `systemGestureOwnedTouchIDs`.
            let finger = allFingers.filter { !systemGestureOwnedTouchIDs.contains(ObjectIdentifier($0)) }
            if ended {
                for touch in allFingers {
                    let id = ObjectIdentifier(touch)
                    activeFingerTouchIDs.remove(id)
                    let wasOwned = systemGestureOwnedTouchIDs.remove(id) != nil
                    let releasedNow = wasOwned && systemGestureOwnedTouchIDs.isEmpty
                    // The last owned touch ending is what makes it SAFE to
                    // reset `twoFingerRecognizer`/`viewportDoubleTapRecognizer`'s
                    // own session (below) — but only once no touch of ANY
                    // kind, owned or not, is still physically down. A fresh
                    // (unowned) touch can genuinely overlap the tail of a
                    // draining system sequence — it's routed to
                    // `pointerEngine` completely normally the moment it
                    // isn't owned, and that's already correct — but toggling
                    // `isEnabled` while THAT touch is still live would
                    // reintroduce the exact bug this replaced, just for the
                    // overlapping sequence instead of the drained one.
                    // `recognizerResetPending` defers the toggle until a
                    // later touch end (of the overlapping touch itself, or
                    // whatever ends last) actually brings `activeFingerTouchIDs`
                    // to zero too — never sooner.
                    if releasedNow { recognizerResetPending = true }
                }
                if recognizerResetPending, activeFingerTouchIDs.isEmpty {
                    recognizerResetPending = false
                    cancelRecognizer(.twoFingerViewport)
                    cancelRecognizer(.viewportDoubleTap)
                }
                for touch in touches { surfaceAdmission.end(ObjectIdentifier(touch)) }
            }

            // Palm rejection: ignore resting fingers while the pen is down.
            if !finger.isEmpty && !inputEngine.hasActivePen {
                if receiver?.macSupportsPointerWire ?? false {
                    handlePointerFingerTouches(phase, finger, event)
                } else if videoEnabled {
                    send(phase, finger, event)
                }
            }
        }

        private func surfaceTouches(_ touches: Set<UITouch>, phase: UITouch.Phase) -> Set<UITouch> {
            if phase == .began, scrollStrips.contains(where: \.isTracking) {
                touchesBlockedByStrip.formUnion(touches.map(ObjectIdentifier.init))
            }
            let allowed = touches.filter { !touchesBlockedByStrip.contains(ObjectIdentifier($0)) }
            if phase == .ended || phase == .cancelled {
                touchesBlockedByStrip.subtract(touches.map(ObjectIdentifier.init))
            }
            return allowed
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            let pointer = touches.filter { $0.type == .indirectPointer }
            if !pointer.isEmpty { handlePointerTouches(pointer, event) }
            let touches = surfaceTouches(touches.subtracting(pointer), phase: .began)
            guard !touches.isEmpty else { return }
            if workspaceTouch != nil || workspacePaneKind != nil, let first = touches.first {
                // The pane under the finger as drawn, mid-slide too, so the
                // pane this selects is the one the click lands in.
                let base = manualZoom.isIdentity ? presentedTransform().displayedRect
                    : unzoomedBaseTransform().displayedRect
                if base.width > 0, base.height > 0 {
                    let p = first.location(in: self)
                    let n = CGPoint(x: (p.x - base.minX) / base.width, y: (p.y - base.minY) / base.height)
                    if let workspaceTouch, workspaceTouch(n) {
                        blockedSequenceSelectedPane = true
                    }
                    // A new touch sequence takes the pointer model of the pane it starts in
                    // (an Overview pane: always a trackpad); later fingers join it unchanged.
                    if activeFingerTouchIDs.isEmpty, !touches.contains(where: isPencil) {
                        sequencePaneKind = workspacePaneKind?(n)
                        applyInputMode()
                    }
                }
            }
            trackBlockedSequence(touches, began: true, ended: false)
            if moveViewActive {
                onActivityBegan?()
                routeNavigationTouches(touches, ended: false)
                return
            }
            // Any new touch beginning — pointer, chord, pinch, system
            // gesture, or a fresh scroll's own first samples — cancels a
            // still-coasting momentum phase immediately (PRODUCT RULE:
            // "touching again immediately cancels any active momentum").
            // `beginScroll` also cancels it explicitly for the specific
            // fresh-scroll case; this is the catch-all for every other one.
            cancelScrollMomentum()
            // A pure notification — never consumes/alters the touch — so
            // Auto-hide can reveal from any receiver-surface interaction.
            onActivityBegan?()
            routeTouches("began", touches, event, ended: false)
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            let pointer = touches.filter { $0.type == .indirectPointer }
            if !pointer.isEmpty { handlePointerTouches(pointer, event) }
            let touches = surfaceTouches(touches.subtracting(pointer), phase: .moved)
            guard !touches.isEmpty else { return }
            if moveViewActive || touches.contains(where: { navigationTouches[ObjectIdentifier($0)] != nil }) {
                routeNavigationTouches(touches, ended: false)
                return
            }
            routeTouches("moved", touches, event, ended: false)
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            let pointer = touches.filter { $0.type == .indirectPointer }
            if !pointer.isEmpty { handlePointerTouches(pointer, event) }
            let touches = surfaceTouches(touches.subtracting(pointer), phase: .ended)
            guard !touches.isEmpty else { return }
            trackBlockedSequence(touches, began: false, ended: true)
            if moveViewActive || touches.contains(where: { navigationTouches[ObjectIdentifier($0)] != nil }) {
                routeNavigationTouches(touches, ended: true)
                if navigationTouches.isEmpty { onActivityEnded?() }
                return
            }
            routeTouches("ended", touches, event, ended: true)
            // Only once every finger has actually lifted — not per-touch in
            // a multi-finger gesture — is it safe to restart Auto-hide's
            // countdown.
            if activeFingerTouchIDs.isEmpty { onActivityEnded?() }
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            let pointer = touches.filter { $0.type == .indirectPointer }
            if !pointer.isEmpty { handlePointerTouches(pointer, event) }
            let touches = surfaceTouches(touches.subtracting(pointer), phase: .cancelled)
            guard !touches.isEmpty else { return }
            trackBlockedSequence(touches, began: false, ended: true)
            if moveViewActive || touches.contains(where: { navigationTouches[ObjectIdentifier($0)] != nil }) {
                routeNavigationTouches(touches, ended: true)
                if navigationTouches.isEmpty { onActivityEnded?() }
                return
            }
            routeTouches("cancelled", touches, event, ended: true)
            if activeFingerTouchIDs.isEmpty { onActivityEnded?() }
        }
    }
}

/// Recognizes a three-finger tap and fails as soon as any contact moves beyond
/// the shared threshold, allowing the existing three-finger pan to take over.
final class ThreeFingerTapGestureRecognizer: UIGestureRecognizer {
    private var initialLocations: [ObjectIdentifier: CGPoint] = [:]
    private var activeTouches = Set<ObjectIdentifier>()
    private(set) var maximumMovement = 0.0
    var recognizedTouchCount: Int { initialLocations.count }

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        cancelsTouchesInView = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard state == .possible,
              touches.allSatisfy({ $0.type == .direct }),
              let view else {
            state = .failed
            return
        }
        for touch in touches {
            let identifier = ObjectIdentifier(touch)
            initialLocations[identifier] = touch.location(in: view)
            activeTouches.insert(identifier)
        }
        if initialLocations.count > 3 { state = .failed }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard state == .possible, let view else { return }
        updateMovement(for: touches, in: view)
        if maximumMovement > ReceiverGesture.threeFingerTapMaximumMovement {
            state = .failed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard state == .possible, let view else { return }
        updateMovement(for: touches, in: view)
        guard maximumMovement <= ReceiverGesture.threeFingerTapMaximumMovement else {
            state = .failed
            return
        }
        for touch in touches { activeTouches.remove(ObjectIdentifier(touch)) }
        guard activeTouches.isEmpty else { return }
        if ReceiverGesture.threeFingerTap(touchCount: initialLocations.count,
                                          maximumMovement: maximumMovement) != nil {
            state = .recognized
        } else {
            state = .failed
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        state = .cancelled
    }

    override func reset() {
        super.reset()
        initialLocations.removeAll()
        activeTouches.removeAll()
        maximumMovement = 0
    }

    private func updateMovement(for touches: Set<UITouch>, in view: UIView) {
        for touch in touches {
            guard let start = initialLocations[ObjectIdentifier(touch)] else { continue }
            let current = touch.location(in: view)
            let dx = Double(current.x - start.x)
            let dy = Double(current.y - start.y)
            maximumMovement = max(maximumMovement, (dx * dx + dy * dy).squareRoot())
        }
    }
}

/// Recognizes deliberate pinch/spread gestures made with four or five direct
/// contacts. The receiver measures every active fingertip pair and preserves
/// one gesture session when the active count changes between four and five.
final class PinchSpreadSystemGestureRecognizer: UIGestureRecognizer {
    private var activeTouches: [ObjectIdentifier: UITouch] = [:]
    private var spreadSession = ReceiverGestureSpreadSession()
    private(set) var recognizedGesture: ReceiverGesture?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        cancelsTouchesInView = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard touches.allSatisfy({ $0.type == .direct }) else {
            state = .failed
            return
        }
        for touch in touches { activeTouches[ObjectIdentifier(touch)] = touch }
        updateSpreadSession()
        if activeTouches.count > 5 {
            finishWithoutActionIfNeeded()
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { activeTouches[ObjectIdentifier(touch)] = touch }
        updateSpreadSession()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { activeTouches.removeValue(forKey: ObjectIdentifier(touch)) }
        guard activeTouches.count >= 4 else {
            updateSpreadSession()
            finishWithoutActionIfNeeded()
            return
        }
        updateSpreadSession()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        state = .cancelled
    }

    override func reset() {
        super.reset()
        activeTouches.removeAll()
        spreadSession.reset()
        recognizedGesture = nil
    }

    private func updateSpreadSession() {
        let touchCount = activeTouches.count
        guard let spread = currentSpread() else {
            if touchCount < 4 { _ = spreadSession.update(touchCount: touchCount, spread: 0) }
            if touchCount > 5 { _ = spreadSession.update(touchCount: touchCount, spread: 0) }
            return
        }
        let gesture = spreadSession.update(touchCount: touchCount, spread: spread)
        if let gesture {
            recognizedGesture = gesture
            state = .began
        } else if state == .began || state == .changed {
            state = .changed
        }
    }

    private func finishWithoutActionIfNeeded() {
        if state == .began || state == .changed {
            state = .ended
        } else {
            state = .failed
        }
    }

    private func currentSpread() -> Double? {
        guard let view else { return nil }
        let points = activeTouches.values.map { touch in
            let point = touch.location(in: view)
            return (x: Double(point.x), y: Double(point.y))
        }
        return ReceiverGestureGeometry.meanPairwiseDistance(points)
    }
}

/// The single owner of every two-finger gesture on the video view: ordinary
/// remote-Mac scroll, local viewport pinch-zoom, and (once a pinch/zoom
/// session is already under way) local viewport pan.
///
/// An earlier version used *two* independent recognizers — a plain
/// `UIPanGestureRecognizer` for scroll and a separate custom one for
/// viewport pinch/pan — racing each other and reconciled with `isEnabled`
/// toggling. That produced exactly the failure mode this replaces:
/// unreliable scrolling at 1x (whichever recognizer happened to win a given
/// frame), and, worse, a rule that treated *any* small two-finger movement
/// while already manually zoomed as viewport pan, which made remote
/// scrolling effectively impossible whenever zoomed in.
///
/// This recognizer instead makes the three-way choice exactly once per
/// touch-down sequence and then holds it: `intent` starts `.undecided` and,
/// once `TwoFingerGestureClassifier.classify` returns a real answer, is
/// fixed for the rest of the gesture — the state transitions to `.began`
/// only at that moment, so `VideoView`'s action method never has to
/// re-decide anything, only branch on `intent` (see
/// `VideoView.didTwoFingerGesture`). "Viewport pan while already zoomed" is
/// not a separate state: once `intent == .viewportZoomPan`, every
/// subsequent `.changed` sample (whether it looks like more pinching or
/// pure dragging) is fed through the same `ManualViewportState.pinching`
/// math, which already degrades to pure pan when the distance ratio stops
/// changing — so a pinch-then-drag-without-lifting session naturally zooms
/// and then pans within one continuous, single-owner gesture, and lifting
/// fingers (`reset()`) is the only thing that returns to `.undecided` for
/// the next fresh two-finger touch.
final class TwoFingerViewportGestureRecognizer: UIGestureRecognizer {
    private var activeTouches: [ObjectIdentifier: UITouch] = [:]
    private var orderedTouchIDs: [ObjectIdentifier] = []
    private(set) var initialMidpoint: CGPoint = .zero
    private var initialDistance: CGFloat = 0
    private(set) var midpoint: CGPoint = .zero
    private var distance: CGFloat = 0
    private var initialAngle: CGFloat = 0
    private var angle: CGFloat = 0

    /// Fixed for the lifetime of a gesture once it leaves `.undecided` —
    /// see the type doc's "acquire ownership and keep it" contract. Backed
    /// by the pure, independently-testable `TwoFingerGestureSession` rather
    /// than duplicating its commit-once logic here.
    private var session = TwoFingerGestureSession()
    var intent: TwoFingerGestureIntent { session.intent }

    /// `distance / initialDistance`, i.e. how much the two fingers have
    /// spread or pinched since the gesture started; `1` (no-op) until
    /// there is a valid baseline to compare against.
    var scaleRatio: CGFloat {
        guard initialDistance > 0 else { return 1 }
        return distance / initialDistance
    }

    var rotationDelta: CGFloat {
        ManualViewportState.normalizedAngle(angle - initialAngle)
    }

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        cancelsTouchesInView = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let view, touches.allSatisfy({ $0.type == .direct }) else {
            state = .failed
            return
        }
        for touch in touches {
            let id = ObjectIdentifier(touch)
            activeTouches[id] = touch
            if !orderedTouchIDs.contains(id) { orderedTouchIDs.append(id) }
        }
        // A third touch landing means this is not (or is no longer) a
        // two-finger gesture — cleanly hand off to 3+-finger system
        // gestures. `.failed` is only a legal transition from `.possible`;
        // once already committed (`.began`/`.changed`) use `.cancelled`
        // instead so a mid-scroll or mid-viewport-manipulation third finger
        // doesn't hit an invalid state transition.
        guard activeTouches.count <= 2 else {
            state = (state == .began || state == .changed) ? .cancelled : .failed
            return
        }
        guard activeTouches.count == 2 else { return }
        let points = orderedTouchIDs.compactMap { activeTouches[$0]?.location(in: view) }
        initialMidpoint = Self.midpoint(points)
        initialDistance = Self.distance(points)
        initialAngle = Self.angle(points)
        midpoint = initialMidpoint
        distance = initialDistance
        angle = initialAngle
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard state == .possible || state == .began || state == .changed,
              activeTouches.count == 2, let view else { return }
        let points = orderedTouchIDs.compactMap { activeTouches[$0]?.location(in: view) }
        midpoint = Self.midpoint(points)
        distance = Self.distance(points)
        angle = Self.angle(points)
        guard distance.isFinite else { return }
        if state == .possible {
            let classified = session.update(
                initialDistance: initialDistance, currentDistance: distance,
                initialMidpoint: initialMidpoint, currentMidpoint: midpoint,
                rotationDelta: rotationDelta)
            guard classified != .undecided else { return }
            state = .began
        } else {
            state = .changed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { activeTouches.removeValue(forKey: ObjectIdentifier(touch)) }
        state = (state == .began || state == .changed) ? .ended : .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { activeTouches.removeValue(forKey: ObjectIdentifier(touch)) }
        state = .cancelled
    }

    override func reset() {
        super.reset()
        activeTouches.removeAll()
        orderedTouchIDs.removeAll()
        initialMidpoint = .zero
        initialDistance = 0
        midpoint = .zero
        distance = 0
        initialAngle = 0
        angle = 0
        session = TwoFingerGestureSession()
    }

    private static func midpoint(_ points: [CGPoint]) -> CGPoint {
        guard points.count == 2 else { return .zero }
        return CGPoint(x: (points[0].x + points[1].x) / 2, y: (points[0].y + points[1].y) / 2)
    }

    private static func distance(_ points: [CGPoint]) -> CGFloat {
        guard points.count == 2 else { return 0 }
        return hypot(points[0].x - points[1].x, points[0].y - points[1].y)
    }

    private static func angle(_ points: [CGPoint]) -> CGFloat {
        guard points.count == 2 else { return 0 }
        return atan2(points[1].y - points[0].y, points[1].x - points[0].x)
    }
}

// MARK: - Apple Pencil capture

/// Captures Apple Pencil hover and stroke on a host view.
/// Finger touches stay on VideoView's existing `touch` wire path.
///
/// TODO: Capture Apple Pencil Pro barrel roll (UIKit rollAngle, iOS 17.5+) once
/// hardware is available for testing.
@MainActor
final class InputCaptureEngine: NSObject {
    var onPencil: ((_ phase: String, _ x: Double, _ y: Double,
                    _ pressure: Double, _ azimuth: Double, _ altitude: Double) -> Void)?
    var onProximity: ((_ entering: Bool, _ x: Double, _ y: Double) -> Void)?

    /// True while at least one pen contact is on the glass (palm rejection).
    var hasActivePen: Bool { !activePens.isEmpty }

    /// Map a point in the host view to normalized video coordinates.
    var normalize: ((CGPoint) -> (x: Double, y: Double)?)?

    private weak var hostView: UIView?
    private var activePens: Set<UInt64> = []
    private var proximityActive = false

    func install(on view: UIView) {
        hostView = view
        view.isMultipleTouchEnabled = true

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hoverChanged(_:)))
        hover.allowedTouchTypes = [UITouch.TouchType.pencil.rawValue as NSNumber]
        view.addGestureRecognizer(hover)
    }

    func cancelForDisplayPause() {
        activePens.removeAll()
        proximityActive = false
    }

    @objc private func hoverChanged(_ gr: UIHoverGestureRecognizer) {
        guard activePens.isEmpty, let view = hostView else { return }
        guard let n = normalize?(gr.location(in: view)) else { return }
        switch gr.state {
        case .began:
            openProximity(x: n.x, y: n.y)
            fallthrough
        case .changed:
            let azimuth = Double(gr.azimuthAngle(in: view))
            let altitude = Double(gr.altitudeAngle)
            onPencil?("hover", n.x, n.y, 0, azimuth, altitude)
        case .ended, .cancelled, .failed:
            guard activePens.isEmpty else { return }
            closeProximity(x: n.x, y: n.y)
        default:
            break
        }
    }

    func handle(_ touches: Set<UITouch>, event: UIEvent?, ended: Bool) {
        guard hostView != nil else { return }
        for touch in touches where touch.type == .pencil {
            emitPen(touch, event: event, ended: ended)
        }
    }

    private func openProximity(x: Double, y: Double) {
        guard !proximityActive else { return }
        proximityActive = true
        onProximity?(true, x, y)
    }

    private func closeProximity(x: Double, y: Double) {
        guard proximityActive else { return }
        proximityActive = false
        onProximity?(false, x, y)
    }

    private func emitPen(_ touch: UITouch, event: UIEvent?, ended: Bool) {
        guard let view = hostView else { return }
        let id = UInt64(bitPattern: Int64(ObjectIdentifier(touch).hashValue))
        let loc = touch.location(in: view)
        guard let n = normalize?(loc) else { return }
        let (nx, ny) = (n.x, n.y)

        let pressure = min(Double(touch.force), 1.0)
        let azimuth = Double(touch.azimuthAngle(in: view))
        let altitude = Double(touch.altitudeAngle)

        if !ended && !activePens.contains(id) {
            activePens.insert(id)
            openProximity(x: nx, y: ny)
            emitPencil("down", x: nx, y: ny, pressure: pressure,
                       azimuth: azimuth, altitude: altitude)
            return
        }

        if !ended {
            for c in event?.samples(for: touch) ?? [touch] {
                guard let cn = normalize?(c.location(in: view)) else { continue }
                emitPencil("move", x: cn.x, y: cn.y,
                           pressure: min(Double(c.force), 1.0),
                           azimuth: Double(c.azimuthAngle(in: view)),
                           altitude: Double(c.altitudeAngle))
            }
            return
        }

        defer { activePens.remove(id) }
        emitPencil("up", x: nx, y: ny, pressure: 0,
                   azimuth: azimuth, altitude: altitude)
        closeProximity(x: nx, y: ny)
    }

    private func emitPencil(_ phase: String, x: Double, y: Double,
                            pressure: Double, azimuth: Double, altitude: Double) {
        onPencil?(phase, x, y, pressure, azimuth, altitude)
    }
}

/// The small Request Control affordance on the receiver
/// surface — see `ReceiverInputPrompt`.
/// The screen this app's scene is on (foldables, external displays, Stage
/// Manager) rather than `UIScreen.main`, which only names the built-in panel.
@MainActor
enum ActiveScene {
    static var windowScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }

    /// Falls back to the main screen only before any scene has connected.
    /// Right for screen properties (refresh rate, native panel); a layout
    /// or a size that follows the app's window uses `window` instead.
    static var screen: UIScreen { windowScene?.screen ?? UIScreen.main }

    /// The app's window in the active scene. A fold, Stage Manager or Slide
    /// Over resize it mid-session without changing the screen.
    static var window: UIWindow? {
        let scene = windowScene
        return scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first
    }

    /// The window's size in pixels: its bounds at its own display scale,
    /// never the screen's. `nil` before a window exists.
    static var windowPixels: CGSize? {
        guard let window else { return nil }
        let scale = window.traitCollection.displayScale > 0 ? window.traitCollection.displayScale : screen.scale
        return CGSize(width: window.bounds.width * scale, height: window.bounds.height * scale)
    }
}

/// Full-desktop view: a small yes/no offer to switch to Window view.
private struct WindowModePrompt: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    /// In Extend, Yes also ends Extend: the prompt says so before it is answered.
    var extending = false
    let onYes: () -> Void
    let onNo: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.split.2x1")
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Switch to Window view?").font(.subheadline.weight(.semibold))
                if extending {
                    Text("Ends Extend. Windows on it move to your Mac's other displays.")
                        .font(.caption2).foregroundStyle(.white.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button("Yes", action: onYes)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("windowModePromptYes")
                .accessibilityHint(extending
                    ? Text("Window view shows chosen Mac windows as tiles. Extend ends: the extended display goes away and its windows move to your Mac's other displays.")
                    : Text("Window view shows chosen Mac windows as tiles instead of the whole screen."))
            Button("No", action: onNo)
                .font(.subheadline)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(.white)
                .accessibilityIdentifier("windowModePromptNo")
        }
        .foregroundStyle(.white)
        .padding(.leading, 16).padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color(white: 0.16).opacity(0.94)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        // It sits over the Mac's menu bar: unanswered, it leaves by itself (as No).
        // Not while VoiceOver is running: reading it and finding the buttons takes longer than 8 seconds.
        .task {
            guard !voiceOverEnabled else { return }
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if !Task.isCancelled { onNo() }
        }
    }
}

private struct InputPromptButton: View {
    let kind: ReceiverInputPrompt.Kind
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if kind == .requesting {
                    ProgressView().controlSize(.small).tint(.white)
                } else {
                    Image(systemName: symbol)
                }
                // The longest title ("This Mac isn't accepting control requests")
                // fits one line from a 375 pt phone; on a narrower screen it wraps.
                Text(title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Capsule().fill(Color(white: 0.16).opacity(0.94)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
            .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .disabled(!isActionable)
        .accessibilityHint(isActionable ? Text("Asks your Mac to let this device control it.") : Text(""))
        // Control granted or refused arrives without any action on this device: say it.
        .onChange(of: kind) { new in
            if new == .enabled || new == .unavailable {
                UIAccessibility.post(notification: .announcement, argument: title)
            }
        }
    }

    private var isActionable: Bool { kind == .requestInput || kind == .enableInput }

    private var title: String {
        switch kind {
        case .enableInput: return String(localized: "Request Control")
        case .requestInput: return String(localized: "Request Control")
        case .requesting: return String(localized: "Requesting Control…")
        case .enabled: return String(localized: "Control Allowed")
        case .unavailable: return String(localized: "This Mac isn't accepting control requests")
        }
    }

    private var symbol: String {
        switch kind {
        case .enableInput, .requestInput: return "hand.tap"
        case .requesting: return "hourglass"
        case .enabled: return "checkmark.circle.fill"
        case .unavailable: return "hand.raised.slash"
        }
    }
}

/// The one-time choice at the start of a video-off episode.
private struct VideoOffStatus: View {
    let onTurnOn: () -> Void
    let onUseTrackpad: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Label("Video is off", systemImage: "video.slash.fill")
                    .font(.headline)
                Spacer(minLength: 8)
                BannerCloseButton(onDismiss: onDismiss)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    turnOn.fixedSize(horizontal: true, vertical: false)
                    useTrackpad.fixedSize(horizontal: true, vertical: false)
                }
                VStack(spacing: 6) {
                    turnOn
                    useTrackpad
                }
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.primary.opacity(0.12), lineWidth: 0.75))
        .padding(.top, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("videoOffStatus")
        .dismissibleSessionNotice(onDismiss: onDismiss)
    }

    private var turnOn: some View {
        Button("Turn Video On", action: onTurnOn)
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("videoOffTurnOn")
    }

    private var useTrackpad: some View {
        Button("Use as Trackpad", action: onUseTrackpad)
            .buttonStyle(.bordered)
            .accessibilityIdentifier("videoOffUseTrackpad")
    }
}

private struct BannerCloseButton: View {
    let onDismiss: () -> Void

    var body: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.footnote.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss")
    }
}

private extension View {
    func dismissibleSessionNotice(onDismiss: @escaping () -> Void) -> some View {
        simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { drag in
            let distance = drag.translation
            if distance.height < -30 || abs(distance.width) > 45 { onDismiss() }
        })
        .accessibilityAction(named: Text("Dismiss"), onDismiss)
    }
}

/// The Mac's pointer and screen arrangement are presentation-only. Receiver touches
/// on this area still go directly to the relative-input surface behind it.
@MainActor final class TrackpadScrollFeedback: ObservableObject {
    @Published private(set) var velocity = CGVector.zero
    private var idle: Task<Void, Never>?

    func update(_ sample: CGVector, tracking: Bool = true) {
        guard !UIAccessibility.isReduceMotionEnabled, !ProcessInfo.processInfo.isLowPowerModeEnabled else {
            stop(immediately: true)
            return
        }
        idle?.cancel()
        if sample != velocity { velocity = sample }
        if tracking, sample != .zero {
            idle = Task { [weak self] in
                try? await Task.sleep(for: .seconds(ScrollMomentumConfig.velocitySampleWindow))
                guard !Task.isCancelled else { return }
                self?.stop()
            }
        }
    }

    func stop(immediately: Bool = false) {
        idle?.cancel()
        idle = nil
        guard velocity != .zero else { return }
        withAnimation(immediately ? nil : .easeOut(duration: ScrollMomentumConfig.velocitySampleWindow)) {
            velocity = .zero
        }
    }
}

private struct TrackpadSurfaceDecoration: View {
    let showDots: Bool
    let showBorder: Bool
    /// A quiet trail under each finger (`TrackpadTouchTrail`), only while touches reach the Mac.
    var touchTrail = false
    let dotAreas: [CGRect]
    let guideArea: CGRect
    let displays: [TrackpadDisplayGeometry]
    let cursor: TrackpadCursorPresentation
    @ObservedObject var feedback: TrackpadScrollFeedback
    @StateObject private var trail = TrackpadTouchTrail()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .global)
            let areas = dotAreas.filter { $0.width > 1 && $0.height > 1 }
            let guide = guideArea
            let shapes = outlineShapes(areas, origin: frame.origin)
            let result = TrackpadDisplayGuideGeometry.layout(
                displays: displays.map(\.bounds), cursor: nil, in: guide.size)
            let outlines = result.outlines.map { $0.offsetBy(dx: guide.minX, dy: guide.minY) }
            let trailOn = touchTrail && !reduceMotion
            ZStack(alignment: .topLeading) {
                if showDots {
                    // Masked to the pad's own outline: no dot shows past its border or its
                    // rounded corners.
                    TrackpadDots(areas: areas, outlines: outlines,
                                 velocity: reduceMotion ? .zero : feedback.velocity)
                        .mask(TrackpadAreasShape(shapes: shapes).fill(style: FillStyle(eoFill: false)))
                }
                if trailOn {
                    TrackpadTouchTrailView(trail: trail, origin: frame.origin)
                        .mask(TrackpadAreasShape(shapes: shapes).fill(style: FillStyle(eoFill: false)))
                }
                if showBorder { border(shapes) }
                guideOutlines(outlines)
                ForEach(Array(zip(displays, outlines)), id: \.0.id) { display, outline in
                    if let name = display.name, outline.width >= 52, outline.height >= 24 {
                        Text(verbatim: name)
                            .font(.caption2)
                            .lineLimit(1)
                            .foregroundStyle(.white.opacity(0.30))
                            .frame(width: outline.width - 12, alignment: .leading)
                            .position(x: outline.midX, y: outline.minY + 11)
                    }
                }
                if !displays.isEmpty, !guide.isEmpty { TrackpadCursorMarker(cursor: cursor, displays: displays, area: guide) }
            }
            .background {
                if trailOn { TrackpadTouchTrailWatch(trail: trail).allowsHitTesting(false).accessibilityHidden(true) }
            }
            // Local to the watcher (it fills this view): checked on each touch, so a pane that
            // moved or first laid out at zero size never leaves a stale frame behind.
            .onAppear { trail.regions = areas }
            .onChange(of: areas) { trail.regions = $0 }
        }
    }

    /// Each area's outline, drawn in place: on the display's own edges where it reaches them,
    /// curving with the glass in a screen corner, twelve points everywhere else.
    private func outlineShapes(_ areas: [CGRect], origin: CGPoint) -> [(area: CGRect, shape: PaneOutlineShape)] {
        let screen = PaneOutlineShape.screenBounds
        let screenRadius = PaneOutlineShape.screenCornerRadius
        return areas.map { area in
            (area, PaneOutlineShape.following(screen: screen, screenRadius: screenRadius,
                                              rect: area.offsetBy(dx: origin.x, dy: origin.y), inner: 12))
        }
    }

    private func border(_ shapes: [(area: CGRect, shape: PaneOutlineShape)]) -> some View {
        Canvas { context, _ in
            for (area, shape) in shapes {
                context.stroke(shape.inset(by: 0.75).path(in: area),
                               with: .color(Color(uiColor: .separator)), lineWidth: 1.5)
            }
        }
        .allowsHitTesting(false)
    }

    private func guideOutlines(_ outlines: [CGRect]) -> some View {
        Canvas { context, _ in
            for outline in outlines {
                context.stroke(Path(roundedRect: outline, cornerRadius: 3),
                               with: .color(.white.opacity(0.18)), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The pad's areas as one shape (each with its own outline's corners), for masking.
private struct TrackpadAreasShape: Shape {
    let shapes: [(area: CGRect, shape: PaneOutlineShape)]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (area, shape) in shapes { path.addPath(shape.path(in: area)) }
        return path
    }
}

/// Cursor samples invalidate only the marker while the dot grid and video keep their own cadence.
private struct TrackpadCursorMarker: View {
    @ObservedObject var cursor: TrackpadCursorPresentation
    let displays: [TrackpadDisplayGeometry]
    let area: CGRect
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let result = TrackpadDisplayGuideGeometry.layout(
            displays: displays.map(\.bounds), cursor: cursor.location, in: area.size)
        if let marker = result.cursor, let point = cursor.location,
           let target = displays.first(where: { $0.bounds.contains(point) }) {
            let topology = displays.flatMap { display in
                [CGFloat(display.id), display.bounds.minX, display.bounds.minY,
                 display.bounds.width, display.bounds.height]
            }
            Circle().fill(.white.opacity(0.65))
                .frame(width: 6, height: 6)
                .position(x: area.minX + marker.x, y: area.minY + marker.y)
                .animation(reduceMotion ? nil : .linear(duration: TrackpadLayoutWire.sampleInterval), value: marker)
                .id(topology + [CGFloat(target.id), area.minX, area.minY, area.width, area.height])
        }
    }
}

private nonisolated struct TrackpadDots: View, Animatable {
    let areas: [CGRect]
    let outlines: [CGRect]
    var velocity: CGVector

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(velocity.dx, velocity.dy) }
        set { velocity = .init(dx: newValue.first, dy: newValue.second) }
    }

    var body: some View {
        Canvas { context, _ in
            let radius = TrackpadDisplayGuideGeometry.dotRadius
            // Limit the longest dimension to 1.6× the resting dot, even at fast flick speed.
            let speed = hypot(velocity.dx, velocity.dy)
            let fullStretch = min(1, speed / (ScrollMomentumConfig.maxReleaseVelocity / 4))
            let maximumRadius = TrackpadDisplayGuideGeometry.stretchedDotRadius
            let longRadius = radius + (maximumRadius - radius) * fullStretch
            let ellipse = Path(ellipseIn: CGRect(x: -longRadius, y: -radius,
                                                width: 2 * longRadius, height: 2 * radius))
                .applying(CGAffineTransform(rotationAngle: atan2(velocity.dy, velocity.dx)))
            var dots = Path()
            for area in areas {
                for center in TrackpadDisplayGuideGeometry.dotCenters(in: area, excluding: outlines) {
                    dots.addPath(ellipse, transform: CGAffineTransform(translationX: center.x, y: center.y))
                }
            }
            context.fill(dots, with: .color(.white.opacity(0.28)))
        }
    }
}

#if DEBUG
/// An offline fixture for the actual Video Off presentation. The only state
/// it changes is local to the fixture; there is no connection or input.
private struct UITestTrackpadFixture: View {
    static var displayCount: Int? {
        ProcessInfo.processInfo.environment["MEOW_UITEST_TRACKPAD_DISPLAYS"].flatMap(Int.init)
    }

    let displayCount: Int
    @State private var showChoice = true
    @State private var videoOn = false
    @State private var feedback = TrackpadScrollFeedback()
    private let scrollMode = ProcessInfo.processInfo.environment["MEOW_UITEST_EDGE_SCROLL"]

    var body: some View {
        let displays = Array([
            TrackpadDisplayGeometry(id: 1, bounds: CGRect(x: 0, y: 0, width: 1512, height: 982), name: "Built-in Display"),
            TrackpadDisplayGeometry(id: 2, bounds: CGRect(x: 1530, y: -260, width: 1920, height: 1080), name: "Studio Display"),
        ].prefix(max(0, displayCount)))
        ZStack(alignment: .top) {
            Color(white: 0.07).ignoresSafeArea()
                .accessibilityHidden(true)
            if videoOn {
                Text("Video on").accessibilityIdentifier("uitestTrackpadVideoOn")
            } else {
                GeometryReader { proxy in
                    let area = CGRect(origin: .zero, size: proxy.size)
                    let divisions = ControlReservedRegion.frames(of: .division, in: ControlReservedRegion.active(in: proxy))
                    ZStack {
                        if let scrollMode {
                            UITestEdgeScrollSurface(area: area, divisions: divisions, mode: scrollMode, feedback: feedback)
                        }
                        TrackpadSurfaceDecoration(
                            showDots: ProcessInfo.processInfo.environment["MEOW_UITEST_TRACKPAD_DOTS"] != "0",
                            showBorder: true,
                            dotAreas: VideoOffSurfaceGeometry.usablePieces(of: area, removing: divisions),
                            guideArea: VideoOffSurfaceGeometry.usablePiece(of: area, removing: divisions),
                            displays: displays, cursor: TrackpadCursorPresentation(location: displays.last.map {
                                CGPoint(x: $0.bounds.midX, y: $0.bounds.midY)
                            }), feedback: feedback)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                if showChoice, scrollMode == nil {
                    VideoOffStatus(onTurnOn: { videoOn = true }, onUseTrackpad: dismiss, onDismiss: dismiss)
                        .frame(maxWidth: 400)
                        .padding(.horizontal, 12)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("uitestTrackpadSurface")
    }

    private func dismiss() { showChoice = false }
}

private struct UITestEdgeScrollSurface: UIViewRepresentable {
    let area: CGRect
    let divisions: [CGRect]
    let mode: String
    let feedback: TrackpadScrollFeedback

    func makeUIView(context: Context) -> VideoLayerView.VideoView {
        let view = VideoLayerView.VideoView()
        view.setVideoEnabled(false)
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: VideoLayerView.VideoView, context: Context) {
        let preferences = ReceiverControlPreferences()
        let edges: [ScrollStripEdge] = mode == "hidden" ? [] : preferences.activeScrollEdges(trackpad: mode != "video")
        view.setScrollRailFrames(EdgeScrollStripGeometry.frames(edges: edges, in: area, avoiding: divisions))
        view.setScrollOptions(momentum: true, sensitivity: EdgeScrollSensitivity.defaultValue, feedback: feedback)
    }
}
#endif

private struct ReceiverEdgeScrollOverlay: UIViewRepresentable {
    let layer: EdgeScrollRailLayer
    let touchExclusions: [CGRect]

    func makeUIView(context: Context) -> EdgeScrollRailLayer { layer }
    func updateUIView(_ view: EdgeScrollRailLayer, context: Context) {
        view.touchExclusions = touchExclusions
    }
}

/// Hit-test just the strips. Non-touch events pass through to the workspace;
/// the video view still handles any hardware touches forwarded by a strip.
private final class EdgeScrollRailLayer: UIView {
    private weak var surface: VideoLayerView.VideoView?
    var touchExclusions: [CGRect] = []

    func install(_ strips: [EdgeScrollStrip], over surface: VideoLayerView.VideoView) {
        self.surface = surface
        subviews.forEach { $0.removeFromSuperview() }
        strips.forEach { addSubview($0) }
    }

    override var next: UIResponder? { surface ?? super.next }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let event, event.type != .touches { return nil }
        // Pane buttons can take their own touches without resizing the rail.
        guard !touchExclusions.contains(where: { $0.contains(point) }) else { return nil }
        // The strips count as picture touches even though they now live above it.
        // VoiceOver's adjustable actions remain independent of direct hit testing.
        guard let hit = super.hitTest(point, with: event), hit !== self,
              let surface, surface.window === window,
              surface.allowsPictureTouch(at: convert(point, to: surface)) else { return nil }
        return hit
    }
}

/// Touch ownership stays with the strip from contact to release.
private final class EdgeScrollStrip: UIView {
    let edge: ScrollStripEdge
    weak var surface: VideoLayerView.VideoView?
    var mayBegin: (() -> Bool)?
    var onBegan: (() -> Void)?
    var onDelta: ((CGFloat) -> Void)?
    var onEnded: ((Bool) -> Bool)?
    private weak var activeTouch: UITouch?
    private var position: CGFloat = 0
    private var interaction = EdgeScrollInteraction()
    private var holdTask: Task<Void, Never>?
    private let rail = UIView()
    private let contact = UIView()
    var isTracking: Bool { activeTouch != nil }

    init(edge: ScrollStripEdge) {
        self.edge = edge
        super.init(frame: .zero)
        rail.backgroundColor = .white
        rail.layer.shadowColor = UIColor.black.cgColor
        rail.layer.shadowOpacity = 0.45
        rail.layer.shadowRadius = 1
        rail.layer.shadowOffset = .zero
        rail.isUserInteractionEnabled = false
        contact.backgroundColor = .white
        contact.isUserInteractionEnabled = false
        addSubview(rail)
        rail.addSubview(contact)
        isAccessibilityElement = true
        accessibilityLabel = edge.isVertical ? String(localized: "Vertical Scrollbar") : String(localized: "Horizontal Scrollbar")
        accessibilityIdentifier = edge.isVertical ? "edgeScrollVertical" : "edgeScrollHorizontal"
        accessibilityTraits = .adjustable
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unsupported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateAppearance()
    }

    private func updateAppearance(animated: Bool = false) {
        let expanded = interaction.isExpanded
        accessibilityValue = expanded ? String(localized: "Expanded") : nil
        let frames = EdgeScrollStripGeometry.visualFrames(edge: edge, size: bounds.size,
                                                           expanded: expanded, position: position)
        let update = {
            self.rail.frame = frames.rail
            self.rail.layer.cornerRadius = min(frames.rail.width, frames.rail.height) / 2
            self.rail.backgroundColor = UIColor.white.withAlphaComponent(expanded ? 0.62 : 0.27)
            self.contact.frame = frames.contact
            self.contact.layer.cornerRadius = min(frames.contact.width, frames.contact.height) / 2
            self.contact.alpha = self.isTracking ? 0.85 : 0
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.88,
                           initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: update)
        } else {
            update()
        }
    }

    private func location(of touch: UITouch) -> CGFloat {
        let point = touch.location(in: self)
        return edge.isVertical ? point.y : point.x
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let otherTouches = touches.filter { $0.type != .direct }
        if !otherTouches.isEmpty { super.touchesBegan(otherTouches, with: event) }
        guard activeTouch == nil, let touch = touches.first(where: { $0.type == .direct }),
              mayBegin?() != false,
              event?.allTouches?.contains(where: {
                  $0.view === surface && $0.phase != .ended && $0.phase != .cancelled
              }) != true else { return }
        activeTouch = touch
        position = location(of: touch)
        holdTask?.cancel()
        holdTask = nil
        interaction.begin()
        onBegan?()
        updateAppearance(animated: true)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let otherTouches = touches.filter { $0.type != .direct }
        if !otherTouches.isEmpty { super.touchesMoved(otherTouches, with: event) }
        guard let touch = activeTouch, touches.contains(touch) else { return }
        let next = location(of: touch)
        let delta = next - position
        position = next
        updateAppearance()
        if delta != 0 { onDelta?(delta) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let otherTouches = touches.filter { $0.type != .direct }
        if !otherTouches.isEmpty { super.touchesEnded(otherTouches, with: event) }
        guard let touch = activeTouch, touches.contains(touch) else { return }
        finish(released: true)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        let otherTouches = touches.filter { $0.type != .direct }
        if !otherTouches.isEmpty { super.touchesCancelled(otherTouches, with: event) }
        guard let touch = activeTouch, touches.contains(touch) else { return }
        finish(released: false)
    }

    override func accessibilityIncrement() { accessibilityScrollStep(-40) }
    override func accessibilityDecrement() { accessibilityScrollStep(40) }

    private func accessibilityScrollStep(_ delta: CGFloat) {
        guard mayBegin?() != false else { return }
        holdTask?.cancel()
        holdTask = nil
        interaction.begin()
        onBegan?()
        onDelta?(delta)
        finish(released: false)
    }

    func cancelScroll() {
        let wasTracking = isTracking
        activeTouch = nil
        holdTask?.cancel()
        holdTask = nil
        interaction.reset()
        updateAppearance()
        if wasTracking { _ = onEnded?(false) }
    }

    func momentumEnded() {
        interaction.momentumEnded(now: CACurrentMediaTime())
        scheduleIdle()
    }

    private func finish(released: Bool) {
        activeTouch = nil
        let coasting = onEnded?(released) ?? false
        interaction.end(coasting: coasting, now: CACurrentMediaTime())
        updateAppearance(animated: true)
        scheduleIdle()
    }

    private func scheduleIdle() {
        guard let holdUntil = interaction.holdUntil else { return }
        holdTask?.cancel()
        holdTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, holdUntil - CACurrentMediaTime())))
            guard let self, !Task.isCancelled else { return }
            self.holdTask = nil
            self.interaction.settle(now: CACurrentMediaTime())
            self.updateAppearance(animated: true)
        }
    }
}

/// One-time note after Natural Touch became the default: what changed and
/// where Classic is. Shown once; dismissed by the button or after a while.
struct NaturalTouchHint: View {
    let onDone: () -> Void
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "hand.tap")
                .font(.title3)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Natural Touch is on")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Swipe to scroll, press then move to drag, touch and hold to right-click. To use Classic, go to Settings → Input.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("OK", action: onDone)
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("naturalTouchHintOK")
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("naturalTouchHint")
        .task {
            // With VoiceOver the note stays until OK is activated; it takes longer to read.
            guard !voiceOverEnabled else { return }
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            onDone()
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
