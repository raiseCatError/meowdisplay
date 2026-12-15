import AppKit

/// Restart MeowDisplay. Asks first when it would interrupt a session, ends this Mac's sessions with
/// a goodbye (as Disconnect does), then quits through the normal quit path (`AppDelegate`: the
/// Privacy Shield lock, the display role's goodbye, the closed-lid offer). Once termination is
/// certain, it opens this same app bundle again, the QA or Dev build included.
///
/// Nothing is reset. Settings, pairings (the keychain), Built-In Tailscale's sign-in and macOS
/// permissions stay with the bundle, as with any quit.
@MainActor
enum AppRestart {
    private static var state = AppRestartState()

    static func request() {
        guard !state.isPending(now: Date()) else { return }
        let controller = SenderController.shared
        if let summary = AppRestartPolicy.interruptionSummary(
            deviceNames: controller.activeDisplayEntries.map(\.name),
            displayingForAMac: ReceiverController.shared.connected) {
            guard confirm(summary) else { return }
        }
        guard state.begin(now: Date()) else { return }
        Log.info("restart: requested; ending sessions, then quitting")
        controller.endAllSessions {
            NSApp.terminate(nil)
        }
    }

    /// From `applicationWillTerminate`, when the process is about to exit.
    static func relaunchIfRequested() {
        guard state.takeRelaunch(now: Date()) else { return }
        let command = AppRestartPolicy.relaunchCommand(waitingFor: getpid(), appPath: Bundle.main.bundleURL.path)
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: command.executable)
        helper.arguments = command.arguments
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        do {
            try helper.run()
            Log.info("restart: opening \(Bundle.main.bundleURL.lastPathComponent) again once this process exits")
        } catch {
            Log.info("restart: couldn't start the relaunch helper: \(error.localizedDescription)")
        }
    }

    /// Whether this launch is the restart's: then Settings opens, where the person asked for it.
    static var isRelaunch: Bool {
        ProcessInfo.processInfo.arguments.contains(AppRestartPolicy.restartedArgument)
    }

    private static func confirm(_ summary: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Restart MeowDisplay?")
        alert.informativeText = summary + " " + String(localized: "MeowDisplay opens again by itself. Settings, pairings, Tailscale sign-in and permissions are kept.")
        alert.addButton(withTitle: String(localized: "Restart"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
