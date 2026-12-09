import Foundation

public struct ZipEntry: Identifiable, Hashable, Sendable {
    public let path: String
    public let method: UInt16
    public let flags: UInt16
    public let compressedSize: UInt64
    public let uncompressedSize: UInt64
    public let crc32: UInt32
    public let localHeaderOffset: UInt64

    public var id: String { "\(localHeaderOffset):\(path)" }
    public var isDirectory: Bool { path.hasSuffix("/") || uncompressedSize == 0 && path.hasSuffix("/") }
    public var isEncrypted: Bool { flags & 1 != 0 }

    public var methodName: String {
        switch method {
        case 0: return "存储"
        case 8: return "Deflate"
        default: return "方式 \(method)"
        }
    }
}

public struct ExtractedEntry: Sendable {
    public let data: Data
    public let crcMatches: Bool
}

public final class ZipArchive: @unchecked Sendable {
    private let bytes: [UInt8]
    public let entries: [ZipEntry]
    public static let outputCap = 128 * 1024 * 1024

    public init(data: Data) throws {
        let bytes = [UInt8](data)
        self.bytes = bytes
        self.entries = try ZipArchive.parseCentralDirectory(bytes)
    }

    public convenience init(url: URL) throws {
        let data: Data
        if let mapped = try? Data(contentsOf: url, options: [.mappedIfSafe]) {
            data = mapped
        } else {
            data = try Data(contentsOf: url)
        }
        try self.init(data: data)
    }

    public func entry(at path: String) -> ZipEntry? {
        entries.first { $0.path == path }
    }

    public func extract(_ entry: ZipEntry) throws -> ExtractedEntry {
        if entry.isEncrypted {
            throw APKError.encrypted(entry.path)
        }
        if entry.uncompressedSize > UInt64(Self.outputCap) {
            throw APKError.tooLarge(entry.path)
        }
        if entry.isDirectory || (entry.compressedSize == 0 && entry.uncompressedSize == 0) {
            return ExtractedEntry(data: Data(), crcMatches: true)
        }
        let range = try localDataRange(entry)
        let compressed = Array(bytes[range])
        let output: [UInt8]
        switch entry.method {
        case 0:
            output = compressed
        case 8:
            let reserve = Int(min(entry.uncompressedSize, UInt64(Self.outputCap)))
            output = try Inflate.decompress(
                bytes: compressed,
                maxOutput: Self.outputCap,
                reserve: reserve,
                truncateAt: nil
            )
        default:
            throw APKError.unsupportedCompression(entry.method, entry.path)
        }
        if entry.uncompressedSize != 0, UInt64(output.count) != entry.uncompressedSize {
            throw APKError.badZip("解压后大小不符：\(entry.path)")
        }
        let crc = CRC32.checksum(output)
        return ExtractedEntry(data: Data(output), crcMatches: crc == entry.crc32)
    }

    public func extract(path: String) throws -> ExtractedEntry {
        guard let entry = entry(at: path) else {
            throw APKError.badZip("找不到条目：\(path)")
        }
        return try extract(entry)
    }

    /// Reads only the ELF header. Stops inflate once a few dozen bytes are available.
    public func prefix(_ entry: ZipEntry, count: Int) throws -> [UInt8] {
        if entry.isEncrypted { throw APKError.encrypted(entry.path) }
        let range = try localDataRange(entry)
        let compressed = Array(bytes[range])
        switch entry.method {
        case 0:
            return Array(compressed.prefix(count))
        case 8:
            return try Inflate.decompress(
                bytes: compressed,
                maxOutput: max(count, 64),
                reserve: count,
                truncateAt: count
            )
        default:
            throw APKError.unsupportedCompression(entry.method, entry.path)
        }
    }

    private func localDataRange(_ entry: ZipEntry) throws -> Range<Int> {
        let offset = Int(entry.localHeaderOffset)
        let signature = try Bytes.u32(bytes, offset)
        guard signature == 0x04034B50 else {
            throw APKError.badZip("本地文件头无效：\(entry.path)")
        }
        let flags = try Bytes.u16(bytes, offset + 6)
        if flags & 1 != 0 {
            throw APKError.encrypted(entry.path)
        }
        let nameLength = Int(try Bytes.u16(bytes, offset + 26))
        let extraLength = Int(try Bytes.u16(bytes, offset + 28))
        let start = offset + 30 + nameLength + extraLength
        let size = Int(entry.compressedSize)
        guard start >= 0, size >= 0, start <= bytes.count, start + size <= bytes.count else {
            throw APKError.truncated
        }
        return start..<(start + size)
    }

