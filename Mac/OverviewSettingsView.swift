import SwiftUI

/// Overview is primarily STATUS — the first thing the user should see, read
/// entirely from `SenderController.activeDisplayEntries`, the same canonical
/// projection Devices → Active Display and the menu bar use.
struct OverviewSettingsView: View {
    @AppStorage(DesignExperience.defaultsKey) private var design = DesignExperience.classic.rawValue
    @ObservedObject var controller: SenderController
    @ObservedObject var permissions: PermissionMonitor
    let onOpenDisplays: () -> Void
    let onOpenDevices: () -> Void
    let onOpenSystem: () -> Void
    let onOpenDisplayRole: () -> Void

    var body: some View {
        Form {
            if design == DesignExperience.unified.rawValue {
                if controller.activeDisplayEntries.isEmpty || !permissions.screenRecording {
                    Section {
                        Button("Set Up a Display…") { SetupWindow.show() }
                    }
                }
            } else if !permissions.screenRecording || !permissions.accessibility {
                Section {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("More Permissions Required").font(.headline)
                            Text("MEOW needs Screen Recording and Accessibility permissions to work fully.")
                                .font(.caption).foregroundStyle(.secondary)
                            Text("Missing: " + [
                                !permissions.screenRecording ? "Screen Recording" : nil,
                                !permissions.accessibility ? "Accessibility" : nil
                            ].compactMap { $0 }.joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Review Permissions", action: onOpenSystem).controlSize(.small)
                    }
                }
            }
            if controller.activeDisplayEntries.isEmpty {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "display")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("No active display")
                                .font(.headline)
                            Text(design == DesignExperience.unified.rawValue ? "Open MeowDisplay on your other device." : "Ready to connect")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                disconnectedSuggestions
            } else {
                if controller.activeDisplayEntries.count > 1 {
                    Section {
                        Button("Disconnect All") { controller.disconnectAll() }
                    }
                }
                ForEach(controller.activeDisplayEntries) { entry in
                    Section(entry.name) {
                        Text(headline(for: entry))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        LabeledContent("Video", value: entry.videoActive ? String(localized: "Streaming") : String(localized: "Off"))
                        LabeledContent("Audio", value: entry.audioActive ? String(localized: "Streaming") : String(localized: "Off"))
                        LabeledContent("Input", value: entry.allowInput ? String(localized: "Enabled") : String(localized: "Disabled"))

                        if entry.videoWidth > 0, entry.videoHeight > 0 {
                            LabeledContent("Resolution", value: "\(entry.videoWidth) × \(entry.videoHeight)")
                        }
                        LabeledContent("Video Bitrate", value: "\(entry.bitrateBps / 1_000_000) Mbps")

                        LabeledContent("Active Connection", value: entry.routeLabel ?? ActiveConnectionStatus.unknown.label)
                        LabeledContent("Status", value: String(localized: "Authenticated"))

                        HStack {
                            if let session = controller.session(for: entry.id) {
                                if session.canPauseOrResume {
                                    Button(session.isPaused ? "Resume" : "Pause") {
                                        if session.isPaused {
                                            session.sender.resumeDisplay()
                                        } else {
                                            session.sender.pauseDisplay()
                                        }
                                    }
                                    .controlSize(.small)
                                }
                                Button("Reconnect") {
                                    if session.failed {
                                        controller.retry(session)
                                    } else {
                                        session.sender.forceReconnect()
                                    }
                                }
                                .controlSize(.small)
                                Button("Disconnect") { controller.disconnect(session) }
                                    .controlSize(.small)
                            }
                            Button("Open Displays…") { onOpenDisplays() }
                                .controlSize(.small)
                            Spacer()
                        }
                    }
                }
            }
            DisplayRoleSection(controller: controller, onOpenSettings: onOpenDisplayRole)
        }
        .formStyle(.grouped)
    }

    /// Disconnected-state "what can I do now?" — priority: reconnectable
    /// known devices, then unrecognized nearby ones, then (nothing shown)
    /// the true empty state already covered above. Deliberately concise —
    /// this is not a second copy of the Devices page, just enough to act
    /// without leaving Overview; Devices remains where full management
    /// (Forget, all known/nearby rows) lives.
    @ViewBuilder
    private var disconnectedSuggestions: some View {
        let reconnectableKnown = controller.knownDeviceEntries.filter { $0.resolvedTarget != nil }
        let unknownNearby = controller.deviceEntries.filter { controller.pairedPeerID(for: $0) == nil }

        if !reconnectableKnown.isEmpty {
            Section("Known Devices") {
                ForEach(reconnectableKnown) { entry in
                    HStack {
                        Text(entry.name)
                        Spacer()
                        if let target = entry.resolvedTarget {
                            Button("Connect") { controller.explicitConnect(to: target) }
                                .controlSize(.small)
                        }
                    }
                }
            }
        }

        if !unknownNearby.isEmpty {
            Section("Nearby") {
                ForEach(unknownNearby) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name)
                            Text(entry.transportLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let target = entry.preferredTarget {
                            if case .wifi(let result) = target, !controller.isPaired(result) {
                                Button("Pair") { controller.pair(result) }
                                    .controlSize(.small)
                            } else {
                                Button("Connect") { controller.explicitConnect(to: target) }
                                    .controlSize(.small)
                            }
                        }
                    }
                }
            }
        }

        if !reconnectableKnown.isEmpty || !unknownNearby.isEmpty {
            Section {
                Button("Open Devices…") { onOpenDevices() }
                    .controlSize(.small)
            }
        }
    }

    private func headline(for entry: SenderController.ActiveDisplayEntry) -> String {
        var text = CanonicalRuntimeStatus.entryStatusText(mode: entry.mode, routeLabel: entry.routeLabel, phase: entry.phase)
        if entry.videoWidth > 0, entry.videoHeight > 0 {
            text += "\n\(entry.videoWidth) × \(entry.videoHeight)"
        }
        return text
    }
}
