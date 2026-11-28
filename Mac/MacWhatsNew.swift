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

    /// The waiting notes, if there are any.
    static func showPendingIfAny() {
        guard let version = pending, let release = WhatsNewCatalog.release(version) else { return }
        show(release, marksSeen: version)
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
