import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

struct SetupWindowContent {
    struct Device: Identifiable {
        let id: String
        let name: String
        let transport: String
        let paired: Bool
    }

    /// A reason to pause the ordinary journey. Selecting a device only chooses a
    /// destination. The next action still needs a separate, explicit press.
    enum Pause: Equatable {
        case choose, unavailable, pairing, interrupted, requesting, checkDevice, checkMac, paused, videoOff
    }

    var progress: SetupProgress
    var deviceName: String?
    var devices: [Device] = []
    var pause: Pause?
    var permission: PermissionGuideKind?
    var guideState: PermissionGuideState = .waiting
    var requested = false
    var connectionFailed = false
    var controlGranted = false
    var appIcon: NSImage?
    var receiverAppURL = AppStore.webURL ?? AppStore.projectURL
    var frozenPhase: Double?
    var liveMode: DisplayPreviewMode?
    var canStop = false
    var onSelect: (String) -> Void = { _ in }
    var onChangeDevice: () -> Void = {}
    var onPair: () -> Void = {}
    var onContinuePermission: (PermissionGuideKind) -> Void = { _ in }
    var onConnect: (_ extend: Bool) -> Void = { _ in }
    var onStop: () -> Void = {}
    var onDone: () -> Void = {}

    var guide: PermissionGuideKind? {
        if let permission { return permission }
        if pause == nil, progress.current == .shareScreen { return .screenRecording }
        return nil
    }
}

struct SetupWindowView: View {
    let content: SetupWindowContent
    @State var mode = DisplayPreviewMode.mirror

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let guide = content.guide {
                        PermissionGuideBody(kind: guide, state: content.guideState, appIcon: content.appIcon,
                                            frozenPhase: content.frozenPhase)
                        PermissionGuideStatus(kind: guide, state: content.guideState,
                                              requested: content.requested)
                    } else if let pause = content.pause {
                        interrupted(pause)
                    } else {
                        step
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 36)
                .padding(.vertical, 30)
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            HStack(spacing: 12) {
                if content.guide == nil, content.pause != .choose, !content.devices.isEmpty,
                   content.devices.count > 1 || content.pause == .unavailable {
                    Button("Choose Another Device", action: content.onChangeDevice)
                        .buttonStyle(.borderless)
                }
                Spacer()
                actions
            }
            .controlSize(.large)
            .padding(.horizontal, 24)
            .frame(minHeight: 70)
        }
        .frame(width: 548, height: 488)
    }

    @ViewBuilder private var step: some View {
        switch content.progress.current {
        case .otherDevice:
            welcome
        case .pair:
            message("Pair with \(name)?", "Keep both apps open. You’ll compare a code on both screens, then confirm your identity on this Mac.")
            DisplayIllustration(mode: .mirror)
                .frame(maxWidth: 340)
                .frame(maxWidth: .infinity)
            Text("Pairing lets the devices recognize each other. Control requires separate permission.")
                .foregroundStyle(.secondary)
        case .connect:
            if content.connectionFailed {
                message("Couldn’t connect to \(name)", "Open MeowDisplay on the other device and check for a request when you try again.")
            } else {
                message("Show this Mac on \(name)", "Try both layouts below. You can switch during a session.")
            }
            DisplayPreview(mode: $mode)
        case .firstPicture:
            message("Starting the display", "Keep MeowDisplay open on \(name) while this Mac sends the first picture.")
            if let liveMode = content.liveMode { illustration(liveMode) }
        case .shareScreen, .control, .remote, nil:
            if content.progress.facts.pictureShown {
                message("Sharing with \(name)", "Open MeowDisplay in the menu bar to switch displays or stop sharing.")
                if let liveMode = content.liveMode { illustration(liveMode) }
                if !content.controlGranted {
                    Text("To use touch or the keyboard, choose Request Control on the other device.")
                        .foregroundStyle(.secondary)
                }
            } else {
                message("Ready to connect", "Open MeowDisplay on your paired device. Choose it in the menu bar when it appears.")
            }
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 24) {
            message("Give your Mac another screen", "Open MeowDisplay on your iPhone or iPad. Use the same Wi-Fi or plug in a USB cable.")
            illustration(.extend)
            HStack(spacing: 18) {
                QRCodeView(url: content.receiverAppURL)
                    .frame(width: 94, height: 94)
                    .padding(10)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
                VStack(alignment: .leading, spacing: 7) {
                    Text("Get the app").font(.headline)
                    Text("Scan with your iPhone or iPad camera.")
                        .foregroundStyle(.secondary)
                    Link("Open in the App Store", destination: content.receiverAppURL)
                }
            }
        }
    }

    private var name: String { content.deviceName ?? String(localized: "your device") }

    private func illustration(_ layout: DisplayPreviewMode) -> some View {
        DisplayIllustration(mode: layout).frame(maxWidth: 316).frame(maxWidth: .infinity)
    }

    @ViewBuilder private func interrupted(_ pause: SetupWindowContent.Pause) -> some View {
        switch pause {
        case .choose:
            message("Choose a display", "Select the device you have with you.")
            VStack(spacing: 0) {
                ForEach(content.devices) { device in
                    Divider()
                    Button { content.onSelect(device.id) } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: device.name).font(.headline)
                                Text(verbatim: device.transport).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(device.paired ? "Paired" : "Nearby").foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").accessibilityHidden(true)
                        }
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        case .unavailable:
            message("Looking for your device", "Open MeowDisplay on your iPhone or iPad. Check that both devices are on the same Wi-Fi or connect a USB cable.")
            Text("If it still doesn’t appear, check Local Network for MeowDisplay in Privacy & Security on both devices.")
                .foregroundStyle(.secondary)
            Link("Get MeowDisplay in the App Store", destination: content.receiverAppURL)
        case .pairing:
            message("Compare the codes", "Check the pairing request on both devices. Cancel if you didn’t start pairing or the codes differ.")
        case .interrupted:
            message("Setup stopped", "Keep both apps open and try again. If you’re asked to pair, compare the new code.")
        case .requesting:
            message("Contacting \(name)", "Keep MeowDisplay open on the other device.")
        case .checkDevice:
            message("Check \(name)", "Review the connection request there to start sharing.")
        case .checkMac:
            message("Review the request on this Mac", "Check which device is asking before you share your screen.")
        case .videoOff:
            message("Video is off", "Turn video on to see the picture, or keep using your device as a trackpad.")
        case .paused:
            message("Sharing is paused", "Resume from MeowDisplay in the menu bar.")
        }
    }

    @ViewBuilder private var actions: some View {
        if let guide = content.guide {
            PermissionGuideAction(state: content.guideState, requested: content.requested,
                                  onContinue: { content.onContinuePermission(guide) })
        } else if content.canStop {
            Button("Disconnect", role: .destructive, action: content.onStop)
            if content.progress.facts.pictureShown { done }
        } else if content.pause == .interrupted {
            Button("Try Again", action: content.onChangeDevice).buttonStyle(.borderedProminent)
        } else if content.pause == nil {
            switch content.progress.current {
            case .pair:
                Button("Pair", action: content.onPair).buttonStyle(.borderedProminent)
            case .connect:
                Button(content.connectionFailed ? "Try Again" : "Connect") { content.onConnect(mode == .extend) }.buttonStyle(.borderedProminent)
            case .control, .remote, nil: done
            default: EmptyView()
            }
        }
    }

    private var done: some View {
        Button("Done", action: content.onDone).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
    }

    private func message(_ title: LocalizedStringKey, _ body: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text(body).font(.body).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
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
