import SwiftUI

// Receiver-side SwiftUI pieces for session invitations (pv 21), shared by
// the iPhone/iPad Receiver and the Mac Receiver.

/// Per-Mac override of "Automatically Allow Connections". Saved through
/// `StreamReceiver.setIncomingSessionPolicy`, so choosing Block also
/// revokes what that Mac could still use: an open prompt, a remembered
/// acceptance, this device's own pending request, its current connection.
struct IncomingSessionPolicyPicker: View {
    let peerID: String
    let title: LocalizedStringKey
    let receiver: StreamReceiver
    @State private var policy: IncomingSessionPeerPolicy?

    init(_ title: LocalizedStringKey = "Connection Requests", peerID: String, receiver: StreamReceiver) {
        self.title = title
        self.peerID = peerID
        self.receiver = receiver
        _policy = State(initialValue: IncomingSessionPolicyStore.policy(peerID: peerID, role: .receiverRole))
    }

    var body: some View {
        Picker(title, selection: Binding(
            get: { policy },
            set: { newValue in
                policy = newValue
                receiver.setIncomingSessionPolicy(newValue, peerID: peerID)
            })) {
            Text("Default").tag(IncomingSessionPeerPolicy?.none)
            Text("Always Allow").tag(IncomingSessionPeerPolicy?.some(.alwaysAllow))
            Text("Block").tag(IncomingSessionPeerPolicy?.some(.blocked))
        }
    }
}

/// The receiver role's global incoming-invitation preference, with its
/// explanation. Bound to the same role-scoped key and default that
/// `StreamReceiver` decides with, never the Mac sender's.
struct AutomaticallyAllowConnectionsToggle: View {
    @AppStorage private var automaticallyAllow: Bool

    init() {
        _automaticallyAllow = AppStorage(
            wrappedValue: IncomingSessionPolicyStore.automaticallyAllowDefault(.receiverRole),
            IncomingSessionPolicyStore.automaticallyAllowKey(.receiverRole))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Automatically Allow Connections", isOn: $automaticallyAllow)
            Text("When a paired Mac starts sharing with this device, connect without asking. Blocked Macs are never connected.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// "Waiting for <Mac> to accept…" while this device's own Connect request
/// waits for the Mac's user.
struct SessionInvitationWaitingCard: View {
    let peerName: String
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
                .accessibilityHidden(true)
            Text("Waiting for \(peerName) to accept…")
                .font(.callout)
            Spacer(minLength: 8)
            Button("Cancel", action: onCancel)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding()
        .accessibilityElement(children: .contain)
    }
}

extension PendingSessionApproval {
    /// Title for a Mac's invitation shown on a receiver.
    var receiverPromptTitle: String {
        String(localized: "\(peerName) wants to share its display with this device.")
    }

    /// The Sender-chosen mode, as context only.
    var receiverPromptMessage: String {
        switch mode {
        case .mirror: return String(localized: "It will connect using Mirror.")
        case .extend: return String(localized: "It will connect using Extend.")
        }
    }
}

extension View {
    /// Receiver approval actions for a Mac's invitation: the Sender already
    /// chose Mirror/Extend, so there is no mode choice here. `waits`: another presentation is
    /// still going away (What's New stepping aside); the prompt shows once it has gone.
    func sessionInvitationPrompt(receiver: StreamReceiver, waits: Bool = false, unified: Bool = false) -> some View {
        modifier(SessionInvitationPromptModifier(receiver: receiver, waits: waits, unified: unified))
    }
}

private struct SessionInvitationPromptModifier: ViewModifier {
    @ObservedObject var receiver: StreamReceiver
    let waits: Bool
    let unified: Bool

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                receiver.pendingSessionApproval?.receiverPromptTitle ?? "",
                // Dismissing without a choice runs the cancel-role button:
                // Reject for This Session.
                isPresented: Binding(get: { receiver.pendingSessionApproval != nil && !waits }, set: { _ in }),
                titleVisibility: .visible,
                presenting: receiver.pendingSessionApproval
            ) { pending in
                Button(unified ? "Accept Once" : "Allow") { receiver.respondToSessionInvitation(id: pending.id, decision: .allow) }
                Button(unified ? "Always Accept from This Mac" : "Allow Permanently") {
                    receiver.respondToSessionInvitation(id: pending.id, decision: .allowPermanently)
                }
                Button(unified ? "Block This Mac" : "Reject Permanently", role: .destructive) {
                    receiver.respondToSessionInvitation(id: pending.id, decision: .rejectPermanently)
                }
                Button(unified ? "Decline" : "Reject for This Session", role: .cancel) {
                    receiver.respondToSessionInvitation(id: pending.id, decision: .rejectForSession)
                }
            } message: { pending in
                if unified {
                    Text(pending.mode == .mirror ? "Mirror shows the same picture on both screens."
                                                : "Extend adds this screen to your Mac’s desktop.")
                } else {
                    Text(pending.receiverPromptMessage)
                }
            }
            .overlay(alignment: .bottom) {
                if let name = receiver.awaitingSenderApprovalName {
                    SessionInvitationWaitingCard(peerName: name) {
                        receiver.cancelOutgoingSessionRequest()
                    }
                }
            }
    }
}
