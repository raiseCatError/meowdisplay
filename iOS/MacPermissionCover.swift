import SwiftUI

/// The Mac is connected but macOS won't let MeowDisplay capture its screen yet. Instead of a silent
/// black screen: what is happening, where to fix it, and that the picture comes by itself.
/// Nothing here can grant the permission; it only explains it.
struct MacPermissionCoverOverlay: ViewModifier {
    @ObservedObject var receiver: StreamReceiver
    let macName: String
    let sessionOnScreen: Bool
    var unified = false
    @State private var delayed = false
    var onBackToHome: (() -> Void)?

    private var showing: Bool {
        MacPermissionCoverPolicy.showsCover(needsScreenRecording: receiver.macNeedsScreenRecording,
                                            sessionOnScreen: sessionOnScreen)
    }

    private var name: String { macName.isEmpty ? String(localized: "your Mac") : macName }

    private var coverContent: some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.dashed.badge.record")
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .accessibilityHidden(true)
            Text("Allow MeowDisplay on \(name)")
                .font(.title2.weight(.semibold)).foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text("macOS asks before any app can share the screen. On the Mac, open System Settings > Privacy & Security and turn on MeowDisplay under Screen Recording.")
                .font(.body).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ProgressView().tint(.white)
                Text("The picture appears here once it's on.")
                    .font(.callout).foregroundStyle(.white.opacity(0.85))
            }
            .accessibilityElement(children: .combine)
            .padding(.top, 4)
            HStack(spacing: 10) {
                if let onBackToHome {
                    Button(action: onBackToHome) { Label("Back to Home", systemImage: "house") }
                        .buttonStyle(.bordered)
                }
                Button("Disconnect", role: .destructive) { receiver.disconnect() }
                    .buttonStyle(.bordered)
            }
            .tint(.white)
            .padding(.top, 6)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: 460)
        .accessibilityElement(children: .contain)
    }

    private var cover: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ViewThatFits(in: .vertical) {
                coverContent
                ScrollView { coverContent.frame(maxWidth: .infinity) }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {}   // takes every touch: nothing reaches the views behind
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("macPermissionCover")
    }

    private var waiting: JourneyWaiting.Reason? {
        guard unified, sessionOnScreen, receiver.connected, receiver.session.allowsLiveInput,
              receiver.macLock == nil, !receiver.macDisplayAsleep, receiver.videoEnabled,
              !receiver.awaitingMirrorDisplay, !receiver.mirrorUnavailable else { return nil }
        if showing { return .permission }
        guard !receiver.hasSessionPicture, receiver.videoSize == .zero,
              SetupProgress(ReceiverSetupFacts.facts(receiver: receiver)).current == .firstPicture else { return nil }
        return delayed ? .delayed : .picture
    }

    func body(content: Content) -> some View {
        let reason = waiting
        content
            .accessibilityHidden(reason != nil)
            .allowsHitTesting(reason == nil)
            .overlay {
                if let reason {
                    JourneyWaiting(reason: reason, mac: name, home: onBackToHome, disconnect: { receiver.disconnect() })
                        .accessibilityIdentifier(reason == .permission ? "macPermissionCover" : "waitingForPicture")
                } else if !unified && showing {
                    cover.transition(.opacity)
                }
            }
            .task(id: reason == .picture || reason == .delayed) {
                delayed = false
                guard reason == .picture else { return }
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                delayed = true
            }
            .animation(unified ? nil : .easeOut(duration: 0.15), value: showing)
    }
}
