// `TailnetNode` over libtailscale (tsnet), in MeowTailnet.framework built by
// scripts/tailscale/build-libtailscale.sh. Compiled into every app, but it calls the library only
// through `TailnetLibraryAPI`, which `TailnetLibrary.load()` resolves when integrated Tailscale is
// turned on (ADR-003); the apps never link the framework.
//
// Upstream issues this works around (TAILSCALE.md):
// - #21005: `down()` is `up()`. Never called; `close()` stops the node.
// - #21167: `tailscale_up` blocks and ignores `close`. Never called; `start()` uses
//   `tailscale_start` and polls the status, with its own deadline.
// - #21934: accepted connection records are not cleaned up. The remote address is read right
//   after `accept`, before the descriptor can be closed and its number reused.
// - R-007 A2/A7 (descriptor ownership in accept and connection cleanup): fixed by the build's
//   patches/0001-fd-ownership.patch (tailscale/libtailscale#69 and #76).
// - R-009: on Darwin, an accepted connection could read EOF at once while its peer was open (the
//   kernel's in-flight descriptor collector flushed it in transit to `accept`): fixed by
//   patches/0003-accept-in-flight.patch, which keeps libtailscale's own descriptor until `accept`
//   has received the connection.
// Logs are dropped (`api.setLogFD(-1)`): tsnet logs the login URL, which must never reach a
// log. The archive is built without logtail, so nothing is uploaded either.

import Foundation

final class LibTailscaleNode: TailnetNode, @unchecked Sendable {
    struct Configuration: Sendable {
        var stateDirectory: TailnetStateDirectory
        /// The node's name in the tailnet (MagicDNS), as the person would recognize the device.
        var hostname: String
        /// nil: Tailscale's own control server. Set only by tests (a local test control server).
        var controlURL: URL?
        /// How long `start()` waits for the node to be running or to need a login.
        var startTimeout: TimeInterval = 30
    }

    enum Failure: Error, Equatable, CustomStringConvertible {
        case notStarted
        /// A C call that failed, with libtailscale's own message. The message stays out of logs
        /// and UI (it can name the control server and more): `description` leaves it out.
        case call(String, String)
        case timedOut
        /// The node stopped and its state is erased, but the control server didn't confirm the
        /// logout: the device may still be listed in the tailnet.
        case logoutUnconfirmed

        var description: String {
            switch self {
            case .notStarted: return "not started"
            case .call(let call, _): return "\(call) failed"
            case .timedOut: return "timed out"
            case .logoutUnconfirmed: return "logout unconfirmed"
            }
        }
    }

    private let configuration: Configuration
    private let api: TailnetLibraryAPI
    private let lock = NSLock()
    private var handle: Int32?
    /// The last start, close or logout: each waits for the one before (`serialized`), so two starts
    /// never run against one state directory and a logout never erases state a start is using.
    private var lifecycleTail: Task<Void, Never>?

    init(configuration: Configuration, api: TailnetLibraryAPI) {
        self.configuration = configuration
        self.api = api
    }

    func start() async throws {
        try await serialized { try await self.startNow() }
    }

