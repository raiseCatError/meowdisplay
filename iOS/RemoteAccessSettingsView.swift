import SwiftUI

/// iPhone-side Remote Access: lets this device request a connection from an
/// already-paired Mac through a reachable private-network address (a
/// Tailscale IP, a MagicDNS name, or any other routable hostname), for when
/// the Mac isn't visible on the local network. The saved address is only a
/// routing hint the Mac's authenticated remote connect-request listener is
/// dialed with — pinned mutual TLS (`TrustStore`/`TLSConfigurator`) remains
/// the sole authority over whether either side trusts the other; nothing
/// here can change that. Mirrors `Mac/RemoteAccessSettingsView.swift`'s
/// editor, but keyed on a *paired Mac's* peerID and defaulting to
/// `WireCrypto.remoteRequestPort` rather than the media `tlsPort`.
///
/// What to set up comes first (Before You Start), open until an address is
/// saved. Nothing on this page checks a network: it reads only what this
/// device already stores.
struct RemoteAccessSettingsView: View {
    @AppStorage(DesignExperience.defaultsKey) private var design = DesignExperience.classic.rawValue
    @ObservedObject var receiver: StreamReceiver
    /// Preselects a paired Mac in the editor (e.g. from a Home remote row's menu).
    var initialPeerID: String?

    @State private var showsManualAddress = false
    @State private var showsPrerequisites: Bool
    @Environment(\.settingsHighlight) private var highlight

    init(receiver: StreamReceiver, initialPeerID: String? = nil) {
        self.receiver = receiver
        self.initialPeerID = initialPeerID
        _showsManualAddress = State(initialValue: initialPeerID != nil)
        _showsPrerequisites = State(initialValue: Self.currentSetup().showsPrerequisitesExpanded)
    }

    private static func currentSetup() -> RemoteAccessSetup {
        RemoteAccessSetup(pairedPeerIDs: TrustStore.receiverRole.pinnedPeers().map(\.peerID),
                          savedAddressPeerIDs: Set(RemoteEndpointStore.allPeerIDs(role: .receiverRole))) { peerID in
            AutomaticRemoteRoutes.receiverEndpoint(forPeerID: peerID, pin: TrustStore.receiverRole.cachedPin(for: peerID))?
                .requiresBuiltIn == true
        }
    }

    var body: some View {
        if design == DesignExperience.unified.rawValue {
            SettingsForm {
                if let tailnet = TailnetRoute.current {
                    Section { JourneyRemoteSection(tailnet: tailnet) }
                    if TrustStore.receiverRole.pinnedPeers().isEmpty {
                        Text("Pair with your Mac nearby first. Use the same Wi-Fi or a USB cable.")
                    } else {
                        PairedMacReadinessSection(tailnet: tailnet, concise: true)
                    }
                } else {
                    Section { JourneyRemote(phase: .unavailable, enabled: .constant(false)) }
                }
                Section {
                    AutomaticRemoteAccessToggle(role: .receiverRole, peers: .macs, concise: true)
                        .settingsAnchor("shareTailscaleAddresses")
                }
            }
            .navigationTitle("Remote Access")
        } else {
            classic
        }
    }

