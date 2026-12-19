import Compression
import Foundation

/// Reads files out of a zip archive held in memory: enough for Word and PowerPoint documents, which are zip
/// archives of XML. Stored and deflated entries only; no encryption, no ZIP64. Entries are never written to disk,
/// so names are only looked up, never used as paths.
struct ZipArchive {
    enum Failure: Error, Equatable {
        case notAZip
        case damaged
        /// Encrypted, ZIP64, or a compression method other than stored or deflate.
        case unsupported
        case tooLarge
    }

    /// No entry in an Office document's text needs more than this once expanded.
    static let maximumEntrySize = 64 << 20
    static let maximumEntryCount = 20_000

    private struct Entry {
        var method: UInt16
        var crc: UInt32
        var compressedSize: Int
        var size: Int
        var localHeader: Int
    }

    private let bytes: [UInt8]
    private let entries: [String: Entry]

    var names: [String] { Array(entries.keys) }

    init(_ data: Data) throws(Failure) {
        let bytes = [UInt8](data)
        self.bytes = bytes
        guard bytes.count >= 22 else { throw .notAZip }

        // The end-of-central-directory record is in the last 22 bytes, plus up to 64 KB of comment.
        var end: Int?
        var index = bytes.count - 22
        let floor = max(0, bytes.count - 22 - 0xFFFF)
        while index >= floor {
            if Self.u32(bytes, index) == 0x0605_4B50 {
                end = index
                break
            }
            index -= 1
        }
        guard let end else { throw .notAZip }
        let count = Int(Self.u16(bytes, end + 10))
        let directorySize = Int(Self.u32(bytes, end + 12))
        let directoryOffset = Int(Self.u32(bytes, end + 16))
        guard count != 0xFFFF, directoryOffset != 0xFFFF_FFFF else { throw .unsupported }
        guard count <= Self.maximumEntryCount else { throw .tooLarge }
        guard directoryOffset + directorySize <= end else { throw .damaged }

        var entries: [String: Entry] = [:]
        var cursor = directoryOffset
        for _ in 0..<count {
            guard cursor + 46 <= end, Self.u32(bytes, cursor) == 0x0201_4B50 else { throw .damaged }
            let flags = Self.u16(bytes, cursor + 8)
            let nameLength = Int(Self.u16(bytes, cursor + 28))
            let extraLength = Int(Self.u16(bytes, cursor + 30))
            let commentLength = Int(Self.u16(bytes, cursor + 32))
            guard cursor + 46 + nameLength <= end else { throw .damaged }
            let name = String(decoding: bytes[(cursor + 46)..<(cursor + 46 + nameLength)], as: UTF8.self)
            let entry = Entry(
                method: Self.u16(bytes, cursor + 10),
                crc: Self.u32(bytes, cursor + 16),
                compressedSize: Int(Self.u32(bytes, cursor + 20)),
                size: Int(Self.u32(bytes, cursor + 24)),
                localHeader: Int(Self.u32(bytes, cursor + 42))
            )
            if flags & 1 != 0 { throw .unsupported }
            entries[name] = entry
            cursor += 46 + nameLength + extraLength + commentLength
        }
        self.entries = entries
    }

    /// The expanded contents of `name`, or nil when the archive has no such entry.
    func contents(of name: String) throws(Failure) -> Data? {
        guard let entry = entries[name] else { return nil }
        guard entry.size <= Self.maximumEntrySize, entry.compressedSize <= Self.maximumEntrySize else { throw .tooLarge }
        let header = entry.localHeader
        guard header + 30 <= bytes.count, Self.u32(bytes, header) == 0x0403_4B50 else { throw .damaged }
        let start = header + 30 + Int(Self.u16(bytes, header + 26)) + Int(Self.u16(bytes, header + 28))
        guard start + entry.compressedSize <= bytes.count else { throw .damaged }
        let stored = bytes[start..<(start + entry.compressedSize)]

        let output: [UInt8]
        switch entry.method {
        case 0:
            guard entry.compressedSize == entry.size else { throw .damaged }
            output = Array(stored)
        case 8:
            output = try Self.inflate(stored, size: entry.size)
        default:
            throw .unsupported
        }
        guard CRC32.checksum(output) == entry.crc else { throw .damaged }
        return Data(output)
    }

    /// Raw deflate (RFC 1951), which is what the Compression framework calls zlib.
    private static func inflate(_ input: ArraySlice<UInt8>, size: Int) throws(Failure) -> [UInt8] {
        if size == 0 { return [] }
        var output = [UInt8](repeating: 0, count: size)
        let written = input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                compression_decode_buffer(destination.baseAddress!, size, source.baseAddress!, source.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw .damaged }
        return output
    }

    private static func u16(_ bytes: [UInt8], _ at: Int) -> UInt16 {
        UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
    }

    private static func u32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
    }
}

/// The CRC-32 that zip uses to check each entry.
enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 { crc = crc & 1 == 1 ? 0xEDB8_8320 ^ (crc >> 1) : crc >> 1 }
        return crc
    }

    static func checksum(_ bytes: some Sequence<UInt8>) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }
}
