import Foundation

/// Minimal ZIP archive reader -- the counterpart to `ZipWriter`, here so EPUB files can be
/// imported. Reads the central directory (the authoritative entry list, unlike local headers whose
/// sizes may be zeroed when a data descriptor is used) and supports the only two compression
/// methods EPUBs use in practice: 0 (STORE) and 8 (DEFLATE, via `Inflate`). No ZIP64, no
/// encryption, no multi-disk archives -- none of those show up in real EPUBs.
public struct ZipReader {
    public enum ZipError: Error, Equatable {
        case notAZipFile
        case corruptArchive
        case unsupportedCompression(method: Int)
        case encryptedEntry
        case checksumMismatch(name: String)
        case entryNotFound(name: String)
    }

    public struct Entry: Equatable {
        public let name: String
        let method: Int
        let flags: Int
        let crc32: UInt32
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    private let bytes: [UInt8]
    public let entries: [Entry]
    private let entriesByName: [String: Entry]

    public init(data: Data) throws {
        bytes = [UInt8](data)
        entries = try Self.readCentralDirectory(bytes)
        var byName: [String: Entry] = [:]
        // First occurrence wins if an archive (incorrectly) repeats a name.
        for entry in entries where byName[entry.name] == nil { byName[entry.name] = entry }
        entriesByName = byName
    }

    public func contains(_ name: String) -> Bool { entriesByName[name] != nil }

    /// Looks the name up exactly first, then case-insensitively -- EPUBs authored on Windows/macOS
    /// (case-insensitive filesystems) sometimes reference `Text/Chapter1.xhtml` as `text/chapter1.xhtml`.
    public func data(for name: String) throws -> Data {
        let entry = entriesByName[name]
            ?? entries.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        guard let entry else { throw ZipError.entryNotFound(name: name) }
        return try extract(entry)
    }

    public func extract(_ entry: Entry) throws -> Data {
        guard entry.flags & 0x1 == 0 else { throw ZipError.encryptedEntry }
        let offset = entry.localHeaderOffset
        guard offset + 30 <= bytes.count, Self.uint32(bytes, offset) == 0x04034b50 else {
            throw ZipError.corruptArchive
        }
        let nameLength = Int(Self.uint16(bytes, offset + 26))
        let extraLength = Int(Self.uint16(bytes, offset + 28))
        let start = offset + 30 + nameLength + extraLength
        guard start + entry.compressedSize <= bytes.count else { throw ZipError.corruptArchive }
        let raw = Data(bytes[start..<start + entry.compressedSize])

        let result: Data
        switch entry.method {
        case 0: result = raw
        case 8: result = try Inflate.inflate(raw)
        default: throw ZipError.unsupportedCompression(method: entry.method)
        }
        guard CRC32.checksum(result) == entry.crc32 else { throw ZipError.checksumMismatch(name: entry.name) }
        return result
    }

    // MARK: - Parsing

    private static func readCentralDirectory(_ bytes: [UInt8]) throws -> [Entry] {
        // The end-of-central-directory record sits at the very end, possibly followed by a
        // comment of up to 65535 bytes -- scan backwards for its signature.
        guard bytes.count >= 22 else { throw ZipError.notAZipFile }
        let earliest = max(0, bytes.count - 22 - 0xFFFF)
        var eocd: Int?
        var i = bytes.count - 22
        while i >= earliest {
            if uint32(bytes, i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard let eocd else { throw ZipError.notAZipFile }

        let entryCount = Int(uint16(bytes, eocd + 10))
        let directoryOffset = Int(uint32(bytes, eocd + 16))
        var entries: [Entry] = []
        entries.reserveCapacity(entryCount)
        var p = directoryOffset
        for _ in 0..<entryCount {
            guard p + 46 <= bytes.count, uint32(bytes, p) == 0x02014b50 else { throw ZipError.corruptArchive }
            let flags = Int(uint16(bytes, p + 8))
            let method = Int(uint16(bytes, p + 10))
            let crc = uint32(bytes, p + 16)
            let compressedSize = Int(uint32(bytes, p + 20))
            let uncompressedSize = Int(uint32(bytes, p + 24))
            let nameLength = Int(uint16(bytes, p + 28))
            let extraLength = Int(uint16(bytes, p + 30))
            let commentLength = Int(uint16(bytes, p + 32))
            let localOffset = Int(uint32(bytes, p + 42))
            guard p + 46 + nameLength <= bytes.count else { throw ZipError.corruptArchive }
            let nameBytes = bytes[(p + 46)..<(p + 46 + nameLength)]
            // Bit 11 = UTF-8 names. Without it the spec says CP437, but in practice non-ASCII
            // names in EPUBs are UTF-8 anyway, so try that first either way.
            let name = String(bytes: nameBytes, encoding: .utf8)
                ?? String(bytes: nameBytes, encoding: .isoLatin1) ?? ""
            entries.append(Entry(
                name: name, method: method, flags: flags, crc32: crc, compressedSize: compressedSize,
                uncompressedSize: uncompressedSize, localHeaderOffset: localOffset
            ))
            p += 46 + nameLength + extraLength + commentLength
        }
        return entries
    }

    private static func uint16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func uint32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }
}
