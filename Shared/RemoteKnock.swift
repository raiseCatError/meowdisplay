import Foundation
import Network
import Security

/// How a Remote Access knock ended (Android: `KnockResult` in RemoteKnock.kt). The recovery policy
/// decides from this whether to try again; the security failures end a run for good.
enum RemoteKnockResult: Equatable, Sendable {
    /// The pinned Mac took the frame.
    case delivered
    /// The Mac at the address is this device's pinned Mac, and it refused this device's
    /// certificate: it no longer trusts it.
    case notAccepted
    /// Someone else's key answered at the saved address: another paired Mac (named when known)
    /// or an unknown one. Never retried.
    case identityMismatch(otherPeerID: String?)
    case timedOut
    case refused
    case unreachable
    case dnsFailed
    case failed
    case cancelled

    var isSecurityFailure: Bool {
        if case .identityMismatch = self { return true }
        return self == .notAccepted
    }
}

/// The pure part of a knock's outcome, tested without a network.
enum RemoteKnockClassifier {
    /// Why the connection ended, reduced to what classification needs.
    enum Ending: Equatable, Sendable {
        /// After the frame went out, the Mac closed (or sent anything): it read the frame.
        case closedAfterFrame
        case deadline
        case cancelled
        case tls
        case dns
        case posix(Int32)
        case other
    }

    static func ending(for error: NWError) -> Ending {
        switch error {
        case .tls: return .tls
        case .dns: return .dns
        case .posix(let code): return .posix(code.rawValue)
        default: return .other
        }
    }

    /// - Parameters:
    ///   - frameSent: the intent frame was handed to TLS without error.
    ///   - presented: the key the answering side presented, if the handshake got that far.
    ///   - expected: this Mac's pin.
    ///   - otherPeer: the paired peer a presented key belongs to, if any.
    static func classify(_ ending: Ending, frameSent: Bool, presented: Data?, expected: Data,
                         otherPeer: (Data) -> String? = { _ in nil }) -> RemoteKnockResult {
        if let presented, presented != expected { return .identityMismatch(otherPeerID: otherPeer(presented)) }
        switch ending {
        case .cancelled: return .cancelled
        case .closedAfterFrame: return .delivered
        case .deadline: return frameSent ? .delivered : .timedOut
        case .tls:
            // TLS 1.3: the client can see the handshake done before the Mac has checked this
            // device's certificate; an alert after that, from the pinned Mac, is its refusal.
            return presented == expected ? .notAccepted : .failed
        default:
            // The frame left: an untidy close afterwards doesn't undo that (Android: IOException after write).
            if frameSent { return .delivered }
            switch ending {
            case .dns: return .dnsFailed
            case .posix(ECONNREFUSED): return .refused
            case .posix(EHOSTUNREACH), .posix(ENETUNREACH), .posix(ENETDOWN): return .unreachable
            case .posix(ETIMEDOUT): return .timedOut
            default: return .failed
            }
        }
    }
}

/// Only offered on the embedded Mac node. ALPN distinguishes a read-only check before the
/// normal request parser runs. An older Mac has no listener on the node's availability port.
enum TailnetAvailability {
    static let alpn = "meowdisplay-availability/1"
    static let acknowledgement = Data([1])

    static func negotiated(on connection: NWConnection) -> Bool {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata,
              let name = sec_protocol_metadata_get_negotiated_protocol(metadata.securityProtocolMetadata) else { return false }
        return String(cString: name) == alpn
    }
}

