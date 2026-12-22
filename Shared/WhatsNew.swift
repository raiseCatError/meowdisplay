import Foundation

// What's New: a short list of a release's highlights, shown once after updating to a release
// that has one, never after a fresh install (that is onboarding's job), and always reachable
// again from Settings. Pure apart from `WhatsNewStore`'s UserDefaults, so the rules are tested.
//
// Adding a release: append a `WhatsNewRelease` to `WhatsNewCatalog.releases` with its
// marketing version's major.minor ("2.3"). Only list what that release really ships, on the
// platforms it ships on.

enum WhatsNewPlatform: String, CaseIterable, Sendable {
    case phone, pad, mac
}

#if os(iOS)
import UIKit

extension WhatsNewPlatform {
    @MainActor static var current: WhatsNewPlatform { UIDevice.current.userInterfaceIdiom == .pad ? .pad : .phone }
}
#endif

struct WhatsNewItem: Identifiable, Equatable, Sendable {
    let id: String
    /// An SF Symbol already used for the feature elsewhere in the app.
    let symbol: String
    let title: String
    /// One short sentence: what the person can do, not how it works.
    let detail: String
    let platforms: Set<WhatsNewPlatform>
    /// A highlight gets a large row; the rest share a compact "Also new" list.
    var isHighlight = true
}

struct WhatsNewRelease: Equatable, Sendable {
    /// Major.minor, as `WhatsNewPolicy.releaseKey` makes it.
    let version: String
    let items: [WhatsNewItem]

    func items(for platform: WhatsNewPlatform) -> [WhatsNewItem] {
        items.filter { $0.platforms.contains(platform) }
    }

    func highlights(for platform: WhatsNewPlatform) -> [WhatsNewItem] { items(for: platform).filter(\.isHighlight) }
    func more(for platform: WhatsNewPlatform) -> [WhatsNewItem] { items(for: platform).filter { !$0.isHighlight } }
}

enum WhatsNewCatalog {
    private static let devices: Set<WhatsNewPlatform> = [.phone, .pad]
    private static let everywhere = Set(WhatsNewPlatform.allCases)

