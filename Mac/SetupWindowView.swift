import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// What the Mac's Setup window shows: a pure description, so every state can be rendered and tested
/// without a live controller. `SetupProgress` decides the step; nothing here marks a step done.
struct SetupWindowContent {
    var progress: SetupProgress
    /// The iPhone or iPad this setup is about, once one is known (nearby or paired).
    var deviceName: String?
    var deviceKind: DeviceLinkKind = .iPad
    var screenRecording: PermissionGuideState = .waiting
    /// The system request for Screen Recording has been shown (in this launch or an earlier one).
    var screenRecordingRequested = false
    var appIcon: NSImage?
    /// Where the iPhone and iPad app is (the QR code and the link).
    var receiverAppURL: URL = AppStore.webURL ?? URL(string: "https://apps.apple.com/app/id6817552864")!
    var frozenPhase: Double?

    var onPair: () -> Void = {}
    var onContinuePermission: (PermissionGuideKind) -> Void = { _ in }
    var onReopen: () -> Void = {}
    var onConnect: (_ extend: Bool) -> Void = { _ in }
    var onDone: () -> Void = {}

    var linkState: DeviceLinkState {
        let facts = progress.facts
        if facts.pictureShown { return .streaming }
        if facts.connected { return .connecting }
        switch progress.current {
        case .otherDevice: return .looking
        case .pair: return .found
        // First time, the permission is simply the next step; after a picture has been shown,
        // a missing permission means it was turned off: that needs attention.
        case .shareScreen: return facts.hasShownPictureBefore ? .attention : .paired
        case .connect, .firstPicture, nil: return facts.pairedDevices > 0 ? .paired : .found
        default: return .paired
        }
    }
}

/// The Mac's first-run window: one step at a time, the action always in the same place (bottom
/// right), and a quiet indicator of where the setup stands (bottom left). It opens on an explicit
/// first launch and from the menu bar's "Finish setup", never at login.
struct SetupWindowView: View {
    let content: SetupWindowContent
    @State private var extend = true

    private static let required: [SetupStep] = [.otherDevice, .pair, .shareScreen, .connect, .firstPicture]

    var body: some View {
        VStack(spacing: 0) {
            DeviceLinkView(mac: nil, other: content.deviceName, otherKind: content.deviceKind,
                           state: content.linkState, glyphSize: 52, frozenPhase: content.frozenPhase)
                .padding(.top, 28)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)

            step
                .padding(.horizontal, 28)
                .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 16)

            HStack(alignment: .center, spacing: 12) {
                progressIndicator
                Spacer(minLength: 12)
                actions
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(minHeight: 64)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
        .frame(width: 540, height: 500)
    }

