// UI-test seam (DEBUG builds only; none of this exists in Release).
//
// Inert unless a UI test sets `MEOW_UITEST_TOUCH_PROBE=1`: an accessibility element
// `uitestSurfaceTouches` whose value is two counts, "surface window": the touches that reached
// the receiver surface (the demo's or the stream's, through `ReceiverControlStore.noteSurfaceTouch`)
// and the touches that began anywhere in the app's window. A UI test that touches the stream to
// show the controls reads both to tell its failures apart (D-011):
// - neither count moved: the simulator dropped the touch while a rotation or a dismissal settled
//   (an infrastructure failure; touching again is fair);
// - the window got it and the surface did not: something over the stream took the touch;
// - the surface got it and the controls did not show.
// The last two are product failures, never retried. See `wakeUntilSettingsReachable` in
// AdaptiveLayoutTests.

#if DEBUG
import SwiftUI
import UIKit

@MainActor
final class UITestTouchProbe: ObservableObject {
    static let shared = UITestTouchProbe()
    /// Read once: a launch environment never changes while the app runs.
    nonisolated static let isEnabled = ProcessInfo.processInfo.environment["MEOW_UITEST_TOUCH_PROBE"] == "1"

    /// Only the probe's own element observes these, so counting re-renders nothing else.
    @Published private(set) var surfaceTouches = 0
    @Published private(set) var windowTouches = 0

    /// Callers check `isEnabled` first, so a disabled probe is never even created.
    func noteTouch() { surfaceTouches &+= 1 }
    func noteWindowTouch() { windowTouches &+= 1 }
}

private struct UITestTouchProbeMarker: ViewModifier {
    func body(content: Content) -> some View {
        if UITestTouchProbe.isEnabled {
            content.overlay(alignment: .topLeading) { UITestTouchProbeElement() }
        } else {
            content
        }
    }
}

private struct UITestTouchProbeElement: View {
    @ObservedObject private var probe = UITestTouchProbe.shared

    var body: some View {
        // Not empty, so it is never left out of the tree; one point, never touched.
        WindowTouchCounterInstaller()
            .frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: "Surface touches"))
            .accessibilityIdentifier("uitestSurfaceTouches")
            .accessibilityValue(Text(verbatim: "\(probe.surfaceTouches) \(probe.windowTouches)"))
            .allowsHitTesting(false)
    }
}

/// Adds one `WindowTouchCounter` to the window this view is in.
private struct WindowTouchCounterInstaller: UIViewRepresentable {
    func makeUIView(context: Context) -> InstallerView { InstallerView() }
    func updateUIView(_ uiView: InstallerView, context: Context) {}

    final class InstallerView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = UIColor.orange.withAlphaComponent(0.01)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, !(window.gestureRecognizers ?? []).contains(where: { $0 is WindowTouchCounter }) else { return }
            window.addGestureRecognizer(WindowTouchCounter())
        }
    }
}

/// Counts every touch sequence that begins in the window, before any view handles it. It never
/// recognizes: it fails at once, and it neither delays nor cancels the touches, so every other
/// view and recognizer sees them exactly as without it.
private final class WindowTouchCounter: UIGestureRecognizer, UIGestureRecognizerDelegate {
    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        UITestTouchProbe.shared.noteWindowTouch()
        state = .failed
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

extension View {
    /// See `UITestTouchProbe`. Does nothing unless `MEOW_UITEST_TOUCH_PROBE` is set.
    func uiTestTouchProbe() -> some View { modifier(UITestTouchProbeMarker()) }

    /// See `QARouteProbe`. Does nothing unless the launch sets `MEOW_ROUTE_POLICY`.
    func qaRouteProbe() -> some View { modifier(QARouteProbe()) }
}

/// Device QA (`LiveRemoteQATests`): the route the receiver last saw a session's live path take,
/// as an accessibility element `qaActualRoute`, so a test reads it without opening Settings over
/// a stream whose floating controls may be faded or moved. Inert unless the launch environment
/// sets `MEOW_ROUTE_POLICY` (the harness always does).
private struct QARouteProbe: ViewModifier {
    static let isEnabled = ProcessInfo.processInfo.environment[RouteTestPolicy.environmentKey] != nil

    func body(content: Content) -> some View {
        if Self.isEnabled {
            content.overlay(alignment: .topTrailing) {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    // Not clear: a fully transparent view can be left out of the tree.
                    Color.black.opacity(0.01)
                        .frame(width: 1, height: 1)
                        .accessibilityElement()
                        .accessibilityLabel(Text(verbatim: "Actual route"))
                        .accessibilityIdentifier("qaActualRoute")
                        .accessibilityValue(Text(verbatim: RouteTestPolicy.lastObserved?.label ?? "Not Connected"))
                        .allowsHitTesting(false)
                }
            }
        } else {
            content
        }
    }
}
#endif
