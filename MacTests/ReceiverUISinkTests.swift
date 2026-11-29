import XCTest
import AVFoundation

@MainActor
final class ReceiverUISinkTests: XCTestCase {

    /// A headless `AVSampleBufferDisplayLayer` is enough to construct a real
    /// `StreamReceiver` off-screen — same pattern `ReceiverVideoPresenterTests`
    /// already uses for the presenter it owns.
    private func makeReceiver() -> StreamReceiver {
        StreamReceiver(displayLayer: AVSampleBufferDisplayLayer(),
                        deviceKind: "Test", fallbackServiceName: "Test")
    }

    func testPublishStatusWritesTargetStatus() {
        let receiver = makeReceiver()
        let sink = ReceiverUISink()
        sink.target = receiver
        sink.publishStatus("Connected · USB")
        XCTAssertEqual(receiver.status, "Connected · USB")
    }

    func testPublishStatusIsNoOpWithNoTargetAssigned() {
        let sink = ReceiverUISink()
        // Must not crash/trap when nobody has wired `target` yet.
        sink.publishStatus("ignored")
    }

    func testPublishSessionSnapshotWritesTargetSession() {
        let receiver = makeReceiver()
        let sink = ReceiverUISink()
        sink.target = receiver
        let snapshot = ReceiverSessionState()
        sink.publishSessionSnapshot(snapshot)
        XCTAssertEqual(receiver.session, snapshot)
    }

    func testPublishSessionSnapshotIsNoOpWithNoTargetAssigned() {
        let sink = ReceiverUISink()
        sink.publishSessionSnapshot(ReceiverSessionState())
    }

    func testReassigningTargetRedirectsSubsequentPublishes() {
        let firstReceiver = makeReceiver()
        let secondReceiver = makeReceiver()
        let sink = ReceiverUISink()
        sink.target = firstReceiver
        sink.publishStatus("first")
        XCTAssertEqual(firstReceiver.status, "first")
        sink.target = secondReceiver
        sink.publishStatus("second")
        XCTAssertEqual(secondReceiver.status, "second")
        XCTAssertEqual(firstReceiver.status, "first", "must not still be writing into the old target")
    }

    func testPublishAuthenticatedPeerIDWritesTargetField() {
        let receiver = makeReceiver()
        let sink = ReceiverUISink()
        sink.target = receiver
        sink.publishAuthenticatedPeerID("peer-123")
        XCTAssertEqual(receiver.authenticatedPeerID, "peer-123")
        sink.publishAuthenticatedPeerID(nil)
        XCTAssertNil(receiver.authenticatedPeerID)
    }

    func testPublishAuthenticatedPeerIDIsNoOpWithNoTargetAssigned() {
        let sink = ReceiverUISink()
        sink.publishAuthenticatedPeerID("ignored")
    }

    func testPublishPairingSucceededIncrementsTargetCount() {
        let receiver = makeReceiver()
        let sink = ReceiverUISink()
        sink.target = receiver
        XCTAssertEqual(receiver.pairingSuccessCount, 0)
        sink.publishPairingSucceeded()
        XCTAssertEqual(receiver.pairingSuccessCount, 1)
        sink.publishPairingSucceeded()
        XCTAssertEqual(receiver.pairingSuccessCount, 2)
    }

    func testPublishPairingSucceededIsNoOpWithNoTargetAssigned() {
        let sink = ReceiverUISink()
        sink.publishPairingSucceeded()
    }

    /// Lifetime review: `ReceiverUISink` must hold `target` weakly — it must
    /// never be the reason a `StreamReceiver` stays alive.
    func testTargetIsHeldWeakly() {
        let sink = ReceiverUISink()
        weak var weakReceiver: StreamReceiver?
        autoreleasepool {
            let receiver = makeReceiver()
            weakReceiver = receiver
            sink.target = receiver
            XCTAssertNotNil(weakReceiver)
        }
        XCTAssertNil(weakReceiver, "ReceiverUISink.target must not keep StreamReceiver alive")
    }
}

/// Active Connection's source: the live path reaches the receiver, every change notifies, and a
/// disconnect clears it (never left describing an earlier connection).
@MainActor
final class ReceiverConnectionPathTests: XCTestCase {
    func testPublishConnectionPathWritesAndClears() {
        let receiver = StreamReceiver(displayLayer: AVSampleBufferDisplayLayer(),
                                      deviceKind: "Test", fallbackServiceName: "Test")
        let sink = ReceiverUISink()
        sink.target = receiver
        sink.publishConnectionPath(ConnectionPathDescription(route: .awdl))
        XCTAssertEqual(receiver.connectionPath?.label, "AWDL")
        sink.publishConnectionPath(ConnectionPathDescription(route: .usb))
        XCTAssertEqual(receiver.connectionPath?.route, .usb)
        sink.publishConnectionPath(nil)
        XCTAssertNil(receiver.connectionPath)
    }

    func testADisconnectClearsThePath() {
        let receiver = StreamReceiver(displayLayer: AVSampleBufferDisplayLayer(),
                                      deviceKind: "Test", fallbackServiceName: "Test")
        receiver.applyConnectionPath(ConnectionPathDescription(route: .lan))
        receiver.applyConnectedUIMirrorFields(false)
        XCTAssertNil(receiver.connectionPath)
    }

    func testTransportStateNotifiesEveryChangeAndClears() {
        let state = ReceiverTransportState()
        final class Count: @unchecked Sendable { var value = 0 }
        let count = Count()
        state.setObserver { count.value += 1 }
        let first = NSObject(), second = NSObject()   // kept alive: distinct identities
        let a = ObjectIdentifier(first), b = ObjectIdentifier(second)
        state.set(ConnectionPathDescription(route: .awdl), for: a)
        XCTAssertNil(state.pathDescription(), "no established connection yet")
        state.begin(a)
        state.set(ConnectionPathDescription(route: .awdl), for: a)
        XCTAssertEqual(state.pathDescription(), ConnectionPathDescription(route: .awdl))
        XCTAssertEqual(state.label(), "AWDL")
        state.set(ConnectionPathDescription(route: .lan), for: a)
        XCTAssertEqual(state.get(), "LAN")
        state.clear()
        XCTAssertNil(state.pathDescription())
        XCTAssertEqual(state.get(), "—")
        // A path update for the connection that went, landing after the clear, never shows.
        state.set(ConnectionPathDescription(route: .lan), for: a)
        XCTAssertNil(state.pathDescription())
        state.begin(b)
        state.set(ConnectionPathDescription(route: .lan), for: a)
        XCTAssertNil(state.pathDescription(), "an earlier connection's path never describes the new one")
        state.set(ConnectionPathDescription(route: .usb), for: b)
        XCTAssertEqual(state.get(), "USB")
        XCTAssertEqual(count.value, 4)
        withExtendedLifetime((first, second)) {}
    }
}