    private func startNow() async throws {
        if synced({ handle }) != nil { return }
        try configuration.stateDirectory.prepare()
        let configuration = configuration
        let api = api
        let sd: Int32 = try await blocking {
            let sd = api.new()
            do {
                try Self.check(api, sd, "set_logfd", api.setLogFD(sd, -1))
                try Self.check(api, sd, "set_dir", api.setDir(sd, configuration.stateDirectory.url.path))
                try Self.check(api, sd, "set_hostname", api.setHostname(sd, configuration.hostname))
                if let control = configuration.controlURL {
                    try Self.check(api, sd, "set_control_url", api.setControlURL(sd, control.absoluteString))
                }
                try Self.check(api, sd, "start", api.start(sd))
            } catch {
                _ = api.close(sd)
                throw error
            }
            return sd
        }
        synced { handle = sd }
        let deadline = Date().addingTimeInterval(configuration.startTimeout)
        while Date() < deadline {
            switch await state() {
            case .running, .needsLogin, .needsApproval: return
            case .failed(let reason):
                await closeNow()
                throw Failure.call("start", reason)
            case .starting, .stopped:
                // Never cancelled (the serialized task is unstructured): a start always ends by
                // returning a usable node or closing the one it made.
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        await closeNow()
        throw Failure.timedOut
    }

    func status() async -> TailnetStatus {
        guard let sd = synced({ handle }) else { return TailnetStatus(state: .stopped) }
        // The status call goes through tsnet's LocalAPI and can take seconds: off the executor.
        let api = api
        let data: Data? = await blocking {
            var json: UnsafeMutablePointer<CChar>?
            guard api.statusJSON(sd, &json) == 0, let json else { return nil }
            defer { free(json) }
            return Data(bytes: json, count: strlen(json))
        }
        guard let data else { return TailnetStatus(state: .failed(Self.errorMessage(api, sd))) }
        return Self.status(fromStatusJSON: data)
    }

    /// Tailscale's login page is HTTPS. Plain HTTP only from a control server on this machine (the
    /// interop check's testcontrol): a login link is never opened over the network unencrypted.
    static func isLoginURL(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "https": return url.host != nil
        case "http": return ["127.0.0.1", "localhost", "::1"].contains(url.host ?? "")
        default: return false
        }
    }

    /// `ipnstate.Status` → status. Only the fields this needs; everything else is ignored.
    static func status(fromStatusJSON data: Data) -> TailnetStatus {
        struct Peer: Decodable {
            let ID: String?
            let HostName: String?
            let DNSName: String?
            let TailscaleIPs: [String]?
            let Online: Bool?
        }
        struct SelfStatus: Decodable {
            let UserID: Int64?
            let ID: String?
        }
        struct UserProfile: Decodable { let LoginName: String? }
        struct Tailnet: Decodable { let Name: String? }
        struct Status: Decodable {
            let BackendState: String?
            let AuthURL: String?
            let TailscaleIPs: [String]?
            let Peer: [String: Peer]?
            let `Self`: SelfStatus?
            let User: [String: UserProfile]?
            let CurrentTailnet: Tailnet?
        }
        guard let status = try? JSONDecoder().decode(Status.self, from: data) else {
            return TailnetStatus(state: .failed("unreadable status"))
        }
        let state: TailnetNodeState
        switch status.BackendState {
        case "Running":
            state = .running(addresses: status.TailscaleIPs ?? [])
        case "NeedsLogin":
            if let text = status.AuthURL, let url = URL(string: text), Self.isLoginURL(url) {
                state = .needsLogin(url)
            } else {
                state = .starting   // the login URL arrives shortly after
            }
        case "NeedsMachineAuth":
            state = .needsApproval
        case "Stopped":
            state = .stopped
        default:
            state = .starting
        }
        guard case .running = state else { return TailnetStatus(state: state) }
        let peers = (status.Peer ?? [:]).values.compactMap { peer -> TailnetPeer? in
            guard let addresses = peer.TailscaleIPs, !addresses.isEmpty else { return nil }
            let dnsName = peer.DNSName.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }.flatMap { $0.isEmpty ? nil : $0 }
            let hostName = peer.HostName.flatMap { $0.isEmpty ? nil : $0 }
            return TailnetPeer(name: hostName ?? dnsName ?? addresses[0], addresses: addresses, dnsName: dnsName,
                               online: peer.Online ?? false, nodeID: peer.ID)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let login = status.Self?.UserID.flatMap { status.User?[String($0)]?.LoginName }.flatMap { $0.isEmpty ? nil : $0 }
        let tailnetName = status.CurrentTailnet?.Name.flatMap { $0.isEmpty ? nil : $0 }
        return TailnetStatus(state: state, peers: peers,
                             account: login.map { TailnetAccount(loginName: $0, tailnetName: tailnetName) },
                             ownNodeID: status.Self?.ID)
    }

    func dial(host: String, port: UInt16) async throws -> TailnetConnection {
        guard let sd = synced({ handle }) else { throw Failure.notStarted }
        let address = host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
        let api = api
        return try await blocking {
            var fd: Int32 = -1
            guard api.dial(sd, "tcp", address, &fd) == 0, fd >= 0 else {
                throw Failure.call("dial", Self.errorMessage(api, sd))
            }
            return TailnetConnection(fileDescriptor: fd, remoteAddress: host)
        }
    }

    func listen(port: UInt16) async throws -> any TailnetListening {
        guard let sd = synced({ handle }) else { throw Failure.notStarted }
        let api = api
        let listener: Int32 = try await blocking {
            var listener: Int32 = -1
            guard api.listen(sd, "tcp", ":\(port)", &listener) == 0, listener >= 0 else {
                throw Failure.call("listen", Self.errorMessage(api, sd))
            }
            return listener
        }
        return Listener(listener: listener, api: api)
    }

    func close() async {
        _ = try? await serialized { await self.closeNow() }
    }

    private func closeNow() async {
        guard let sd = synced({ () -> Int32? in defer { handle = nil }; return handle }) else { return }
        let api = api
        _ = await blocking { api.close(sd) }
    }

    /// Asks the control server to forget this node (so its key cannot be used again), stops it and
    /// deletes its state. A control server that cannot be reached still leaves nothing on disk.
    func logout() async throws {
        try await serialized {
            var confirmed = false
            if let sd = self.synced({ self.handle }) {
                confirmed = await Self.localAPILogout(self.api, sd)
            }
            await self.closeNow()
            try self.configuration.stateDirectory.erase()
            if !confirmed { throw Failure.logoutUnconfirmed }
        }
    }

    /// Runs lifecycle operations one at a time, in call order.
    private func serialized<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let task: Task<T, Error> = synced {
            let previous = lifecycleTail
            let task = Task<T, Error> {
                await previous?.value
                return try await body()
            }
            lifecycleTail = Task { _ = try? await task.value }
            return task
        }
        return try await task.value
    }

