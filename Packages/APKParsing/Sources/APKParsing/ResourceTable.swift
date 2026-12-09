import Foundation

public struct AppString: Identifiable, Equatable, Hashable, Sendable {
    public let name: String
    public let value: String
    public let locale: String
    public let resourceID: UInt32

    public var id: String { "\(resourceID)-\(locale)-\(name)" }
}

struct ResourceFile: Equatable, Sendable {
    var resourceID: UInt32
    var path: String
    var density: Int
}

struct ResourceTable: Sendable {
    struct Name {
        var type: String
        var entry: String
    }

    var strings: [AppString]
    var files: [ResourceFile]
    private var names: [UInt32: Name]
    private var stringValues: [UInt32: String]

    func referenceName(_ id: UInt32) -> String? {
        guard let name = names[id] else { return nil }
        let packageID = UInt8((id >> 24) & 0xFF)
        if packageID == 0x01 {
            return "@android:\(name.type)/\(name.entry)"
        }
        return "@\(name.type)/\(name.entry)"
    }

    func stringValue(resourceID: UInt32) -> String? {
        stringValues[resourceID]
    }

    func stringValue(named name: String) -> String? {
        if let match = strings.first(where: { $0.name == name && $0.locale.isEmpty }) {
            return match.value
        }
        return strings.first { $0.name == name }?.value
    }

    func bestFile(resourceID: UInt32) -> String? {
        let matches = files.filter { $0.resourceID == resourceID }
        guard !matches.isEmpty else { return nil }
        let concrete = matches.filter { $0.density != 0xFFFF && $0.density != 0 }
        let pool = concrete.isEmpty ? matches : concrete
        return pool.max { $0.density < $1.density }?.path
    }

    static func parse(data: Data) throws -> ResourceTable {
        let bytes = [UInt8](data)
        guard bytes.count >= 12 else { throw APKError.badResourceTable("文件太短") }
        let type = try Bytes.u16(bytes, 0)
        guard type == 0x0002 else { throw APKError.badResourceTable("不是 resources.arsc") }
        let headerSize = Int(try Bytes.u16(bytes, 2))
        let tableSize = Int(try Bytes.u32(bytes, 4))
        let end = min(bytes.count, tableSize)
        var cursor = headerSize
        var global: StringPool?
        var table = ResourceTable(strings: [], files: [], names: [:], stringValues: [:])

        while cursor + 8 <= end {
            let chunkType = try Bytes.u16(bytes, cursor)
            let chunkSize = Int(try Bytes.u32(bytes, cursor + 4))
            guard chunkSize >= 8, cursor + chunkSize <= end else { break }
            if chunkType == 0x0001, global == nil {
                global = try StringPool.parse(bytes: bytes, offset: cursor)
            } else if chunkType == 0x0200 {
                try parsePackage(bytes: bytes, start: cursor, size: chunkSize, global: global, into: &table)
            }
            cursor += chunkSize
        }
        return table
    }

    private static func parsePackage(
        bytes: [UInt8],
        start: Int,
        size: Int,
        global: StringPool?,
        into table: inout ResourceTable
    ) throws {
        let headerSize = Int(try Bytes.u16(bytes, start + 2))
        // Classic package headers are 284 bytes (no typeIdOffset) or 288 bytes.
        guard headerSize >= 280, start + headerSize <= bytes.count else { return }
        let packageID = UInt8(try Bytes.u32(bytes, start + 8) & 0xFF)
        let typeStringsOffset = Int(try Bytes.u32(bytes, start + 268))
        let keyStringsOffset = Int(try Bytes.u32(bytes, start + 276))
        let typePool = try? StringPool.parse(bytes: bytes, offset: start + typeStringsOffset)
        let keyPool = try? StringPool.parse(bytes: bytes, offset: start + keyStringsOffset)
        let end = start + size
        var cursor = start + headerSize
        while cursor + 8 <= end {
            let chunkType = try Bytes.u16(bytes, cursor)
            let chunkSize = Int(try Bytes.u32(bytes, cursor + 4))
            guard chunkSize >= 8, cursor + chunkSize <= end else { break }
            if chunkType == 0x0201 {
                parseType(
                    bytes: bytes,
                    start: cursor,
                    packageID: packageID,
                    typePool: typePool,
                    keyPool: keyPool,
                    global: global,
                    into: &table
                )
            }
            cursor += chunkSize
        }
    }

