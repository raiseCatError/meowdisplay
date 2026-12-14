import AppKit
import SwiftUI
import XCTest

/// Renders design-overhaul views offscreen to PNG for review. Runs only when
/// `MEOW_DESIGN_SNAPSHOTS` names an output folder (pass `TEST_RUNNER_MEOW_DESIGN_SNAPSHOTS` to
/// xcodebuild); otherwise skipped, so CI and ordinary test runs are unaffected. Nothing is shown on
/// screen: the window is never ordered in.
@MainActor
final class DesignSnapshotTests: XCTestCase {
    private var outputFolder: URL!
    private var appIcon: NSImage?

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["MEOW_DESIGN_SNAPSHOTS"], !path.isEmpty else {
            throw XCTSkip("Set MEOW_DESIGN_SNAPSHOTS to render design snapshots.")
        }
        outputFolder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
        let icon = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Mac/Assets.xcassets/AppIcon.appiconset/icon_512.png")
        appIcon = NSImage(contentsOf: icon)
    }

    func testPermissionGuides() throws {
        for (dark, suffix) in [(false, "light"), (true, "dark")] {
            for phase in [0.2, 0.47, 0.8] {
                try render(PermissionGuideView(kind: .screenRecording, state: .waiting, appIcon: appIcon,
                                               frozenPhase: phase),
                           "permission-screen-waiting-\(Int(phase * 100))-\(suffix)", dark: dark)
            }
            try render(PermissionGuideView(kind: .screenRecording, state: .waiting, appIcon: appIcon,
                                           requested: true, frozenPhase: 0.8),
                       "permission-screen-requested-\(suffix)", dark: dark)
            try render(PermissionGuideView(kind: .screenRecording, state: .needsRelaunch, appIcon: appIcon),
                       "permission-screen-relaunch-\(suffix)", dark: dark)
            try render(PermissionGuideView(kind: .screenRecording, state: .granted, appIcon: appIcon),
                       "permission-screen-granted-\(suffix)", dark: dark)
            try render(PermissionGuideView(kind: .accessibility, state: .waiting, appIcon: appIcon,
                                           frozenPhase: 0.8),
                       "permission-control-waiting-\(suffix)", dark: dark)
        }
    }

    func testDeviceLinkStates() throws {
        let states: [(DeviceLinkState, String)] = [(.looking, "looking"), (.found, "found"), (.paired, "paired"),
                                                   (.connecting, "connecting"), (.streaming, "streaming"),
                                                   (.attention, "attention")]
        for (dark, suffix) in [(false, "light"), (true, "dark")] {
            for (state, name) in states {
                try render(DeviceLinkView(mac: "Studio", other: "Travel iPad", otherKind: .iPad, state: state,
                                          glyphSize: 52, frozenPhase: 0.4).padding(20),
                           "link-\(name)-\(suffix)", dark: dark)
            }
        }
    }

    func testSetupWindowSteps() throws {
        func facts(_ edit: (inout SetupFacts) -> Void) -> SetupProgress {
            var f = SetupFacts(role: .mac)
            edit(&f)
            return SetupProgress(f)
        }
        let steps: [(String, SetupProgress, String?)] = [
            ("1-get-app", facts { $0.screenRecording = .missing }, nil),
            ("2-pair", facts { $0.otherDeviceNearby = true; $0.screenRecording = .missing }, "Travel iPad"),
            ("3-screen", facts { $0.pairedDevices = 1; $0.screenRecording = .missing }, "Travel iPad"),
            ("4-connect", facts { $0.pairedDevices = 1; $0.screenRecording = .granted }, "Travel iPad"),
            ("5-look", facts { $0.pairedDevices = 1; $0.screenRecording = .granted; $0.connected = true }, "Travel iPad"),
            ("6-done", facts { $0.pairedDevices = 1; $0.screenRecording = .granted; $0.connected = true
                $0.pictureShown = true }, "Travel iPad"),
        ]
        for (name, progress, device) in steps {
            var content = SetupWindowContent(progress: progress, deviceName: device, appIcon: appIcon)
            content.frozenPhase = 0.8
            if progress.facts.connected {
                content.liveMode = .extend
                content.canStop = true
            }
            try render(SetupWindowView(content: content), "setup-\(name)-light", dark: false)
            try render(SetupWindowView(content: content), "setup-\(name)-dark", dark: true)
        }
        let screen = steps[2].1
        var requested = SetupWindowContent(progress: screen, deviceName: "Travel iPad", appIcon: appIcon)
        requested.requested = true
        requested.frozenPhase = 0.8
        try render(SetupWindowView(content: requested), "setup-3b-screen-requested-light", dark: false)
        requested.guideState = .needsRelaunch
        try render(SetupWindowView(content: requested), "setup-3c-screen-relaunch-light", dark: false)
    }

    func testJourneyHome() throws {
        let nearby = JourneyHomeState.Mac(id: "near", name: "Studio Mac", paired: false, detail: "Not paired", action: .pair)
        let paired = JourneyHomeState.Mac(id: "known", name: "Studio Mac", paired: true,
                                          detail: "Nearby · ID 403B", action: .connect)
        let offline = JourneyHomeState.Mac(id: "away", name: "Max’s MacBook Pro", paired: true,
                                           detail: "Not nearby", action: .wake)
        let retry = JourneyHomeState.Mac(id: "away", name: "Max’s MacBook Pro", paired: true,
                                         detail: "Couldn’t reach your Mac", action: .retry,
                                         issue: "Keep your Mac awake and check that Tailscale is on for both devices.")
        for (label, size) in [("phone", Self.iPhone), ("pad", Self.iPad)] {
            let name = label == "phone" ? "Arun’s iPhone" : "Travel iPad"
            for dark in [false, true] {
                let suffix = "\(label)-\(dark ? "dark" : "light")"
                let screens: [(String, JourneyHomeState, DisplayPreviewMode)] = [
                    ("welcome", .init(deviceName: name), .mirror),
                    ("found", .init(deviceName: name, macs: [nearby]), .extend),
                    ("paired", .init(deviceName: name, macs: [paired, offline], remoteAvailable: true), .mirror),
                    ("stopped", .init(deviceName: name, macs: [nearby], pairingInterrupted: true), .mirror),
                    ("retry", .init(deviceName: name, macs: [retry, nearby], remoteAvailable: true), .extend)
                ]
                for (title, state, mode) in screens {
                    try renderDevice(JourneyHome(state: state, mode: .constant(mode)),
                                     "home-\(title)-\(suffix)", size: size, dark: dark)
                }
                try renderDevice(JourneyConnectionHelp(), "help-\(suffix)", size: size, dark: dark)
            }
        }
    }

    func testJourneyPairingAndSession() throws {
        let name = "Studio Mac"
        let pairing: [(String, JourneyPairingState)] = [
            ("compare", .compare(name: name, code: "038 641", identity: .new, authenticating: false)),
            ("known", .compare(name: name, code: "038 641", identity: .known, authenticating: false)),
            ("changed", .compare(name: name, code: "038 641", identity: .changed, authenticating: false)),
            ("waiting", .waiting(name: name, committing: false)),
            ("finishing", .waiting(name: name, committing: true))
        ]
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            for (title, state) in pairing {
                try renderDevice(JourneyPairing(state: state), "code-\(title)-\(suffix)",
                                 size: CGSize(width: 393, height: 528), dark: dark)
            }
            for lesson in JourneyControlGuide.Lesson.allCases {
                try renderDevice(JourneyControlGuide(lesson: lesson, viewOnly: lesson == .touch),
                                 "controls-\(lesson)-\(suffix)", size: Self.iPhone, dark: dark)
            }
            try render(JourneyControlTip().padding(30), "tip-\(suffix)", dark: dark)
            for phase in [JourneyRemote.Phase.off, .starting, .signIn, .approval, .running, .retrying, .unavailable] {
                try render(JourneyRemote(phase: phase, enabled: .constant(phase != .off && phase != .unavailable))
                    .padding(20).frame(width: 393), "remote-\(phase)-\(suffix)", dark: dark)
            }
        }
        for reason in [JourneyWaiting.Reason.permission, .picture, .delayed] {
            for (label, size) in [("phone", Self.iPhone), ("pad", Self.iPad)] {
                try renderDevice(JourneyWaiting(reason: reason, mac: name, home: {}),
                                 "waiting-\(reason)-\(label)", size: size, dark: true)
            }
        }
    }

    func testAdditionalMacSteps() throws {
        var facts = SetupFacts(role: .mac)
        facts.pairedDevices = 1
        facts.screenRecording = .granted
        var content = SetupWindowContent(progress: SetupProgress(facts), deviceName: "Travel iPad", devices: [
            .init(id: "one", name: "Travel iPad", transport: "USB", paired: true),
            .init(id: "two", name: "Arun’s iPhone", transport: "Wi-Fi", paired: false)
        ], appIcon: appIcon)
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            for pause in [SetupWindowContent.Pause.choose, .unavailable, .requesting, .pairing,
                          .interrupted, .checkDevice, .checkMac, .paused, .videoOff] {
                content.pause = pause
                content.canStop = [.checkDevice, .checkMac, .paused, .videoOff].contains(pause)
                try render(SetupWindowView(content: content), "setup-\(pause)-\(suffix)", dark: dark)
            }
            content.pause = nil
            content.canStop = false
            try render(SetupWindowView(content: content, mode: .extend), "setup-extend-\(suffix)", dark: dark)
            try render(PermissionGuideView(kind: .localNetwork, state: .waiting, appIcon: appIcon,
                                           requested: true, frozenPhase: 1), "local-network-\(suffix)", dark: dark)
        }
    }

    /// iPhone 17 Pro and iPad Pro 13-inch, in points, for pure SwiftUI views shared with iOS.
    static let iPhone = CGSize(width: 393, height: 852)
    static let iPad = CGSize(width: 1032, height: 1376)

    /// A pure (UIKit-free) view at a device's size: close to iOS for layout and hierarchy; controls
    /// draw in their macOS style, so hosted iOS screenshots stay the final check.
    private func renderDevice<V: View>(_ view: V, _ name: String, size: CGSize, dark: Bool) throws {
        try render(view.frame(width: size.width, height: size.height), name, dark: dark)
    }

    private func render<V: View>(_ view: V, _ name: String, dark: Bool) throws {
        _ = NSApplication.shared
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)
            // Draw controls as in the key window (an offscreen window is never key).
            .environment(\.controlActiveState, .key))
        host.appearance = appearance
        let size = host.fittingSize
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        // 2x, like a Retina display, whatever the (offscreen) window's backing scale.
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: outputFolder.appendingPathComponent("\(name).png"))
    }
}
