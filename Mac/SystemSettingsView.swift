import SwiftUI
import Sparkle

/// The macOS application itself — permissions, app behavior, updates.
struct SystemSettingsView: View {
    @ObservedObject var controller: SenderController
    @AppStorage(DesignExperience.defaultsKey) private var designExperience = DesignExperience.classic.rawValue
    @ObservedObject var permissions: PermissionMonitor
    let updater: SPUStandardUpdaterController?

    // Cat Mode (hidden easter egg — nine taps on the About/version row
    // below). Local-only presentation state: never synced, never on the
    // wire. `catModeTapCount` intentionally isn't persisted — a relaunch
    // mid-tapping just resets the count.
    @AppStorage(CatMode.unlockedDefaultsKey) private var catModeUnlocked = false
    @AppStorage(PairedMacUserName.showKey) private var showUserName = true
    @AppStorage(CatMode.enabledDefaultsKey) private var catModeEnabledStorage = false
    @AppStorage(CatMode.tapCountDefaultsKey) private var catModeTapCount = 0
    @State private var showCatModeUnlockedAlert = false

    private var catModeEnabled: Bool {
        CatMode.resolveEnabled(requestedEnabled: catModeEnabledStorage, unlocked: catModeUnlocked)
    }

    private var catModeToggleBinding: Binding<Bool> {
        Binding(
            get: { catModeEnabled },
            set: { catModeEnabledStorage = CatMode.resolveEnabled(requestedEnabled: $0, unlocked: catModeUnlocked) }
        )
    }

    private func registerCatModeTap() {
        let result = CatMode.registerTap(tapCount: catModeTapCount, alreadyUnlocked: catModeUnlocked)
        catModeTapCount = result.tapCount
        if result.justUnlocked {
            catModeUnlocked = true
            showCatModeUnlockedAlert = true
        }
    }

    var body: some View {
        Form {
            Section("Permissions") {
                permissionRow(
                    "Screen Recording",
                    granted: permissions.screenRecording,
                    help: "Required to capture the display.",
                    kind: .screenRecording,
                    request: { permissions.requestScreenRecording() }
                )
                permissionRow(
                    "Accessibility",
                    granted: permissions.accessibility,
                    help: "Required for touch input from the device.",
                    kind: .accessibility,
                    request: { permissions.requestAccessibility() }
                )
                if designExperience != DesignExperience.unified.rawValue {
                    localNetworkRow
                } else if #available(macOS 15, *) {
                    localNetworkRow
                }
                WakeForNetworkAccessRow()
            }

            Section {
                Toggle("Auto-Reconnect", isOn: $controller.autoReconnectEnabled)
                Text("Automatically connect and reconnect to paired devices when available.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Connection")
            } footer: {
                Text("Turning this off only stops automatic connecting — Connect, Reconnect, and Wake & Connect still work, and an active session stays connected.")
            }

            PrivacyShieldSettingsSection()
            StageManagerSettingsSection()

            Section("App Behavior") {
                Picker("Show app in", selection: $controller.presentation) {
                    ForEach(AppPresentation.allCases, id: \.self) { p in
                        Text(p.label).tag(p)
                    }
                }

                Picker("Interface", selection: $designExperience) {
                    Text("Classic").tag(DesignExperience.classic.rawValue)
                    Text("New (Preview)").tag(DesignExperience.unified.rawValue)
                }
                .onChange(of: designExperience) { _, design in
                    if design != DesignExperience.unified.rawValue { SetupWindow.close() }
                }
                if designExperience == DesignExperience.unified.rawValue {
                    Button("Show Setup…") { SetupWindow.show() }
                }

                Toggle("Start at Login", isOn: $controller.startAtLoginEnabled)
                if let message = controller.startAtLoginStatusMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                HStack(spacing: 8) {
                    Circle()
                        .fill(controller.keepMacAvailableActive ? Color.green
                              : controller.keepMacAvailableRequested ? Color.orange
                              : Color.secondary.opacity(0.5))
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Toggle("Keep Mac Available", isOn: $controller.keepMacAvailableRequested)
                }
                if controller.keepMacAvailableRequested && !controller.keepMacAvailableActive {
                    Text("macOS didn't allow the sleep-prevention request, so this Mac may still sleep.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Text("Prevent this Mac from automatically sleeping while MEOW is running, so remote devices can connect without Wake-on-LAN.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("The display can still turn off normally. Closing a MacBook's lid without an external display can still put it to sleep — Stay Awake with Lid Closed below covers that case.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ClosedLidAvailabilityRow(controller: controller)
                    .padding(.top, 4)
                DisclosureGroup("Prefer Terminal?") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("caffeinate -i")
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        Text("Press Ctrl-C to stop. Add -t 3600 to stop after an hour. On a Mac connected to power, caffeinate -is also requests system-sleep prevention.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Copy Command") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("caffeinate -i", forType: .string)
                        }
                        .controlSize(.small)
                    }
                }
                .font(.caption)
            } header: {
                Text("Availability")
            }

            SessionDiscoverySection(controller: controller)

            Section("Updates") {
                if let updater {
                    CheckForUpdatesView(updater: updater)
                } else {
                    Text("Updater unavailable").font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Support") {
                Button("Reveal Log Files in Finder") { Log.revealInFinder() }
                    .controlSize(.small)
            }

            StreamDiagnosticsSettingsSection(controller: controller)

            Section {
                // Devices list this Mac with the same ID, so two Macs with one name can be told apart.
                if let spki = TrustStore.shared.ownSPKI() {
                    LabeledContent("This Mac's ID", value: TrustStore.shortID(spki: spki))
                        .help("Shown next to this Mac's name on paired iPhones, iPads and Android devices.")
                }
                Toggle("Show My Name to Paired Devices", isOn: $showUserName)
                    .help(showUserName
                          ? "Paired devices show \(NSFullUserName()) next to this Mac, from their next connection. It's sent only to paired devices over their secure connection, never on the network for discovery."
                          : "Paired devices show only this Mac's name and ID. Each forgets your name the next time it connects.")
                LabeledContent("Version", value: AppVersion.current)
                    // Hidden unlock gesture: nine taps here (a cat's nine
                    // lives) reveals Cat Mode below. No visible affordance
                    // before unlock — this reads like an ordinary,
                    // non-interactive detail row.
                    .contentShape(Rectangle())
                    .onTapGesture { registerCatModeTap() }
                Button {
                    MacWhatsNew.showCurrent()
                } label: {
                    Label("What's New", systemImage: "sparkles")
                }
                Link(destination: ProjectLinks.gitHub) {
                    Label("MeowDisplay on GitHub", systemImage: "link")
                }
                if let support = ProjectLinks.support {
                    Link(destination: support) {
                        Label("Support MeowDisplay", systemImage: "heart")
                    }
                }
                if catModeUnlocked {
                    Toggle(isOn: catModeToggleBinding) {
                        Label("Cat Mode", systemImage: "pawprint.fill")
                    }
                }
            } header: {
                HStack(spacing: 4) {
                    Text("About")
                    if catModeEnabled {
                        Image(systemName: "pawprint.fill")
                            .accessibilityHidden(true)
                    }
                }
            } footer: {
                Text(ProjectLinks.tagline)
            }
        }
        .formStyle(.grouped)
        .alert("Cat Mode unlocked 🐾", isPresented: $showCatModeUnlockedAlert) {
            Button("Nice", role: .cancel) {}
        }
    }

