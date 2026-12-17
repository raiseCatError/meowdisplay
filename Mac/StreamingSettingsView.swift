import SwiftUI

/// Streaming answers: HOW SHOULD MEOW TRANSMIT THE DISPLAY/AUDIO? Video
/// bitrate configuration lives here (see the ownership rule in the settings
/// taxonomy — Displays owns geometry, Streaming owns transmission).
struct StreamingSettingsView: View {
    @ObservedObject var controller: SenderController

    var body: some View {
        Form {
            Section("Video") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Video Streaming", isOn: Binding(
                        get: { controller.videoEnabled },
                        set: { controller.requestVideoEnabled($0, preserveCaptureMode: true) }))
                    Text("Stop screen capture and streaming while keeping connected-device controls active.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Streaming Mode", selection: $controller.streamingMode) {
                        ForEach(StreamingMode.allCases) { m in
                            Text(m.label).tag(m)
                        }
                    }
                    // No .onChange(of:) here, unlike the other pickers below:
                    // `streamingMode`'s own didSet (OpenSidecarMacApp.swift)
                    // already calls restartAll() exactly once. Adding one
                    // here too used to fire restartAll() twice per switch —
                    // tearing every session down, rebuilding it, and tearing
                    // that rebuild down again — which caused the mode-switch
                    // hardware regressions (stuck "Reconnecting", transient
                    // duplicate device rows, codec desync).
                    Text(controller.streamingMode.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if controller.streamingMode == .automatic {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Adaptive Automatic (Beta)", isOn: $controller.adaptiveAutomaticBeta)
                        Text("Adjusts frame rate, bitrate and resolution for each device from what its stream measures, never above Automatic's usual quality. Off: Automatic uses its fixed settings. Changing it restarts the streams. Not yet tuned on real hardware.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if controller.streamingMode == .custom {
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("Streaming Profile", selection: $controller.streamingProfile) {
                            ForEach(StreamingProfile.allCases) { p in
                                Text(p.label).tag(p)
                            }
                        }
                        .onChange(of: controller.streamingProfile) { controller.restartForStreamingSettingChange() }
                        Text(controller.streamingProfile.explanation)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("Streaming Priority", selection: $controller.streamingPriority) {
                            ForEach(StreamingPriority.pickerOrder) { p in
                                Text(p.label).tag(p)
                            }
                        }
                        .onChange(of: controller.streamingPriority) { controller.restartForStreamingSettingChange() }
                        Text(controller.streamingPriority.explanation)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("Codec", selection: $controller.codecPreference) {
                            ForEach(CodecPreference.allCases) { c in
                                Text(c.label).tag(c)
                            }
                        }
                        .onChange(of: controller.codecPreference) { controller.restartForStreamingSettingChange() }
                        Text(controller.codecPreference.explanation)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if controller.streamingProfile == .custom {
                        VStack(alignment: .leading, spacing: 4) {
                            Picker("Frame Rate", selection: $controller.customFrameRate) {
                                ForEach(CustomFrameRateSelection.allCases) { r in
                                    Text(r.label).tag(r)
                                }
                            }
                            .onChange(of: controller.customFrameRate) { controller.restartForStreamingSettingChange() }
                            Text("Clamped to the connected device's actual maximum refresh rate. "
                                + "Auto uses the same ceiling as Performance.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("Quality", selection: $controller.quality) {
                            ForEach(StreamQuality.allCases, id: \.self) { q in
                                Text(q.label).tag(q)
                            }
                        }
                        .onChange(of: controller.quality) { controller.restartForStreamingSettingChange() }
                        Text(controller.quality.explanation)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("Video Bitrate", value: "\(controller.quality.bitrate / 1_000_000) Mbps")
                }
            }

            Section("Audio") {
                let anyAudioActive = controller.activeDisplayEntries.contains { $0.audioActive }
                LabeledContent("Audio Streaming", value: anyAudioActive ? String(localized: "Streaming") : String(localized: "Off"))
                Text("Audio streaming is started by the connected device — there is no Mac-side enable toggle.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ExperimentalStreamingSection(controller: controller)

            if !controller.activeDisplayEntries.isEmpty {
                Section("Current Stream") {
                    ForEach(controller.activeDisplayEntries) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name).font(.subheadline.bold())
                            if entry.videoWidth > 0, entry.videoHeight > 0 {
                                // "Stream", not "Video": in Extend mode this can be
                                // smaller than the desktop's own resolution (Quality
                                // below 100%, or the receiver's decode ceiling) —
                                // the virtual display itself always stays native.
                                LabeledContent("Stream Resolution", value: "\(entry.videoWidth) × \(entry.videoHeight)")
                            }
                            if entry.videoFPS > 0 {
                                LabeledContent("Frame Rate", value: "\(entry.videoFPS) fps")
                            }
                            LabeledContent("Bitrate", value: "\(entry.bitrateBps / 1_000_000) Mbps")
                            LabeledContent("Audio", value: entry.audioActive ? String(localized: "On") : String(localized: "Off"))
                            // Receiver-owned playback timing — see
                            // `ReceiverDeviceDetailView`'s Audio & Sync
                            // section for the same value; shown here too
                            // since Streaming is where the rest of this
                            // device's stream health already lives.
                            if let session = controller.session(for: entry.id), session.receiverPreferencesReported {
                                LabeledContent("A/V Sync",
                                    value: "\(session.receiverAVSyncOffsetMs >= 0 ? "+" : "")\(session.receiverAVSyncOffsetMs) ms")
                            }
                            LabeledContent("Active Connection", value: entry.routeLabel ?? ActiveConnectionStatus.unknown.label)
                            if let session = controller.session(for: entry.id) {
                                AdaptiveStreamUsageRows(monitor: session.sender.adaptive.monitor)
                            }
                            // Pause/Resume here means exactly what the label
                            // says: MacSender.pauseDisplay() stops capture
                            // (video + audio) while the connection stays up
                            // — never a connection-level action, which is
                            // why only this toggle (not Reconnect/Disconnect)
                            // belongs on the Streaming page.
                            if let session = controller.session(for: entry.id), session.canPauseOrResume {
                                Button(session.isPaused ? "Resume" : "Pause") {
                                    if session.isPaused {
                                        session.sender.resumeDisplay()
                                    } else {
                                        session.sender.pauseDisplay()
                                    }
                                }
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Sender behaviours that are not yet standard (`ExperimentalStreamingSettings`).
/// Each is off by default and applies to running streams without a restart.
private struct ExperimentalStreamingSection: View {
    @ObservedObject var controller: SenderController

    var body: some View {
        Section("Experimental") {
            Text("Off by default. These change how this Mac sends video, may not suit every connection, and may change or go away in a later version.")
                .font(.caption)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Sharpen Still Screens", isOn: $controller.experimentalStreaming.stillScreenRefinement)
                Text("When the screen stops changing, sends the same picture again so text and fine detail get sharper. Uses a little more data after each pause, and a change that starts during a resend can arrive a few milliseconds later. Not used on slow connections or while saving data.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Keep Remote Connections Ready", isOn: $controller.experimentalStreaming.remoteKeepWarm)
                Text("On a Built-In Tailscale connection, sends a tiny message up to a few times a second while the screen is still, so the next change arrives in a fraction of a second instead of one to two seconds on a slow path. Uses a little extra data while connected, and wakes this Mac more often while the screen is still. Needs MeowDisplay 2.3 or later on the other device. Not used on the local network or USB.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Button("Restore Standard Behavior") { controller.restoreStandardStreamingBehavior() }
                    .disabled(controller.experimentalStreaming.isStandard)
                Text("Turns every experiment off.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Per-device video data sent and, when active, the adaptive or data-saving
/// operating point (#123). Refreshes every 2 s.
private struct AdaptiveStreamUsageRows: View {
    let monitor: AdaptiveStreamingMonitor

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let snapshot = monitor.snapshot()
            VStack(alignment: .leading, spacing: 2) {
                LabeledContent("Video Data Sent", value: AdaptiveUsageText.payload(snapshot))
                Text("App video payload only, not what a carrier bills.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let plan = AdaptiveUsageText.plan(snapshot) {
                    LabeledContent("Operating Point", value: plan)
                }
            }
        }
    }
}
