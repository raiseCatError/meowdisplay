import Foundation

/// The decisions behind Restart MeowDisplay (`AppRestart`), kept apart from AppKit so they can be
/// tested: when to ask first, whether a quit is a restart, and how the same app opens again.
enum AppRestartPolicy {
    /// Passed to the relaunched app, which then opens Settings, where the person asked to restart.
    static let restartedArgument = "--restarted"

    /// What a restart would interrupt, for the confirmation; nil when nothing would be, so the
    /// restart needs no confirmation. `deviceNames`: devices with an authenticated session.
    static func interruptionSummary(deviceNames: [String], displayingForAMac: Bool) -> String? {
        let devices = ListFormatter.localizedString(byJoining: deviceNames)
        switch (deviceNames.isEmpty, displayingForAMac) {
        case (true, false):
            return nil
        case (false, false):
            return String(localized: "Restarting ends the session with \(devices).")
        case (true, true):
            return String(localized: "Restarting ends the session with the Mac using this Mac as a display.")
        case (false, true):
            return String(localized: "Restarting ends the session with \(devices), and with the Mac using this Mac as a display.")
        }
    }

    /// The helper `AppRestart` leaves behind as this process exits: it waits until the process
    /// `pid` is gone, then opens the same app bundle with `opener` (`/usr/bin/open`). Without `-n`,
    /// `open` brings an already running copy forward instead of starting a second one. It gives up
    /// without opening anything if the process is still there after `attempts` checks, 0.1 s apart.
    /// Every value is a positional parameter of the script, never part of the shell code.
    static func relaunchCommand(waitingFor pid: Int32, appPath: String, opener: String = "/usr/bin/open",
                                attempts: Int = 300) -> (executable: String, arguments: [String]) {
        let script = """
            n=0
            while kill -0 "$1" 2>/dev/null; do
              n=$((n + 1))
              [ "$n" -ge "$4" ] && exit 1
              sleep 0.1
            done
            exec "$3" "$2" --args "$5"
            """
        return ("/bin/sh", ["-c", script, "meowdisplay-relaunch", String(pid), appPath, opener, String(attempts),
                            restartedArgument])
    }
}

/// Whether a restart was asked for. In memory only: the relaunched app never restarts by itself.
struct AppRestartState {
    /// A quit this long after the request is no longer taken as the restart (it was held up, and the
    /// person may have quit for another reason since).
    static let window: TimeInterval = 300

    private var requestedAt: Date?

    func isPending(now: Date) -> Bool {
        guard let requestedAt else { return false }
        return now.timeIntervalSince(requestedAt) < Self.window
    }

    /// False while a restart is already under way: a second click starts nothing.
    mutating func begin(now: Date) -> Bool {
        guard !isPending(now: now) else { return false }
        requestedAt = now
        return true
    }

    /// At termination: whether to open the app again. Answers true at most once per request.
    mutating func takeRelaunch(now: Date) -> Bool {
        defer { requestedAt = nil }
        return isPending(now: now)
    }
}
