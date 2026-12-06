import Foundation

/// The wire frame of one encoded video sample, built in one allocation and one copy of the encoded
/// bytes: a 4-byte big-endian length (the TCP framing, reused per QUIC stream:
/// `QUICFrameAssembler.frame`), the telemetry prefix, then the sample in Annex B, a keyframe led by
/// its parameter sets.
///
/// It replaces `annexB(from:)` + prefix append + `QUICFrameAssembler.frame`, which together copied
/// every encoded byte about four times (a temporary `Data` per NAL unit, its append, the prefix
/// append, the length-prefix append) and grew each buffer by reallocation. The bytes produced are
/// identical, including when the sample ends in a truncated NAL unit: units up to it are kept, the
/// rest is dropped, as before. `scripts/perf/sender-packaging-bench.swift` measures both.
enum EncodedVideoFramePackager {
    static let startCode: [UInt8] = [0, 0, 0, 1]

    struct Packaged: Equatable {
        /// Length prefix, telemetry prefix and Annex B: what goes on the media channel.
        let wireFrame: Data
        /// The Annex B part alone (what the sender's encoder statistics count).
        let annexBByteCount: Int
    }

    /// - Parameters:
    ///   - prefix: the telemetry JSON (`{"cap":…,"snd":…}`).
    ///   - parameterSets: SPS/PPS (H.264) or VPS/SPS/PPS (HEVC), keyframes only; empty otherwise.
    ///   - avcc: the sample's data, NAL units each behind a 4-byte big-endian length.
    static func package(prefix: Data, parameterSets: [UnsafeRawBufferPointer],
                        avcc: UnsafeRawBufferPointer) -> Packaged {
        // Pass 1: the NAL units a conversion keeps (it stops at the first that overruns the sample).
        var units: [Range<Int>] = []
        var offset = 0
        while offset + 4 <= avcc.count {
            let length = Int(UInt32(avcc[offset]) << 24 | UInt32(avcc[offset + 1]) << 16
                             | UInt32(avcc[offset + 2]) << 8 | UInt32(avcc[offset + 3]))
            offset += 4
            guard length <= avcc.count - offset else { break }
            units.append(offset..<offset + length)
            offset += length
        }
        let annexBCount = parameterSets.reduce(0) { $0 + startCode.count + $1.count }
            + units.reduce(0) { $0 + startCode.count + $1.count }
        let payloadCount = prefix.count + annexBCount
        precondition(payloadCount <= Int(UInt32.max), "a video frame larger than the wire framing allows")

        // Pass 2: each byte copied once into a buffer of exactly the right size.
        var frame = Data(capacity: 4 + payloadCount)
        let length = UInt32(payloadCount)
        frame.append(contentsOf: [UInt8(length >> 24), UInt8(truncatingIfNeeded: length >> 16),
                                  UInt8(truncatingIfNeeded: length >> 8), UInt8(truncatingIfNeeded: length)])
        frame.append(prefix)
        for set in parameterSets {
            frame.append(contentsOf: startCode)
            append(set, to: &frame)
        }
        for unit in units {
            frame.append(contentsOf: startCode)
            append(UnsafeRawBufferPointer(rebasing: avcc[unit]), to: &frame)
        }
        return Packaged(wireFrame: frame, annexBByteCount: annexBCount)
    }

    private static func append(_ bytes: UnsafeRawBufferPointer, to data: inout Data) {
        guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
        data.append(base.assumingMemoryBound(to: UInt8.self), count: bytes.count)
    }
}
