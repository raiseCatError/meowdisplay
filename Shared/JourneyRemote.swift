import SwiftUI

/// Only presentation state crosses this boundary. The sign-in URL, account and
/// network details stay with the sign-in provider and never enter the illustration.
struct JourneyRemote: View {
    enum Phase { case off, starting, signIn, approval, running, retrying, unavailable }

    let phase: Phase
    var onMac = false
    var signOutFailed = false
    @Binding var enabled: Bool
    var signIn: () -> Void = {}
    var signOut: () -> Void = {}
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Use away from home", systemImage: "globe").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Tailscale lets your paired devices find each other on different Wi-Fi networks. Only MeowDisplay uses this connection.")
            if phase != .unavailable {
                Toggle("Use Built-In Tailscale", isOn: $enabled)
            }
            switch phase {
            case .off:
                Text("You can always connect nearby without Tailscale.")
                if signOutFailed { Text("Sign-out didn’t finish. Check your account in Tailscale.") }
            case .starting:
                Text("Starting Tailscale…")
            case .signIn:
                Text("Sign in on both devices with the same Tailscale account.")
                Button("Sign In with Tailscale", action: signIn)
            case .approval:
                Text("Signed in. Ask your Tailscale administrator to approve this device.")
            case .running:
                Text(onMac ? "Signed in on this Mac. On your other device, open Remote Access and sign in there too."
                           : "Signed in here. On your Mac, open MeowDisplay Settings, choose Remote Access and sign in there too.")
                Text("Keep the Mac awake with MeowDisplay open. Connect once nearby to help the devices find each other later.")
            case .retrying:
                Text("Tailscale stopped. MeowDisplay will try again while this is on.")
            case .unavailable:
                Text("Built-In Tailscale isn’t available here. Use the same Wi-Fi or a USB cable.")
            }
            if phase == .running || phase == .approval || phase == .signIn {
                Button("Sign Out of Tailscale…", role: .destructive) { confirming = true }
                    .confirmationDialog("Sign out of Tailscale?", isPresented: $confirming) {
                        Button("Sign Out", role: .destructive, action: signOut)
                    } message: {
                        Text("This turns off Built-In Tailscale here. You’ll need to sign in again to use it.")
                    }
            }
        }
        .buttonStyle(.borderless)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 6)
    }
}
