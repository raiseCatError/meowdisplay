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
            try render(SetupWindowView(content: content), "setup-\(name)-light", dark: false)
            try render(SetupWindowView(content: content), "setup-\(name)-dark", dark: true)
        }
        let screen = steps[2].1
        var requested = SetupWindowContent(progress: screen, deviceName: "Travel iPad", appIcon: appIcon)
        requested.screenRecordingRequested = true
        requested.frozenPhase = 0.8
        try render(SetupWindowView(content: requested), "setup-3b-screen-requested-light", dark: false)
        requested.screenRecording = .needsRelaunch
        try render(SetupWindowView(content: requested), "setup-3c-screen-relaunch-light", dark: false)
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
