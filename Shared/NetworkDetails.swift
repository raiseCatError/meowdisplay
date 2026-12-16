import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Remote Access › Show Network Details. Privacy and presentation only: nothing here changes how
/// devices connect or what they trust (pairing and pinned mutual TLS decide that). Tailnet
/// addresses, MagicDNS names, the tailnet's name and the signed-in account stay hidden until the
/// person asks; device names, availability and connection status always show.
///
/// The choice is never stored. Each Remote Access page holds it and hands it down as
/// `networkDetailsRevealed`, so it is hidden again when Settings closes (`onHostingWindowClose` on
/// macOS, whose Settings windows outlive a close) or the app restarts.
enum NetworkDetails {
    /// Shown in place of an address, MagicDNS name or tailnet name while details are hidden.
    static var hiddenText: String {
        String(localized: "Hidden", comment: "Remote Access: in place of a network address while network details are hidden.")
    }

    static func address(_ value: String, revealed: Bool) -> String {
        revealed ? value : hiddenText
    }

    static func account(_ loginName: String, revealed: Bool) -> String {
        revealed ? loginName : TailnetAccount.masked(loginName)
    }

    /// A personal tailnet is named after its owner's email, and any tailnet's name identifies it.
    static func tailnet(_ name: String, revealed: Bool) -> String {
        revealed ? name : TailnetAccount.masked(name)
    }

    #if os(macOS)
    static func copy(_ value: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
    }
    #else
    static func copy(_ value: String) {
        UIPasteboard.general.string = value
    }
    #endif
}

private struct NetworkDetailsRevealedKey: EnvironmentKey {
    static var defaultValue: Binding<Bool> { .constant(false) }
}

extension EnvironmentValues {
    /// Whether the Remote Access page shows network details in full. Hidden unless a page provides
    /// its own state.
    var networkDetailsRevealed: Binding<Bool> {
        get { self[NetworkDetailsRevealedKey.self] }
        set { self[NetworkDetailsRevealedKey.self] = newValue }
    }
}

/// Show / Hide Network Details: one switch for every detail on the page, offered in each section
/// that hides some.
struct NetworkDetailsToggle: View {
    @Environment(\.networkDetailsRevealed) private var revealed

    var body: some View {
        Button(revealed.wrappedValue ? String(localized: "Hide Network Details") : String(localized: "Show Network Details")) {
            revealed.wrappedValue.toggle()
        }
        .accessibilityHint(Text(revealed.wrappedValue
            ? String(localized: "Hides addresses and the account name again.")
            : String(localized: "Shows Tailscale addresses and the full account name, with Copy buttons.")))
    }
}

/// Copies one revealed address. Borderless, so in an iOS Form it fires on its own, not with its row.
struct NetworkDetailsCopyButton: View {
    let value: String

    var body: some View {
        Button(String(localized: "Copy")) { NetworkDetails.copy(value) }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .accessibilityLabel(Text("Copy \(value)"))
    }
}

#if os(macOS)
extension View {
    /// Runs `action` when the window showing this view closes. Settings windows are kept when closed
    /// (`isReleasedWhenClosed = false`), so their views' state outlives a close.
    func onHostingWindowClose(_ action: @escaping @MainActor () -> Void) -> some View {
        background(HostingWindowCloseObserver(action: action))
    }
}

private struct HostingWindowCloseObserver: NSViewRepresentable {
    let action: @MainActor () -> Void

    func makeNSView(context: Context) -> WindowCloseObservingView {
        let view = WindowCloseObservingView()
        view.action = action
        return view
    }

    func updateNSView(_ view: WindowCloseObservingView, context: Context) {
        view.action = action
    }
}

/// Calls `action` when its current window is about to close; follows the view between windows.
final class WindowCloseObservingView: NSView {
    var action: (@MainActor () -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                                   name: NSWindow.willCloseNotification, object: window)
        }
    }

    @objc private func windowWillClose(_ notification: Notification) {
        action?()
    }
}
#endif
