// Loads MeowTailnet.framework (libtailscale, built by scripts/tailscale/build-libtailscale.sh) only
// when integrated Tailscale is turned on (ADR-003).
//
// The apps embed the framework but never link it. Loading it starts a Go runtime, so with the
// option off nothing of Tailscale is in the process: no threads, no sockets, no timers. Only the
// copy inside this app's own bundle is ever loaded (the hardened runtime's library validation then
// refuses one not signed with the app's team), never a path from settings or the network.

import Foundation
import MachO

/// The C API of MeowTailnet.framework, resolved with `dlsym`. Names and signatures as in
/// libtailscale's `tailscale.h` (pinned in scripts/tailscale/build-libtailscale.sh).
struct TailnetLibraryAPI: @unchecked Sendable {
    typealias Handle = Int32
    let new: @convention(c) () -> Handle
    let start: @convention(c) (Handle) -> Int32
    let close: @convention(c) (Handle) -> Int32
    let setDir: @convention(c) (Handle, UnsafePointer<CChar>) -> Int32
    let setHostname: @convention(c) (Handle, UnsafePointer<CChar>) -> Int32
    let setControlURL: @convention(c) (Handle, UnsafePointer<CChar>) -> Int32
    let setLogFD: @convention(c) (Handle, Int32) -> Int32
    let dial: @convention(c) (Handle, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafeMutablePointer<Int32>) -> Int32
    let listen: @convention(c) (Handle, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafeMutablePointer<Int32>) -> Int32
    let accept: @convention(c) (Int32, UnsafeMutablePointer<Int32>) -> Int32
    let getRemoteAddr: @convention(c) (Int32, Int32, UnsafeMutablePointer<CChar>, Int) -> Int32
    let loopback: @convention(c) (Handle, UnsafeMutablePointer<CChar>, Int, UnsafeMutablePointer<CChar>,
                                  UnsafeMutablePointer<CChar>) -> Int32
    let statusJSON: @convention(c) (Handle, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32
    let errmsg: @convention(c) (Handle, UnsafeMutablePointer<CChar>, Int) -> Int32
}

enum TailnetLibrary {
    /// Why integrated Tailscale can't run here. The manual route (a Tailscale app, any VPN) is
    /// unaffected by every one of these.
    enum Unavailable: Error, Equatable, Sendable {
        /// Go 1.27, which builds libtailscale, needs macOS 13. The Mac Receiver supports macOS 12.
        case operatingSystemTooOld(required: String)
        /// This build doesn't include the framework (a development build without it).
        case notInThisBuild
        case loadFailed(String)
        case missingSymbol(String)
    }

    static let frameworkName = "MeowTailnet"

    /// macOS 13 (the Go 1.27 floor); iOS 16.4 is already every iOS app's minimum.
    static func operatingSystemSupported(_ version: OperatingSystemVersion
                                         = ProcessInfo.processInfo.operatingSystemVersion) -> Bool {
        #if os(macOS)
        return version.majorVersion >= 13
        #else
        return true
        #endif
    }

