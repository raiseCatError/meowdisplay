import AppKit
import SwiftUI

enum PermissionGuideKind: String, Equatable, Sendable {
    case screenRecording, accessibility, localNetwork

    var title: LocalizedStringKey {
        switch self {
        case .screenRecording: "Share your screen"
        case .accessibility: "Use touch and typing"
        case .localNetwork: "Find devices on Wi-Fi"
        }
    }

    var reason: LocalizedStringKey {
        switch self {
        case .screenRecording: "MeowDisplay needs Screen Recording to send the picture from this Mac to your display."
        case .accessibility: "Accessibility lets MeowDisplay move the pointer and type on this Mac when you approve control. You can keep watching without it."
        case .localNetwork: "Local Network lets MeowDisplay find nearby devices and connect over Wi-Fi. You can also use a USB cable."
        }
    }

    var paneName: LocalizedStringKey {
        switch self {
        case .screenRecording:
            if #available(macOS 15, *) { return "Screen & System Audio Recording" }
            return "Screen Recording"
        case .accessibility: return "Accessibility"
        case .localNetwork: return "Local Network"
        }
    }

    var anchor: String {
        switch self {
        case .screenRecording: "Privacy_ScreenCapture"
        case .accessibility: "Privacy_Accessibility"
        case .localNetwork: "Privacy_LocalNetwork"
        }
    }
}

enum PermissionGuideState: Equatable, Sendable {
    case waiting, needsRelaunch, granted
}

struct PermissionGuideView: View {
    let kind: PermissionGuideKind
    let state: PermissionGuideState
    var appIcon: NSImage?
    var requested = false
    var frozenPhase: Double?
    var onContinue: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PermissionGuideBody(kind: kind, state: state, appIcon: appIcon, frozenPhase: frozenPhase)
            PermissionGuideStatus(kind: kind, state: state, requested: requested)
            HStack {
                Spacer()
                PermissionGuideAction(state: state, requested: requested, onContinue: onContinue)
            }
        }
        .padding(28)
        .frame(width: 500)
    }
}

struct PermissionGuideBody: View {
    let kind: PermissionGuideKind
    let state: PermissionGuideState
    var appIcon: NSImage?
    var frozenPhase: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A development build has a separate entry in System Settings.
    private var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String == "MeowDisplay Dev"
            ? "MeowDisplay Dev" : "MeowDisplay"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text(kind.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text(kind.reason).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("In System Settings, open Privacy & Security, then \(Text(kind.paneName)).")
                Text("Turn on \(appName).").font(.headline)
            }
            PermissionExample(kind: kind, appName: appName, appIcon: appIcon,
                              frozenPhase: frozenPhase ?? (reduceMotion || state != .waiting ? 1 : nil))
                .id(kind)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct PermissionGuideStatus: View {
    let kind: PermissionGuideKind
    let state: PermissionGuideState
    var requested = false

    var body: some View {
        Group {
            switch state {
            case .waiting:
                if requested {
                    if kind == .screenRecording {
                        Text("If macOS asks, choose Quit & Reopen. If the switch is already on, quit MeowDisplay and open it again.")
                    } else {
                        Text("Leave this window open. It updates when access changes.")
                    }
                }
            case .needsRelaunch:
                Text("Choose Quit & Reopen in macOS, or quit MeowDisplay and open it again.")
            case .granted:
                Label("Permission granted", systemImage: "checkmark.circle")
            }
        }
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct PermissionGuideAction: View {
    let state: PermissionGuideState
    var requested = false
    var onContinue: () -> Void = {}

    var body: some View {
        if state != .granted {
            Button(requested || state == .needsRelaunch ? "Open System Settings" : "Continue", action: onContinue)
                .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
        }
    }
}

/// An inert, labelled example of the Settings row. No timer survives the
/// demonstration and no value here can change a permission.
private struct PermissionExample: View {
    let kind: PermissionGuideKind
    let appName: String
    let appIcon: NSImage?
    let frozenPhase: Double?
    @State private var phase = 0.0

    var body: some View {
        let progress = frozenPhase ?? phase
        let on = progress >= 0.5
        let travel = min(1, progress / 0.45)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(kind.paneName).font(.headline)
                Spacer()
                Text("Example").foregroundStyle(.secondary)
            }
            Divider()
            HStack(spacing: 10) {
                if let appIcon {
                    Image(nsImage: appIcon).resizable().interpolation(.high).frame(width: 28, height: 28)
                } else {
                    Image(systemName: "app.fill").font(.title).foregroundStyle(.tint)
                }
                Text(verbatim: appName).font(.headline)
                Spacer()
                Capsule()
                    .fill(on ? Color.accentColor : Color.secondary.opacity(0.4))
                    .frame(width: 36, height: 22)
                    .overlay(alignment: on ? .trailing : .leading) {
                        Circle().fill(.white).padding(2)
                    }
                    .overlay(alignment: .topLeading) {
                        Image(systemName: "cursorarrow")
                            .font(.system(size: 20))
                            .shadow(color: .white.opacity(0.7), radius: 1)
                            .scaleEffect((0.45..<0.55).contains(progress) ? 0.85 : 1)
                            .offset(x: 19 - (1 - travel) * 165, y: 11 + (1 - travel) * 12)
                    }
            }
            .padding(.bottom, 12)
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator))
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Example switch for \(appName) in \(Text(kind.paneName))"))
        .task(id: frozenPhase) {
            guard frozenPhase == nil else { return }
            phase = 0
            do {
                try await Task.sleep(for: .milliseconds(350))
                withAnimation(.easeInOut(duration: 0.7)) { phase = 0.46 }
                try await Task.sleep(for: .milliseconds(750))
                withAnimation(.easeOut(duration: 0.18)) { phase = 1 }
            } catch { return }
        }
    }
}
