import Foundation
#if canImport(Compression)
import Compression
#endif

/**
 * A minimal, read-only ZIP reader for archives such as Spotify's
 * `my_spotify_data.zip`. Reads the central directory, then extracts chosen
 * entries into memory (stored, or deflated where Apple's Compression framework
 * is available). Never writes to disk. Refuses ZIP64, encrypted entries,
 * unsafe entry names (absolute paths, `..`), and anything over
 * `TransferLimits` (archive size, entry count, total uncompressed bytes,
 * suspicious compression ratios). CRC-32 is verified on every extracted entry.
 */
public struct TransferZipArchive: Sendable {
    public struct Entry: Sendable, Hashable {
        /** The entry's path inside the archive, with "/" separators. */
        public var name: String
        public var method: UInt16
        public var flags: UInt16
        public var crc32: UInt32
        public var compressedSize: Int64
        public var uncompressedSize: Int64
        var localHeaderOffset: Int64

        public var isDirectory: Bool { name.hasSuffix("/") }
        /** Last path component. */
        public var basename: String { name.split(separator: "/").last.map(String.init) ?? name }
        public var isEncrypted: Bool { flags & 0x1 != 0 }
    }

    public static let methodStored: UInt16 = 0
    public static let methodDeflate: UInt16 = 8
    /** Uncompressed/compressed ratio above which an entry is treated as a zip bomb. */
    public static let maxCompressionRatio: Int64 = 200

    public let entries: [Entry]
    private let data: Data

    /** True when [data] starts with a ZIP local file header ("PK\u{3}\u{4}") or is an empty archive. */
    public static func isZip(_ data: Data) -> Bool {
        let p = [UInt8](data.prefix(4))
        return p.count == 4 && p[0] == 0x50 && p[1] == 0x4B && ((p[2] == 3 && p[3] == 4) || (p[2] == 5 && p[3] == 6))
    }

    public init(data: Data) throws {
        if Int64(data.count) > TransferLimits.maxArchiveBytes {
            throw TransferError.fileTooLarge(limitBytes: TransferLimits.maxArchiveBytes)
        }
        let data = data.startIndex == 0 ? data : Data(data)
        self.data = data
        let reader = ByteReader(data: data)
        guard let eocd = reader.findEndOfCentralDirectory() else {
            throw TransferError.malformedFile("the archive's directory is missing or damaged.")
        }
        if eocd >= 20, reader.u32(eocd - 20) == 0x0706_4B50 {
            throw TransferError.unsupportedFormat("This archive uses ZIP64, which OpenTune can't open. Unzip it and import the Playlist and YourLibrary JSON files instead.")
        }
        let disk = reader.u16(eocd + 4)
        let cdDisk = reader.u16(eocd + 6)
        let count = Int(reader.u16(eocd + 10))
        let cdSize = Int64(reader.u32(eocd + 12))
        let cdOffset = Int64(reader.u32(eocd + 16))
        if count == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF {
            throw TransferError.unsupportedFormat("This archive uses ZIP64, which OpenTune can't open. Unzip it and import the Playlist and YourLibrary JSON files instead.")
        }
        guard disk == 0, cdDisk == 0 else {
            throw TransferError.unsupportedFormat("Multi-part archives aren't supported.")
        }
        if count > TransferLimits.maxArchiveEntries {
            throw TransferError.unsupportedFormat("The archive has more than \(TransferLimits.maxArchiveEntries) files.")
        }
        guard cdOffset + cdSize <= Int64(eocd) else {
            throw TransferError.malformedFile("the archive's directory is damaged.")
        }
        var entries: [Entry] = []
        entries.reserveCapacity(count)
        var offset = Int(cdOffset)
        for _ in 0..<count {
            guard offset + 46 <= eocd, reader.u32(offset) == 0x0201_4B50 else {
                throw TransferError.malformedFile("the archive's directory is damaged.")
            }
            let flags = reader.u16(offset + 8)
            let method = reader.u16(offset + 10)
            let crc = reader.u32(offset + 16)
            let compressed = Int64(reader.u32(offset + 20))
            let uncompressed = Int64(reader.u32(offset + 24))
            let nameLength = Int(reader.u16(offset + 28))
            let extraLength = Int(reader.u16(offset + 30))
            let commentLength = Int(reader.u16(offset + 32))
            let localOffset = Int64(reader.u32(offset + 42))
            if compressed == 0xFFFF_FFFF || uncompressed == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF {
                throw TransferError.unsupportedFormat("This archive uses ZIP64, which OpenTune can't open. Unzip it and import the Playlist and YourLibrary JSON files instead.")
            }
            let nameStart = offset + 46
            guard nameStart + nameLength + extraLength + commentLength <= eocd else {
                throw TransferError.malformedFile("the archive's directory is damaged.")
            }
            let nameBytes = data[nameStart..<(nameStart + nameLength)]
            let name = String(data: nameBytes, encoding: .utf8) ?? String(decoding: nameBytes, as: UTF8.self)
            guard Self.isSafeName(name) else {
                throw TransferError.malformedFile("the archive contains an unsafe file name.")
            }
            entries.append(Entry(
                name: name, method: method, flags: flags, crc32: crc, compressedSize: compressed,
                uncompressedSize: uncompressed, localHeaderOffset: localOffset
            ))
            offset = nameStart + nameLength + extraLength + commentLength
        }
        self.entries = entries
    }