    /// The framework's binary inside this app's bundle, if the build has one.
    static func bundledBinaryURL(bundle: Bundle = .main) -> URL? {
        guard let frameworks = bundle.privateFrameworksURL else { return nil }
        let url = frameworks.appendingPathComponent("\(frameworkName).framework", isDirectory: true)
            .appendingPathComponent(frameworkName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Whether the framework is in the process: never, until `load()` ran.
    static var isLoaded: Bool {
        // dyld names the image by its real path: inside the framework on iOS, under Versions/A on
        // macOS (a versioned bundle).
        for index in 0..<_dyld_image_count() {
            guard let name = _dyld_get_image_name(index) else { continue }
            if isFrameworkBinary(String(cString: name)) { return true }
        }
        return false
    }

    static func isFrameworkBinary(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        guard parts.last == Substring(frameworkName),
              let bundle = parts.lastIndex(of: Substring("\(frameworkName).framework")) else { return false }
        let inside = parts[(bundle + 1)...]
        return inside.count == 1 || (inside.count == 3 && inside.first == "Versions")
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var loaded: Result<TailnetLibraryAPI, Unavailable>?   // guarded by `lock`

    /// Loads the framework once and resolves the API. Starts the Go runtime: call it only when the
    /// person has turned integrated Tailscale on.
    static func load(bundle: Bundle = .main) -> Result<TailnetLibraryAPI, Unavailable> {
        lock.lock()
        defer { lock.unlock() }
        if let loaded { return loaded }
        let result = resolve(bundle: bundle)
        loaded = result
        return result
    }

    /// Loads a framework binary at `url`: the interop check and tests only (the apps load their own
    /// bundle's copy through `load(bundle:)`).
    static func load(frameworkBinary url: URL) -> Result<TailnetLibraryAPI, Unavailable> {
        lock.lock()
        defer { lock.unlock() }
        if let loaded { return loaded }
        let result = operatingSystemSupported() ? open(url) : .failure(.operatingSystemTooOld(required: "macOS 13"))
        loaded = result
        return result
    }

    /// tsnet and Tailscale's knobs read `TS_*` environment variables (an auth key, a control
    /// server, debug switches). The node must take its configuration only from the app (ADR-003):
    /// they are removed before the Go runtime starts and copies the environment, under `lock`.
    static func scrubTailscaleEnvironment() {
        var names: [String] = []
        var entry = environ
        while let pointer = entry.pointee {
            let pair = String(cString: pointer)
            if pair.hasPrefix("TS_"), let name = pair.split(separator: "=", maxSplits: 1).first {
                names.append(String(name))
            }
            entry += 1
        }
        names.forEach { unsetenv($0) }
    }

    private static func resolve(bundle: Bundle) -> Result<TailnetLibraryAPI, Unavailable> {
        guard operatingSystemSupported() else { return .failure(.operatingSystemTooOld(required: "macOS 13")) }
        guard let url = bundledBinaryURL(bundle: bundle) else { return .failure(.notInThisBuild) }
        return open(url)
    }

    private static func open(_ url: URL) -> Result<TailnetLibraryAPI, Unavailable> {
        scrubTailscaleEnvironment()
        guard let handle = dlopen(url.path, RTLD_NOW | RTLD_LOCAL) else {
            return .failure(.loadFailed(dlerror().map { String(cString: $0) } ?? "dlopen failed"))
        }
        func symbol<T>(_ name: String, as: T.Type) throws -> T {
            guard let pointer = dlsym(handle, name) else { throw Unavailable.missingSymbol(name) }
            return unsafeBitCast(pointer, to: T.self)
        }
        do {
            return .success(TailnetLibraryAPI(
                new: try symbol("tailscale_new", as: (@convention(c) () -> Int32).self),
                start: try symbol("tailscale_start", as: (@convention(c) (Int32) -> Int32).self),
                close: try symbol("tailscale_close", as: (@convention(c) (Int32) -> Int32).self),
                setDir: try symbol("tailscale_set_dir", as: (@convention(c) (Int32, UnsafePointer<CChar>) -> Int32).self),
                setHostname: try symbol("tailscale_set_hostname",
                                        as: (@convention(c) (Int32, UnsafePointer<CChar>) -> Int32).self),
                setControlURL: try symbol("tailscale_set_control_url",
                                          as: (@convention(c) (Int32, UnsafePointer<CChar>) -> Int32).self),
                setLogFD: try symbol("tailscale_set_logfd", as: (@convention(c) (Int32, Int32) -> Int32).self),
                dial: try symbol("tailscale_dial", as: (@convention(c) (Int32, UnsafePointer<CChar>, UnsafePointer<CChar>,
                                                                        UnsafeMutablePointer<Int32>) -> Int32).self),
                listen: try symbol("tailscale_listen", as: (@convention(c) (Int32, UnsafePointer<CChar>, UnsafePointer<CChar>,
                                                                            UnsafeMutablePointer<Int32>) -> Int32).self),
                accept: try symbol("tailscale_accept", as: (@convention(c) (Int32, UnsafeMutablePointer<Int32>) -> Int32).self),
                getRemoteAddr: try symbol("tailscale_getremoteaddr",
                                          as: (@convention(c) (Int32, Int32, UnsafeMutablePointer<CChar>, Int) -> Int32).self),
                loopback: try symbol("tailscale_loopback",
                                     as: (@convention(c) (Int32, UnsafeMutablePointer<CChar>, Int, UnsafeMutablePointer<CChar>,
                                                          UnsafeMutablePointer<CChar>) -> Int32).self),
                statusJSON: try symbol("tailscale_status_json",
                                       as: (@convention(c) (Int32, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32).self),
                errmsg: try symbol("tailscale_errmsg", as: (@convention(c) (Int32, UnsafeMutablePointer<CChar>, Int) -> Int32).self)))
        } catch let error as Unavailable {
            return .failure(error)
        } catch {
            return .failure(.loadFailed("\(error)"))
        }
    }
}
