// Host benchmark of the sender's per-frame packaging (Mac/EncodedVideoFramePackager.swift) against
// the path it replaced (kept below as the reference): AVCC to Annex B, the telemetry prefix and the
// 4-byte length prefix. Optimized build, like the app:
//
//   xcrun swiftc -O -parse-as-library Mac/EncodedVideoFramePackager.swift scripts/perf/sender-packaging-bench.swift -o bench && ./bench
//
// Samples: AVCC data of random slice bytes (one slice, or several as a multi-slice encoder emits),
// keyframes with an SPS and a PPS. Every case first checks that both paths produce the same bytes.
import Foundation

let startCode: [UInt8] = [0, 0, 0, 1]

/// MacSender before (dev 83d3b467): annexB(from:) on the sample's bytes, then `framed` (prefix +
/// Annex B), then QUICFrameAssembler.frame in sendFramed. Verbatim but for the CoreMedia types.
func reference(prefix: String, parameterSets: [Data], avcc: Data) -> Data {
    let total = avcc.count
    var out = Data(capacity: total + 128)
    for set in parameterSets {
        out.append(contentsOf: startCode)
        set.withUnsafeBytes { out.append(Data(bytes: $0.baseAddress!, count: set.count)) }
    }
    avcc.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
        var offset = 0
        while offset + 4 <= total {
            var nalLen: UInt32 = 0
            memcpy(&nalLen, raw.baseAddress! + offset, 4)
            nalLen = CFSwapInt32BigToHost(nalLen)
            offset += 4
            guard offset + Int(nalLen) <= total else { break }
            out.append(contentsOf: startCode)
            out.append(Data(bytes: raw.baseAddress! + offset, count: Int(nalLen)))
            offset += Int(nalLen)
        }
    }
    var framed = Data(prefix.utf8)
    framed.append(out)
    var header = UInt32(framed.count).bigEndian
    var frame = Data(bytes: &header, count: 4)
    frame.append(framed)
    return frame
}

/// Parameter sets in memory that outlives every call, as a format description's are.
func stable(_ sets: [Data]) -> [UnsafeRawBufferPointer] {
    sets.map { set in
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: set.count, alignment: 1)
        buffer.copyBytes(from: set)
        return UnsafeRawBufferPointer(buffer)
    }
}

func packaged(prefix: String, parameterSets: [UnsafeRawBufferPointer], avcc: Data) -> Data {
    avcc.withUnsafeBytes { raw in
        EncodedVideoFramePackager.package(prefix: Data(prefix.utf8), parameterSets: parameterSets, avcc: raw).wireFrame
    }
}

func randomBytes(_ count: Int, seed: inout UInt64) -> Data {
    var data = Data(count: count)
    data.withUnsafeMutableBytes { raw in
        for i in 0..<count {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            raw[i] = UInt8(truncatingIfNeeded: seed >> 33)
        }
    }
    return data
}

func avcc(sliceBytes: Int, slices: Int, seed: UInt64) -> Data {
    var seed = seed
    var out = Data()
    for i in 0..<slices {
        let count = sliceBytes / slices + (i == 0 ? sliceBytes % slices : 0)
        var unit = randomBytes(count, seed: &seed)
        unit[0] = 0x41
        var length = UInt32(count).bigEndian
        out.append(Data(bytes: &length, count: 4))
        out.append(unit)
    }
    return out
}

func bestOf(_ runs: Int, iterations: Int, _ body: () -> Int) -> Double {
    var best = Double.infinity
    var sink = 0
    for _ in 0..<runs {
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations { sink &+= body() }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(iterations)
        best = min(best, elapsed)
    }
    if sink == 42 { print("") }
    return best / 1000   // µs
}

@main
struct Bench {
    static func main() {
        let prefix = "{\"cap\":1765000000000,\"snd\":1765000000004}"
        let sps = Data([0x67, 0x64, 0x00, 0x33, 0xAC, 0x34, 0xE4, 0x02, 0x80, 0x2D, 0xD8, 0x08, 0x80, 0x00, 0x00, 0x03, 0x00, 0x80])
        let pps = Data([0x68, 0xEE, 0x3C, 0xB0])
        let cases: [(String, Int, Int, [Data], Int)] = [
            ("P-frame 40 KB, 1 slice", 40_000, 1, [], 20_000),
            ("P-frame 40 KB, 4 slices", 40_000, 4, [], 20_000),
            ("keyframe 1.5 MB, 1 slice", 1_500_000, 1, [sps, pps], 400),
            ("keyframe 1.5 MB, 8 slices", 1_500_000, 8, [sps, pps], 400),
            ("keyframe 6 MB, 1 slice", 6_000_000, 1, [sps, pps], 100),
        ]
        print("| Sample | Before | After | Speed-up |")
        print("| --- | ---: | ---: | ---: |")
        for (name, bytes, slices, sets, iterations) in cases {
            let sample = avcc(sliceBytes: bytes, slices: slices, seed: UInt64(bytes + slices))
            let old = reference(prefix: prefix, parameterSets: sets, avcc: sample)
            let stableSets = stable(sets)
            let new = packaged(prefix: prefix, parameterSets: stableSets, avcc: sample)
            guard old == new else { fatalError("\(name): the two paths differ") }
            let before = bestOf(5, iterations: iterations) { reference(prefix: prefix, parameterSets: sets, avcc: sample).count }
            let after = bestOf(5, iterations: iterations) { packaged(prefix: prefix, parameterSets: stableSets, avcc: sample).count }
            print(String(format: "| %@ | %.1f µs | %.1f µs | %.1f× |", name, before, after, before / after))
        }
    }
}
