import SwiftUI

struct JourneyHomeState {
    struct Mac: Identifiable {
        enum Action { case pair, connect, wake, retry, cancel, resume, none }

        let id: String
        let name: String
        let paired: Bool
        let detail: String
        let action: Action
        var issue: String?
    }

    var deviceName: String
    var macs: [Mac] = []
    var pairingInterrupted = false
    var demoAvailable = true
    var remoteAvailable = false
    var sessionKept = false
    var glass = false
    var hasPairedMac: Bool { macs.contains(where: \.paired) }
}

struct JourneyHomeActions {
    var select: (JourneyHomeState.Mac, DisplayPreviewMode) -> Void = { _, _ in }
    var forget: (String) -> Void = { _ in }
    var settings: () -> Void = {}
    var device: () -> Void = {}
    var demo: () -> Void = {}
    var remote: () -> Void = {}
    var help: () -> Void = {}
    var dismissIssue: () -> Void = {}
}

/// One scroll surface in either layout. The two columns join before the list or
/// the preview has to squeeze, including in an iPad split window.
struct JourneyHome: View {
    let state: JourneyHomeState
    var actions = JourneyHomeActions()
    @Binding var mode: DisplayPreviewMode
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 780 && !type.isAccessibilitySize
            let gutter: CGFloat = wide ? 44 : 22
            ScrollView {
                VStack(alignment: .leading, spacing: wide ? 32 : 20) {
                    header
                    if wide {
                        HStack(alignment: .top, spacing: 52) {
                            introduction(wide: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            destinations
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.top, min(140, proxy.size.height * 0.09))
                    } else {
                        introduction(wide: false)
                        destinations
                    }
                }
                .padding(.horizontal, gutter)
                .padding(.top, wide ? 24 : 10)
                .padding(.bottom, 32)
                .frame(maxWidth: wide ? 1040 : 560, alignment: .topLeading)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background((scheme == .dark ? Color(white: 0.065) : Color(white: 0.975)).ignoresSafeArea())
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button(action: actions.device) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "MeowDisplay").font(.headline)
                    Text(verbatim: state.deviceName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .frame(minHeight: 44, alignment: .leading)
                .multilineTextAlignment(.leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows this device’s name and details.")
            Spacer(minLength: 4)
            Button(action: actions.settings) {
                Image(systemName: "gearshape")
                    .font(.title3)
                    .frame(minWidth: 26, minHeight: 30)
                    .contentShape(Circle())
            }
            .buttonBorderShape(.capsule)
            .modifier(JourneyButton(glass: state.glass, prominent: false))
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityLabel("Settings & Help")
        }
    }

    private func introduction(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: wide ? 28 : 16) {
            if !state.sessionKept {
                Text(state.hasPairedMac ? "Choose a display mode" : "Your Mac on this screen")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                DisplayPreview(mode: $mode, compact: state.hasPairedMac && !wide)
                    .disabled(state.macs.contains { $0.action == .cancel })
            } else {
                Text("Your session is still open")
                    .font(.title.bold())
                Text("Resume to see the picture. Disconnect before switching Macs.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var destinations: some View {
        VStack(alignment: .leading, spacing: 16) {
            if state.pairingInterrupted {
                HStack(alignment: .top) {
                    Label("Pairing stopped. Choose Pair to compare a new code.", systemImage: "exclamationmark.circle")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(action: actions.dismissIssue) {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss")
                }
                .font(.callout)
            }
            if state.macs.isEmpty {
                discovery
            } else {
                if state.hasPairedMac { macList(paired: true) }
                if state.macs.contains(where: { !$0.paired }) { macList(paired: false) }
            }
            VStack(alignment: .leading, spacing: 0) {
                link("Can’t find your Mac?", "questionmark.circle", actions.help)
                if state.remoteAvailable && state.hasPairedMac {
                    link("Use away from home", "globe", actions.remote)
                }
                if state.demoAvailable {
                    link("Try the Demo", "play.rectangle", actions.demo)
                        .accessibilityHint("Opens a sample desktop on this device.")
                        .accessibilityIdentifier("exploreDemo")
                }
            }
        }
    }

    private var discovery: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Looking for your Mac", systemImage: "magnifyingglass")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("Open MeowDisplay on your Mac. Use the same Wi-Fi or plug in a USB cable.")
                .fixedSize(horizontal: false, vertical: true)
            Text("With USB, choose this device on your Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
            ShareLink(item: JourneyConnectionHelp.download) {
                Label("Send Mac download link", systemImage: "square.and.arrow.up")
                    .frame(minHeight: 44)
            }
            .buttonStyle(.borderless)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.secondary.opacity(contrast == .increased ? 0.7 : 0.12)))
    }

    private var panel: Color { scheme == .dark ? Color(white: 0.13) : .white }

    private func macList(paired: Bool) -> some View {
        let rows = state.macs.filter { $0.paired == paired }
        return VStack(alignment: .leading, spacing: 10) {
            Text(paired ? "Paired Macs" : "Nearby Macs")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if !paired && !state.hasPairedMac {
                Text("Choose your Mac. You’ll compare a code on both screens.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(rows) { mac in
                    if mac.id != rows.first?.id { Divider() }
                    row(mac)
                }
            }
            .padding(.horizontal, 16)
            .background(panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.secondary.opacity(contrast == .increased ? 0.7 : 0.12)))
        }
    }

    private func row(_ mac: JourneyHomeState.Mac) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    identity(mac).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    buttons(mac)
                }
                VStack(alignment: .leading, spacing: 8) {
                    identity(mac)
                    buttons(mac)
                }
            }
            if let issue = mac.issue {
                Label(issue, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
        .accessibilityElement(children: .contain)
    }

    private func identity(_ mac: JourneyHomeState.Mac) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: mac.name).font(.headline)
            Text(verbatim: mac.detail).font(.subheadline).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func buttons(_ mac: JourneyHomeState.Mac) -> some View {
        HStack(spacing: 4) {
            if let title = mac.action.title {
                Button {
                    actions.select(mac, mode)
                } label: {
                    Text(title).font(.body.weight(.medium)).frame(minHeight: 30)
                }
                .modifier(JourneyButton(glass: state.glass, prominent: mac.action != .cancel))
                .frame(minHeight: 44)
                .accessibilityLabel(Text("\(Text(title)) — \(mac.name)"))
                .accessibilityInputLabels([Text(title)])
            }
            if mac.paired && !state.sessionKept {
                Menu {
                    Button("Forget Mac…", role: .destructive) { actions.forget(mac.id) }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel(Text("More for \(mac.name)"))
            }
        }
    }

    private func link(_ title: LocalizedStringKey, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 24).accessibilityHidden(true)
                Text(title).multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private extension JourneyHomeState.Mac.Action {
    var title: LocalizedStringKey? {
        switch self {
        case .pair: "Pair"
        case .connect: "Connect"
        case .wake: "Wake & Connect"
        case .retry: "Try Again"
        case .cancel: "Cancel"
        case .resume: "Resume"
        case .none: nil
        }
    }
}

private struct JourneyButton: ViewModifier {
    let glass: Bool
    let prominent: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26, macOS 26, *), glass {
            if prominent { content.buttonStyle(.glassProminent) } else { content.buttonStyle(.glass) }
        } else {
            if prominent { content.buttonStyle(.borderedProminent) } else { content.buttonStyle(.bordered) }
        }
    }
}

struct JourneyConnectionHelp: View {
    static let download = URL(string: "https://meowdisplay.app/downloads")!
    var openSettings: () -> Void = {}

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Find your Mac").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                section("Get the Mac app", "On your Mac, visit meowdisplay.app/downloads. Install MeowDisplay and open it from Applications.")
                ShareLink(item: Self.download) { Label("Send Mac download link", systemImage: "square.and.arrow.up") }
                section("Over Wi-Fi", "Join the same Wi-Fi and keep both apps open. In Privacy & Security on each device, check that Local Network is on for MeowDisplay.")
                Button("Open Settings", action: openSettings)
                section("With a cable", "Use a USB cable that carries data. Unlock this device, then choose it in MeowDisplay on your Mac.")
                section("Already paired?", "Wake your Mac and sign in. If someone else is using the Mac, switch back to your account.")
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    private func section(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
