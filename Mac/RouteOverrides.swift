#if DEBUG
import Foundation
import Combine

/// Session-only route-testing switches for Settings → Developer / Diagnostics
/// → Route Overrides. Exists only in DEBUG builds and never touches trust,
/// pairing, or persisted endpoint data — it only excludes a route from
/// candidate selection and reconnect/migration for the life of this process.
/// Resets to all-enabled on every launch, matching the "session-only" and
/// "no persistence" requirements: nothing here is written to UserDefaults.
@MainActor
final class RouteOverrides: ObservableObject {
    static let shared = RouteOverrides()

    @Published var usbEnabled = true { didSet { announceAndEnforce() } }
    @Published var lanEnabled = true { didSet { announceAndEnforce() } }
    @Published var awdlEnabled = true { didSet { announceAndEnforce() } }
    @Published var remoteEnabled = true { didSet { announceAndEnforce() } }

    /// Set by `SenderController` at startup. Called after every toggle so a
    /// route disabled mid-session is enforced immediately, not just against
    /// future candidates — see the "true hard gate" requirement.
    var onChange: (() -> Void)?

    /// The shared test route policy (`RouteTestPolicy`): it sets the toggles below, and also
    /// decides whether a remote dial may (or must) go through the integrated Tailscale node. Starts
    /// from the launch environment (`MEOW_ROUTE_POLICY`), so a QA run needs no clicks.
    @Published var policy: RouteTestPolicy = RouteTestPolicy.current {
        didSet {
            guard policy != oldValue else { return }
            RouteTestPolicy.current = policy
            applyToggles(for: policy)
        }
    }

    private init() {
        applyToggles(for: policy)
    }

    private func applyToggles(for policy: RouteTestPolicy) {
        switch policy {
        case .automatic: reset()
        case .local:
            usbEnabled = false; lanEnabled = true; awdlEnabled = true; remoteEnabled = false
        case .remote, .builtInTailscale, .externalTailscale: forceRemoteOnly()
        }
    }

    /// The single authoritative admission check. Every dial site — auto-
    /// connect, explicit user connect, pairing, cable upgrade, and WiFi
    /// failover — must call this immediately before starting a connection,
    /// not rely on a value cached when a candidate was first built.
    func isAllowed(_ route: ConnectionRoute) -> Bool {
        switch route {
        case .usb: return usbEnabled
        case .lan: return lanEnabled
        case .awdl: return awdlEnabled
        case .remote: return remoteEnabled
        }
    }

    /// Automatic: every route, no policy.
    func resetAll() {
        if policy != .automatic { policy = .automatic } else { reset() }
    }

    func reset() {
        usbEnabled = true
        lanEnabled = true
        awdlEnabled = true
        remoteEnabled = true
    }

    func forceRemoteOnly() {
        usbEnabled = false
        lanEnabled = false
        awdlEnabled = false
        remoteEnabled = true
    }

    private func announceAndEnforce() {
        Log.info("routeDebug: overrides USB=\(usbEnabled) LAN=\(lanEnabled) AWDL=\(awdlEnabled) Remote=\(remoteEnabled)")
        onChange?()
    }
}
#endif