    private var localNetworkRow: some View {
        let preview = designExperience == DesignExperience.unified.rawValue
        let allowed = preview ? LocalNetworkAccess.state == .allowed : !controller.discovered.isEmpty
        return permissionRow(
            "Local Network",
            granted: allowed,
            uncertain: preview ? LocalNetworkAccess.state == .unknown : !allowed,
            help: preview ? "Find nearby devices and connect over Wi-Fi."
                : "Required for Wi-Fi mode. If no device appears in the Devices list, allow MeowDisplay under Privacy & Security → Local Network on this Mac AND on the device — and keep the MeowDisplay app open there.",
            kind: .localNetwork)
    }

    @ViewBuilder
    // `LocalizedStringResource`, not `LocalizedStringKey`: the title is also
    // interpolated into the localized help text below, and only a resource
    // interpolates as localized text (a key would appear as its debug form).
    private func permissionRow(_ title: LocalizedStringResource, granted: Bool, uncertain: Bool = false,
                               help: LocalizedStringKey, kind: PermissionGuideKind,
                               request: (() -> Void)? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: uncertain ? "questionmark.circle.fill"
                            : granted ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(uncertain ? .orange : granted ? .green : .red)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if uncertain || !granted {
                    Text(help)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if designExperience == DesignExperience.unified.rawValue, uncertain || !granted {
                Button("Show Steps…") { SetupWindow.show(permission: kind) }
                    .controlSize(.small)
            } else if uncertain || !granted {
                if let request {
                    Button("Grant…") { request() }
                        .controlSize(.small)
                        .help("Ask macOS for this permission. If the system dialog was already dismissed once, this registers the app under \(title) in System Settings — flip the toggle there.")
                }
                Button("Open Settings") {
                    PermissionMonitor.openPrivacyPane(kind.anchor)
                }
                .controlSize(.small)
            }
        }
    }
}

/// Fast User Switching (`SessionDiscoveryPreferences`): this user's opt-in to
/// being listed as one of several login sessions on this Mac. Only the name
/// typed here is shown to receivers, never the account name; each session
/// keeps its own pairings.
private struct SessionDiscoverySection: View {
    @ObservedObject var controller: SenderController
    @AppStorage(SessionDiscoveryPreferences.enabledKey) private var enabled = false
    @AppStorage(SessionDiscoveryPreferences.labelKey) private var label = ""

    var body: some View {
        Section {
            TextField("Your Session's Name", text: $label, prompt: Text("For example, Alex"))
                .onSubmit { controller.refreshSenderAdvertisement() }
            Toggle("List My Session Separately", isOn: $enabled)
                .disabled(SenderSessionAdvertisement.normalizedLabel(label) == nil)
        } header: {
            Text("Other People on This Mac")
        } footer: {
            Text("When several people are logged in to this Mac at once, devices list this Mac once, with each person's session under it. Each session pairs on its own, and a session that's switched out shows as unavailable.")
        }
        .onChange(of: enabled) { _, _ in controller.refreshSenderAdvertisement() }
        .onDisappear { controller.refreshSenderAdvertisement() }
    }
}