    /** Rejects absolute paths, drive letters, backslash paths escaping upward, "..", and NUL bytes. */
    static func isSafeName(_ name: String) -> Bool {
        if name.isEmpty || name.contains("\u{0}") { return false }
        let normalized = name.replacingOccurrences(of: "\\", with: "/")
        if normalized.hasPrefix("/") { return false }
        let scalars = Array(normalized.unicodeScalars.prefix(2))
        if scalars.count == 2, scalars[1] == ":", CharacterSet.letters.contains(scalars[0]) { return false }
        return !normalized.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }

    /**
     * Extracts the entries [matching] selects, enforcing the total-size and ratio
     * guards before decompressing anything.
     */
    public func extractEntries(where matching: (Entry) -> Bool) throws -> [(entry: Entry, data: Data)] {
        let chosen = entries.filter { !$0.isDirectory && matching($0) }
        var total: Int64 = 0
        for entry in chosen {
            try Self.checkLimits(entry)
            total += entry.uncompressedSize
            if total > TransferLimits.maxUncompressedArchiveBytes {
                throw TransferError.fileTooLarge(limitBytes: TransferLimits.maxUncompressedArchiveBytes)
            }
        }
        return try chosen.map { ($0, try extract($0)) }
    }

    static func checkLimits(_ entry: Entry) throws {
        if entry.uncompressedSize > TransferLimits.maxFileBytes {
            throw TransferError.fileTooLarge(limitBytes: TransferLimits.maxFileBytes)
        }
        if entry.uncompressedSize > TransferLimits.maxUncompressedArchiveBytes {
            throw TransferError.fileTooLarge(limitBytes: TransferLimits.maxUncompressedArchiveBytes)
        }
        if entry.method != methodStored, entry.uncompressedSize > 1024 * 1024,
           entry.uncompressedSize > max(1, entry.compressedSize) * maxCompressionRatio {
            throw TransferError.malformedFile("“\(entry.basename)” is compressed suspiciously well, so it wasn't opened.")
        }
    }

    /** One entry's bytes, CRC-checked. */
    public func extract(_ entry: Entry) throws -> Data {
        try Self.checkLimits(entry)
        if entry.isEncrypted {
            throw TransferError.unsupportedFormat("“\(entry.basename)” is encrypted.")
        }
        let reader = ByteReader(data: data)
        let local = Int(entry.localHeaderOffset)
        guard local + 30 <= data.count, reader.u32(local) == 0x0403_4B50 else {
            throw TransferError.malformedFile("the archive is damaged.")
        }
        let start = local + 30 + Int(reader.u16(local + 26)) + Int(reader.u16(local + 28))
        let end = start + Int(entry.compressedSize)
        guard start <= end, end <= data.count else { throw TransferError.malformedFile("the archive is damaged.") }
        let payload = data[start..<end]

        let output: Data
        switch entry.method {
        case Self.methodStored:
            guard entry.compressedSize == entry.uncompressedSize else { throw TransferError.malformedFile("the archive is damaged.") }
            output = Data(payload)
        case Self.methodDeflate:
            output = try Self.inflate(payload, expectedSize: Int(entry.uncompressedSize), name: entry.basename)
        default:
            throw TransferError.unsupportedFormat("“\(entry.basename)” uses a compression method OpenTune can't read.")
        }
        guard Self.crc32(output) == entry.crc32 else {
            throw TransferError.malformedFile("“\(entry.basename)” is damaged (checksum mismatch).")
        }
        return output
    }

    static func inflate(_ payload: Data, expectedSize: Int, name: String) throws -> Data {
        #if canImport(Compression)
        if expectedSize == 0 { return Data() }
        // One spare byte detects output larger than the directory declared.
        let capacity = expectedSize + 1
        var out = Data(count: capacity)
        let written = out.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
            payload.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                // COMPRESSION_ZLIB is raw DEFLATE (RFC 1951), which is what ZIP stores.
                return compression_decode_buffer(d, capacity, s, payload.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expectedSize else {
            throw TransferError.malformedFile("“\(name)” couldn't be decompressed.")
        }
        out.removeLast(1)
        return out
        #else
        throw TransferError.unsupportedFormat(
            "Compressed archives can't be opened on this platform. Unzip it and import the Playlist and YourLibrary JSON files instead."
        )
        #endif
    }

    // MARK: - CRC-32 (IEEE 802.3, as used by ZIP)

    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        let table = crcTable
        data.withUnsafeBytes { raw in
            for b in raw.bindMemory(to: UInt8.self) {
                crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}

private struct ByteReader {
    let data: Data

    func u16(_ o: Int) -> UInt16 {
        guard o >= 0, o + 2 <= data.count else { return 0 }
        return UInt16(data[o]) | UInt16(data[o + 1]) << 8
    }

    func u32(_ o: Int) -> UInt32 {
        guard o >= 0, o + 4 <= data.count else { return 0 }
        return UInt32(data[o]) | UInt32(data[o + 1]) << 8 | UInt32(data[o + 2]) << 16 | UInt32(data[o + 3]) << 24
    }

    /** Offset of the End Of Central Directory record, scanning back over a comment of up to 64 KB. */
    func findEndOfCentralDirectory() -> Int? {
        guard data.count >= 22 else { return nil }
        let lowest = max(0, data.count - 22 - 0xFFFF)
        var o = data.count - 22
        while o >= lowest {
            if data[o] == 0x50, u32(o) == 0x0605_4B50 { return o }
            o -= 1
        }
        return nil
    }
}
