// UI-test seam (DEBUG builds only; none of this exists in Release).
//
// Inert unless a UI test sets `MEOW_UITEST_TOUCH_PROBE=1`: an accessibility element
// `uitestSurfaceTouches` whose value counts the touches that reached the receiver surface (the
// demo's or the stream's, through `ReceiverControlStore.noteSurfaceTouch`). A UI test that touches
// the stream to show the controls reads it to tell two failures apart: a touch the app never
// received (the simulator dropped it while a rotation or a dismissal settled; touching again is
// fair) and a touch the app received that did not show the controls (a product regression; never
// retried). See `wakeUntilSettingsReachable` in AdaptiveLayoutTests.

#if DEBUG
import SwiftUI

@MainActor
final class UITestTouchProbe: ObservableObject {
    static let shared = UITestTouchProbe()
    /// Read once: a launch environment never changes while the app runs.
    nonisolated static let isEnabled = ProcessInfo.processInfo.environment["MEOW_UITEST_TOUCH_PROBE"] == "1"

    /// Only the probe's own element observes this, so counting re-renders nothing else.
    @Published private(set) var touches = 0

    func noteTouch() {
        guard Self.isEnabled else { return }
        touches &+= 1
    }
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
        // Not `Color.clear`, so it is never left out of the tree as empty; one point, never touched.
        Color.orange.opacity(0.01)
            .frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: "Surface touches"))
            .accessibilityIdentifier("uitestSurfaceTouches")
            .accessibilityValue(Text(verbatim: "\(probe.touches)"))
            .allowsHitTesting(false)
    }
}

extension View {
    /// See `UITestTouchProbe`. Does nothing unless `MEOW_UITEST_TOUCH_PROBE` is set.
    func uiTestTouchProbe() -> some View { modifier(UITestTouchProbeMarker()) }
}
#endif
