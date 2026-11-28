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
    let detail: String
    let platforms: Set<WhatsNewPlatform>
}

struct WhatsNewRelease: Equatable, Sendable {
    /// Major.minor, as `WhatsNewPolicy.releaseKey` makes it.
    let version: String
    let items: [WhatsNewItem]

    func items(for platform: WhatsNewPlatform) -> [WhatsNewItem] {
        items.filter { $0.platforms.contains(platform) }
    }
}

enum WhatsNewCatalog {
    private static let devices: Set<WhatsNewPlatform> = [.phone, .pad]

    static let releases: [WhatsNewRelease] = [
        WhatsNewRelease(version: "2.2", items: [
            WhatsNewItem(id: "overviewPane", symbol: "rectangle.3.group",
                         title: String(localized: "Display Overview pane", comment: "What's New 2.2"),
                         detail: String(localized: "In Window mode, one pane can show every Mac display live, and you control it like a trackpad.",
                                        comment: "What's New 2.2"),
                         platforms: devices),
            WhatsNewItem(id: "autoPan", symbol: "arrow.up.and.down.and.arrow.left.and.right",
                         title: String(localized: "Auto-Pan", comment: "What's New 2.2"),
                         detail: String(localized: "Zoomed in, the view moves with the Mac pointer when you take it to an edge. Choose where in Settings › Gestures.",
                                        comment: "What's New 2.2"),
                         platforms: devices),
            WhatsNewItem(id: "arrange", symbol: "rectangle.on.rectangle",
                         title: String(localized: "Arrange displays (Beta)", comment: "What's New 2.2"),
                         detail: String(localized: "See every display and rearrange them from Stage Peek. Your Mac asks first, unless it always allows this device.",
                                        comment: "What's New 2.2"),
                         platforms: devices),
            WhatsNewItem(id: "cursorLocator", symbol: "location.north.line",
                         title: String(localized: "Find the pointer", comment: "What's New 2.2"),
                         detail: String(localized: "An optional arrow points to the Mac pointer when it is out of view. Turn it on in Settings › Display.",
                                        comment: "What's New 2.2"),
                         platforms: devices),
            WhatsNewItem(id: "useLessData", symbol: "antenna.radiowaves.left.and.right",
                         title: String(localized: "Use Less Data", comment: "What's New 2.2"),
                         detail: String(localized: "Streams lighter in Low Data Mode, and on mobile data if you choose, while the Mac's Streaming Mode is Automatic.",
                                        comment: "What's New 2.2"),
                         platforms: devices),
            WhatsNewItem(id: "wake", symbol: "moon.zzz",
                         title: String(localized: "Sleep and wake", comment: "What's New 2.2"),
                         detail: String(localized: "You can see when your Mac is asleep or locked, and wake it from here.",
                                        comment: "What's New 2.2"),
                         platforms: devices),
            WhatsNewItem(id: "lidClosed", symbol: "laptopcomputer",
                         title: String(localized: "Stay awake with the lid closed", comment: "What's New 2.2"),
                         detail: String(localized: "Optional: keep a MacBook available for your devices with its lid closed.",
                                        comment: "What's New 2.2"),
                         platforms: [.mac]),
            WhatsNewItem(id: "desktopSize", symbol: "textformat.size",
                         title: String(localized: "Desktop Size", comment: "What's New 2.2"),
                         detail: String(localized: "Choose larger text and controls on an extended display.",
                                        comment: "What's New 2.2"),
                         platforms: [.mac]),
            WhatsNewItem(id: "arrangeMac", symbol: "rectangle.on.rectangle",
                         title: String(localized: "Arrange from iPhone or iPad (Beta)", comment: "What's New 2.2"),
                         detail: String(localized: "A paired device can rearrange your displays. You confirm each change, unless you always allow that device.",
                                        comment: "What's New 2.2"),
                         platforms: [.mac]),
            WhatsNewItem(id: "thunderbolt", symbol: "cable.connector",
                         title: String(localized: "Thunderbolt between Macs", comment: "What's New 2.2"),
                         detail: String(localized: "Sessions over a Thunderbolt cable say so.", comment: "What's New 2.2"),
                         platforms: [.mac]),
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