    // MARK: -

    /// The listener descriptor is closed exactly once, and only when no `accept` is using it, so a
    /// number the system hands out again is never touched by this listener.
    private final class Listener: TailnetListening, @unchecked Sendable {
        private let listener: Int32
        private let api: TailnetLibraryAPI
        private let lock = NSLock()
        private var closed = false
        private var accepting = 0
        private var released = false

        init(listener: Int32, api: TailnetLibraryAPI) {
            self.listener = listener
            self.api = api
        }

        func accept() async throws -> TailnetConnection {
            let open: Bool = synced {
                if closed { return false }
                accepting += 1
                return true
            }
            guard open else { throw Failure.call("accept", "listener closed") }
            defer { synced { accepting -= 1 }; releaseIfDone() }
            return try await blocking { [listener, api] in
                var fd: Int32 = -1
                guard api.accept(listener, &fd) == 0, fd >= 0 else { throw Failure.call("accept", "listener closed") }
                // Read now, before this connection can be closed and its number reused (#21934).
                var buffer = [CChar](repeating: 0, count: 64)
                let remote = api.getRemoteAddr(listener, fd, &buffer, buffer.count) == 0
                    ? cString(buffer) : nil
                return TailnetConnection(fileDescriptor: fd, remoteAddress: remote)
            }
        }

        /// Wakes a blocked `accept` (it then throws); the descriptor is freed once none is running.
        func close() {
            let first: Bool = synced {
                guard !closed else { return false }
                closed = true
                // Under the lock, so `releaseIfDone` cannot close the descriptor first and let its
                // number be reused before this shuts it down.
                shutdown(listener, SHUT_RDWR)
                return true
            }
            guard first else { return }
            releaseIfDone()
        }

        private func releaseIfDone() {
            let release: Bool = synced {
                guard closed, accepting == 0, !released else { return false }
                released = true
                return true
            }
            if release { Darwin.close(listener) }
        }

        private func synced<T>(_ body: () throws -> T) rethrows -> T {
            lock.lock()
            defer { lock.unlock() }
            return try body()
        }
    }

    /// LocalAPI `logout`, through the node's loopback server (the only way the C API offers).
    /// Whether the node's local API accepted the logout (it then told the control server).
    private static func localAPILogout(_ api: TailnetLibraryAPI, _ sd: Int32) async -> Bool {
        var address = [CChar](repeating: 0, count: 64)
        var proxyCredential = [CChar](repeating: 0, count: 33)
        var apiCredential = [CChar](repeating: 0, count: 33)
        guard api.loopback(sd, &address, address.count, &proxyCredential, &apiCredential) == 0,
              let url = URL(string: "http://\(cString(address))/localapi/v0/logout") else { return false }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("localapi", forHTTPHeaderField: "Sec-Tailscale")
        let credential = Data(":\(cString(apiCredential))".utf8).base64EncodedString()
        request.setValue("Basic \(credential)", forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        guard let (_, response) = try? await session.data(for: request) else { return false }
        return (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
    }

    private static func errorMessage(_ api: TailnetLibraryAPI, _ sd: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 512)
        _ = api.errmsg(sd, &buffer, buffer.count)
        return cString(buffer)
    }

    private static func check(_ api: TailnetLibraryAPI, _ sd: Int32, _ call: String, _ result: Int32) throws {
        guard result == 0 else { throw Failure.call(call, errorMessage(api, sd)) }
    }

    private func synced<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

/// A NUL-terminated C string in a buffer the library filled.
private func cString(_ buffer: [CChar]) -> String {
    String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

/// Runs a blocking C call on its own thread, off the cooperative pool.
private func blocking<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        Thread { continuation.resume(with: Result { try body() }) }.start()
    }
}

private func blocking<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        Thread { continuation.resume(returning: body()) }.start()
    }
}
