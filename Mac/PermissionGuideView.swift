import AppKit
import SwiftUI

/// A permission MeowDisplay asks the Mac for, at the moment it is needed.
enum PermissionGuideKind: Equatable, Sendable {
    /// Screen Recording: needed to show anything on the iPhone or iPad.
    case screenRecording
    /// Accessibility: needed only to control the Mac from the other device.
    case accessibility

    var title: LocalizedStringKey {
        switch self {
        case .screenRecording: "Let MeowDisplay show your screen"
        case .accessibility: "Control this Mac from your iPad"
        }
    }

    var reason: LocalizedStringKey {
        switch self {
        case .screenRecording: "Your iPhone or iPad shows what's on this Mac. macOS asks you to allow this once."
        case .accessibility: "Accessibility lets your iPhone or iPad move the pointer and type on this Mac. You can keep watching without it."
        }
    }

    /// The name of the System Settings list, as this Mac's macOS shows it (renamed in macOS 15).
    var paneName: LocalizedStringKey {
        switch self {
        case .screenRecording:
            ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0))
                ? "Screen & System Audio Recording" : "Screen Recording"
        case .accessibility: "Accessibility"
        }
    }
}

/// Where the permission stands, as the system reports it. Never set from a button press.
enum PermissionGuideState: Equatable, Sendable {
    /// Not granted yet: show what to do.
    case waiting
    /// Granted in System Settings, but macOS applies it only after MeowDisplay reopens.
    case needsRelaunch
    case granted
}

/// One permission, explained where it's needed: why, an example of the exact switch to turn on,
/// and a single Continue that opens the system request (Apple's guidance for screens shown before
/// a permission request: one button, no Allow wording, no picture of the system alert).
/// Standalone (a small window when a permission goes missing later); the setup window embeds the
/// parts instead, so its own footer carries the action.
struct PermissionGuideView: View {
    let kind: PermissionGuideKind
    let state: PermissionGuideState
    var appIcon: NSImage?
    /// Continue was pressed: the system request has been shown, so waiting is real now and the button
    /// reopens System Settings (a second press can't show the system request again).
    var requested = false
    /// Fixes the example's animation at one moment (0...1) for still renders; nil animates.
    var frozenPhase: Double?
    var onContinue: () -> Void = {}
    var onReopen: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PermissionGuideBody(kind: kind, state: state, appIcon: appIcon, frozenPhase: frozenPhase)
            HStack(spacing: 12) {
                PermissionGuideStatus(kind: kind, state: state, requested: requested)
                Spacer(minLength: 12)
                PermissionGuideAction(state: state, requested: requested, onContinue: onContinue,
                                      onReopen: onReopen)
            }
        }
        .padding(24)
        .frame(width: 480)
    }
}

/// The title, the reason and the example.
struct PermissionGuideBody: View {
    let kind: PermissionGuideKind
    let state: PermissionGuideState
    var appIcon: NSImage?
    var frozenPhase: Double?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text(kind.title)
                    .font(.system(size: 22, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(kind.reason)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PermissionExample(kind: kind, granted: state != .waiting, appIcon: appIcon,
                              frozenPhase: frozenPhase ?? (reduceMotion ? 1 : nil))
        }
    }
}

/// What the system reports, in words: nothing before the request, then waiting, then the result.
struct PermissionGuideStatus: View {
    let kind: PermissionGuideKind
    let state: PermissionGuideState
    var requested = false

