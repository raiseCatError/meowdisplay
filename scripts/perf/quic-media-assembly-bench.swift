// Host benchmark of how the receiver deframes a QUIC media stream (QUICFrameAssembler, in
// Shared/QUICTransportProtocol.swift), driven the way ReceiverFramePipeline.ingestQUICMedia drives it:
// one assembler per channel kept in a dictionary, one call per received chunk of
// QUICFrameLimits.receiveChunkBytes. Optimized build, like the app:
//
//   xcrun swiftc -O -parse-as-library Shared/QUICTransportProtocol.swift scripts/perf/quic-media-assembly-bench.swift -o bench && ./bench
//
// "copy" is the call pattern before the fix: the assembler is copied out of the dictionary, appended
// to, and written back. While the dictionary still holds the original, the buffered Data is shared,
// so every append copies everything buffered so far: a frame spanning k chunks costs O(k²) bytes.
// "in place" takes the assembler out of the dictionary first, so its buffer is uniquely referenced.
import Foundation

// The two names QUICTransportProtocol.swift takes from Shared/Protocol.swift, so it builds alone.
enum WireCrypto { static let tlsPort: UInt16 = 0 }
enum WireMessage { static let videoState = "videoState"; static let streamCodecState = "streamCodecState" }

enum Pattern: String, CaseIterable { case copy = "copy", inPlace = "in place" }

/// One stream's bytes: `count` frames of `size` random bytes, each behind its 4-byte length.
func stream(frameSize size: Int, count: Int) -> Data {
    var generator = SystemRandomNumberGenerator()
    var out = Data()
    for _ in 0..<count {
        var payload = Data(count: size)
        payload.withUnsafeMutableBytes { raw in
            for i in 0..<raw.count { raw[i] = UInt8.random(in: 1...255, using: &generator) }
        }
        out.append(QUICFrameAssembler.frame(payload))
    }
    return out
}

/// Feeds `bytes` in receive-sized chunks and returns the frames delivered, checking each against `size`.
func run(_ pattern: Pattern, _ bytes: Data, frameSize size: Int) -> Int {
    var assemblers: [UInt8: QUICFrameAssembler] = [:]
    let key = TransportChannel.video.rawValue
    var delivered = 0
    var offset = 0
    while offset < bytes.count {
        let chunk = bytes.subdata(in: offset..<min(offset + QUICFrameLimits.receiveChunkBytes, bytes.count))
        offset += chunk.count
        var assembler: QUICFrameAssembler
        switch pattern {
        case .copy: assembler = assemblers[key] ?? QUICFrameAssembler(channel: .video)
        case .inPlace: assembler = assemblers.removeValue(forKey: key) ?? QUICFrameAssembler(channel: .video)
        }
        let frames = try! assembler.append(chunk)
        assemblers[key] = assembler
        for frame in frames {
            precondition(frame.count == size, "a frame came out with the wrong size")
            delivered += 1
        }
    }
    return delivered
}

@main
struct Bench {
    static func main() {
        let cases: [(name: String, size: Int, count: Int)] = [
            ("P-frame 40 KB", 40_000, 400),
            ("keyframe 1.5 MB", 1_500_000, 20),
            ("keyframe 6 MB", 6_000_000, 6),
        ]
        print("chunk \(QUICFrameLimits.receiveChunkBytes) bytes, best of 5, per frame")
        for c in cases {
            let bytes = stream(frameSize: c.size, count: c.count)
            var line = "\(c.name):"
            var best: [Pattern: Double] = [:]
            for pattern in Pattern.allCases {
                var times: [Double] = []
                for _ in 0..<5 {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let delivered = run(pattern, bytes, frameSize: c.size)
                    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start)
                    precondition(delivered == c.count, "\(pattern.rawValue) delivered \(delivered) of \(c.count)")
                    times.append(elapsed / Double(c.count))
                }
                best[pattern] = times.min()!
                line += " \(pattern.rawValue) \(format(best[pattern]!))"
            }
            line += String(format: " (%.1f×)", best[.copy]! / best[.inPlace]!)
            print(line)
        }
        print("held after a 6 MB keyframe with the next frame partly received: \(retainedAfterKeyframe() / 1024) KiB")
    }

    /// Heap still held by one assembler after a 6 MB keyframe and the start of the next frame, as
    /// when a frame straddles two reads.
    static func retainedAfterKeyframe() -> Int {
        var bytes = stream(frameSize: 6_000_000, count: 1)
        bytes.append(stream(frameSize: 40_000, count: 1).prefix(1_000))
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        let before = statistics.size_in_use
        var assembler: QUICFrameAssembler? = QUICFrameAssembler(channel: .video)
        var offset = 0
        while offset < bytes.count {
            let chunk = bytes.subdata(in: offset..<min(offset + QUICFrameLimits.receiveChunkBytes, bytes.count))
            offset += chunk.count
            _ = try! assembler!.append(chunk)
        }
        malloc_zone_statistics(nil, &statistics)
        let retained = statistics.size_in_use - before
        precondition(assembler!.bufferedByteCount == 1_000)
        withExtendedLifetime(bytes) {}
        assembler = nil
        return retained
    }

    static func format(_ ns: Double) -> String {
        ns >= 1_000_000 ? String(format: "%.2f ms", ns / 1_000_000) : String(format: "%.1f µs", ns / 1_000)
    }
}
