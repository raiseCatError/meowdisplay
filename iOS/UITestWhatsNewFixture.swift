#if DEBUG
import SwiftUI

/// Debug builds only: `MEOW_WHATS_NEW_PREVIEW=1` shows this release's What's New over an empty
/// screen with nothing else started (no receiver, no connection, nothing marked seen), to check
/// its layout on a device or in a UI test.
enum UITestWhatsNewFixture {
    static let isEnabled = ProcessInfo.processInfo.environment["MEOW_WHATS_NEW_PREVIEW"] == "1"
}

struct UITestWhatsNewFixtureHost: View {
    @State private var shown = true

    var body: some View {
        Color(uiColor: .systemBackground)
            .ignoresSafeArea()
            .sheet(isPresented: $shown) {
                if let release = WhatsNewCatalog.latest {
                    WhatsNewView(release: release, platform: WhatsNewPlatform.current) { shown = false }
                }
            }
    }
}
#endif