    private static func parseType(
        bytes: [UInt8],
        start: Int,
        packageID: UInt8,
        typePool: StringPool?,
        keyPool: StringPool?,
        global: StringPool?,
        into table: inout ResourceTable
    ) {
        guard start + 20 <= bytes.count else { return }
        guard let typeID = bytes[safe: start + 8] else { return }
        let flags = bytes[safe: start + 9] ?? 0
        guard let entryCount = try? Bytes.u32(bytes, start + 12),
              let entriesStart = try? Bytes.u32(bytes, start + 16),
              let configSize = try? Bytes.u32(bytes, start + 20) else { return }
        let configStart = start + 20
        let locale = decodeLocale(bytes: bytes, configStart: configStart, configSize: Int(configSize))
        let density = decodeDensity(bytes: bytes, configStart: configStart, configSize: Int(configSize))
        let typeName: String
        if typeID > 0, let name = typePool?.get(UInt32(typeID) - 1), !name.isEmpty {
            typeName = name
        } else {
            typeName = "type\(typeID)"
        }
        let offsetsStart = configStart + Int(configSize)
        let entriesBase = start + Int(entriesStart)
        let count = Int(entryCount)

        func accept(entryIndex: Int, entryOffset: Int) {
            guard entryOffset >= 0, entryOffset + 8 <= bytes.count else { return }
            guard let entrySize = try? Bytes.u16(bytes, entryOffset),
                  let entryFlags = try? Bytes.u16(bytes, entryOffset + 2),
                  let keyIndex = try? Bytes.u32(bytes, entryOffset + 4) else { return }
            let entryName = keyPool?.get(keyIndex) ?? "entry\(entryIndex)"
            let resourceID = (UInt32(packageID) << 24) | (UInt32(typeID) << 16) | UInt32(entryIndex & 0xFFFF)
            table.names[resourceID] = Name(type: typeName, entry: entryName)
            if entryFlags & 0x0001 != 0 { return }
            let valueAt = entryOffset + Int(entrySize == 0 ? 8 : entrySize)
            guard valueAt + 8 <= bytes.count else { return }
            guard let dataType = bytes[safe: valueAt + 3],
                  let data = try? Bytes.u32(bytes, valueAt + 4) else { return }
            if dataType == 0x03, let text = global?.get(data) {
                if typeName == "string" {
                    table.strings.append(AppString(name: entryName, value: text, locale: locale, resourceID: resourceID))
                    if table.stringValues[resourceID] == nil || locale.isEmpty {
                        table.stringValues[resourceID] = text
                    }
                }
                if text.hasPrefix("res/") {
                    table.files.append(ResourceFile(resourceID: resourceID, path: text, density: density))
                }
            }
        }

        if flags & 0x01 != 0 {
            var cursor = offsetsStart
            while cursor + 4 <= entriesBase {
                guard let index = try? Bytes.u16(bytes, cursor),
                      let offset = try? Bytes.u16(bytes, cursor + 2) else { break }
                if offset != 0xFFFF {
                    accept(entryIndex: Int(index), entryOffset: entriesBase + Int(offset) * 4)
                }
                cursor += 4
            }
        } else if flags & 0x02 != 0 {
            for index in 0..<count {
                guard let offset = try? Bytes.u16(bytes, offsetsStart + index * 2) else { break }
                if offset == 0xFFFF { continue }
                accept(entryIndex: index, entryOffset: entriesBase + Int(offset) * 4)
            }
        } else {
            for index in 0..<count {
                guard let offset = try? Bytes.u32(bytes, offsetsStart + index * 4) else { break }
                if offset == 0xFFFFFFFF { continue }
                accept(entryIndex: index, entryOffset: entriesBase + Int(offset))
            }
        }
    }

    private static func decodeLocale(bytes: [UInt8], configStart: Int, configSize: Int) -> String {
        guard configSize >= 12, configStart + 12 <= bytes.count else { return "" }
        let language = unpackLanguage(bytes[configStart + 8], bytes[configStart + 9], base: 0x61)
        let region = unpackLanguage(bytes[configStart + 10], bytes[configStart + 11], base: 0x30)
        if language.isEmpty { return "" }
        if region.isEmpty { return language }
        return "\(language)-r\(region)"
    }

    private static func unpackLanguage(_ first: UInt8, _ second: UInt8, base: UInt8) -> String {
        if first & 0x80 != 0 {
            let a = Int(second & 0x1F) + Int(base)
            let b = Int(((second & 0xE0) >> 5) + ((first & 0x03) << 3)) + Int(base)
            let c = Int((first & 0x7C) >> 2) + Int(base)
            return String(UnicodeScalar(a)!) + String(UnicodeScalar(b)!) + String(UnicodeScalar(c)!)
        }
        var text = ""
        if first != 0, let scalar = UnicodeScalar(UInt32(first)) { text.append(Character(scalar)) }
        if second != 0, let scalar = UnicodeScalar(UInt32(second)) { text.append(Character(scalar)) }
        return text
    }

    private static func decodeDensity(bytes: [UInt8], configStart: Int, configSize: Int) -> Int {
        guard configSize >= 16, configStart + 16 <= bytes.count else { return 0 }
        let value = Int(UInt16(bytes[configStart + 14]) | (UInt16(bytes[configStart + 15]) << 8))
        return value
    }
}

private extension Array where Element == UInt8 {
    subscript(safe index: Int) -> UInt8? {
        guard index >= 0, index < count else { return nil }
        return self[index]
    }
}