    @ViewBuilder
    private var step: some View {
        switch content.progress.current {
        case .otherDevice:
            message(title: "Open MeowDisplay on your iPhone or iPad",
                    body: "Get it from the App Store and keep it open. This Mac finds it on the same Wi\u{2011}Fi or over a USB cable.") {
                HStack(alignment: .center, spacing: 16) {
                    QRCodeView(url: content.receiverAppURL)
                        .frame(width: 104, height: 104)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Scan with the camera on your iPhone or iPad.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Link("Open in the App Store", destination: content.receiverAppURL)
                            .font(.system(size: 12, weight: .medium))
                    }
                }
            }
        case .pair:
            message(title: content.deviceName.map { "Pair with \($0)" } ?? "Pair with your iPhone or iPad",
                    body: "Both screens show the same code. If they match, confirm on each device. You do this once.") {
                MatchingCodeExample(otherKind: content.deviceKind)
            }
        case .shareScreen:
            PermissionGuideBody(kind: .screenRecording, state: content.screenRecording, appIcon: content.appIcon,
                                frozenPhase: content.frozenPhase)
        case .connect:
            message(title: content.deviceName.map { "Show this Mac on \($0)" } ?? "Show this Mac on your device",
                    body: "You can switch any time from the menu bar.") {
                HStack(spacing: 12) {
                    DisplayModeCard(extend: true, selected: extend) { extend = true }
                    DisplayModeCard(extend: false, selected: !extend) { extend = false }
                }
            }
        case .firstPicture:
            message(title: content.deviceName.map { "Connecting to \($0)" } ?? "Connecting",
                    body: "Your screen appears there in a moment.") { EmptyView() }
        case .control, .remote, nil:
            message(title: "You're set",
                    body: "MeowDisplay waits in the menu bar. Open it there to connect, switch displays or stop sharing.") {
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch content.progress.current {
        case .otherDevice:
            EmptyView()
        case .pair:
            Button("Pair", action: content.onPair)
                .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
        case .shareScreen:
            PermissionGuideStatus(kind: .screenRecording, state: content.screenRecording,
                                  requested: content.screenRecordingRequested)
            PermissionGuideAction(state: content.screenRecording, requested: content.screenRecordingRequested,
                                  onContinue: { content.onContinuePermission(.screenRecording) },
                                  onReopen: content.onReopen)
        case .connect:
            Button("Connect") { content.onConnect(extend) }
                .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
        case .firstPicture:
            ProgressView().controlSize(.small)
        case .control, .remote, nil:
            Button("Done", action: content.onDone)
                .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
        }
    }

    private func message<Action: View>(title: String, body: LocalizedStringKey,
                                        @ViewBuilder extra: () -> Action) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(body)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            extra().padding(.top, 10)
        }
    }

    /// The footer carries the permission's status text, so the step count gives way to it.
    private var showsPermissionStatus: Bool {
        content.progress.current == .shareScreen
            && (content.screenRecordingRequested || content.screenRecording != .waiting)
    }

    /// Where the setup stands, as quietly as a page indicator: a dot per required step and the name
    /// of the current one. Read as one phrase by VoiceOver.
    private var progressIndicator: some View {
        let current = content.progress.current
        let index = current.flatMap { Self.required.firstIndex(of: $0) }
        return HStack(spacing: 10) {
            HStack(spacing: 5) {
                ForEach(Self.required, id: \.self) { step in
                    let status = content.progress.status(of: step)
                    Circle()
                        .fill(status == .done ? Color.accentColor : Color.secondary.opacity(0.25))
                        .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 1.5)
                            .opacity(step == current ? 1 : 0))
                        .frame(width: 7, height: 7)
                }
            }
            if !showsPermissionStatus, let index {
                Text("Step \(index + 1) of \(Self.required.count)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(index.map { Text("Step \($0 + 1) of \(Self.required.count)") } ?? Text("Setup complete"))
    }
}

/// Mirror or Extend, each with a small picture of what it does.
private struct DisplayModeCard: View {
    let extend: Bool
    let selected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    screen(filled: true)
                    screen(filled: extend ? false : true, dashed: extend)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.5)))
                Text(extend ? "Extend" : "Mirror")
                    .font(.system(size: 13, weight: .semibold))
                Text(extend ? "A second display to drag windows to." : "The same screen on both.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.background.secondary))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(selected ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: selected ? 2 : 1))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func screen(filled: Bool, dashed: Bool = false) -> some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(filled ? Color.accentColor.opacity(0.35) : Color.clear)
            .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.7),
                              style: StrokeStyle(lineWidth: 1.2, dash: dashed ? [3, 2] : [])))
            .overlay(alignment: .topLeading) {
                if filled {
                    RoundedRectangle(cornerRadius: 1.5).fill(Color.accentColor.opacity(0.8))
                        .frame(width: 14, height: 9).padding(5)
                }
            }
            .frame(width: 58, height: 38)
    }
}

/// Two screens showing the same code, to show what "the codes match" means. The digits are
/// placeholders: the real code appears only in the pairing prompt.
private struct MatchingCodeExample: View {
    let otherKind: DeviceLinkKind

    var body: some View {
        HStack(spacing: 14) {
            card(symbol: DeviceLinkKind.mac.symbol)
            Image(systemName: "equal")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
            card(symbol: otherKind.symbol)
            Text("Example")
                .font(.system(size: 10, weight: .semibold))
                .textCase(.uppercase)
                .foregroundStyle(.secondary)
                .padding(.leading, 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Example: the same code on this Mac and on your device."))
    }

    private func card(symbol: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .light))
                .foregroundStyle(.secondary)
            Text(verbatim: "••• •••")
                .font(.system(size: 17, weight: .semibold, design: .monospaced))
                .foregroundStyle(.primary)
        }
        .frame(width: 112, height: 70)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.background.secondary))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
    }
}

/// A QR code for a public link (the App Store page), drawn crisp at any size.
private struct QRCodeView: View {
    let url: URL

    var body: some View {
        if let image = Self.image(for: url) {
            Image(nsImage: image).interpolation(.none).resizable()
                .accessibilityLabel(Text("QR code for MeowDisplay in the App Store"))
        } else {
            Image(systemName: "qrcode").resizable().foregroundStyle(.secondary)
        }
    }

    private static func image(for url: URL) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
