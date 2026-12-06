import XCTest

/// `AnnexBSplitter` jumps between zero bytes with memchr; it must find exactly the start codes, units
/// and prefix the byte-by-byte scan it replaced found (kept here as the reference). Speed:
/// scripts/perf/annexb-bench.swift (PERFORMANCE.md).
final class AnnexBSplitterTests: XCTestCase {
    /// ReceiverFramePipeline's split before the change (dev 83d3b467).
    private func reference(_ data: Data) -> AnnexBSplitter.Split {
        var nalus: [Data] = []
        var metaPrefix: Data?
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            var naluStart: Int?
            var firstSC: Int?
            var i = 0
            while i + 4 <= bytes.count {
                if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 0, bytes[i + 3] == 1 {
                    if firstSC == nil { firstSC = i }
                    if let s = naluStart, s < i { nalus.append(Data(bytes[s..<i])) }
                    naluStart = i + 4
                    i += 4
                } else {
                    i += 1
                }
            }
            if let s = naluStart, s < bytes.count { nalus.append(Data(bytes[s...])) }
            if let f = firstSC, f > 0 { metaPrefix = Data(bytes[0..<f]) }
        }
        return AnnexBSplitter.Split(prefix: metaPrefix, nalus: nalus)
    }

    private let sc: [UInt8] = [0, 0, 0, 1]

    func testAFrameSplitsIntoPrefixAndUnits() {
        let prefix = Array("{\"cap\":1.5,\"snd\":2}".utf8)
        let data = Data(prefix + sc + [0x67, 1, 2] + sc + [0x68, 3] + sc + [0x65, 0, 0, 4, 9])
        let split = AnnexBSplitter.split(data)
        XCTAssertEqual(split.prefix, Data(prefix))
        XCTAssertEqual(split.nalus, [Data([0x67, 1, 2]), Data([0x68, 3]), Data([0x65, 0, 0, 4, 9])])
    }

    func testEdgeCasesMatchTheReference() {
        let cases: [[UInt8]] = [
            [], [0], [0, 0, 0], [0, 0, 0, 1], sc + sc, sc + [5] + sc, [0, 0, 0, 0, 1, 7],
            [9, 0, 0, 0, 1], [0, 0, 0, 1, 0, 0, 0, 1, 0], sc + [1, 0, 0, 0], sc + [1, 0, 0, 0, 0, 1, 2],
            [0, 0, 1, 0, 0, 0, 1, 3], [0, 0, 0, 2, 0, 0, 0, 1, 4], Array(repeating: 0, count: 9) + [1, 6],
            sc + [0x65] + Array(repeating: 0, count: 7),
        ]
        for bytes in cases {
            XCTAssertEqual(AnnexBSplitter.split(Data(bytes)), reference(Data(bytes)), "\(bytes)")
        }
        XCTAssertEqual(AnnexBSplitter.split(Data([0, 0, 0, 0, 1, 7])).nalus, [Data([7])])
        XCTAssertNil(AnnexBSplitter.split(Data(sc + [5])).prefix, "no prefix before a leading start code")
    }

    /// Random frames heavy in zeros and planted start codes (at the ends, back to back, after runs
    /// of zeros), and slices of a larger buffer (a nonzero start index).
    func testRandomFramesMatchTheReference() {
        var generator = SystemRandomNumberGenerator()
        for round in 0..<3_000 {
            var bytes: [UInt8] = []
            let pieces = Int.random(in: 0...12, using: &generator)
            for _ in 0..<pieces {
                switch Int.random(in: 0..<6, using: &generator) {
                case 0: bytes += sc
                case 1: bytes += Array(repeating: 0, count: Int.random(in: 1...5, using: &generator))
                case 2: bytes += [0, 0, 1]
                default:
                    bytes += (0..<Int.random(in: 0...40, using: &generator)).map { _ in
                        UInt8.random(in: 0...3, using: &generator) == 0 ? 0 : UInt8.random(in: 0...255, using: &generator)
                    }
                }
            }
            let data = Data(bytes)
            XCTAssertEqual(AnnexBSplitter.split(data), reference(data), "round \(round): \(bytes)")
            if bytes.count > 2 {
                let slice = data[1..<(data.count - 1)]
                XCTAssertEqual(AnnexBSplitter.split(slice), reference(Data(slice)), "slice, round \(round)")
            }
        }
    }
}
