import AppKit
import Combine
import SwiftUI

/// Feeds the setup window from live state: the controller's devices and sessions, the trust
/// store's pins and the shared permission monitor. Scope the shared steps to one destination.
@MainActor
final class SetupWindowModel: ObservableObject {
    /// This Mac has sent at least one frame. Only the receiver can observe arrival.
    static let firstPictureKey = "setup.firstPictureShown"
    /// The system's Screen Recording request has been shown once (macOS shows it only once).
    static let screenRequestKey = "setup.screenRecordingRequested"

    let controller: SenderController
    let permissions: PermissionMonitor
    @Published var selectedID: String?
    @Published var permission: PermissionGuideKind?
    @Published private var pairingAttempt: String?
    @Published private var requested: Set<PermissionGuideKind> = []
    private var watched: [String: AnyCancellable] = [:]
    private var sessionsWatch: AnyCancellable?

    init(controller: SenderController = .shared, permissions: PermissionMonitor = .shared) {
        self.controller = controller
        self.permissions = permissions
        if UserDefaults.standard.bool(forKey: Self.screenRequestKey) { requested.insert(.screenRecording) }
        if UserDefaults.standard.bool(forKey: "setup.accessibilityRequested") { requested.insert(.accessibility) }
        // Both publishers are main-actor objects' @Published values: they fire on the main thread.
        sessionsWatch = controller.$sessions.sink { [weak self] sessions in
            MainActor.assumeIsolated { self?.watchFirstFrames(sessions) }
        }
    }

    /// Records the first real frame sent to a device, once.
    private func watchFirstFrames(_ sessions: [DeviceSession]) {
        guard !UserDefaults.standard.bool(forKey: Self.firstPictureKey) else { watched.removeAll(); return }
        let live = Set(sessions.map(\.id))
        watched = watched.filter { live.contains($0.key) }
        for session in sessions where watched[session.id] == nil {
            watched[session.id] = session.$framesSent.first { $0 > 0 }.sink { [weak self] _ in
                MainActor.assumeIsolated {
                    UserDefaults.standard.set(true, forKey: Self.firstPictureKey)
                    self?.objectWillChange.send()
                }
            }
        }
    }

    static func progress(controller: SenderController, permissions: PermissionMonitor) -> SetupProgress {
        SetupProgress(facts(controller: controller, permissions: permissions))
    }

    static func facts(controller: SenderController, permissions: PermissionMonitor) -> SetupFacts {
        var facts = SetupFacts(role: .mac)
        let admitted = controller.sessions.filter { !$0.failed && $0.invitationAdmitted }
        facts.otherDeviceNearby = !controller.deviceEntries.isEmpty
        facts.pairedDevices = TrustStore.shared.allPinnedPeerSPKIs().count
        facts.connected = !admitted.isEmpty
        facts.pairingInProgress = controller.pairingPrompt.pending != nil || controller.pairingPrompt.confirmedLocally != nil
        facts.pictureShown = admitted.contains { $0.framesSent > 0 }
        facts.hasShownPictureBefore = UserDefaults.standard.bool(forKey: firstPictureKey)
        facts.screenRecording = permissions.screenRecording ? .granted : .missing
        facts.accessibility = permissions.accessibility ? .granted : .missing
        return facts
    }

    func select(_ id: String?) {
        selectedID = id
        pairingAttempt = nil
    }

    func focus(session: DeviceSession) {
        if let entry = controller.deviceEntries.first(where: { controller.session(for: $0) === session }) {
            select(entry.id)
        }
    }

    func content(close: @escaping () -> Void) -> SetupWindowContent {
        let entries = controller.deviceEntries
        let entry: SenderController.DeviceEntry?
        if let selectedID {
            entry = entries.first { $0.id == selectedID }
        } else {
            entry = entries.count == 1 ? entries.first : nil
        }
        let attempt = entry.flatMap { controller.session(for: $0) }
        let session = attempt.flatMap { $0.failed ? nil : $0 }
        let peerID = entry.flatMap { controller.pairedPeerID(for: $0) }
        var facts = Self.facts(controller: controller, permissions: permissions)
        // History can retire the menu bar hint. It must never stand in for a
        // pin, admission or first picture on the selected display.
        facts.hasShownPictureBefore = false
        facts.pairedDevices = peerID == nil ? 0 : 1
        facts.connected = session?.invitationAdmitted == true
        facts.pictureShown = facts.connected && (session?.framesSent ?? 0) > 0

        var content = SetupWindowContent(progress: SetupProgress(facts))
        content.devices = entries.map {
            .init(id: $0.id, name: $0.name, transport: $0.transportLabel, paired: controller.pairedPeerID(for: $0) != nil)
        }
        content.deviceName = session?.name ?? entry?.name
        content.appIcon = NSApp.applicationIconImage
        content.permission = permission
        content.canStop = session != nil
        content.connectionFailed = attempt?.failed == true
        content.controlGranted = session?.sessionInputGranted == true
        if let session {
            switch session.displayAssignment.mode {
            case .mirror: content.liveMode = .mirror
            case .extend: content.liveMode = .extend
            case .window: content.liveMode = nil
            }
        }
        if facts.pairingInProgress {
            content.pause = .pairing
        } else if entry == nil {
            if !entries.isEmpty && selectedID == nil {
                content.pause = .choose
            } else if selectedID != nil || !TrustStore.shared.allPinnedPeerSPKIs().isEmpty {
                content.pause = .unavailable
            }
        } else if let session, !facts.connected {
            switch session.invitationProgress {
            case .waitingForReceiver: content.pause = .checkDevice
            case .waitingForSender: content.pause = .checkMac
            default: content.pause = .requesting
            }
        } else if facts.connected && !controller.videoEnabled {
            content.pause = .videoOff
        } else if session?.isPaused == true {
            content.pause = .paused
        } else if session == nil && entry?.preferredTarget == nil {
            content.pause = .unavailable
        } else if let entry, peerID == nil {
            if controller.setupPairingBusy { content.pause = .requesting }
            else if pairingAttempt == entry.id { content.pause = .interrupted }
        }
        if let guide = content.guide {
            content.requested = requested.contains(guide) || guide == .localNetwork
            content.guideState = granted(guide) ? .granted : .waiting
        }

        content.onSelect = { [weak self] in self?.select($0) }
        content.onChangeDevice = { [weak self] in self?.select(nil) }
        content.onPair = { [weak self] in
            guard let self, let entry, !self.controller.setupPairingBusy,
                  self.controller.pairedPeerID(for: entry) == nil else { return }
            select(entry.id)
            pairingAttempt = entry.id
            if case .wifi(let result)? = entry.wifiTarget {
                controller.pair(result)
            } else if case .usb(let udid?)? = entry.usbTarget {
                controller.retrySetupPairing(udid: udid)
            }
        }
        content.onContinuePermission = { [weak self] kind in self?.request(kind) }
        content.onConnect = { [weak self] extend in
            guard let self, let entry, let peerID, let target = entry.preferredTarget,
                  self.controller.pairedPeerID(for: entry) == peerID else { return }
            select(entry.id)
            controller.connect(to: target, mode: extend ? .extend : .mirror)
        }
        content.onStop = { [weak self, weak session] in
            guard let self, let session, self.controller.sessions.contains(where: { $0 === session }) else { return }
            controller.disconnect(session)
        }
        content.onDone = close
        return content
    }

