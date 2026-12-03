import Foundation

/// The checksum Live stores as a sample's `FileRef/OriginalCrc`.
///
/// Live fingerprints a sample with CRC-16/BUYPASS (polynomial 0x8005, initial value 0, not reflected,
/// no final XOR) over the file's first 16 KiB. When a set is opened, a file whose checksum doesn't match
/// is treated as a different file: the clip shows "Sample Offline", Live's Log.txt says "The file …
/// could not be opened", and the Missing Media Files list shows it as missing even though it's on disk.
/// So every audio clip has to carry the real value; 0 doesn't work.
///
/// Worked out from 48 samples referenced by sets that Live 12 saved, all of which match.
public enum SampleCRC {
    /// How much of the file Live reads.
    public static let prefixLength = 16_384

    public static func crc(ofFileAt url: URL) -> UInt16? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let prefix = try? handle.read(upToCount: prefixLength) else { return nil }
        return crc(prefix)
    }

    public static func crc<Bytes: Sequence>(_ bytes: Bytes) -> UInt16 where Bytes.Element == UInt8 {
        var crc: UInt16 = 0
        for byte in bytes {
            crc = (crc << 8) ^ table[Int(UInt8(truncatingIfNeeded: crc >> 8) ^ byte)]
        }
        return crc
    }

    private static let table: [UInt16] = (0..<256).map { index in
        var value = UInt16(index) << 8
        for _ in 0..<8 {
            value = value & 0x8000 != 0 ? (value << 1) ^ 0x8005 : value << 1
        }
        return value
    }
}
