import Foundation

public enum GzipError: Error, LocalizedError {
    case notGzip
    case truncated
    case inflateFailed
    case deflateFailed

    public var errorDescription: String? {
        switch self {
        case .notGzip: "Data is not gzip-compressed."
        case .truncated: "Gzip data is truncated."
        case .inflateFailed: "Could not decompress gzip data."
        case .deflateFailed: "Could not compress data."
        }
    }
}

/// Minimal gzip (RFC 1952) reader/writer. Ableton `.als`/`.adg` files are gzip-wrapped XML.
/// Apple's `.zlib` algorithm is raw DEFLATE (RFC 1951), so we add/strip the gzip header and trailer ourselves.
public enum Gzip {
    public static func isGzipped(_ data: Data) -> Bool {
        data.count >= 2 && data[data.startIndex] == 0x1F && data[data.startIndex + 1] == 0x8B
    }

    public static func decompress(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else {
            throw GzipError.notGzip
        }
        let flags = bytes[3]
        var index = 10
        if flags & 0x04 != 0 { // FEXTRA
            guard index + 2 <= bytes.count else { throw GzipError.truncated }
            index += 2 + (Int(bytes[index]) | Int(bytes[index + 1]) << 8)
        }
        if flags & 0x08 != 0 { index = try skipZeroTerminated(bytes, from: index) } // FNAME
        if flags & 0x10 != 0 { index = try skipZeroTerminated(bytes, from: index) } // FCOMMENT
        if flags & 0x02 != 0 { index += 2 } // FHCRC
        guard index <= bytes.count - 8 else { throw GzipError.truncated }

        let deflated = Data(bytes[index..<(bytes.count - 8)])
        do {
            return try (deflated as NSData).decompressed(using: .zlib) as Data
        } catch {
            throw GzipError.inflateFailed
        }
    }

    public static func compress(_ data: Data) throws -> Data {
        let deflated: Data
        do {
            deflated = try (data as NSData).compressed(using: .zlib) as Data
        } catch {
            throw GzipError.deflateFailed
        }
        // ID1 ID2 CM FLG MTIME(4) XFL OS(3 = Unix)
        var out = Data([0x1F, 0x8B, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0x03])
        out.append(deflated)
        appendLittleEndian(&out, CRC32.checksum(data))
        appendLittleEndian(&out, UInt32(truncatingIfNeeded: data.count))
        return out
    }

    private static func skipZeroTerminated(_ bytes: [UInt8], from start: Int) throws -> Int {
        var index = start
        while index < bytes.count, bytes[index] != 0 { index += 1 }
        guard index < bytes.count else { throw GzipError.truncated }
        return index + 1
    }

    private static func appendLittleEndian(_ data: inout Data, _ value: UInt32) {
        data.append(contentsOf: [
            UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF),
        ])
    }
}

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1
        }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            for byte in buffer {
                crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}