    private var classic: some View {
        SettingsForm {
            if let tailnet = TailnetRoute.current {
                Section("Built-In Tailscale") {
                    IntegratedTailscaleSection(tailnet: tailnet)
                }
                PairedMacReadinessSection(tailnet: tailnet)
            }
            Section {
                DisclosureGroup(isExpanded: $showsPrerequisites) {
                    if TailnetRoute.current != nil {
                        // This build has Built-In Tailscale: no other app is needed on this device.
                        prerequisite("network", "Turn on Built-In Tailscale here and on your Mac, or use the Tailscale app. Sign in on both devices to the same tailnet, or one allowed to reach the other.")
                        prerequisite("power", "Keep Tailscale on, on both devices.")
                    } else {
                        prerequisite("network", "Install Tailscale on your Mac and on this \(deviceKind), and sign in on both. They need to be on the same tailnet, or allowed to reach each other.")
                        prerequisite("power", "Turn on Tailscale on both devices.")
                    }
                    prerequisite("laptopcomputer", "Keep your Mac awake and logged in, with MeowDisplay open.")
                    prerequisite("lock", "Pair this \(deviceKind) with the Mac first: on the same Wi-Fi, with a USB cable, or with Pair over Remote.")
                    if TailnetRoute.current != nil {
                        Link(destination: TailscaleLinks.appStore) {
                            Label("Or Get the Tailscale App", systemImage: "arrow.down.app")
                        }
                    } else {
                        Link(destination: TailscaleLinks.appStore) {
                            Label("Get Tailscale on the App Store", systemImage: "arrow.down.app")
                        }
                        Link(destination: TailscaleLinks.vpnOnDemand) {
                            Label("Keep Tailscale On with VPN On Demand", systemImage: "arrow.up.forward.app")
                        }
                    }
                } label: {
                    Text("Before You Start")
                }
                .settingsAnchor("remoteAccessPrerequisites")
            } footer: {
                if TailnetRoute.current != nil {
                    Text("For automatic setup, sign in to Built-In Tailscale on both paired devices and keep address sharing on. You can then connect from Home without entering an address.")
                } else {
                    Text("Once both devices are on Tailscale, save your paired Mac’s address under Manual Address.")
                }
            }

            Section {
                DisclosureGroup("Manual Address", isExpanded: $showsManualAddress) {
                    RemoteEndpointEditorView(receiver: receiver, initialPeerID: initialPeerID)
                }
            } header: {
                Text("Advanced")
            } footer: {
                Text("Your Mac's Tailscale address or MagicDNS name. On the Mac, Settings → Remote Access → Check Tailscale shows both.")
            }

            Section {
                AutomaticRemoteAccessToggle(role: .receiverRole, peers: .macs)
                    .settingsAnchor("shareTailscaleAddresses")
                if TailnetRoute.current != nil {
                    Text("Connect checks your paired Mac’s identity before using its built-in route. A saved address is a fallback when that route is unavailable.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Automatic")
            }


            Section {
                Text("To pair a Mac that isn't on this Wi-Fi, first choose Settings → Devices → Open Pair over Remote on the Mac. Then, on Home, choose Remote Access → Pair over Remote and enter the Mac's address.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .settingsAnchor("pairOverRemote")
            } header: {
                Text("Pair over Remote")
            }

            Section {
                NavigationLink {
                    RemoteAccessHelpView()
                } label: {
                    Label("If Remote Access Doesn't Connect", systemImage: "questionmark.circle")
                }
                .settingsAnchor("remoteAccessHelp")
            }
        }
        .navigationTitle(MobileSettingsCategory.remoteAccess.title)
        // A search result for Before You Start opens it, even after setup closed it.
        .onAppear { if highlight == "remoteAccessPrerequisites" { showsPrerequisites = true } }
        .onChange(of: highlight) { id in if id == "remoteAccessPrerequisites" { showsPrerequisites = true } }
    }

    /// One requirement: a decorative symbol and a sentence, read as one element.
    private func prerequisite(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .center)
                .accessibilityHidden(true)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

struct RemoteEndpointEditorView: View {
    @ObservedObject var receiver: StreamReceiver
    var initialPeerID: String?

    @State private var peerID = ""
    @State private var host = ""
    @State private var errorMessage: String?
    @State private var savedConfirmation = false
    /// Bumped when the saved address changes, so the (non-observable) store is re-read.
    @State private var storeRevision = 0

    private var pairedMacs: [(peerID: String, displayName: String)] {
        TrustStore.shared.pinnedPeers()
    }

    private var savedHost: String? {
        _ = storeRevision
        guard !peerID.isEmpty else { return nil }
        return RemoteEndpointStore.endpoint(forPeerID: peerID, role: .receiverRole)?.host
    }

    /// What the selected Mac shared about itself during an earlier connection, while its pin still
    /// matches and the report is fresh. Offered only, never saved or used by itself
    /// (`RemoteAddressSuggestion`).
    private var sharedEntry: AutomaticRemoteEndpointStore.Entry? {
        _ = storeRevision
        guard !peerID.isEmpty, AutomaticRemoteAccessPreference.isEnabled(.receiverRole) else { return nil }
        return AutomaticRemoteEndpointStore(role: .receiverRole)
            .entry(forPeerID: peerID, currentPin: TrustStore.receiverRole.pin(peerID: peerID))
    }

    private func sharedCandidates(_ entry: AutomaticRemoteEndpointStore.Entry) -> [RemoteAddressCandidate] {
        RemoteAddressSuggestion.candidates(sharedNames: entry.names, sharedIPs: entry.ips,
                                           nodeIPs: entry.node ?? [], saved: savedHost)
    }

    var body: some View {
        if pairedMacs.isEmpty {
            Text("Pair with a Mac first — Remote Access uses the same secure pairing as local connections.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .settingsAnchor("remoteAddress")
        } else {
            Picker("Paired Mac", selection: $peerID) {
                Text("Select…").tag("")
                ForEach(pairedMacs, id: \.peerID) { peer in
                    Text(peer.displayName).tag(peer.peerID)
                }
            }
            .settingsAnchor("remoteAddress")
            .onChange(of: peerID) { newValue in loadSavedEndpoint(for: newValue) }
            .onAppear {
                if peerID.isEmpty, let initialPeerID,
                   pairedMacs.contains(where: { $0.peerID == initialPeerID }) {
                    peerID = initialPeerID
                }
            }

            if !peerID.isEmpty {
                if let entry = sharedEntry {
                    let candidates = sharedCandidates(entry)
                    if !candidates.isEmpty {
                        Text("Shared by Your Mac")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(candidates) { candidate in
                            sharedAddressRow(candidate)
                        }
                        Text("Last shared \(entry.updatedAt, format: .relative(presentation: .named)). An address only finds your Mac; whether it answers shows when you connect.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                // No port: this device always knocks on the Mac's connect-request port
                // (WireCrypto.remoteRequestPort); a field here changed nothing.
                TextField("Address", text: $host, prompt: Text("Tailscale address or MagicDNS name"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.done)
                    .onSubmit { save() }
                    .onChange(of: host) { _ in errorMessage = nil; savedConfirmation = false }
                    .onChange(of: errorMessage) { message in
                        if let message { UIAccessibility.post(notification: .announcement, argument: message) }
                    }
                    .onChange(of: savedConfirmation) { saved in
                        if saved { UIAccessibility.post(notification: .announcement, argument: String(localized: "Saved")) }
                    }

                if let errorMessage {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                        .accessibilityLabel(Text("Error: \(errorMessage)"))
                } else if savedConfirmation {
                    Text("Saved").font(.caption).foregroundStyle(.secondary)
                }

                // One button per row: in a Form, every button in a row fires on a tap, so a
                // Save beside Remove Address also removed the address it had just saved.
                Button("Save") { save() }
                    .disabled(peerID.isEmpty)
                Button("Remove Address", role: .destructive) { remove() }
                    .disabled(savedHost == nil)
            }
        }
    }

    /// One shared address: where it comes from, and a tap that fills it in (never saves it).
    @ViewBuilder
    private func sharedAddressRow(_ candidate: RemoteAddressCandidate) -> some View {
        let label = HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: candidate.host).textSelection(.enabled)
                Text(candidate.source.label).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if candidate.isSaved {
                Text("Saved").font(.caption).foregroundStyle(.secondary)
            } else if host.caseInsensitiveCompare(candidate.host) == .orderedSame {
                Text("Not Saved").font(.caption).foregroundStyle(.secondary)
            }
        }
        if candidate.isSaved {
            label.accessibilityElement(children: .combine)
        } else {
            Button {
                host = candidate.host
                errorMessage = nil
                savedConfirmation = false
                UIAccessibility.post(notification: .announcement,
                                     argument: String(localized: "Address filled in. Tap Save to use it."))
            } label: {
                label.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text("Fills in the address. Nothing is saved until you tap Save."))
        }
    }

    private func loadSavedEndpoint(for peerID: String) {
        errorMessage = nil
        savedConfirmation = false
        guard let hint = RemoteEndpointStore.endpoint(forPeerID: peerID, role: .receiverRole) else {
            host = ""
            return
        }
        host = hint.host
    }

    private func save() {
        switch RemoteEndpointValidation.validate(host: host, port: String(WireCrypto.remoteRequestPort)) {
        case .success(let value):
            RemoteEndpointStore.setEndpoint(value.host, port: value.port, forPeerID: peerID, role: .receiverRole)
            storeRevision &+= 1
            guard let readBack = RemoteEndpointStore.endpoint(forPeerID: peerID, role: .receiverRole),
                  readBack.host == value.host, readBack.port == value.port else {
                errorMessage = String(localized: "Couldn't save this address. Try again.")
                return
            }
            host = readBack.host
            errorMessage = nil
            savedConfirmation = true
        case .failure(let error):
            savedConfirmation = false
            switch error {
            case .emptyHost: errorMessage = String(localized: "Enter an address.")
            case .invalidHost: errorMessage = String(localized: "That doesn't look like an address. Enter a name such as mac.tailnet-name.ts.net or an address such as 100.101.102.103.")
            case .invalidPort: errorMessage = String(localized: "Enter a port between 1 and 65535.")
            }
        }
    }

    /// Removing a saved Remote endpoint never touches `TrustStore`'s pin —
    /// the Mac remains paired and reachable locally exactly as before (see
    /// `ForgetDeviceAction` on the Mac side for the same distinction).
    private func remove() {
        RemoteEndpointStore.removeEndpoint(forPeerID: peerID, role: .receiverRole)
        storeRevision &+= 1
        host = ""
        errorMessage = nil
        savedConfirmation = false
    }
}

/// What each Remote Access message on Home means and what to do about it: the same words the
/// Mac's row shows (`RemoteAccessProblem`), so the two never disagree.
struct RemoteAccessHelpView: View {
    var body: some View {
        Form {
            Section {
                Text("When Connect over Remote doesn't finish, the Mac's row on Home says what happened and what to check.")
                    .font(.callout)
            }
            Section("Messages") {
                ForEach(RemoteAccessProblem.allCases, id: \.self) { problem in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: problem.summary(deviceKind: deviceKind))
                            .font(.body.weight(.semibold))
                        Text(verbatim: problem.hint(deviceKind: deviceKind))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                }
            }
            Section("Still Not Connecting") {
                Text("Check that Tailscale (Built-In Tailscale, or the Tailscale app) shows both devices as connected. Connecting once on the same Wi-Fi or with a USB cable shows that the pairing works, and lets your Mac share its Tailscale address when sharing is on. A Mac that is asleep can't answer until it wakes.")
                    .font(.callout)
            }
        }
        .navigationTitle("If Remote Access Doesn't Connect")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Whether each paired Mac is reachable over Built-In Tailscale now, and if not, what was found.
private struct PairedMacReadinessSection: View {
    @ObservedObject var tailnet: IntegratedTailnet
    var concise = false
    @AppStorage(AutomaticRemoteAccessPreference.key(.receiverRole)) private var sharingEnabled = true
    @State private var refresh = 0

    var body: some View {
        let macs = TrustStore.receiverRole.pinnedPeers()
        if sharingEnabled, case .running = tailnet.phase, !macs.isEmpty {
            Section {
                ForEach(macs, id: \.peerID) { mac in
                    row(name: mac.displayName, peerID: mac.peerID)
                }
            } header: {
                Text("Your Macs")
            }
            .id(refresh)
            .onReceive(NotificationCenter.default.publisher(for: PairedNodeVerifier.didVerify).receive(on: RunLoop.main)) { _ in
                refresh += 1
            }
        }
    }

    private func row(name: String, peerID: String) -> some View {
        let ready = AutomaticRemoteRoutes.receiverEndpoint(forPeerID: peerID, pin: TrustStore.receiverRole.cachedPin(for: peerID))?
            .requiresBuiltIn == true
        let (symbol, status, color): (String, LocalizedStringKey, Color) = {
            if ready { return ("checkmark.circle.fill", "Ready", .green) }
            switch PairedNodeVerifier.finding(forPeerID: peerID) {
            case .checking?, nil: return ("ellipsis.circle", "Looking for this Mac…", .secondary)
            case .notAnswering?: return ("exclamationmark.circle", "Found, but MeowDisplay isn't answering. Open it on the Mac and turn on Remote Access.", .orange)
            case .notFound? where concise: return ("questionmark.circle", "Sign in to Built-In Tailscale on your Mac with the same account.", .secondary)
            case .notFound?: return ("questionmark.circle", "Not on your tailnet. Turn on Built-In Tailscale on the Mac and sign in to the same tailnet.", .secondary)
            }
        }()
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
