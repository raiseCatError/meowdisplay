import AppKit
import SwiftUI
import XCTest

/// Remote Access › Show Network Details: addresses and the account stay hidden until the person
/// asks, the choice is never stored, and closing Settings hides them again. Presentation only:
/// nothing here touches pairing or how devices connect.
@MainActor
final class NetworkDetailsTests: XCTestCase {
    func testDetailsAreHiddenUnlessAPageRevealsThem() {
        XCTAssertFalse(EnvironmentValues().networkDetailsRevealed.wrappedValue)
    }

    func testAddressesAreHiddenUntilRevealed() {
        for address in ["100.101.102.103", "fd7a:115c:a1e0::1", "my-mac.tail1234.ts.net"] {
            XCTAssertEqual(NetworkDetails.address(address, revealed: false), NetworkDetails.hiddenText)
            XCTAssertFalse(NetworkDetails.address(address, revealed: false).contains(address))
            XCTAssertEqual(NetworkDetails.address(address, revealed: true), address)
        }
    }

    func testAccountAndTailnetAreMaskedUntilRevealed() {
        XCTAssertEqual(NetworkDetails.account("jane.doe@gmail.com", revealed: false), "j•••@g•••.com")
        XCTAssertEqual(NetworkDetails.account("jane.doe@gmail.com", revealed: true), "jane.doe@gmail.com")
        // A personal tailnet is named after its owner's email; any tailnet name identifies it.
        XCTAssertEqual(NetworkDetails.tailnet("jane.doe@gmail.com", revealed: false), "j•••@g•••.com")
        XCTAssertFalse(NetworkDetails.tailnet("example-corp.com", revealed: false).contains("example-corp"))
        XCTAssertEqual(NetworkDetails.tailnet("example-corp.com", revealed: true), "example-corp.com")
    }

    func testCopyPutsTheAddressOnThePasteboard() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("NetworkDetailsTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("stale", forType: .string)
        NetworkDetails.copy("100.101.102.103", to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "100.101.102.103")
    }

    /// Settings windows are kept when closed (`isReleasedWhenClosed = false`), so a page's state
    /// would outlive a close without this.
    func testClosingTheWindowRunsTheResetOnce() {
        let window = Self.window()
        let observer = WindowCloseObservingView()
        var resets = 0
        observer.action = { resets += 1 }
        window.contentView?.addSubview(observer)

        window.close()
        XCTAssertEqual(resets, 1)
        window.makeKeyAndOrderFront(nil)
        window.close()
        XCTAssertEqual(resets, 2, "a reopened, kept window resets again on its next close")
    }

    func testTheResetFollowsTheViewToItsCurrentWindow() {
        let first = Self.window(), second = Self.window()
        let observer = WindowCloseObservingView()
        var resets = 0
        observer.action = { resets += 1 }
        first.contentView?.addSubview(observer)
        second.contentView?.addSubview(observer)

        first.close()
        XCTAssertEqual(resets, 0, "a window the view left no longer resets it")
        second.close()
        XCTAssertEqual(resets, 1)

        observer.removeFromSuperview()
        second.makeKeyAndOrderFront(nil)
        second.close()
        XCTAssertEqual(resets, 1, "a view in no window resets nothing")
    }

    // Every page that shows these details holds the choice itself, in memory only.

    func testEachPageHoldsTheChoiceInMemoryAndHidesItWhenSettingsCloses() throws {
        let pages = ["Mac/RemoteAccessSettingsView.swift", "MacReceiver/ReceiverDevicesSettingsView.swift",
                     "iOS/RemoteAccessSettingsView.swift"]
        for page in pages {
            let text = try Self.source(page)
            XCTAssertTrue(text.contains("@State private var revealsNetworkDetails = false"), page)
            XCTAssertTrue(text.contains(".environment(\\.networkDetailsRevealed, $revealsNetworkDetails)"), page)
        }
        // iOS drops the page's state when Settings closes; the Mac's windows are kept.
        for page in pages where page.hasPrefix("Mac") {
            XCTAssertTrue(try Self.source(page).contains(".onHostingWindowClose { revealsNetworkDetails = false }"), page)
        }
        for file in pages + ["Shared/NetworkDetails.swift", "Shared/IntegratedTailscaleSection.swift"] {
            let text = try Self.source(file)
            XCTAssertFalse(text.contains("AppStorage(\"networkDetails"), file)
            XCTAssertFalse(text.contains("UserDefaults"), "\(file): the choice is never stored")
        }
    }

    func testBuiltInTailscaleSectionUsesThePageChoice() throws {
        let section = try Self.source("Shared/IntegratedTailscaleSection.swift")
        XCTAssertFalse(section.contains("Show Account"))
        XCTAssertFalse(section.contains("revealsAccount"), "one switch for the page, not one per section")
        XCTAssertTrue(section.contains("@Environment(\\.networkDetailsRevealed)"))
        XCTAssertTrue(section.contains("NetworkDetailsToggle()"))
        XCTAssertFalse(section.contains("Text(peer.addresses.first ?? \"\")"), "a peer's address shows only when revealed")
    }

    private static func window() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    private static func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }
}
