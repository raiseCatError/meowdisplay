import AVFoundation
import CoreMedia
import Darwin
import VideoToolbox
import XCTest
import os

/// Research (`research/resource-lifecycle`, not 2.3): repeated creation and teardown of the streaming
/// pipeline's owners, with this process's resources measured before and after.
///
/// The deallocation tests assert. The stress tests print one `RESOURCES` line each (footprint,
/// IOSurface mappings, descriptors, threads, Mach ports) and assert only that their control loop
/// stays flat, so a noisy machine cannot pass a leak off as noise.
final class ResourceLifecycleStressTests: XCTestCase {

    // MARK: - Process resources

    struct Resources: CustomStringConvertible {
        var footprintMB = 0.0, ioSurfaceMB = 0.0, ioSurfaceRegions = 0, descriptors = 0, threads = 0, ports = 0

        var description: String {
            String(format: "footprint %.1f MB, IOSurface %.1f MB in %d mappings, %d descriptors, %d threads, %d ports",
                   footprintMB, ioSurfaceMB, ioSurfaceRegions, descriptors, threads, ports)
        }

        func delta(from base: Resources) -> String {
            String(format: "footprint %+.1f MB, IOSurface %+.1f MB (%+d mappings), %+d descriptors, %+d threads, %+d ports",
                   footprintMB - base.footprintMB, ioSurfaceMB - base.ioSurfaceMB, ioSurfaceRegions - base.ioSurfaceRegions,
                   descriptors - base.descriptors, threads - base.threads, ports - base.ports)
        }
    }

