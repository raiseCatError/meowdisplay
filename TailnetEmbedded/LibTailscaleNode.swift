// `TailnetNode` over libtailscale (tsnet as a C archive), built by
// scripts/tailscale/build-libtailscale.sh. Not part of any app target yet: the option is off by
// default and nothing links this file until the owner decides to ship it (ADR-002). The interop
// check (scripts/tailscale/interop.sh) compiles it with `tailscale.h` as its bridging header.
//
// Upstream issues this works around (TAILSCALE.md):
// - #21005: `down()` is `up()`. Never called; `close()` stops the node.
// - #21167: `tailscale_up` blocks and ignores `close`. Never called; `start()` uses
//   `tailscale_start` and polls the status, with its own deadline.
// - #21934: accepted connection records are not cleaned up. The remote address is read right
//   after `accept`, before the descriptor can be closed and its number reused.
// Logs are dropped (`tailscale_set_logfd(-1)`): tsnet logs the login URL, which must never reach a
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

    enum Failure: Error, Equatable {
        case notStarted
        case call(String, String)
        case timedOut
    }

    private let configuration: Configuration
    private let lock = NSLock()
    private var handle: Int32?
    /// The last start, close or logout: each waits for the one before (`serialized`), so two starts
    /// never run against one state directory and a logout never erases state a start is using.
    private var lifecycleTail: Task<Void, Never>?

    init(configuration: Configuration) {
        self.configuration = configuration
    }

    func start() async throws {
        try await serialized { try await self.startNow() }
    }

    private func startNow() async throws {
        if synced({ handle }) != nil { return }
        try configuration.stateDirectory.prepare()
        let configuration = configuration
        let sd: Int32 = try await blocking {
            let sd = tailscale_new()
            do {
                try Self.check(sd, "set_logfd", tailscale_set_logfd(sd, -1))
                try Self.check(sd, "set_dir", tailscale_set_dir(sd, configuration.stateDirectory.url.path))
                try Self.check(sd, "set_hostname", tailscale_set_hostname(sd, configuration.hostname))
                if let control = configuration.controlURL {
                    try Self.check(sd, "set_control_url", tailscale_set_control_url(sd, control.absoluteString))
                }
                try Self.check(sd, "start", tailscale_start(sd))
            } catch {
                _ = tailscale_close(sd)
                throw error
            }
            return sd
        }
        synced { handle = sd }
        let deadline = Date().addingTimeInterval(configuration.startTimeout)
        while Date() < deadline {
            switch await state() {
            case .running, .needsLogin: return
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

    func state() async -> TailnetNodeState {
        guard let sd = synced({ handle }) else { return .stopped }
        // The status call goes through tsnet's LocalAPI and can take seconds: off the executor.
        let data: Data? = await blocking {
            var json: UnsafeMutablePointer<CChar>?
            guard tailscale_status_json(sd, &json) == 0, let json else { return nil }
            defer { free(json) }
            return Data(bytes: json, count: strlen(json))
        }
        guard let data else { return .failed(Self.errorMessage(sd)) }
        return Self.state(fromStatusJSON: data)
    }

    /// `ipnstate.Status` → state. Only the fields this needs; everything else is ignored.
    static func state(fromStatusJSON data: Data) -> TailnetNodeState {
        struct Status: Decodable {
            let BackendState: String?
            let AuthURL: String?
            let TailscaleIPs: [String]?
        }
        guard let status = try? JSONDecoder().decode(Status.self, from: data) else {
            return .failed("unreadable status")
        }
        switch status.BackendState {
        case "Running":
            return .running(addresses: status.TailscaleIPs ?? [])
        case "NeedsLogin", "NeedsMachineAuth":
            if let text = status.AuthURL, let url = URL(string: text), url.scheme == "https" || url.scheme == "http" {
                return .needsLogin(url)
            }
            return .starting   // the login URL arrives shortly after
        case "Stopped":
            return .stopped
        default:
            return .starting
        }
    }

    func dial(host: String, port: UInt16) async throws -> TailnetConnection {
        guard let sd = synced({ handle }) else { throw Failure.notStarted }
        let address = host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
        return try await blocking {
            var fd: Int32 = -1
            guard tailscale_dial(sd, "tcp", address, &fd) == 0, fd >= 0 else {
                throw Failure.call("dial", Self.errorMessage(sd))
            }
            return TailnetConnection(fileDescriptor: fd, remoteAddress: host)
        }
    }

    func listen(port: UInt16) async throws -> any TailnetListening {
        guard let sd = synced({ handle }) else { throw Failure.notStarted }
        let listener: Int32 = try await blocking {
            var listener: Int32 = -1
            guard tailscale_listen(sd, "tcp", ":\(port)", &listener) == 0, listener >= 0 else {
                throw Failure.call("listen", Self.errorMessage(sd))
            }
            return listener
        }
        return Listener(listener: listener)
    }

    func close() async {
        _ = try? await serialized { await self.closeNow() }
    }

    private func closeNow() async {
        guard let sd = synced({ () -> Int32? in defer { handle = nil }; return handle }) else { return }
        _ = await blocking { tailscale_close(sd) }
    }

    /// Asks the control server to forget this node (so its key cannot be used again), stops it and
    /// deletes its state. A control server that cannot be reached still leaves nothing on disk.
    func logout() async throws {
        try await serialized {
            if let sd = self.synced({ self.handle }) {
                await Self.localAPILogout(sd)
            }
            await self.closeNow()
            try self.configuration.stateDirectory.erase()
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
        private let lock = NSLock()
        private var closed = false
        private var accepting = 0
        private var released = false

        init(listener: Int32) {
            self.listener = listener
        }

        func accept() async throws -> TailnetConnection {
            let open: Bool = synced {
                if closed { return false }
                accepting += 1
                return true
            }
            guard open else { throw Failure.call("accept", "listener closed") }
            defer { synced { accepting -= 1 }; releaseIfDone() }
            return try await blocking { [listener] in
                var fd: Int32 = -1
                guard tailscale_accept(listener, &fd) == 0, fd >= 0 else { throw Failure.call("accept", "listener closed") }
                // Read now, before this connection can be closed and its number reused (#21934).
                var buffer = [CChar](repeating: 0, count: 64)
                let remote = tailscale_getremoteaddr(listener, fd, &buffer, buffer.count) == 0
                    ? String(cString: buffer) : nil
                return TailnetConnection(fileDescriptor: fd, remoteAddress: remote)
            }
        }

        /// Wakes a blocked `accept` (it then throws); the descriptor is freed once none is running.
        func close() {
            let first: Bool = synced {
                defer { closed = true }
                return !closed
            }
            guard first else { return }
            shutdown(listener, SHUT_RDWR)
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
    private static func localAPILogout(_ sd: Int32) async {
        var address = [CChar](repeating: 0, count: 64)
        var proxyCredential = [CChar](repeating: 0, count: 33)
        var apiCredential = [CChar](repeating: 0, count: 33)
        guard tailscale_loopback(sd, &address, address.count, &proxyCredential, &apiCredential) == 0,
              let url = URL(string: "http://\(String(cString: address))/localapi/v0/logout") else { return }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("localapi", forHTTPHeaderField: "Sec-Tailscale")
        let credential = Data(":\(String(cString: apiCredential))".utf8).base64EncodedString()
        request.setValue("Basic \(credential)", forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        _ = try? await session.data(for: request)
    }

    private static func errorMessage(_ sd: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 512)
        _ = tailscale_errmsg(sd, &buffer, buffer.count)
        return String(cString: buffer)
    }

    private static func check(_ sd: Int32, _ call: String, _ result: Int32) throws {
        guard result == 0 else { throw Failure.call(call, errorMessage(sd)) }
    }

    private func synced<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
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
