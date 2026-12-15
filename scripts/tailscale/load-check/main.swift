// Loads MeowTailnet.framework from a built Mac app the way the app does (Shared/TailnetLibrary.swift,
// compiled in unchanged) and reports what loading costs. Starts no node: nothing here signs in,
// listens or opens a network connection. Built and run by scripts/tailscale/load-check.sh.
//
//   load-check present APP       the app's framework is found, isn't loaded until load(), then
//                                loads with every symbol; tailscale_new/close round trip
//   load-check absent APP        a build without it: notInThisBuild, nothing loaded
//   load-check broken BINARY     a damaged or incompatible framework binary: a failure value, no crash
//   load-check missing-symbol BINARY   a library without the whole C API: missingSymbol

import Darwin
import Foundation

func footprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : 0
}

func threadCount() -> Int {
    var threads: thread_act_array_t?
    var count: mach_msg_type_number_t = 0
    guard task_threads(mach_task_self_, &threads, &count) == KERN_SUCCESS, let threads else { return -1 }
    vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: threads)),
                  vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
    return Int(count)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: load-check: \(message)\n".utf8))
    exit(1)
}

func mib(_ bytes: UInt64) -> String { String(format: "%.1f MiB", Double(bytes) / 1_048_576) }

let arguments = CommandLine.arguments
guard arguments.count == 3 else { fail("usage: load-check present|absent|broken|missing-symbol PATH") }
let mode = arguments[1], path = arguments[2]
#if arch(arm64)
let arch = "arm64"
#else
let arch = "x86_64"
#endif

switch mode {
case "present", "absent":
    guard let bundle = Bundle(url: URL(fileURLWithPath: path)) else { fail("\(path) is not a bundle") }
    if TailnetLibrary.isLoaded { fail("MeowTailnet is loaded before anything asked for it") }
    let found = TailnetLibrary.bundledBinaryURL(bundle: bundle)
    if mode == "absent" {
        if let found { fail("found \(found.path) in a build without the framework") }
        guard case .failure(.notInThisBuild) = TailnetLibrary.load(bundle: bundle) else {
            fail("load() in a build without the framework did not report notInThisBuild")
        }
        if TailnetLibrary.isLoaded { fail("MeowTailnet is loaded after a failed load()") }
        print("ok \(arch) absent: notInThisBuild, nothing loaded")
        break
    }
    guard let found else { fail("TailnetLibrary.bundledBinaryURL found no framework in \(path)") }
    let before = footprint(), threadsBefore = threadCount()
    let start = Date()
    let api: TailnetLibraryAPI
    switch TailnetLibrary.load(bundle: bundle) {
    case .success(let loaded): api = loaded
    case .failure(let error): fail("load() failed: \(error)")
    }
    let loadSeconds = Date().timeIntervalSince(start)
    guard TailnetLibrary.isLoaded else { fail("load() succeeded but dyld has no MeowTailnet image") }
    // Let the Go runtime's start-up threads settle before measuring.
    Thread.sleep(forTimeInterval: 1)
    let afterLoad = footprint(), threadsAfterLoad = threadCount()
    let handle = api.new()
    guard handle > 0 else { fail("tailscale_new returned \(handle)") }
    let afterNew = footprint()
    guard api.close(handle) == 0 else { fail("tailscale_close failed") }
    print("ok \(arch) present: \(found.path.replacingOccurrences(of: path + "/", with: ""))")
    print("   load \(String(format: "%.0f", loadSeconds * 1000)) ms; footprint \(mib(before)) -> \(mib(afterLoad)) loaded"
          + " (+\(mib(afterLoad &- before))) -> \(mib(afterNew)) after tailscale_new; threads \(threadsBefore) -> \(threadsAfterLoad)")
case "broken", "missing-symbol":
    let result = TailnetLibrary.load(frameworkBinary: URL(fileURLWithPath: path))
    switch (mode, result) {
    case ("broken", .failure(.loadFailed(let reason))):
        print("ok \(arch) broken: loadFailed (\(reason.prefix(80))...)")
    case ("missing-symbol", .failure(.missingSymbol(let name))):
        print("ok \(arch) missing-symbol: missingSymbol(\(name))")
    default:
        fail("\(mode): unexpected result \(result)")
    }
default:
    fail("unknown mode \(mode)")
}
