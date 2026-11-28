import AppKit
import SwiftUI

/// What's New on the Mac (`WhatsNewCatalog`): once after an update, in a small window of its
/// own, and from Settings › System at any time. Never at a login launch or over a connected
/// device: then it waits for the next time Settings opens.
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

    /// Nothing that must not wait behind the notes: no device connected or asking (pairing,
    /// a session or control request), this Mac isn't being used as a display, and no update is
    /// being checked for or installed.
    static var isCalm: Bool {
        let c = SenderController.shared
        return c.sessions.isEmpty && !c.receiverModeEnabled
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
    static func showPendingIfAny() {
        guard let version = pending, let release = WhatsNewCatalog.release(version), isCalm else { return }
        show(release, marksSeen: version)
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
        guard let release = WhatsNewPolicy.releaseKey(marketingVersion: WhatsNewStore.bundleMarketingVersion)
            .flatMap(WhatsNewCatalog.release) ?? WhatsNewCatalog.latest else { return }
        show(release, marksSeen: pending == release.version ? release.version : nil)
    }

    private static func show(_ release: WhatsNewRelease, marksSeen version: String?) {
        let w: NSWindow
        if let window {
            w = window
        } else {
            w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 560),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = String(localized: "What's New", comment: "Mac What's New window title")
            w.isReleasedWhenClosed = false
            window = w
        }
        w.contentView = NSHostingView(rootView: WhatsNewView(release: release, platform: .mac) { window?.close() })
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
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