    private static func parseCentralDirectory(_ bytes: [UInt8]) throws -> [ZipEntry] {
        guard bytes.count >= 22 else { throw APKError.notAZip }
        let eocd = try findEOCD(bytes)
        var totalEntries = UInt64(try Bytes.u16(bytes, eocd + 10))
        var directorySize = UInt64(try Bytes.u32(bytes, eocd + 12))
        var directoryOffset = UInt64(try Bytes.u32(bytes, eocd + 16))
        let diskEntries = try Bytes.u16(bytes, eocd + 8)
        if diskEntries == 0xFFFF || totalEntries == 0xFFFF || directorySize == 0xFFFFFFFF || directoryOffset == 0xFFFFFFFF {
            guard eocd >= 20 else { throw APKError.badZip("缺少 ZIP64 目录") }
            let locator = eocd - 20
            guard try Bytes.u32(bytes, locator) == 0x07064B50 else {
                throw APKError.badZip("缺少 ZIP64 定位记录")
            }
            let zip64Offset = Int(try Bytes.u64(bytes, locator + 8))
            guard try Bytes.u32(bytes, zip64Offset) == 0x06064B50 else {
                throw APKError.badZip("ZIP64 目录无效")
            }
            totalEntries = try Bytes.u64(bytes, zip64Offset + 32)
            directorySize = try Bytes.u64(bytes, zip64Offset + 40)
            directoryOffset = try Bytes.u64(bytes, zip64Offset + 48)
        }

        var entries: [ZipEntry] = []
        entries.reserveCapacity(Int(min(totalEntries, 100_000)))
        var cursor = Int(directoryOffset)
        let directoryEnd = cursor + Int(directorySize)
        while cursor + 46 <= bytes.count && cursor < directoryEnd {
            guard try Bytes.u32(bytes, cursor) == 0x02014B50 else { break }
            let flags = try Bytes.u16(bytes, cursor + 8)
            let method = try Bytes.u16(bytes, cursor + 10)
            let crc = try Bytes.u32(bytes, cursor + 16)
            var compressed = UInt64(try Bytes.u32(bytes, cursor + 20))
            var uncompressed = UInt64(try Bytes.u32(bytes, cursor + 24))
            let nameLength = Int(try Bytes.u16(bytes, cursor + 28))
            let extraLength = Int(try Bytes.u16(bytes, cursor + 30))
            let commentLength = Int(try Bytes.u16(bytes, cursor + 32))
            var localOffset = UInt64(try Bytes.u32(bytes, cursor + 42))
            let nameStart = cursor + 46
            guard nameStart + nameLength + extraLength + commentLength <= bytes.count else {
                throw APKError.truncated
            }
            let nameBytes = Array(bytes[nameStart..<(nameStart + nameLength)])
            let name = decodeName(nameBytes, forceUTF8: flags & 0x800 != 0)
            let extraStart = nameStart + nameLength
            if compressed == 0xFFFFFFFF || uncompressed == 0xFFFFFFFF || localOffset == 0xFFFFFFFF {
                applyZip64Extra(
                    bytes: bytes,
                    start: extraStart,
                    length: extraLength,
                    compressed: &compressed,
                    uncompressed: &uncompressed,
                    localOffset: &localOffset
                )
            }
            let directory = name.hasSuffix("/")
            entries.append(ZipEntry(
                path: name,
                method: method,
                flags: flags,
                compressedSize: compressed,
                uncompressedSize: uncompressed,
                crc32: crc,
                localHeaderOffset: localOffset
            ))
            if directory && uncompressed == 0 && compressed == 0 {
                // Directory markers carry no payload.
            }
            cursor = extraStart + extraLength + commentLength
        }
        guard !entries.isEmpty || totalEntries == 0 else {
            throw APKError.badZip("中央目录为空或已损坏")
        }
        return entries
    }

    private static func applyZip64Extra(
        bytes: [UInt8],
        start: Int,
        length: Int,
        compressed: inout UInt64,
        uncompressed: inout UInt64,
        localOffset: inout UInt64
    ) {
        var cursor = start
        let end = start + length
        while cursor + 4 <= end {
            guard let id = try? Bytes.u16(bytes, cursor),
                  let size = try? Bytes.u16(bytes, cursor + 2) else { return }
            let payload = cursor + 4
            if id == 0x0001 {
                var reading = payload
                if uncompressed == 0xFFFFFFFF, let value = try? Bytes.u64(bytes, reading) {
                    uncompressed = value
                    reading += 8
                }
                if compressed == 0xFFFFFFFF, let value = try? Bytes.u64(bytes, reading) {
                    compressed = value
                    reading += 8
                }
                if localOffset == 0xFFFFFFFF, let value = try? Bytes.u64(bytes, reading) {
                    localOffset = value
                }
            }
            cursor += 4 + Int(size)
        }
    }

    private static func findEOCD(_ bytes: [UInt8]) throws -> Int {
        let minimum = 22
        let window = min(bytes.count, minimum + 65_535)
        var index = bytes.count - minimum
        let lower = bytes.count - window
        while index >= lower {
            if bytes[index] == 0x50, bytes[index + 1] == 0x4B, bytes[index + 2] == 0x05, bytes[index + 3] == 0x06 {
                let commentLength = Int(try Bytes.u16(bytes, index + 20))
                if index + minimum + commentLength == bytes.count {
                    return index
                }
            }
            if index == 0 { break }
            index -= 1
        }
        throw APKError.notAZip
    }

    private static func decodeName(_ bytes: [UInt8], forceUTF8: Bool) -> String {
        if forceUTF8, let text = String(bytes: bytes, encoding: .utf8) {
            return text
        }
        if let text = String(bytes: bytes, encoding: .utf8), text.utf8.elementsEqual(bytes) {
            return text
        }
        return String(bytes: bytes, encoding: .isoLatin1) ?? ""
    }
}