    /// Keep each list short: three or four highlights a person will notice, then a few lines.
    /// Beta features say so; optional ones say they are optional. Features the app already
    /// introduces where they apply (Use Less Data's own prompt on mobile data) stay out.
    static let releases: [WhatsNewRelease] = [
        WhatsNewRelease(version: "2.2", items: [
            // iPhone and iPad
            WhatsNewItem(id: "autoPan", symbol: "arrow.up.and.down.and.arrow.left.and.right",
                         title: String(localized: "Auto-Pan", comment: "What's New 2.2"),
                         detail: String(localized: "When you're zoomed in, the view follows the pointer to the edge, whether you use touch, Trackpad mode, a mouse or a trackpad.",
                                        comment: "What's New 2.2"),
                         platforms: devices),
            WhatsNewItem(id: "overview", symbol: "rectangle.3.group",
                         title: String(localized: "Display Overview (Beta)", comment: "What's New 2.2"),
                         detail: String(localized: "See all your Mac's displays in one view, full screen or as a pane in Window mode.",
                                        comment: "What's New 2.2"),
                         platforms: devices),
            WhatsNewItem(id: "arrange", symbol: "rectangle.on.rectangle",
                         title: String(localized: "Arrange Displays (Beta)", comment: "What's New 2.2"),
                         detail: String(localized: "Move your Mac's displays around from Stage Peek. Your Mac asks first, unless it always allows this device.",
                                        comment: "What's New 2.2"),
                         platforms: devices),
            WhatsNewItem(id: "rearrangeControls", symbol: "square.grid.2x2",
                         title: String(localized: "Rearrange Controls", comment: "What's New 2.2"),
                         detail: String(localized: "Touch and hold Settings to put your controls in your own order, separately for portrait and landscape.",
                                        comment: "What's New 2.2"),
                         platforms: devices),
            WhatsNewItem(id: "calculator", symbol: "plus.forwardslash.minus",
                         title: String(localized: "Calculator", comment: "What's New 2.2"),
                         detail: String(localized: "Now floats, with history and notes. Optional: add it in Edit Function Tray.",
                                        comment: "What's New 2.2"),
                         platforms: devices, isHighlight: false),
            WhatsNewItem(id: "cursorLocator", symbol: "location.north.line",
                         title: String(localized: "Find the Pointer", comment: "What's New 2.2"),
                         detail: String(localized: "An optional arrow points to the pointer when it's out of view.",
                                        comment: "What's New 2.2"),
                         platforms: devices, isHighlight: false),
            WhatsNewItem(id: "wake", symbol: "moon.zzz",
                         title: String(localized: "Mac Asleep", comment: "What's New 2.2"),
                         detail: String(localized: "See when your Mac sleeps during a session, with a Wake Mac button.",
                                        comment: "What's New 2.2"),
                         platforms: devices, isHighlight: false),
            // Mac
            WhatsNewItem(id: "arrangeMac", symbol: "rectangle.on.rectangle",
                         title: String(localized: "Arrange from iPhone and iPad (Beta)", comment: "What's New 2.2"),
                         detail: String(localized: "A paired device can move your displays around. You confirm each change, unless you always allow that device.",
                                        comment: "What's New 2.2"),
                         platforms: [.mac]),
            WhatsNewItem(id: "displayScaling", symbol: "textformat.size",
                         title: String(localized: "Display Scaling", comment: "What's New 2.2"),
                         detail: String(localized: "Choose larger text and controls for a device you use as an extended display.",
                                        comment: "What's New 2.2"),
                         platforms: [.mac]),
            WhatsNewItem(id: "lidClosed", symbol: "laptopcomputer",
                         title: String(localized: "Stay Awake with Lid Closed", comment: "What's New 2.2"),
                         detail: String(localized: "Optional: keep a MacBook available to your devices with its lid closed.",
                                        comment: "What's New 2.2"),
                         platforms: [.mac]),
            WhatsNewItem(id: "devicesMac", symbol: "ipad.and.iphone",
                         title: String(localized: "On iPhone and iPad", comment: "What's New 2.2"),
                         detail: String(localized: "Auto-Pan, Display Overview (Beta) and Rearrange Controls. Update MeowDisplay there too.",
                                        comment: "What's New 2.2"),
                         platforms: [.mac], isHighlight: false),
        ]),
        WhatsNewRelease(version: "2.3", items: [
            // Everywhere
            WhatsNewItem(id: "builtInTailscale", symbol: "network",
                         title: String(localized: "Built-In Tailscale", comment: "What's New 2.3"),
                         detail: String(localized: "Optional: connect from other networks without the Tailscale app. Turn it on in Settings ▸ Remote Access, on both devices.",
                                        comment: "What's New 2.3"),
                         platforms: everywhere),
            // iPhone and iPad
            WhatsNewItem(id: "connectWithoutAddress", symbol: "laptopcomputer",
                         title: String(localized: "Connect without an Address", comment: "What's New 2.3"),
                         detail: String(localized: "With Built-In Tailscale on both devices, Connect finds your paired Mac for you.",
                                        comment: "What's New 2.3"),
                         platforms: devices),
            WhatsNewItem(id: "liquidGlass", symbol: "circle.lefthalf.filled",
                         title: String(localized: "Liquid Glass", comment: "What's New 2.3"),
                         detail: String(localized: "Optional, on iOS or iPadOS 26 or later: Settings ▸ General ▸ Appearance. Classic stays the default.",
                                        comment: "What's New 2.3"),
                         platforms: devices),
            // Everywhere
            WhatsNewItem(id: "remoteVideo", symbol: "play.rectangle",
                         title: String(localized: "Steadier Remote Video", comment: "What's New 2.3"),
                         detail: String(localized: "Less delay on slow remote connections, with MeowDisplay 2.3 on both devices.",
                                        comment: "What's New 2.3"),
                         platforms: everywhere),
            // Mac
            WhatsNewItem(id: "restart", symbol: "arrow.clockwise",
                         title: String(localized: "Restart MeowDisplay", comment: "What's New 2.3"),
                         detail: String(localized: "Next to Quit in Settings and in the app menu. It asks first if a device is connected.",
                                        comment: "What's New 2.3"),
                         platforms: [.mac]),
            WhatsNewItem(id: "experimental", symbol: "testtube.2",
                         title: String(localized: "Experimental Settings", comment: "What's New 2.3"),
                         detail: String(localized: "Optional: Sharpen Still Screens and Keep Remote Connections Ready, in Settings ▸ Streaming.",
                                        comment: "What's New 2.3"),
                         platforms: [.mac], isHighlight: false),
            // Everywhere
            WhatsNewItem(id: "networkDetails", symbol: "eye.slash",
                         title: String(localized: "Network Details", comment: "What's New 2.3"),
                         detail: String(localized: "Remote Access hides addresses until you choose Show Network Details.",
                                        comment: "What's New 2.3"),
                         platforms: everywhere, isHighlight: false),
            // Mac
            WhatsNewItem(id: "devicesMac", symbol: "ipad.and.iphone",
                         title: String(localized: "On iPhone and iPad", comment: "What's New 2.3"),
                         detail: String(localized: "Liquid Glass, on iOS or iPadOS 26 or later. Update MeowDisplay there too.",
                                        comment: "What's New 2.3"),
                         platforms: [.mac], isHighlight: false),
        ]),
    ]

