import AppKit
import SwiftUI

/// What's New on the Mac (`WhatsNewCatalog`): once after an update, in a small window of its
/// own, and from Settings › System at any time. Never at a login launch. A device connecting
/// (Auto-Connect after the update) doesn't put it away; a pairing, an approval, a control
/// request, receiving as a display or an update check does, unread: then it waits for the next
/// time Settings opens. Only closing it (Continue or the close button) marks it seen.
@MainActor
enum MacWhatsNew {
    private static var window: NSWindow?
    private static var closeObserver: NSObjectProtocol?
    /// The release whose notes wait after an update; nil once seen.
    private(set) static var pending: String?

    /// At launch, before Sparkle marks this launch (`AppPresentationStore.previousLaunchMarkers`
    /// tell an update from a fresh install).
    static func evaluateAtLaunch(defaults: UserDefaults = .standard) {
        // A unit-test host launch is neither an update nor an install.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let usedBefore = AppPresentationStore.previousLaunchMarkers.contains { defaults.object(forKey: $0) != nil }
        pending = WhatsNewStore(defaults: defaults).evaluate(marketingVersion: WhatsNewStore.bundleMarketingVersion,
                                                             usedBefore: usedBefore)
    }

    private static var yieldTimer: Timer?

    /// Nothing that must not wait behind the notes: no device asking (pairing, a session or
    /// control request), this Mac isn't being used as a display, and no update is being checked
    /// for or installed. A connected session is fine: it runs in its own windows.
    static var isCalm: Bool {
        let c = SenderController.shared
        return !c.receiverModeEnabled
            && c.pairingPrompt.pending == nil && c.pairingPrompt.confirmedLocally == nil
            && c.sessionApprovalPrompt.approvals.entries.isEmpty && c.inputControlPrompt.pending == nil
            && MacSettingsWindow.updater?.updater.sessionInProgress != true
    }

    private static func stopYieldTimer() {
        yieldTimer?.invalidate()
        yieldTimer = nil
    }

    /// The waiting notes, if there are any and nothing else needs the person. Put away again
    /// (still waiting, not seen) if something does while they are up.
    /// `automatic`: the launch's own offer (not the person opening Settings): over a connected
    /// device it comes up without taking focus.
    static func showPendingIfAny(automatic: Bool = false) {
        guard let version = pending, let release = WhatsNewCatalog.release(version), isCalm else { return }
        show(release, marksSeen: version, takeFocus: !automatic || SenderController.shared.sessions.isEmpty)
        yieldTimer?.invalidate()
        yieldTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let w = window, w.isVisible, pending != nil else { stopYieldTimer(); return }
                if !isCalm {
                    w.orderOut(nil)   // not closed: it comes back the next time Settings opens
                    stopYieldTimer()
                }
            }
        }
    }

    /// This release's notes (or the newest there are), from Settings.
    static func showCurrent() {
        guard let release = currentRelease else { return }
        show(release, marksSeen: pending == release.version ? release.version : nil)
    }

    #if DEBUG
    /// Layout check (`MEOW_WHATS_NEW_PREVIEW`): the same window, marking nothing seen.
    static func preview() {
        guard let release = currentRelease else { return }
        show(release, marksSeen: nil)
    }
    #endif

    private static var currentRelease: WhatsNewRelease? {
        WhatsNewPolicy.releaseKey(marketingVersion: WhatsNewStore.bundleMarketingVersion)
            .flatMap(WhatsNewCatalog.release) ?? WhatsNewCatalog.latest
    }

    private static func show(_ release: WhatsNewRelease, marksSeen version: String?, takeFocus: Bool = true) {
        let w: NSWindow
        if let window {
            w = window
        } else {
            w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 400),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
            // Named for the Window menu and VoiceOver; the heading says it, so the bar doesn't.
            w.title = String(localized: "What's New", comment: "Mac What's New window title")
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            window = w
        }
        // Sized to the content: no fixed empty area, whatever the release lists.
        let host = NSHostingController(rootView: WhatsNewView(release: release, platform: .mac) { window?.close() })
        host.sizingOptions = [.preferredContentSize]
        w.contentViewController = host
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w,
                                                               queue: .main) { _ in
            MainActor.assumeIsolated {
                guard let version else { return }
                WhatsNewStore().markSeen(version)
                if pending == version { pending = nil }
            }
        }
        w.center()
        if takeFocus {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            // Offered at launch while a device is in use (it reconnected after the update): shown,
            // but not key, so typing from it or here never lands in the window or presses Continue.
            w.orderFrontRegardless()
        }
    }
}
