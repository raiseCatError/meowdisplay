import Foundation
import XCTest

/// Restart MeowDisplay: asks before it interrupts a session, a quit is a restart only once and only
/// when asked for, and the same bundle opens again only after the old process has gone.
final class AppRestartTests: XCTestCase {
    // MARK: Confirmation

    func testNothingToInterruptNeedsNoConfirmation() {
        XCTAssertNil(AppRestartPolicy.interruptionSummary(deviceNames: [], displayingForAMac: false))
    }

    func testAnActiveSessionIsNamedInTheConfirmation() throws {
        let one = try XCTUnwrap(AppRestartPolicy.interruptionSummary(deviceNames: ["Studio iPad"], displayingForAMac: false))
        XCTAssertTrue(one.contains("Studio iPad"))
        let two = try XCTUnwrap(AppRestartPolicy.interruptionSummary(deviceNames: ["iPad", "iPhone"], displayingForAMac: false))
        XCTAssertTrue(two.contains("iPad") && two.contains("iPhone"))
        XCTAssertNotNil(AppRestartPolicy.interruptionSummary(deviceNames: [], displayingForAMac: true))
        let both = try XCTUnwrap(AppRestartPolicy.interruptionSummary(deviceNames: ["iPad"], displayingForAMac: true))
        XCTAssertTrue(both.contains("iPad") && both.contains("display"))
    }

    // MARK: Whether a quit is the restart

    func testAPlainQuitNeverRelaunches() {
        var state = AppRestartState()
        XCTAssertFalse(state.takeRelaunch(now: Date()))
    }

    func testARequestRelaunchesOnceAndASecondClickStartsNothing() {
        var state = AppRestartState()
        let start = Date()
        XCTAssertTrue(state.begin(now: start))
        XCTAssertFalse(state.begin(now: start.addingTimeInterval(1)), "a restart is already under way")
        XCTAssertTrue(state.takeRelaunch(now: start.addingTimeInterval(2)))
        XCTAssertFalse(state.takeRelaunch(now: start.addingTimeInterval(3)), "one relaunch per request: no loop")
    }

    func testAQuitLongAfterAHeldUpRequestIsNotARestart() {
        var state = AppRestartState()
        let start = Date()
        XCTAssertTrue(state.begin(now: start))
        XCTAssertFalse(state.takeRelaunch(now: start.addingTimeInterval(AppRestartState.window + 1)))
        XCTAssertTrue(state.begin(now: start.addingTimeInterval(AppRestartState.window + 2)), "a new request can start")
    }

    // MARK: Opening the same app again

    func testTheHelperOpensTheRunningBundleWithoutForcingASecondCopy() {
        let command = AppRestartPolicy.relaunchCommand(waitingFor: 4242, appPath: "/Applications/MeowDisplay Dev.app")
        XCTAssertEqual(command.executable, "/bin/sh")
        XCTAssertEqual(Array(command.arguments.dropFirst(2)),
                       ["meowdisplay-relaunch", "4242", "/Applications/MeowDisplay Dev.app", "/usr/bin/open", "300", "--restarted"])
        XCTAssertFalse(command.arguments[1].contains("-n"), "open -n would start a second copy")
        XCTAssertFalse(command.arguments[1].contains("MeowDisplay"), "values are parameters, never shell code")
    }

    func testTheHelperOpensTheAppOnlyAfterTheOldProcessHasExited() throws {
        let dir = try Self.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (opener, marker) = try Self.fakeOpener(in: dir)
        let old = try Self.orphanSleeper(seconds: "1.5")

        let helper = try Self.run(AppRestartPolicy.relaunchCommand(waitingFor: old, appPath: "/Applications/Meow $(touch x) Dev.app",
                                                                   opener: opener.path), in: dir)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertTrue(Self.isRunning(old))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "nothing opens while the old process runs")

        helper.waitUntilExit()
        XCTAssertEqual(helper.terminationStatus, 0)
        XCTAssertFalse(Self.isRunning(old))
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8),
                       "/Applications/Meow $(touch x) Dev.app\n--args\n--restarted\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("x").path))
    }

    func testTheHelperGivesUpWithoutOpeningIfTheOldProcessStays() throws {
        let dir = try Self.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (opener, marker) = try Self.fakeOpener(in: dir)
        let old = try Self.orphanSleeper(seconds: "10")
        defer { kill(old, SIGTERM) }

        let helper = try Self.run(AppRestartPolicy.relaunchCommand(waitingFor: old, appPath: "/Applications/MeowDisplay.app",
                                                                   opener: opener.path, attempts: 3), in: dir)
        helper.waitUntilExit()
        XCTAssertEqual(helper.terminationStatus, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    // MARK: Wiring

    func testRestartIsOfferedBesideQuitAndRelaunchesOnlyAtTermination() throws {
        let settings = try Self.source("Mac/MacSettingsView.swift")
        XCTAssertTrue(settings.contains("footerLabel(\"Restart MeowDisplay\""))
        XCTAssertTrue(settings.contains("footerLabel(\"Quit MeowDisplay\""))
        let app = try Self.source("Mac/OpenSidecarMacApp.swift")
        XCTAssertTrue(app.contains("Button(\"Restart MeowDisplay\") { AppRestart.request() }"))
        let willTerminate = try XCTUnwrap(app.range(of: "func applicationWillTerminate"))
        XCTAssertTrue(app[willTerminate.lowerBound...].prefix(600).contains("AppRestart.relaunchIfRequested()"))
        let restart = try Self.source("Mac/AppRestart.swift")
        XCTAssertTrue(restart.contains("Bundle.main.bundleURL.path"), "the running bundle, whichever build it is")
        XCTAssertTrue(restart.contains("controller.endAllSessions"))
        XCTAssertTrue(restart.contains("NSApp.terminate(nil)"), "the normal quit path, not exit()")
        XCTAssertFalse(restart.contains("exit("))
    }

    // MARK: Helpers

    private static func scratchDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AppRestartTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Stands in for /usr/bin/open: writes its arguments, one per line.
    private static func fakeOpener(in dir: URL) throws -> (opener: URL, marker: URL) {
        let opener = dir.appendingPathComponent("open.sh"), marker = dir.appendingPathComponent("opened")
        try "#!/bin/sh\ncd \"$(dirname \"$0\")\"\nprintf '%s\\n' \"$@\" > opened\n".write(to: opener, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener.path)
        return (opener, marker)
    }

    /// A process that isn't this test's child (like the app, whose parent is launchd): once it
    /// exits nothing here keeps it as a zombie.
    private static func orphanSleeper(seconds: String) throws -> Int32 {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "/bin/sleep \"$1\" >/dev/null 2>&1 & echo $!", "sh", seconds]
        let pipe = Pipe()
        shell.standardOutput = pipe
        try shell.run()
        shell.waitUntilExit()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return try XCTUnwrap(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    private static func run(_ command: (executable: String, arguments: [String]), in dir: URL) throws -> Process {
        let process = Process()
        process.currentDirectoryURL = dir
        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        try process.run()
        return process
    }

    private static func isRunning(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

    private static func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }
}
