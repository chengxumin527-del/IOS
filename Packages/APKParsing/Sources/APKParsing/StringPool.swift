import Foundation

struct StringPool: Sendable {
    let strings: [String]

    func get(_ index: UInt32) -> String? {
        if index == 0xFFFFFFFF { return nil }
        let position = Int(index)
        guard position >= 0, position < strings.count else { return nil }
        return strings[position]
    }

    static func parse(bytes: [UInt8], offset: Int) throws -> StringPool {
        let type = try Bytes.u16(bytes, offset)
        guard type == 0x0001 else {
            throw APKError.badResourceTable("字符串池类型不正确")
        }
        let headerSize = Int(try Bytes.u16(bytes, offset + 2))
        let chunkSize = Int(try Bytes.u32(bytes, offset + 4))
        guard headerSize >= 28, chunkSize >= headerSize, offset + headerSize <= bytes.count else {
            throw APKError.truncated
        }
        let stringCount = Int(try Bytes.u32(bytes, offset + 8))
        let flags = try Bytes.u32(bytes, offset + 16)
        let stringsStart = Int(try Bytes.u32(bytes, offset + 20))
        let utf8 = flags & (1 << 8) != 0
        guard stringCount >= 0, stringCount < 5_000_000 else {
            throw APKError.badResourceTable("字符串数量异常")
        }
        let table = offset + headerSize
        guard table + stringCount * 4 <= bytes.count else { throw APKError.truncated }
        var strings: [String] = []
        strings.reserveCapacity(stringCount)
        for index in 0..<stringCount {
            let relative = Int(try Bytes.u32(bytes, table + index * 4))
            let start = offset + stringsStart + relative
            strings.append(decode(bytes: bytes, start: start, utf8: utf8, limit: offset + chunkSize))
        }
        return StringPool(strings: strings)
    }

    private static func decode(bytes: [UInt8], start: Int, utf8: Bool, limit: Int) -> String {
        guard start >= 0, start < bytes.count, start < limit else { return "" }
        if utf8 {
            var cursor = start
            func length() -> Int? {
                guard cursor < bytes.count else { return nil }
                var value = Int(bytes[cursor])
                cursor += 1
                if value & 0x80 != 0 {
                    guard cursor < bytes.count else { return nil }
                    let next = Int(bytes[cursor])
                    cursor += 1
                    value = ((value & 0x7F) << 8) | next
                }
                return value
            }
            guard length() != nil, let byteCount = length() else { return "" }
            guard byteCount >= 0, cursor + byteCount <= bytes.count else { return "" }
            let slice = Array(bytes[cursor..<(cursor + byteCount)])
            return String(bytes: slice, encoding: .utf8) ?? ""
        }
        var cursor = start
        func length16() -> Int? {
            guard cursor + 1 < bytes.count else { return nil }
            var value = Int(bytes[cursor]) | (Int(bytes[cursor + 1]) << 8)
            cursor += 2
            if value & 0x8000 != 0 {
                guard cursor + 1 < bytes.count else { return nil }
                let next = Int(bytes[cursor]) | (Int(bytes[cursor + 1]) << 8)
                cursor += 2
                value = ((value & 0x7FFF) << 16) | next
            }
            return value
        }
        guard let units = length16(), units >= 0 else { return "" }
        let byteCount = units * 2
        guard cursor + byteCount <= bytes.count else { return "" }
        var codeUnits: [UInt16] = []
        codeUnits.reserveCapacity(units)
        for index in 0..<units {
            let position = cursor + index * 2
            codeUnits.append(UInt16(bytes[position]) | (UInt16(bytes[position + 1]) << 8))
        }
        return String(utf16CodeUnits: codeUnits, count: codeUnits.count)
    }
}
