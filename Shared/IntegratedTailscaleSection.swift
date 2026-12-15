import SwiftUI

/// Remote Access › Built-In Tailscale (ADR-003): the switch, Tailscale's own sign-in, and what the
/// node is doing. Rows for a Section, like `AutomaticRemoteAccessToggle`. Shown only by builds that
/// include MeowTailnet.framework (`IntegratedTailnet.isOffered`).
struct IntegratedTailscaleSection: View {
    @ObservedObject var tailnet: IntegratedTailnet
    @Environment(\.openURL) private var openURL
    @State private var enabled: Bool
    @State private var confirmingSignOut = false
    /// The page's Show Network Details choice (`NetworkDetails`): addresses and the account show
    /// in full only while the person asks; never persisted.
    @Environment(\.networkDetailsRevealed) private var revealed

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
            .onChange(of: tailnet.account) { _ in revealed.wrappedValue = false }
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
                addressRow(String(localized: "This Device"), address)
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
                        if revealed.wrappedValue, let address = peer.addresses.first {
                            Text(address)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            NetworkDetailsCopyButton(value: address)
                        } else {
                            // Said once, by the row's accessibility value.
                            Text(peer.online ? String(localized: "Online") : String(localized: "Offline"))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                    .accessibilityElement(children: revealed.wrappedValue ? .contain : .combine)
                    .accessibilityValue(peer.online ? String(localized: "Online") : String(localized: "Offline"))
                }
            }
            NetworkDetailsToggle()
            signOutButton
        case .failed(let reason):
            Text("Built-In Tailscale stopped (\(reason)). It tries again while this is on.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func accountRows(_ account: TailnetAccount) -> some View {
        row(String(localized: "Account"), NetworkDetails.account(account.loginName, revealed: revealed.wrappedValue))
        if let name = account.tailnetName, name != account.loginName {
            row(String(localized: "Tailnet"), NetworkDetails.tailnet(name, revealed: revealed.wrappedValue))
        }
    }

    /// An address of this node: hidden until the page reveals network details, then selectable with Copy.
    private func addressRow(_ title: String, _ address: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(NetworkDetails.address(address, revealed: revealed.wrappedValue))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if revealed.wrappedValue {
                NetworkDetailsCopyButton(value: address)
            }
        }
    }

    private var signOutButton: some View {
        Button("Sign Out of Tailscale…", role: .destructive) { confirmingSignOut = true }
            .confirmationDialog("Sign out of Tailscale?", isPresented: $confirmingSignOut) {
                Button("Sign Out", role: .destructive) {
                    enabled = false
                    revealed.wrappedValue = false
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
