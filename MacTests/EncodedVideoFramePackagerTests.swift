import CoreMedia
import XCTest

/// The sender's per-frame packaging (`EncodedVideoFramePackager`, `MacSender.package`) produces
/// exactly the bytes of the path it replaced (kept below), and what it produces is what the
/// receiver's parser (`AnnexBSplitter`) reads back.
final class EncodedVideoFramePackagerTests: XCTestCase {
    private static let startCode: [UInt8] = [0, 0, 0, 1]

    /// MacSender before (dev 83d3b467): annexB(from:), the telemetry prefix, QUICFrameAssembler.frame.
    private func reference(prefix: Data, parameterSets: [Data], avcc: Data) -> Data {
        let total = avcc.count
        var out = Data(capacity: total + 128)
        for set in parameterSets {
            out.append(contentsOf: Self.startCode)
            out.append(set)
        }
        avcc.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var offset = 0
            while offset + 4 <= total {
                var nalLen: UInt32 = 0
                memcpy(&nalLen, raw.baseAddress! + offset, 4)
                nalLen = CFSwapInt32BigToHost(nalLen)
                offset += 4
                guard offset + Int(nalLen) <= total else { break }
                out.append(contentsOf: Self.startCode)
                out.append(Data(bytes: raw.baseAddress! + offset, count: Int(nalLen)))
                offset += Int(nalLen)
            }
        }
        var framed = prefix
        framed.append(out)
        return QUICFrameAssembler.frame(framed)
    }

    private func packaged(prefix: Data, parameterSets: [Data], avcc: Data) -> EncodedVideoFramePackager.Packaged {
        let buffers = parameterSets.map { set -> UnsafeMutableRawBufferPointer in
            let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: max(set.count, 1), alignment: 1)
            buffer.copyBytes(from: set)
            return buffer
        }
        defer { buffers.forEach { $0.deallocate() } }
        let sets = zip(buffers, parameterSets).map { UnsafeRawBufferPointer(start: $0.0.baseAddress, count: $0.1.count) }
        return avcc.withUnsafeBytes { EncodedVideoFramePackager.package(prefix: prefix, parameterSets: sets, avcc: $0) }
    }

    private func lengthPrefixed(_ units: [Data]) -> Data {
        var out = Data()
        for unit in units {
            var length = UInt32(unit.count).bigEndian
            out.append(Data(bytes: &length, count: 4))
            out.append(unit)
        }
        return out
    }

    private let prefix = Data("{\"cap\":1765000000000,\"snd\":1765000000004}".utf8)
    private let sps = Data([0x67, 0x42, 0x00, 0x0A, 0xF8, 0x41, 0xA2])
    private let pps = Data([0x68, 0xCE, 0x3C, 0x80])

    func testEdgeCasesMatchTheOldPath() {
        let unit = Data([0x65, 0x88, 0x84, 0x00, 0x10, 0xFF])
        var truncated = lengthPrefixed([unit])
        truncated.append(contentsOf: [0, 0, 0, 9, 0x41, 0x9A])      // says 9 bytes, has 2
        var shortTail = lengthPrefixed([unit, unit])
        shortTail.append(contentsOf: [0, 0])                       // fewer than 4 bytes left
        let cases: [(String, [Data], Data)] = [
            ("empty sample", [], Data()),
            ("one unit", [], lengthPrefixed([unit])),
            ("keyframe", [sps, pps], lengthPrefixed([unit])),
            ("HEVC-like three sets", [Data([0x40, 0x01]), sps, pps], lengthPrefixed([unit, unit])),
            ("zero-length unit", [], lengthPrefixed([Data(), unit])),
            ("truncated last unit", [sps, pps], truncated),
            ("short tail", [], shortTail),
            ("huge length", [], Data([0xFF, 0xFF, 0xFF, 0xFF, 1, 2, 3])),
            ("empty parameter set", [Data(), pps], lengthPrefixed([unit])),
        ]
        for (name, sets, avcc) in cases {
            let expected = reference(prefix: prefix, parameterSets: sets, avcc: avcc)
            let result = packaged(prefix: prefix, parameterSets: sets, avcc: avcc)
            XCTAssertEqual(result.wireFrame, expected, name)
            XCTAssertEqual(result.annexBByteCount, expected.count - 4 - prefix.count, name)
        }
    }

    func testRandomSamplesMatchTheOldPath() {
        var state: UInt64 = 0x5EED
        func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state >> 33
        }
        for round in 0..<2_000 {
            let units = (0..<Int(next() % 6)).map { _ in
                Data((0..<Int(next() % 300)).map { _ in UInt8(truncatingIfNeeded: next()) })
            }
            var avcc = lengthPrefixed(units)
            if next() % 4 == 0 { avcc.append(contentsOf: (0..<Int(next() % 8)).map { _ in UInt8(truncatingIfNeeded: next()) }) }
            let sets = next() % 2 == 0 ? [sps, pps] : []
            let expected = reference(prefix: prefix, parameterSets: sets, avcc: avcc)
            XCTAssertEqual(packaged(prefix: prefix, parameterSets: sets, avcc: avcc).wireFrame, expected, "round \(round)")
        }
    }

    // MARK: - MacSender.package on real CoreMedia samples

    private func formatDescription() -> CMVideoFormatDescription {
        var desc: CMVideoFormatDescription!
        sps.withUnsafeBytes { spsBuf in
            pps.withUnsafeBytes { ppsBuf in
                let pointers = [spsBuf.bindMemory(to: UInt8.self).baseAddress!, ppsBuf.bindMemory(to: UInt8.self).baseAddress!]
                let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: pointers,
                    parameterSetSizes: [sps.count, pps.count], nalUnitHeaderLength: 4, formatDescriptionOut: &desc)
                precondition(status == noErr, "format description: \(status)")
            }
        }
        return desc
    }

    /// A block buffer of `pieces`, each its own memory block: one piece is contiguous, more are not.
    private func sample(_ pieces: [Data], format: CMVideoFormatDescription) -> CMSampleBuffer {
        var block: CMBlockBuffer?
        precondition(CMBlockBufferCreateEmpty(allocator: kCFAllocatorDefault, capacity: 0, flags: 0,
                                              blockBufferOut: &block) == noErr)
        for piece in pieces {
            var part: CMBlockBuffer?
            precondition(CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: piece.count, blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil, offsetToData: 0, dataLength: piece.count, flags: 0, blockBufferOut: &part) == noErr)
            piece.withUnsafeBytes {
                _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: part!, offsetIntoDestination: 0,
                                                  dataLength: piece.count)
            }
            precondition(CMBlockBufferAppendBufferReference(block!, targetBBuf: part!, offsetToData: 0,
                                                            dataLength: piece.count, flags: 0) == noErr)
        }
        var sample: CMSampleBuffer!
        var size = [pieces.reduce(0) { $0 + $1.count }]
        precondition(CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size,
            sampleBufferOut: &sample) == noErr)
        return sample
    }

    func testContiguousAndSegmentedSamplesGiveTheSameFrame() throws {
        let units = [Data([0x65] + (0..<5_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }),
                     Data([0x65] + (0..<777).map { UInt8(truncatingIfNeeded: $0 &* 7) })]
        let avcc = lengthPrefixed(units)
        let format = formatDescription()
        let expected = reference(prefix: prefix, parameterSets: [sps, pps], avcc: avcc)
        let whole = try XCTUnwrap(MacSender.package(sample([avcc], format: format), codec: .h264, keyframe: true, prefix: prefix))
        XCTAssertEqual(whole.wireFrame, expected)
        // Split inside a length field and inside a unit: the old path read past the first segment.
        let segmented = try XCTUnwrap(MacSender.package(sample([avcc.prefix(2), avcc.dropFirst(2).prefix(3_001),
                                                                 avcc.dropFirst(3_003)].map { Data($0) }, format: format),
                                                         codec: .h264, keyframe: true, prefix: prefix))
        XCTAssertEqual(segmented.wireFrame, expected)
        // Not a keyframe: no parameter sets.
        let delta = try XCTUnwrap(MacSender.package(sample([avcc], format: format), codec: .h264, keyframe: false, prefix: prefix))
        XCTAssertEqual(delta.wireFrame, reference(prefix: prefix, parameterSets: [], avcc: avcc))
    }

    func testTheReceiverReadsBackWhatWasPackaged() throws {
        let units = [Data([0x06, 0x05, 0x01]), Data([0x65, 0x88, 0x84, 0x00, 0x10, 0xFF, 0xFE])]
        let frame = packaged(prefix: prefix, parameterSets: [sps, pps], avcc: lengthPrefixed(units)).wireFrame
        var assembler = QUICFrameAssembler(channel: .video)
        let payloads = try assembler.append(frame)
        XCTAssertEqual(payloads.count, 1)
        let split = AnnexBSplitter.split(try XCTUnwrap(payloads.first))
        XCTAssertEqual(split.prefix, prefix)
        XCTAssertEqual(split.nalus, [sps, pps] + units)
    }
}