    var body: some View {
        switch state {
        case .waiting:
            if requested {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(kind == .screenRecording
                         ? "Turn on MeowDisplay there. If macOS asks, choose Quit & Reopen."
                         : "Turn on MeowDisplay there. This updates by itself.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .needsRelaunch:
            Label {
                Text("macOS applies this after MeowDisplay reopens.")
            } icon: {
                Image(systemName: "arrow.clockwise.circle.fill").foregroundStyle(.orange)
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        case .granted:
            Label {
                Text(kind == .screenRecording ? "Screen sharing is on" : "Control is on")
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            .font(.system(size: 13, weight: .medium))
        }
    }
}

/// The one button: Continue (shows the system request), then Open System Settings, or Reopen.
struct PermissionGuideAction: View {
    let state: PermissionGuideState
    var requested = false
    var onContinue: () -> Void = {}
    var onReopen: () -> Void = {}

    var body: some View {
        switch state {
        case .waiting:
            Button(requested ? "Open System Settings" : "Continue", action: onContinue)
                .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
        case .needsRelaunch:
            Button("Reopen MeowDisplay", action: onReopen)
                .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
        case .granted:
            EmptyView()
        }
    }
}

/// A small, clearly labelled illustration of the System Settings list with MeowDisplay's switch.
/// A pointer moves to the switch and turns it on, holds, and repeats; under Reduce Motion (or in a
/// still render) it shows the end state. It is an example, so it never reflects the real setting:
/// the guide's footer does.
private struct PermissionExample: View {
    let kind: PermissionGuideKind
    let granted: Bool
    let appIcon: NSImage?
    let frozenPhase: Double?

    private static let cycle: Double = 3.2

    var body: some View {
        if let frozenPhase {
            scene(phase: frozenPhase)
        } else if granted {
            scene(phase: 1)
        } else {
            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                scene(phase: (t.truncatingRemainder(dividingBy: Self.cycle)) / Self.cycle)
            }
        }
    }

    /// 0–0.45: pointer travels to the switch; 0.45–0.55: click, switch turns on; then holds.
    private func scene(phase: Double) -> some View {
        let travel = min(max(phase / 0.45, 0), 1)
        let eased = 1 - pow(1 - travel, 3)
        let on = granted || phase >= 0.5
        let pressed = phase >= 0.45 && phase < 0.55

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().fill(.quaternary).frame(width: 8, height: 8)
                }
                Text(kind.paneName)
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.leading, 8)
                Spacer()
                Text("Example")
                    .font(.system(size: 10, weight: .semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            VStack(spacing: 0) {
                placeholderRow(width: 92)
                Divider().padding(.leading, 44)
                HStack(spacing: 10) {
                    icon
                    Text(verbatim: "MeowDisplay")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    ExampleSwitch(on: on)
                        .scaleEffect(pressed ? 0.94 : 1)
                        .overlay(alignment: .topLeading) {
                            Image(systemName: "cursorarrow")
                                .font(.system(size: 17, weight: .regular))
                                .foregroundStyle(.primary)
                                .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                                .offset(x: 18 + (1 - eased) * -150, y: 10 + (1 - eased) * 46)
                                .opacity(granted ? 0 : 1)
                                .accessibilityHidden(true)
                        }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor.opacity(on ? 0 : 0.08))
                    .padding(.horizontal, 4))
                Divider().padding(.leading, 44)
                placeholderRow(width: 70)
            }
            .padding(.vertical, 4)
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.background.secondary))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator))
        .overlay(alignment: .bottomLeading) {
            Text("System Settings › Privacy & Security › \(Text(kind.paneName))")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .alignmentGuide(.bottom) { $0[.top] - 8 }
        }
        .padding(.bottom, 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Example: in System Settings, turn on MeowDisplay in \(Text(kind.paneName))."))
    }

    private var icon: some View {
        Group {
            if let appIcon {
                Image(nsImage: appIcon).resizable().interpolation(.high)
            } else {
                Image(systemName: "app.fill").resizable().foregroundStyle(.tint)
            }
        }
        .frame(width: 22, height: 22)
    }

    private func placeholderRow(width: CGFloat) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.quaternary).frame(width: 22, height: 22)
            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(.quaternary).frame(width: width, height: 9)
            Spacer()
            ExampleSwitch(on: false).opacity(0.45)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}

/// A drawn switch for the example (a real `Toggle` would look interactive and take focus).
private struct ExampleSwitch: View {
    let on: Bool

    var body: some View {
        Capsule()
            .fill(on ? Color.accentColor : Color.secondary.opacity(0.35))
            .frame(width: 30, height: 18)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                    .padding(2)
            }
    }
}
