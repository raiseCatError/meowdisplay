// Interop check for the embedded Tailscale node, run by scripts/tailscale/interop.sh against a
// local test control server (interop/control). Two real libtailscale nodes, "meow-mac" and
// "meow-receiver", in this one process:
//
//  1. both start and need a login; the login URL is "finished" (the control server's stand-in for
//     the person's browser) and both reach Running with tailnet addresses; the URL never reaches
//     the process's output (interop.sh checks stderr and stdout);
//  2. the receiver listens on 9001 through its node and hands each connection to an ordinary
//     NWListener on 127.0.0.1 (TailnetLoopbackBridge.deliverInbound), the way the app's media
//     listener would get it; the Mac dials it through its node and an ordinary NWConnection to the
//     bridge's one-shot loopback port (exposeOutbound);
//  3. bytes round-trip, and the receiver's bridge names the Mac's tailnet address as the peer
//     behind the loopback connection (never 127.0.0.1); an unknown loopback port has no peer;
//  4. throughput of the whole path;
//  5. the Mac's node closes and restarts from its saved state without a login (reconnect);
//  6. logout deletes the state; the next start needs a login again.
//
// Prints one line per check and exits non-zero on the first failure.

import Foundation
import Network

/// A state for the output, without the login URL (it can enroll the node until it is finished).
func shown(_ state: TailnetNodeState) -> String {
    if case .needsLogin = state { return "needsLogin(<url withheld>)" }
    return "\(state)"
}

func check(_ condition: Bool, _ what: String) {
    print(condition ? "ok   \(what)" : "FAIL \(what)")
    if !condition {
        FileHandle.standardError.write(Data("FAIL \(what)\n".utf8))
        exit(1)
    }
}

func waitFor(_ node: LibTailscaleNode, timeout: TimeInterval, _ accept: @Sendable (TailnetNodeState) -> Bool) async -> TailnetNodeState {
    let deadline = Date().addingTimeInterval(timeout)
    var state = await node.state()
    while !accept(state), Date() < deadline {
        try? await Task.sleep(nanoseconds: 50_000_000)
        state = await node.state()
    }
    return state
}

func completeLogin(_ url: URL, control: URL) async throws {
    var components = URLComponents(url: control.appendingPathComponent("meow/complete"), resolvingAgainstBaseURL: false)!
    components.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
    let (_, response) = try await URLSession.shared.data(from: components.url!)
    check((response as? HTTPURLResponse)?.statusCode == 200, "control accepted the finished login")
}

/// `personTakes`: how long the login page stays open before it is finished. Longer than tsnet's
/// 5 s reminder interval, so a build that prints the login URL is caught (interop.sh checks).
func signIn(_ node: LibTailscaleNode, _ name: String, control: URL, personTakes: TimeInterval = 0) async throws -> [String] {
    try await node.start()
    let first = await node.state()
    guard case .needsLogin(let url) = first else {
        check(false, "\(name): a new node needs a login (got \(shown(first)))")
        return []
    }
    check(url.host == control.host, "\(name): the login URL is the control server's")
    try await Task.sleep(nanoseconds: UInt64(personTakes * 1_000_000_000))
    let started = Date()
    try await completeLogin(url, control: control)
    let state = await waitFor(node, timeout: 30) { if case .running = $0 { true } else { false } }
    guard case .running(let addresses) = state else {
        check(false, "\(name): running after the login (got \(shown(state)))")
        return []
    }
    check(addresses.contains { $0.hasPrefix("100.") }, "\(name): running with a 100.x address \(addresses)")
    print("     \(name): finished login to running \(Int(Date().timeIntervalSince(started) * 1000)) ms")
    return addresses
}