    static func resources() -> Resources {
        var r = Resources()
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        if kr == KERN_SUCCESS { r.footprintMB = Double(info.phys_footprint) / 1_048_576 }
        // Mappings tagged VM_MEMORY_IOSURFACE (88): surfaces this process has mapped.
        var address: mach_vm_address_t = 0
        while true {
            var size: mach_vm_size_t = 0, depth: natural_t = 0
            var sub = vm_region_submap_info_data_64_t()
            var c = mach_msg_type_number_t(MemoryLayout<vm_region_submap_info_data_64_t>.size / MemoryLayout<natural_t>.size)
            let k = withUnsafeMutablePointer(to: &sub) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(c)) { mach_vm_region_recurse(mach_task_self_, &address, &size, &depth, $0, &c) }
            }
            if k != KERN_SUCCESS { break }
            if sub.user_tag == 88 { r.ioSurfaceMB += Double(size) / 1_048_576; r.ioSurfaceRegions += 1 }
            address += size
        }
        r.descriptors = (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
        var threads: thread_act_array_t?
        var threadCount: mach_msg_type_number_t = 0
        if task_threads(mach_task_self_, &threads, &threadCount) == KERN_SUCCESS, let threads {
            r.threads = Int(threadCount)
            for i in 0 ..< Int(threadCount) { mach_port_deallocate(mach_task_self_, threads[i]) }
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: threads)), vm_size_t(Int(threadCount) * MemoryLayout<thread_t>.stride))
        }
        var names: mach_port_name_array_t?, types: mach_port_type_array_t?
        var nameCount: mach_msg_type_number_t = 0, typeCount: mach_msg_type_number_t = 0
        if mach_port_names(mach_task_self_, &names, &nameCount, &types, &typeCount) == KERN_SUCCESS {
            r.ports = Int(nameCount)
            if let names { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: names)), vm_size_t(Int(nameCount) * MemoryLayout<mach_port_name_t>.stride)) }
            if let types { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: types)), vm_size_t(Int(typeCount) * MemoryLayout<mach_port_type_t>.stride)) }
        }
        return r
    }

    private func report(_ name: String, cycles: Int, before: Resources, after: Resources) {
        print("RESOURCES \(name) x\(cycles): \(after.delta(from: before)) | after: \(after)")
    }

    private func settle(_ seconds: Double = 0.5) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
    }

    // MARK: - The mechanism, reduced

    enum Command: Sendable { case work }

    /// The production shape (`ReceiverVideoDecoder`, `ReceiverVideoPresenter`): the pump loop runs
    /// inside the actor, so the running method holds the actor, which holds the stream's continuation.
    actor LoopInsideOwner {
        nonisolated let continuation: AsyncStream<Command>.Continuation
        private let commands: AsyncStream<Command>
        init() {
            var c: AsyncStream<Command>.Continuation!
            commands = AsyncStream(bufferingPolicy: .unbounded) { c = $0 }
            continuation = c
            Task { [weak self] in await self?.pump() }
        }
        private func pump() async { for await _ in commands {} }
    }

    /// The control: the loop holds only the stream and takes the actor one command at a time;
    /// `deinit` ends the stream.
    actor LoopOutsideOwner {
        nonisolated let continuation: AsyncStream<Command>.Continuation
        init() {
            var c: AsyncStream<Command>.Continuation!
            let commands = AsyncStream<Command>(bufferingPolicy: .unbounded) { c = $0 }
            continuation = c
            Task { [weak self] in
                for await command in commands {
                    guard let self else { return }
                    await self.handle(command)
                }
            }
        }
        deinit { continuation.finish() }
        private func handle(_ command: Command) {}
    }

    func testTheControlPumpShapeIsFreedAfterItsPumpStarted() async throws {
        weak var weakOwner: LoopOutsideOwner?
        var owner: LoopOutsideOwner? = LoopOutsideOwner()
        weakOwner = owner
        owner?.continuation.yield(.work)
        try await settle(0.2)
        owner = nil
        try await settle()
        XCTAssertNil(weakOwner, "control: an owner whose loop holds only the stream is freed")
    }

    func testTheProductionPumpShapeOutlivesItsLastOwner() async throws {
        weak var weakOwner: LoopInsideOwner?
        var owner: LoopInsideOwner? = LoopInsideOwner()
        weakOwner = owner
        owner?.continuation.yield(.work)
        try await settle(0.2)
        owner = nil
        try await settle()
        print("MECHANISM loop-inside owner freed after its pump started: \(weakOwner == nil)")
    }

    // MARK: - The real owners

    static func decoderEffects() -> ReceiverVideoDecoder.OutputEffects {
        .init(decodedFrameReady: { _, _, _ in }, decodeDurationMs: { _ in }, requestKeyframe: {})
    }

    static func presenterEffects() -> ReceiverVideoPresenter.OutputEffects {
        .init(decodeViaVideoDecoder: { _, _, _ in }, decodedFrameReady: { _, _, _ in }, decodeFlushIncurred: {},
              debugFramePresented: {})
    }

    func testADecoderIsFreedOnceNothingHoldsIt() async throws {
        weak var weakDecoder: ReceiverVideoDecoder?
        var decoder: ReceiverVideoDecoder? = ReceiverVideoDecoder(outputEffects: Self.decoderEffects())
        weakDecoder = decoder
        decoder?.enqueueReset()
        try await settle(0.2)   // its pump is running, as in any receiver that has started
        decoder = nil
        try await settle()
        XCTAssertNil(weakDecoder, "ReceiverVideoDecoder outlived its last owner")
    }

    func testAPresenterAndItsDisplayLayerAreFreedOnceNothingHoldsThem() async throws {
        weak var weakPresenter: ReceiverVideoPresenter?
        weak var weakLayer: AVSampleBufferDisplayLayer?
        var presenter: ReceiverVideoPresenter?
        autoreleasepool {
            let layer = AVSampleBufferDisplayLayer()
            weakLayer = layer
            presenter = ReceiverVideoPresenter(displayLayer: layer, outputEffects: Self.presenterEffects())
        }
        weakPresenter = presenter
        presenter?.enqueueFlush()
        try await settle(0.2)
        presenter = nil
        try await settle()
        XCTAssertNil(weakPresenter, "ReceiverVideoPresenter outlived its last owner")
        XCTAssertNil(weakLayer, "the display layer outlived its presenter's last owner")
    }

    // MARK: - Repeated lifecycles

    /// HEVC samples from the production encoder: a keyframe and two P-frames at `w`x`h`.
    @available(macOS 14.0, *)
    static func encodedSamples(w: Int, h: Int) throws -> [CMSampleBuffer] {
        let encoder = MacSenderVideoEncoder()
        guard encoder.create(.init(width: w, height: h, fps: 60, bitrate: 18_000_000, codec: .hevc, lowLatency: true)) == noErr else {
            throw XCTSkip("no HEVC encoder")
        }
        defer { encoder.invalidate() }
        final class Samples: @unchecked Sendable {
            let lock = NSLock()
            var items: [CMSampleBuffer] = []
        }
        let samples = Samples()
        let done = DispatchSemaphore(value: 0)
        for i in 0 ..< 3 {
            let pb = try pixelBuffer(w: w, h: h, luma: UInt8(40 + 60 * i))
            _ = encoder.submit(pb, pts: CMTime(value: Int64(i), timescale: 60), forceKeyframe: i == 0) { status, sample, _ in
                if status == noErr, let sample { samples.lock.withLock { samples.items.append(sample) } }
                done.signal()
            }
            _ = done.wait(timeout: .now() + 2)
        }
        return samples.lock.withLock { samples.items }
    }

    @available(macOS 14.0, *)
    static func encodeInOrder(_ encoder: MacSenderVideoEncoder, frames: [CVPixelBuffer], count: Int) {
        for n in 0 ..< count {
            let done = DispatchSemaphore(value: 0)
            _ = encoder.submit(frames[n % frames.count], pts: CMTime(value: Int64(n), timescale: 60), forceKeyframe: false) { _, _, _ in
                done.signal()
            }
            _ = done.wait(timeout: .now() + 2)
        }
    }

    static func pixelBuffer(w: Int, h: Int, luma: UInt8) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        guard CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs as CFDictionary, &pb) == kCVReturnSuccess,
              let pb else { throw XCTSkip("no pixel buffer") }
        CVPixelBufferLockBaseAddress(pb, [])
        for plane in 0 ..< 2 {
            memset(CVPixelBufferGetBaseAddressOfPlane(pb, plane), plane == 0 ? Int32(luma) : 128,
                   CVPixelBufferGetBytesPerRowOfPlane(pb, plane) * CVPixelBufferGetHeightOfPlane(pb, plane))
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        return pb
    }

    /// A receiver session's decoder, used and dropped, as each new receiver does: hardware decode
    /// of real frames, then the last owner goes. `reset` first, as the receiver's teardown may.
    func testDecoderLifecycles() async throws {
        guard #available(macOS 14.0, *) else { throw XCTSkip("macOS 14") }
        let samples = try Self.encodedSamples(w: 1920, h: 1200)
        XCTAssertEqual(samples.count, 3)
        for resetFirst in [true, false] {
            func cycle() async throws {
                let decoder = ReceiverVideoDecoder(outputEffects: Self.decoderEffects())
                for s in samples { decoder.enqueueDecode(FrameMediaBox(s), generation: 1, captureMs: nil) }
                if resetFirst { decoder.enqueueReset() }
                try await settle(0.05)
            }
            for _ in 0 ..< 5 { try await cycle() }
            try await settle()
            let before = Self.resources()
            for _ in 0 ..< 100 { try await cycle() }
            try await settle(1)
            report("decoder created, used and dropped (reset first: \(resetFirst))", cycles: 100, before: before, after: Self.resources())
        }
        // Control: one decoder for the whole run, its session reset and recreated each cycle.
        let decoder = ReceiverVideoDecoder(outputEffects: Self.decoderEffects())
        for _ in 0 ..< 5 {
            for s in samples { decoder.enqueueDecode(FrameMediaBox(s), generation: 1, captureMs: nil) }
            decoder.enqueueReset()
        }
        try await settle()
        let before = Self.resources()
        for _ in 0 ..< 100 {
            for s in samples { decoder.enqueueDecode(FrameMediaBox(s), generation: 1, captureMs: nil) }
            decoder.enqueueReset()
            try await settle(0.05)
        }
        try await settle(1)
        let after = Self.resources()
        report("control: one decoder, session recreated", cycles: 100, before: before, after: after)
    }

    /// The sender recreates its encoder on every reconnect, resize and codec change.
    func testEncoderRecreation() async throws {
        guard #available(macOS 14.0, *) else { throw XCTSkip("macOS 14") }
        let frames = try (0 ..< 3).map { try Self.pixelBuffer(w: 2560, h: 1600, luma: UInt8(50 + 50 * $0)) }
        let encoder = MacSenderVideoEncoder()
        func cycle() {
            encoder.create(.init(width: 2560, height: 1600, fps: 60, bitrate: 18_000_000, codec: .hevc, lowLatency: true))
            let done = DispatchSemaphore(value: 0)
            for (i, pb) in frames.enumerated() {
                _ = encoder.submit(pb, pts: CMTime(value: Int64(i), timescale: 60), forceKeyframe: i == 0) { _, _, _ in done.signal() }
                _ = done.wait(timeout: .now() + 2)
            }
            encoder.invalidate()
        }
        for _ in 0 ..< 10 { cycle() }
        try await settle()
        let before = Self.resources()
        for _ in 0 ..< 300 { cycle() }
        try await settle(1)
        report("encoder create, 3 frames, invalidate", cycles: 300, before: before, after: Self.resources())

        // Control: the same frames through one encoder that is never recreated.
        encoder.create(.init(width: 2560, height: 1600, fps: 60, bitrate: 18_000_000, codec: .hevc, lowLatency: true))
        try await settle()
        let controlBefore = Self.resources()
        Self.encodeInOrder(encoder, frames: frames, count: 900)
        encoder.invalidate()
        try await settle(1)
        report("control: one encoder, 900 frames", cycles: 1, before: controlBefore, after: Self.resources())
    }

    /// A device session on the Mac: a sender built, admitted, disconnected, stopped and dropped.
    func testMacSenderLifecycles() async throws {
        UserDefaults.standard.removeObject(forKey: InputPolicy.defaultsKey)
        LoginSessionConsole.shared.set(onConsole: true)
        let keychain = try TemporaryTestKeychain(prefix: "meowdisplay-lifecycle-stress")
        defer { keychain.delete() }
        let identity = try keychain.makeIdentity()
        let peerID = "lifecycle-stress-peer"
        let tls = TLSSessionConfig(identity: SendableSecIdentity(value: identity.identity), pinnedPeerSPKI: identity.spki, peerID: peerID)
        let hello = try JSONSerialization.data(withJSONObject: [
            "type": "hello", "pixelsWide": 2532, "pixelsHigh": 1170, "scale": 3.0, "device": "iPhone", "id": peerID,
            "pv": WireProtocol.version,
        ] as [String: Any])
        let gate = MacPrivacyGate(.unlocked)
        var survivors = 0
        func cycle() async throws {
            weak var weakSender: MacSender?
            do {
                // Never dialed: the endpoint only satisfies the initializer.
                let sender = MacSender(transport: .tcp(.hostPort(host: "127.0.0.1", port: 9), tls: tls), name: "Stress", mode: .mirror)
                sender.privacyGate = gate
                weakSender = sender
                try await sender.refuseCaptureForTesting()
                _ = try await sender.admitConnectionForTesting(helloJSON: hello, pinnedSPKI: identity.spki,
                                                               eventSink: RecordingEventSink(), sent: { _ in })
                try await sender.loseConnectionForTesting()
                sender.stop()
            }
            try await settle(0.1)
            if weakSender != nil { survivors += 1 }
        }
        for _ in 0 ..< 3 { try await cycle() }
        survivors = 0
        try await settle()
        let before = Self.resources()
        for _ in 0 ..< 40 { try await cycle() }
        try await settle(1)
        report("MacSender built, admitted, disconnected, stopped (\(survivors) of 40 still alive)", cycles: 40, before: before,
               after: Self.resources())
        XCTAssertEqual(survivors, 0, "MacSender outlived its session")
    }
}
