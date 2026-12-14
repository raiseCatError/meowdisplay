import SwiftUI

/// The menu bar's content: a SMALL quick-status/quick-actions surface, never
/// the main Settings UI. Reads the exact same canonical projection Overview
/// and Devices → Active Display do, so it can never disagree with them.
struct MenuBarQuickView: View {
    @ObservedObject var controller: SenderController
    @AppStorage(DesignExperience.defaultsKey) private var designExperience = DesignExperience.classic.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "MeowDisplay")
                .font(.headline)

            if designExperience == DesignExperience.unified.rawValue {
                let ready = SetupWindowModel.progress(controller: controller, permissions: .shared).isComplete
                Button(ready ? "Set Up a Display…" : "Finish Setup…") { SetupWindow.show() }
            }

            if controller.activeDisplayEntries.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("No active display")
                    Text("Idle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(controller.activeDisplayEntries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.name).font(.subheadline.bold())
                        Text(headline(for: entry))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Text("Video").foregroundStyle(.secondary)
                            Spacer()
                            Text(entry.videoActive ? "On" : "Off")
                        }
                        .font(.caption)
                        HStack {
                            Text("Input").foregroundStyle(.secondary)
                            Spacer()
                            Text(entry.allowInput ? "On" : "Off")
                        }
                        .font(.caption)
                        if let session = controller.session(for: entry.id) {
                            if designExperience == DesignExperience.unified.rawValue, session.invitationAdmitted,
                               !session.failed, controller.videoEnabled {
                                Menu("Display Mode") {
                                    Button("Mirror") { controller.requestMode(.mirror, for: session) }
                                    Button("Extend") { controller.requestMode(.extend, for: session) }
                                    Button("Use Mac Default") { controller.followDefaultMode(for: session) }
                                }
                            }
                            HStack(spacing: 8) {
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
                        }
                    }
                    Divider()
                }
            }

            DisplayRoleMenuToggle(controller: controller)

            Button("Open Settings…") { MacSettingsWindow.show() }
                .controlSize(.small)

            Divider()

            Button("Quit") { NSApp.terminate(nil) }
                .controlSize(.small)
        }
        .padding(12)
        .frame(width: 280)
    }

    private func headline(for entry: SenderController.ActiveDisplayEntry) -> String {
        CanonicalRuntimeStatus.entryStatusText(mode: entry.mode, routeLabel: entry.routeLabel, phase: entry.phase)
    }
}
