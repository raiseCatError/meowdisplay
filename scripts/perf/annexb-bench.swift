// Host benchmark of the receiver's per-frame Annex-B split (Shared/AnnexBSplitter.swift), against
// the byte-by-byte scan it replaced (kept below as the reference). Optimized build, like the app:
//
//   xcrun swiftc -O -parse-as-library Shared/AnnexBSplitter.swift scripts/perf/annexb-bench.swift -o bench && ./bench
//
// Frames: a telemetry prefix, SPS, PPS and one slice of random bytes (a coded slice has no start
// code inside it), at three sizes: a P-frame, a 1080p-class keyframe and a large-panel keyframe.
import Foundation

/// The split as ReceiverFramePipeline did it before (dev 83d3b467), verbatim but for the types.
func referenceSplit(_ data: Data) -> AnnexBSplitter.Split {
    var nalus: [Data] = []
    var metaPrefix: Data?
    data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
        let bytes = raw.bindMemory(to: UInt8.self)
        var naluStart: Int? = nil
        var firstSC: Int? = nil
        var i = 0
        while i + 4 <= bytes.count {
            if bytes[i] == 0, bytes[i+1] == 0, bytes[i+2] == 0, bytes[i+3] == 1 {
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

func frame(sliceBytes: Int, seed: UInt64) -> Data {
    var state = seed
    func next() -> UInt8 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return UInt8(truncatingIfNeeded: state >> 33)
    }
    var data = Data("{\"cap\":123456.789,\"snd\":123460.012}".utf8)
    let startCode: [UInt8] = [0, 0, 0, 1]
    data.append(contentsOf: startCode + [0x67, 0x64, 0x00, 0x28, 0xAC, 0xD9, 0x40, 0x78])   // SPS
    data.append(contentsOf: startCode + [0x68, 0xEB, 0xE3, 0xCB, 0x22, 0xC0])               // PPS
    data.append(contentsOf: startCode + [0x65])
    var slice = [UInt8](repeating: 0, count: sliceBytes)
    for k in 0..<sliceBytes { slice[k] = next() }
    // Emulation prevention: a coded slice never holds 00 00 00..03.
    for k in 2..<sliceBytes where slice[k - 2] == 0 && slice[k - 1] == 0 && slice[k] <= 3 { slice[k] = 4 }
    data.append(contentsOf: slice)
    return data
}

@main
struct Bench {
    static func main() {
        let cases: [(String, Int, Int)] = [("P-frame 40 KB", 40_000, 4_000), ("keyframe 1.5 MB", 1_500_000, 200),
                                           ("keyframe 6 MB", 6_000_000, 50)]
        print("frame | iterations | reference µs/frame | new µs/frame | reference MB/s | new MB/s | speed-up")
        for (name, size, iterations) in cases {
            let data = frame(sliceBytes: size, seed: UInt64(size))
            precondition(referenceSplit(data) == AnnexBSplitter.split(data), "different split")
            func time(_ body: (Data) -> AnnexBSplitter.Split) -> Double {
                var best = Double.infinity
                for _ in 0..<5 {
                    let start = DispatchTime.now().uptimeNanoseconds
                    var units = 0
                    for _ in 0..<iterations { units &+= body(data).nalus.count }
                    precondition(units == 3 * iterations)
                    best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / Double(iterations) / 1_000)
                }
                return best
            }
            let old = time(referenceSplit)
            let new = time(AnnexBSplitter.split)
            let mb = Double(data.count) / 1_048_576
            print(String(format: "%@ | %d | %.1f | %.1f | %.0f | %.0f | %.1f×", name, iterations, old, new,
                         mb / (old / 1e6), mb / (new / 1e6), old / new))
        }
    }
}
