import SwiftUI

/// Remote Access › Built-In Tailscale (ADR-003): the switch, Tailscale's own sign-in, and what the
/// node is doing. Rows for a Section, like `AutomaticRemoteAccessToggle`. Shown only by builds that
/// include MeowTailnet.framework (`IntegratedTailnet.isOffered`).
struct IntegratedTailscaleSection: View {
    @ObservedObject var tailnet: IntegratedTailnet
    @Environment(\.openURL) private var openURL
    @State private var enabled: Bool
    @State private var confirmingSignOut = false
    /// The account shows in full only while the person asks; never persisted.
    @State private var revealsAccount = false

    init(tailnet: IntegratedTailnet) {
        self.tailnet = tailnet
        _enabled = State(initialValue: tailnet.isEnabled)
    }

    var body: some View {
        Toggle(isOn: Binding(get: { enabled }, set: { newValue in
            enabled = newValue
            Task { await tailnet.setEnabled(newValue) }
        })) {
            Text("Use Built-In Tailscale")
        }
        Text("MeowDisplay joins your tailnet as a device of its own, for its own connections only. Nothing else on this device changes: no VPN, no other app's traffic. A Tailscale app keeps working either way. Being in the same tailnet grants nothing: every connection still needs the existing secure pairing.")
            .font(.caption)
            .foregroundStyle(.secondary)
        status
            .onChange(of: tailnet.account) { _ in revealsAccount = false }
    }

    @ViewBuilder private var status: some View {
        switch tailnet.phase {
        case .off:
            if let problem = tailnet.signOutProblem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .unavailable(let reason):
            Text(Self.text(for: reason))
                .font(.caption)
                .foregroundStyle(.secondary)
        case .starting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Starting…")
            }
        case .needsLogin(let url):
            Text("Sign in with your Tailscale account to add this device to your tailnet. The sign-in page is Tailscale's own; MeowDisplay never sees your password.")
                .font(.caption)
                .foregroundStyle(.secondary)
            // The URL itself is never shown or logged: until the sign-in is finished, it can
            // enroll this device.
            Button("Sign In with Tailscale…") { openURL(url) }
            signOutButton
        case .needsApproval:
            Text("Signed in. Waiting for your tailnet's admin to approve this device.")
                .font(.caption)
                .foregroundStyle(.secondary)
            signOutButton
        case .running(let addresses):
            row(String(localized: "Status"), String(localized: "Connected"))
            if let account = tailnet.account {
                accountRows(account)
            }
            if let address = addresses.first(where: { !$0.contains(":") }) ?? addresses.first {
                row(String(localized: "This Device"), address)
            }
            if tailnet.peers.isEmpty {
                Text("No other devices in this tailnet yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(tailnet.peers, id: \.addresses) { peer in
                    HStack {
                        Circle()
                            .fill(peer.online ? Color.green : Color.secondary.opacity(0.4))
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                        Text(peer.name)
                        Spacer()
                        Text(peer.addresses.first ?? "")
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(peer.online ? String(localized: "Online") : String(localized: "Offline"))
                }
            }
            signOutButton
        case .failed(let reason):
            Text("Built-In Tailscale stopped (\(reason)). It tries again while this is on.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func accountRows(_ account: TailnetAccount) -> some View {
        row(String(localized: "Account"), revealsAccount ? account.loginName : TailnetAccount.masked(account.loginName))
        if let name = account.tailnetName, name != account.loginName {
            row(String(localized: "Tailnet"), revealsAccount || !name.contains("@") ? name : TailnetAccount.masked(name))
        }
        Button(revealsAccount ? "Hide Account" : "Show Account") { revealsAccount.toggle() }
            .accessibilityHint(Text(revealsAccount ? "Masks the account name again." : "Shows the full account name."))
    }

    private var signOutButton: some View {
        Button("Sign Out of Tailscale…", role: .destructive) { confirmingSignOut = true }
            .confirmationDialog("Sign out of Tailscale?", isPresented: $confirmingSignOut) {
                Button("Sign Out", role: .destructive) {
                    enabled = false
                    revealsAccount = false
                    Task { await tailnet.signOut() }
                }
            } message: {
                if let account = tailnet.account {
                    Text("MeowDisplay's own device leaves the tailnet of \(TailnetAccount.masked(account.loginName)) and Built-In Tailscale turns off. A Tailscale app on this device stays signed in. Turning Built-In Tailscale on again needs a new sign-in.")
                } else {
                    Text("MeowDisplay's own device leaves your tailnet and Built-In Tailscale turns off. A Tailscale app on this device stays signed in. Turning Built-In Tailscale on again needs a new sign-in.")
                }
            }
    }

    /// `LabeledContent` needs macOS 13; the Mac Receiver supports macOS 12.
    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    static func text(for reason: TailnetLibrary.Unavailable) -> String {
        switch reason {
        case .operatingSystemTooOld:
            return String(localized: "Built-In Tailscale needs macOS 13 or later. The Tailscale app works on this Mac as before.")
        case .notInThisBuild:
            return String(localized: "This build doesn't include Built-In Tailscale.")
        case .loadFailed, .missingSymbol:
            return String(localized: "Built-In Tailscale couldn't start on this device. The Tailscale app still works.")
        }
    }
}

/// Simplified settings share the same node, activation, sign-in and sign-out.
struct JourneyRemoteSection: View {
    @ObservedObject var tailnet: IntegratedTailnet
    var onMac = false
    @Environment(\.openURL) private var openURL
    @AppStorage(IntegratedTailnet.enabledKey) private var enabled = false

    private var phase: JourneyRemote.Phase {
        switch tailnet.phase {
        case .off: .off
        case .starting: .starting
        case .needsLogin: .signIn
        case .needsApproval: .approval
        case .running: .running
        case .failed: .retrying
        case .unavailable: .unavailable
        }
    }

    var body: some View {
        JourneyRemote(phase: phase, onMac: onMac, signOutFailed: tailnet.signOutProblem != nil,
                      enabled: Binding(get: { enabled }, set: { value in
                          Task { await tailnet.setEnabled(value) }
                      }), signIn: {
                          if case .needsLogin(let url) = tailnet.phase { openURL(url) }
                      }, signOut: { Task { await tailnet.signOut() } })
    }
}