/// One knock: pinned mutual TLS to the Mac's connect-request listener, one intent frame, then
/// wait for the Mac to close (or refuse this device), within `deadline`. Never trusts what the
/// address presents; it only reports it.
final class RemoteKnock: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var frameSent = false
    private let availabilityOnly: Bool
    private var presented: Data?
    private var connection: NWConnection?
    private let expected: Data
    private let otherPeer: @Sendable (Data) -> String?
    private let completion: @Sendable (RemoteKnockResult) -> Void

    private init(expected: Data, availabilityOnly: Bool, otherPeer: @escaping @Sendable (Data) -> String?,
                 completion: @escaping @Sendable (RemoteKnockResult) -> Void) {
        self.expected = expected
        self.availabilityOnly = availabilityOnly
        self.otherPeer = otherPeer
        self.completion = completion
    }

    /// Starts a knock. `makeTLS` builds the pinned client options, passing the observer this
    /// knock uses to record the presented key. Returns the knock (to cancel it).
    @discardableResult
    static func start(host: String, port: UInt16, frame: Data, expected: Data, requiresBuiltIn: Bool = false,
                      availabilityOnly: Bool = false,
                      makeTLS: (@escaping @Sendable (Data?) -> Void) -> NWProtocolTLS.Options?,
                      queue: DispatchQueue, deadline: TimeInterval = 8,
                      otherPeer: @escaping @Sendable (Data) -> String? = { _ in nil },
                      completion: @escaping @Sendable (RemoteKnockResult) -> Void) -> RemoteKnock {
        let knock = RemoteKnock(expected: expected, availabilityOnly: availabilityOnly, otherPeer: otherPeer, completion: completion)
        guard let nwPort = NWEndpoint.Port(rawValue: port),
              let tls = makeTLS({ key in knock.record(presented: key) }) else {
            queue.async { knock.finish(.other) }
            return knock
        }
        if availabilityOnly {
            sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, TailnetAvailability.alpn)
        }
        let params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        params.includePeerToPeer = true
        let target = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)
        queue.asyncAfter(deadline: .now() + deadline) { knock.finish(.deadline) }
        // A tailnet peer of the integrated Tailscale node (ADR-003) is knocked through the node: the
        // pinned TLS on top is the same.
        if let tailnet = TailnetRoute.current, TailnetRoute.routes(target, through: tailnet) {
            let parameters = UncheckedParameters(value: params)
            Task {
                do {
                    let relayed = try await TailnetRoute.resolve(target, through: tailnet)
                    queue.async { knock.open(relayed, using: parameters.value, frame: frame, queue: queue) }
                } catch {
                    queue.async { knock.finish(.other) }
                }
            }
        } else if requiresBuiltIn {
            queue.async { knock.finish(.posix(ENETUNREACH)) }
        } else {
            knock.open(target, using: params, frame: frame, queue: queue)
        }
        return knock
    }

    /// NWParameters is a reference type Network.framework copies when a connection is made; this
    /// one is built above and only handed to `open`.
    private struct UncheckedParameters: @unchecked Sendable { let value: NWParameters }

    private func open(_ target: NWEndpoint, using params: NWParameters, frame: Data, queue: DispatchQueue) {
        let knock = self
        let connection = NWConnection(to: target, using: params)
        knock.lock.lock()
        guard !knock.finished else {
            knock.lock.unlock()
            return
        }
        knock.connection = connection
        knock.lock.unlock()
        // The handlers hold the knock until it finishes (`finish` drops the connection and its
        // handler), so a caller may fire and forget.
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if knock.availabilityOnly {
                    guard TailnetAvailability.negotiated(on: connection) else { knock.finish(.other); return }
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { data, _, _, error in
                        if let error { knock.finish(RemoteKnockClassifier.ending(for: error)) }
                        else if data == TailnetAvailability.acknowledgement { knock.finish(.closedAfterFrame) }
                        else { knock.finish(.other) }
                    }
                    return
                }
                connection.send(content: frame, completion: .contentProcessed { error in
                    if let error { knock.finish(RemoteKnockClassifier.ending(for: error)); return }
                    knock.markSent()
                    // The Mac closes once it has read the frame, or alerts if it refuses this device.
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, error in
                        knock.finish(error.map(RemoteKnockClassifier.ending(for:)) ?? .closedAfterFrame)
                    }
                })
            case .waiting(let error), .failed(let error):
                knock.finish(RemoteKnockClassifier.ending(for: error))
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func cancel() { finish(.cancelled) }

    private func record(presented key: Data?) {
        lock.lock(); presented = key; lock.unlock()
    }

    private func markSent() {
        lock.lock(); frameSent = true; lock.unlock()
    }

    private func finish(_ ending: RemoteKnockClassifier.Ending) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let result = RemoteKnockClassifier.classify(ending, frameSent: frameSent, presented: presented,
                                                    expected: expected, otherPeer: otherPeer)
        let connection = self.connection
        self.connection = nil
        lock.unlock()
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        completion(result)
    }
}