/// The app's side: an ordinary TCP NWListener on 127.0.0.1 that echoes what it reads and records
/// the loopback source port of each connection.
final class EchoListener: @unchecked Sendable {
    let listener: NWListener
    let queue = DispatchQueue(label: "echo")
    private let lock = NSLock()
    private var sourcePorts: [UInt16] = []

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 0)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [self] connection in
            if case .hostPort(_, let port) = connection.endpoint {
                lock.lock(); sourcePorts.append(port.rawValue); lock.unlock()
            }
            connection.start(queue: queue)
            echo(connection)
        }
    }

    var lastSourcePort: UInt16? { lock.lock(); defer { lock.unlock() }; return sourcePorts.last }

    func start() async -> UInt16 {
        await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                if case .ready = state, let port = listener.port {
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: port.rawValue)
                }
            }
            listener.start(queue: queue)
        }
    }

    private func echo(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, done, error in
            if let data, !data.isEmpty {
                connection.send(content: data, completion: .contentProcessed { _ in })
            }
            if done || error != nil { connection.cancel() } else { echo(connection) }
        }
    }
}

func connectLoopback(port: UInt16) async throws -> NWConnection {
    let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: connection.stateUpdateHandler = nil; continuation.resume()
            case .failed(let error): connection.stateUpdateHandler = nil; continuation.resume(throwing: error)
            default: break
            }
        }
        connection.start(queue: DispatchQueue(label: "client"))
    }
    return connection
}

func send(_ connection: NWConnection, _ data: Data) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        connection.send(content: data, completion: .contentProcessed { error in
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        })
    }
}

func receive(_ connection: NWConnection, exactly count: Int) async throws -> Data {
    var received = Data()
    while received.count < count {
        let chunk: Data = try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: count - received.count) { data, _, done, error in
                if let error { continuation.resume(throwing: error) }
                else if let data, !data.isEmpty { continuation.resume(returning: data) }
                else if done { continuation.resume(throwing: TailnetRelayError.closed) }
                else { continuation.resume(returning: Data()) }
            }
        }
        received.append(chunk)
    }
    return received
}

func residentMB() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : -1
}

@main
struct Interop {
    static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 4, let control = URL(string: arguments[1]) else {
            print("usage: interop CONTROL_URL STATE_ROOT FRAMEWORK_BINARY")
            exit(2)
        }
        let root = URL(fileURLWithPath: arguments[2], isDirectory: true)
        let rssBefore = residentMB()
        check(!TailnetLibrary.isLoaded, "nothing of Tailscale is in the process before it is turned on")
        let api: TailnetLibraryAPI
        switch TailnetLibrary.load(frameworkBinary: URL(fileURLWithPath: arguments[3])) {
        case .success(let loaded): api = loaded
        case .failure(let reason):
            check(false, "the framework loads (\(reason))")
            exit(1)
        }
        check(TailnetLibrary.isLoaded, "the framework is loaded once turned on")
        func node(_ name: String) -> LibTailscaleNode {
            LibTailscaleNode(configuration: .init(
                stateDirectory: TailnetStateDirectory(url: root.appendingPathComponent(name)),
                hostname: name, controlURL: control), api: api)
        }

