import AppKit
import Combine
import SwiftUI

/// Feeds the setup window from live state: the controller's devices and sessions, the trust
/// store's pins and the shared permission monitor. It decides nothing itself; `SetupProgress` does.
@MainActor
final class SetupWindowModel: ObservableObject {
    /// A picture has reached a device at least once (a teaching receipt, set from a real frame).
    static let firstPictureKey = "setup.firstPictureShown"
    /// The system's Screen Recording request has been shown once (macOS shows it only once).
    static let screenRequestKey = "setup.screenRecordingRequested"

    let controller: SenderController
    let permissions: PermissionMonitor
    @Published private(set) var screenRecordingRequested = UserDefaults.standard.bool(forKey: screenRequestKey)
    private var watched: [String: AnyCancellable] = [:]
    private var sessionsWatch: AnyCancellable?

    init(controller: SenderController = .shared, permissions: PermissionMonitor = .shared) {
        self.controller = controller
        self.permissions = permissions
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
        let live = controller.sessions.filter { !$0.failed }
        facts.otherDeviceNearby = !controller.deviceEntries.isEmpty
        facts.pairedDevices = TrustStore.shared.allPinnedPeerSPKIs().count
        facts.connected = !live.isEmpty
        facts.pictureShown = live.contains { $0.framesSent > 0 }
        facts.hasShownPictureBefore = UserDefaults.standard.bool(forKey: firstPictureKey)
        facts.screenRecording = permissions.screenRecording ? .granted : .missing
        facts.accessibility = permissions.accessibility ? .granted : .missing
        return facts
    }

    /// The device this setup is about: a paired one nearby, else the first one nearby.
    private var targetEntry: SenderController.DeviceEntry? {
        let entries = controller.deviceEntries
        return entries.first { controller.pairedPeerID(for: $0) != nil } ?? entries.first
    }

    func content(close: @escaping () -> Void) -> SetupWindowContent {
        let live = controller.sessions.first { !$0.failed }
        let name = live?.name ?? targetEntry?.name
        var content = SetupWindowContent(progress: Self.progress(controller: controller, permissions: permissions))
        content.deviceName = name
        content.deviceKind = Self.kind(sessionKind: live?.deviceKind, name: name)
        content.screenRecording = permissions.screenRecording ? .granted : .waiting
        content.screenRecordingRequested = screenRecordingRequested
        content.appIcon = NSApp.applicationIconImage
        content.onPair = { [weak self] in self?.pair() }
        content.onContinuePermission = { [weak self] _ in self?.continueScreenRecording() }
        content.onConnect = { [weak self] extend in self?.connect(extend: extend) }
        content.onDone = close
        return content
    }

    private static func kind(sessionKind: String?, name: String?) -> DeviceLinkKind {
        let text = (sessionKind ?? "") + " " + (name ?? "")
        return text.localizedCaseInsensitiveContains("iPhone") ? .iPhone : .iPad
    }

    private func pair() {
        guard let entry = targetEntry else { return }
        if case .wifi(let result)? = entry.wifiTarget, !controller.isPaired(result) {
            controller.pair(result)
        } else if let target = entry.preferredTarget {
            // Over USB, connecting is what starts pairing (the same as Devices' button).
            _ = controller.explicitConnect(to: target)
        }
    }

    /// First press: the system request (shown once by macOS). Later: System Settings itself.
    private func continueScreenRecording() {
        if screenRecordingRequested {
            PermissionMonitor.openPrivacyPane("Privacy_ScreenCapture")
        } else {
            permissions.requestScreenRecording()
            UserDefaults.standard.set(true, forKey: Self.screenRequestKey)
            screenRecordingRequested = true
        }
    }

    private func connect(extend: Bool) {
        guard let target = targetEntry?.preferredTarget else { return }
        controller.connect(to: target, mode: extend ? .extend : .mirror)
    }
}

private struct SetupWindowRoot: View {
    @ObservedObject var model: SetupWindowModel
    @ObservedObject var controller: SenderController
    @ObservedObject var permissions: PermissionMonitor
    let close: () -> Void

    var body: some View {
        SetupWindowView(content: model.content(close: close))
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
    private static var closeObserver: NSObjectProtocol?

    static func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let model = SetupWindowModel()
        let root = SetupWindowRoot(model: model, controller: model.controller, permissions: model.permissions,
                                   close: { SetupWindow.window?.close() })
        let window = NSWindow(contentViewController: NSHostingController(rootView: root))
        window.title = String(localized: "Set Up MeowDisplay")
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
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
