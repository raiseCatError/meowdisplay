import Foundation

/// Splits one received video payload into its telemetry prefix and its NAL units (PROTOCOL.md 3).
/// The sender emits 4-byte start codes (00 00 00 01) only; the bytes before the first start code
/// are the Mac's telemetry prefix (`{"cap":…,"snd":…}`). Empty units are skipped; a unit keeps any
/// zero bytes that precede the next start code. Every received frame goes through this, so it is
/// on the receiver's per-frame path (`ReceiverFramePipeline.handleAnnexB`).
enum AnnexBSplitter {
    struct Split: Equatable, Sendable {
        var prefix: Data?
        var nalus: [Data]
    }

    static func split(_ data: Data) -> Split {
        var nalus: [Data] = []
        var prefix: Data?
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress, raw.count >= 4 else {
                return
            }
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = raw.count
            var unitStart: Int?
            var firstStartCode: Int?
            var i = 0
            // A start code begins with a zero byte: jump from zero to zero with memchr instead of
            // looking at every byte. Positions with any other byte can never start one, so this
            // finds exactly the start codes a byte-by-byte scan finds.
            while i + 4 <= count {
                guard let hit = memchr(base + i, 0, count - 3 - i) else { break }
                let j = base.distance(to: UnsafeRawPointer(hit))
                if bytes[j + 1] == 0, bytes[j + 2] == 0, bytes[j + 3] == 1 {
                    if firstStartCode == nil { firstStartCode = j }
                    if let s = unitStart, s < j { nalus.append(Data(bytes[s..<j])) }
                    unitStart = j + 4
                    i = j + 4
                } else {
                    i = j + 1
                }
            }
            if let s = unitStart, s < count { nalus.append(Data(bytes[s...])) }
            if let f = firstStartCode, f > 0 { prefix = Data(bytes[0..<f]) }
        }
        return Split(prefix: prefix, nalus: nalus)
    }
}