    func granted(_ kind: PermissionGuideKind) -> Bool {
        switch kind {
        case .screenRecording: permissions.screenRecording
        case .accessibility: permissions.accessibility
        case .localNetwork: LocalNetworkAccess.state == .allowed
        }
    }

    private func request(_ kind: PermissionGuideKind) {
        if requested.contains(kind) || kind == .localNetwork {
            PermissionMonitor.openPrivacyPane(kind.anchor)
            return
        }
        requested.insert(kind)
        switch kind {
        case .screenRecording:
            UserDefaults.standard.set(true, forKey: Self.screenRequestKey)
            permissions.requestScreenRecording()
        case .accessibility:
            UserDefaults.standard.set(true, forKey: "setup.accessibilityRequested")
            permissions.requestAccessibility()
        case .localNetwork: break
        }
    }
}

private struct SetupWindowRoot: View {
    @ObservedObject var model: SetupWindowModel
    @ObservedObject var controller: SenderController
    @ObservedObject var permissions: PermissionMonitor
    let close: () -> Void

    var body: some View {
        SetupWindowView(content: model.content(close: close))
            .onChange(of: model.permission.map(model.granted), initial: true) { _, granted in
                if granted == true { finishGuide() }
            }
            .task(id: model.permission) {
                guard model.permission == .localNetwork else { return }
                while !Task.isCancelled {
                    LocalNetworkAccess.check(minimumInterval: 2)
                    if model.granted(.localNetwork) { finishGuide(); return }
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                }
            }
    }

    private func finishGuide() {
        guard model.permission != nil else { return }
        model.permission = nil
        if controller.sessions.isEmpty { close() }
    }
}

/// The setup window: opened on a deliberate first launch (never at login), from the menu bar's
/// "Finish Setup…", or from Settings. If macOS quits MeowDisplay to apply Screen Recording, the
/// window comes back on the next launch.
@MainActor
enum SetupWindow {
    /// The window was open when the app last quit (for example macOS's Quit & Reopen).
    static let openKey = "setup.windowOpen"
    private static var window: NSWindow?
    private static weak var currentModel: SetupWindowModel?
    private static var closeObserver: NSObjectProtocol?

    static func show(permission: PermissionGuideKind? = nil, session: DeviceSession? = nil) {
        guard DesignExperience.current == .unified else { return }
        if let window {
            if let session { currentModel?.focus(session: session) }
            currentModel?.permission = permission
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let model = SetupWindowModel()
        currentModel = model
        if let session { model.focus(session: session) }
        model.permission = permission
        let root = SetupWindowRoot(model: model, controller: model.controller, permissions: model.permissions,
                                   close: { SetupWindow.window?.close() })
        let window = NSWindow(contentViewController: NSHostingController(rootView: root))
        window.title = String(localized: "Set Up MeowDisplay")
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            Task { @MainActor in
                UserDefaults.standard.set(false, forKey: openKey)
                if let observer = closeObserver { NotificationCenter.default.removeObserver(observer) }
                closeObserver = nil
                SetupWindow.window = nil
            }
        }
        Self.window = window
        UserDefaults.standard.set(true, forKey: openKey)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    static func close() { window?.close() }

    /// At launch: only in the new experience, never at login, and only for a Mac that has never
    /// been set up (no pins, no picture yet) or whose setup window was open when it quit.
    static func showAtLaunchIfNeeded() {
        guard DesignExperience.current == .unified, !StartAtLoginPolicy.wasLaunchedAsLoginItem() else { return }
        let defaults = UserDefaults.standard
        let neverSetUp = TrustStore.shared.allPinnedPeerSPKIs().isEmpty
            && !defaults.bool(forKey: SetupWindowModel.firstPictureKey)
        if defaults.bool(forKey: openKey) || neverSetUp { show() }
    }
}