        // 1. Interactive sign-in.
        let mac = node("meow-mac")
        let receiver = node("meow-receiver")
        let macAddresses = try await signIn(mac, "meow-mac", control: control, personTakes: 6)
        let receiverAddresses = try await signIn(receiver, "meow-receiver", control: control)
        let macIPv4 = macAddresses.first { $0.hasPrefix("100.") }!
        let receiverIPv4 = receiverAddresses.first { $0.hasPrefix("100.") }!
        var seen: TailnetPeer?
        let seenDeadline = Date().addingTimeInterval(20)
        while Date() < seenDeadline {
            seen = await mac.status().peer(for: receiverIPv4)
            if seen != nil { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        // testcontrol doesn't report presence (Online), Tailscale's control server does: only the
        // listing is checked here.
        check(seen?.name == "meow-receiver",
              "the Mac's node lists the receiver as a peer (\(seen.map { "\($0.name), online \($0.online)" } ?? "none"))")
        check(await mac.status().peer(for: "100.127.255.254") == nil, "an address outside the tailnet is not a peer")
        print("     RSS with two running nodes: \(String(format: "%.1f", residentMB())) MB (before: \(String(format: "%.1f", rssBefore)) MB)")

        // 2. The receiver's media port, through its node, into an ordinary loopback NWListener.
        let app = try EchoListener()
        let appPort = await app.start()
        let receiverBridge = TailnetLoopbackBridge()
        let tailnetListener = try await receiver.listen(port: 9001)
        let acceptLoop = Task.detached {
            while let connection = try? await tailnetListener.accept() {
                try? receiverBridge.deliverInbound(connection, toLoopbackPort: appPort)
            }
        }

        // The Mac dials it through its own node.
        let macBridge = TailnetLoopbackBridge()
        let dialStarted = Date()
        let dialed = try await mac.dial(host: receiverIPv4, port: 9001)
        let loopbackPort = try macBridge.exposeOutbound(dialed)
        let connection = try await connectLoopback(port: loopbackPort)
        let probe = Data("meow interop \(UUID().uuidString)".utf8)
        try await send(connection, probe)
        let echoed = try await receive(connection, exactly: probe.count)
        check(echoed == probe, "bytes round-trip Mac → receiver → Mac through both nodes and bridges "
              + "(first round trip \(Int(Date().timeIntervalSince(dialStarted) * 1000)) ms)")

        // 3. Who is behind the loopback connection.
        let source = app.lastSourcePort
        check(source != nil, "the app's listener saw a loopback connection")
        let peer = source.flatMap { receiverBridge.tailnetPeer(forLoopbackSourcePort: $0, appPort: appPort) }
        check(peer == macIPv4, "the receiver's bridge names the Mac's tailnet address as the peer (\(peer ?? "nil"))")
        check(receiverBridge.tailnetPeer(forLoopbackSourcePort: 1, appPort: appPort) == nil, "an unknown loopback source has no peer")

        // 4. Throughput: 32 MiB each way.
        let block = Data((0..<65_536).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let total = 32 * 1_048_576
        let started = Date()
        let sender = Task.detached {
            for _ in 0..<(total / block.count) { try await send(connection, block) }
        }
        let back = try await receive(connection, exactly: total)
        try await sender.value
        let seconds = Date().timeIntervalSince(started)
        check(back.prefix(block.count) == block, "32 MiB echoed intact")
        print("     throughput through both nodes (one Mac, loopback): \(String(format: "%.0f", Double(total) / seconds / 1_048_576)) MiB/s each way")
        connection.cancel()

        // 5. Reconnect from saved state, without a login.
        await mac.close()
        check(await mac.state() == .stopped, "the Mac's node stops")
        let restart = Date()
        try await mac.start()
        let again = await waitFor(mac, timeout: 30) { if case .running = $0 { true } else { false } }
        if case .running(let addresses) = again {
            check(addresses.contains(macIPv4), "the Mac's node reconnects from its saved state without a login, same address "
                  + "(\(Int(Date().timeIntervalSince(restart) * 1000)) ms)")
        } else {
            check(false, "the Mac's node reconnects from its saved state without a login (got \(shown(again)))")
        }
        let redial = try await mac.dial(host: receiverIPv4, port: 9001)
        let redialPort = try macBridge.exposeOutbound(redial)
        let second = try await connectLoopback(port: redialPort)
        try await send(second, probe)
        check(try await receive(second, exactly: probe.count) == probe, "the reconnected node reaches the receiver again")
        second.cancel()

        // 6. Logout deletes the state; the next start needs a login.
        do {
            try await mac.logout()
            check(true, "the control server confirmed the logout")
        } catch LibTailscaleNode.Failure.logoutUnconfirmed {
            check(false, "the control server confirmed the logout")
        }
        check(!FileManager.default.fileExists(atPath: root.appendingPathComponent("meow-mac").path), "logout deletes the node's state")
        try await mac.start()
        let afterLogout = await mac.state()
        if case .needsLogin = afterLogout {
            check(true, "after logout, a start needs a login again")
        } else {
            check(false, "after logout, a start needs a login again (got \(shown(afterLogout)))")
        }

        tailnetListener.close()
        acceptLoop.cancel()
        receiverBridge.closeAll()
        macBridge.closeAll()
        await mac.close()
        await receiver.close()
        print("ok   all checks")
    }
}