    static func release(_ version: String) -> WhatsNewRelease? {
        releases.first { $0.version == version }
    }

    /// The newest release with notes: what development and QA builds (version 0.0.0) show.
    static var latest: WhatsNewRelease? {
        releases.max { WhatsNewPolicy.isVersion($0.version, olderThan: $1.version) }
    }
}

enum WhatsNewPolicy {
    enum Decision: Equatable {
        /// Show this release's notes; mark it seen once dismissed.
        case show(String)
        /// Nothing to show (a fresh install, or a release without notes): mark it seen now.
        case markSeen(String)
        case none
    }

    /// "2.2.1" -> "2.2". Development and QA builds ("0.0.0", or no version) count as the newest
    /// release with notes, so build-number changes alone never count as an update.
    static func releaseKey(marketingVersion: String?) -> String? {
        let parts = (marketingVersion ?? "").split(separator: ".").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count >= 2, let major = parts[0], let minor = parts[1], major > 0 || minor > 0 else {
            return WhatsNewCatalog.latest?.version
        }
        return "\(major).\(minor)"
    }

    static func isVersion(_ a: String, olderThan b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r }
        }
        return false
    }

    /// - `current`: this build's release key.
    /// - `lastSeen`: the release whose notes were last dismissed (or marked seen); nil before.
    /// - `usedBefore`: an earlier version ran here (so nil `lastSeen` is an update, not an install).
    static func decide(current: String?, lastSeen: String?, usedBefore: Bool,
                       hasNotes: (String) -> Bool = { WhatsNewCatalog.release($0) != nil }) -> Decision {
        guard let current else { return .none }
        if let lastSeen {
            // Same release (a new build of it), or an older one after a newer was seen.
            guard isVersion(lastSeen, olderThan: current) else { return .none }
        } else if !usedBefore {
            return .markSeen(current)
        }
        return hasNotes(current) ? .show(current) : .markSeen(current)
    }
}

/// When a waiting announcement may come up, and what puts it away. Pure, so the rules are tested.
///
/// - An automatic connection (Auto-Connect, a reconnect) never closes it: the session starts
///   behind it and shows once the person closes it. Input to the Mac waits while it is up.
/// - Something that needs the person now (a pairing, a session invitation, waiting for the Mac's
///   approval, a required or recommended update) puts it away unread. It stays waiting and comes
///   back on Home with no session, or at the next launch.
/// - Only the person closing it (Continue, swipe down, Close) marks the release as seen.
enum WhatsNewPresentation {
    struct Inputs: Equatable {
        /// Notes wait for this launch.
        var pending: Bool
        /// A pairing, an invitation, an approval or an update needs the person.
        var attentionNeeded: Bool
        /// Settings, onboarding, or a prompt of the session's own is up or waiting.
        var otherPresentation: Bool
        /// Home with no session.
        var onHome: Bool
        /// The demo is running.
        var inDemo: Bool
        /// This launch's first offer is still open: the notes may cover a session that started
        /// on its own (Auto-Connect). False once something put them away.
        var mayCoverSession: Bool
    }

    static func mayPresent(_ i: Inputs) -> Bool {
        i.pending && !i.attentionNeeded && !i.otherPresentation && !i.inDemo && (i.onHome || i.mayCoverSession)
    }

    /// Up, and something needs the person: put away unread.
    static func mustStepAside(attentionNeeded: Bool) -> Bool { attentionNeeded }
}

/// Where the last seen release is kept.
struct WhatsNewStore {
    static let lastSeenKey = "whatsNewLastSeenRelease"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var lastSeen: String? { defaults.string(forKey: Self.lastSeenKey) }

    func markSeen(_ version: String) {
        // Never step back: an older build launched after a newer one keeps the newer mark.
        if let seen = lastSeen, !WhatsNewPolicy.isVersion(seen, olderThan: version) { return }
        defaults.set(version, forKey: Self.lastSeenKey)
    }

    /// This launch's decision for this bundle; marks a fresh install or a release without
    /// notes as seen at once. Returns the release to show, if any.
    @discardableResult
    func evaluate(marketingVersion: String?, usedBefore: Bool) -> String? {
        switch WhatsNewPolicy.decide(current: WhatsNewPolicy.releaseKey(marketingVersion: marketingVersion),
                                     lastSeen: lastSeen, usedBefore: usedBefore) {
        case .show(let version): return version
        case .markSeen(let version): markSeen(version); return nil
        case .none: return nil
        }
    }

    static var bundleMarketingVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }
}
