import Foundation

/// A parsed property list value. Dates are kept as their ISO 8601 text.
public indirect enum PlistValue: Equatable, Sendable {
    case string(String)
    case integer(Int64)
    case real(Double)
    case boolean(Bool)
    case data(Data)
    case date(String)
    case array([PlistValue])
    case dictionary([String: PlistValue])

    public var stringValue: String? {
        switch self {
        case .string(let value): return value
        case .integer(let value): return String(value)
        case .real(let value): return String(value)
        case .boolean(let value): return value ? "true" : "false"
        case .date(let value): return value
        case .data, .array, .dictionary: return nil
        }
    }

    public var integerValue: Int64? {
        switch self {
        case .integer(let value): return value
        case .string(let value): return Int64(value.trimmingCharacters(in: .whitespacesAndNewlines))
        default: return nil
        }
    }

    public var arrayValue: [PlistValue]? {
        if case .array(let items) = self { return items }
        return nil
    }

    public var dictionaryValue: [String: PlistValue]? {
        if case .dictionary(let items) = self { return items }
        return nil
    }
}

public enum PlistFormat: String, Sendable {
    case xml = "XML"
    case binary = "二进制"
}

public struct ParsedPlist: Sendable {
    public let value: PlistValue
    public let format: PlistFormat
}

/// Reads XML and binary (bplist00) property lists without any extra dependency.
/// On Apple platforms Foundation's PropertyListSerialization is tried first for XML;
/// the built-in parsers are used for binary plists and as a fallback.
public enum PropertyListReader {
    private static let binaryMagic: [UInt8] = Array("bplist00".utf8)
    private static let maxDepth = 128

    public static func isBinary(_ data: Data) -> Bool {
        data.count >= 8 && Array(data.prefix(8)) == binaryMagic
    }

    public static func parse(_ data: Data) throws -> ParsedPlist {
        if isBinary(data) {
            // Foundation on Linux does not read binary plists, so always use our own reader.
            return ParsedPlist(value: try BinaryPlistParser.parse(data), format: .binary)
        }
        #if canImport(Darwin)
        if let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           let converted = convertFoundation(object, depth: 0) {
            return ParsedPlist(value: converted, format: .xml)
        }
        #endif
        return ParsedPlist(value: try XMLPlistParser.parse(data), format: .xml)
    }

    #if canImport(Darwin)
    private static func convertFoundation(_ object: Any, depth: Int) -> PlistValue? {
        guard depth <= maxDepth else { return nil }
        if let text = object as? String { return .string(text) }
        if let data = object as? Data { return .data(data) }
        if let date = object as? Date {
            return .date(ISO8601DateFormatter().string(from: date))
        }
        if let flag = object as? Bool {
            return .boolean(flag)
        }
        if let number = object as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .boolean(number.boolValue)
            }
            let type = String(cString: number.objCType)
            if type == "f" || type == "d" {
                return .real(number.doubleValue)
            }
            return .integer(number.int64Value)
        }
        if let array = object as? [Any] {
            var items: [PlistValue] = []
            for item in array {
                guard let converted = convertFoundation(item, depth: depth + 1) else { return nil }
                items.append(converted)
            }
            return .array(items)
        }
        if let dictionary = object as? [String: Any] {
            var items: [String: PlistValue] = [:]
            for (key, item) in dictionary {
                guard let converted = convertFoundation(item, depth: depth + 1) else { return nil }
                items[key] = converted
            }
            return .dictionary(items)
        }
        return nil
    }
    #endif
}

// MARK: - Binary plist

enum BinaryPlistParser {
    private struct Trailer {
        var offsetIntSize: Int
        var objectRefSize: Int
        var objectCount: Int
        var topObject: Int
        var offsetTableOffset: Int
    }

    static func parse(_ data: Data) throws -> PlistValue {
        let bytes = [UInt8](data)
        guard bytes.count >= 8 + 32, Array(bytes.prefix(8)) == Array("bplist00".utf8) else {
            throw APKError.badPlist("不是有效的二进制 plist")
        }
        let trailerStart = bytes.count - 32
        let trailer = Trailer(
            offsetIntSize: Int(bytes[trailerStart + 6]),
            objectRefSize: Int(bytes[trailerStart + 7]),
            objectCount: Int(try bigEndian(bytes, trailerStart + 8, 8)),
            topObject: Int(try bigEndian(bytes, trailerStart + 16, 8)),
            offsetTableOffset: Int(try bigEndian(bytes, trailerStart + 24, 8))
        )
        guard (1...8).contains(trailer.offsetIntSize), (1...8).contains(trailer.objectRefSize) else {
            throw APKError.badPlist("二进制 plist 尾部记录无效")
        }
        guard trailer.objectCount > 0,
              trailer.topObject < trailer.objectCount,
              trailer.offsetTableOffset >= 8,
              trailer.offsetTableOffset + trailer.objectCount * trailer.offsetIntSize <= trailerStart else {
            throw APKError.badPlist("二进制 plist 偏移表无效")
        }
        var offsets: [Int] = []
        offsets.reserveCapacity(trailer.objectCount)
        for index in 0..<trailer.objectCount {
            let position = trailer.offsetTableOffset + index * trailer.offsetIntSize
            offsets.append(Int(try bigEndian(bytes, position, trailer.offsetIntSize)))
        }
        var parser = ObjectReader(bytes: bytes, trailer: trailer, offsets: offsets, limit: trailer.offsetTableOffset)
        return try parser.readObject(trailer.topObject, depth: 0)
    }

    private struct ObjectReader {
        let bytes: [UInt8]
        let trailer: Trailer
        let offsets: [Int]
        let limit: Int
        /// Objects currently being read on this path, to reject reference cycles.
        var visiting: Set<Int> = []

        mutating func readObject(_ index: Int, depth: Int) throws -> PlistValue {
            guard depth <= 128 else { throw APKError.badPlist("二进制 plist 嵌套过深") }
            guard !visiting.contains(index) else {
                throw APKError.badPlist("二进制 plist 存在循环引用")
            }
            guard index >= 0, index < offsets.count else {
                throw APKError.badPlist("二进制 plist 对象引用越界")
            }
            var cursor = offsets[index]
            guard cursor >= 8, cursor < limit else {
                throw APKError.badPlist("二进制 plist 对象偏移越界")
            }
            let marker = bytes[cursor]
            cursor += 1
            let kind = marker >> 4
            let info = Int(marker & 0x0F)
            visiting.insert(index)
            defer { visiting.remove(index) }
            switch kind {
            case 0x0:
                switch marker {
                case 0x08: return .boolean(false)
                case 0x09: return .boolean(true)
                case 0x00, 0x0F: return .string("")
                default: throw APKError.badPlist("未知的二进制 plist 标记")
                }
            case 0x1:
                guard info <= 4 else { throw APKError.badPlist("二进制 plist 整数长度无效") }
                let length = 1 << info
                if length == 16 {
                    let high = try bigEndian(bytes, cursor, 8)
                    let low = try bigEndian(bytes, cursor + 8, 8)
                    if high == 0 || (high == UInt64.max && low & (1 << 63) != 0) {
                        return .integer(Int64(bitPattern: low))
                    }
                    throw APKError.badPlist("二进制 plist 整数超出范围")
                }
                let raw = try bigEndian(bytes, cursor, length)
                if length == 8 {
                    return .integer(Int64(bitPattern: raw))
                }
                return .integer(signExtend(raw, bytes: length))
            case 0x2:
                let length = 1 << info
                if length == 4 {
                    let raw = UInt32(try bigEndian(bytes, cursor, 4))
                    return .real(Double(Float(bitPattern: raw)))
                }
                if length == 8 {
                    return .real(Double(bitPattern: try bigEndian(bytes, cursor, 8)))
                }
                throw APKError.badPlist("不支持的实数长度")
            case 0x3:
                let seconds = Double(bitPattern: try bigEndian(bytes, cursor, 8))
                let date = Date(timeIntervalSinceReferenceDate: seconds)
                let formatter = ISO8601DateFormatter()
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                return .date(formatter.string(from: date))
            case 0x4:
                let length = try readCount(info, cursor: &cursor)
                try checkRange(cursor, length)
                return .data(Data(bytes[cursor..<(cursor + length)]))
            case 0x5:
                let length = try readCount(info, cursor: &cursor)
                try checkRange(cursor, length)
                let slice = Array(bytes[cursor..<(cursor + length)])
                let text = String(bytes: slice, encoding: .ascii)
                    ?? String(bytes: slice, encoding: .isoLatin1)
                    ?? ""
                return .string(text)
            case 0x6:
                let count = try readCount(info, cursor: &cursor)
                try checkRange(cursor, count * 2)
                var units: [UInt16] = []
                units.reserveCapacity(count)
                for position in 0..<count {
                    units.append(UInt16(try bigEndian(bytes, cursor + position * 2, 2)))
                }
                return .string(String(decoding: units, as: UTF16.self))
            case 0x8:
                let length = info + 1
                return .integer(Int64(try bigEndian(bytes, cursor, length)))
            case 0xA, 0xC:
                let count = try readCount(info, cursor: &cursor)
                let refs = try readReferences(count, cursor: cursor)
                var items: [PlistValue] = []
                items.reserveCapacity(refs.count)
                for ref in refs {
                    items.append(try readObject(ref, depth: depth + 1))
                }
                return .array(items)
            case 0xD:
                let count = try readCount(info, cursor: &cursor)
                let keyRefs = try readReferences(count, cursor: cursor)
                let valueRefs = try readReferences(count, cursor: cursor + count * trailer.objectRefSize)
                var items: [String: PlistValue] = [:]
                for position in 0..<count {
                    let key = try readObject(keyRefs[position], depth: depth + 1)
                    let value = try readObject(valueRefs[position], depth: depth + 1)
                    items[key.stringValue ?? ""] = value
                }
                return .dictionary(items)
            default:
                throw APKError.badPlist(String(format: "未知的二进制 plist 标记 0x%02X", marker))
            }
        }

        private func readCount(_ info: Int, cursor: inout Int) throws -> Int {
            if info != 0x0F { return info }
            guard cursor < limit else { throw APKError.truncated }
            let marker = bytes[cursor]
            guard marker >> 4 == 0x1 else {
                throw APKError.badPlist("二进制 plist 长度字段无效")
            }
            let length = 1 << Int(marker & 0x0F)
            let value = try bigEndian(bytes, cursor + 1, length)
            cursor += 1 + length
            guard value <= UInt64(Int.max) else { throw APKError.badPlist("二进制 plist 长度过大") }
            return Int(value)
        }

        private func readReferences(_ count: Int, cursor: Int) throws -> [Int] {
            guard count >= 0, count <= bytes.count else { throw APKError.badPlist("二进制 plist 数量无效") }
            try checkRange(cursor, count * trailer.objectRefSize)
            var refs: [Int] = []
            refs.reserveCapacity(count)
            for position in 0..<count {
                refs.append(Int(try bigEndian(bytes, cursor + position * trailer.objectRefSize, trailer.objectRefSize)))
            }
            return refs
        }

        private func checkRange(_ start: Int, _ length: Int) throws {
            guard start >= 0, length >= 0, start <= limit, start + length <= limit else {
                throw APKError.truncated
            }
        }
    }

    static func signExtend(_ value: UInt64, bytes count: Int) -> Int64 {
        let bits = count * 8
        guard bits < 64 else { return Int64(bitPattern: value) }
        let signBit = UInt64(1) << (bits - 1)
        if value & signBit != 0 {
            let mask = ~UInt64(0) << bits
            return Int64(bitPattern: value | mask)
        }
        return Int64(value)
    }

    static func bigEndian(_ bytes: [UInt8], _ offset: Int, _ size: Int) throws -> UInt64 {
        guard size >= 1, size <= 8, offset >= 0, offset + size <= bytes.count else {
            throw APKError.truncated
        }
        var value: UInt64 = 0
        for index in 0..<size {
            value = (value << 8) | UInt64(bytes[offset + index])
        }
        return value
    }
}

// MARK: - XML plist

enum XMLPlistParser {
    indirect enum Node {
        case element(name: String, children: [Node])
        case text(String)
    }

    static func parse(_ data: Data) throws -> PlistValue {
        guard var text = decode(data) else {
            throw APKError.badPlist("plist 不是 UTF-8 或 UTF-16 文本")
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        var scanner = Scanner(characters: Array(text))
        let roots = try scanner.parseNodes(untilClosingTag: false, depth: 0)
        guard let plist = roots.compactMap(asElement).first(where: { $0.name == "plist" }) else {
            throw APKError.badPlist("没有找到 plist 根元素")
        }
        guard let root = plist.children.compactMap(asElement).first else {
            throw APKError.badPlist("plist 为空")
        }
        return try convert(root, depth: 0)
    }

    private static func decode(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(2))
        if bytes.count == 2, (bytes[0] == 0xFF && bytes[1] == 0xFE) || (bytes[0] == 0xFE && bytes[1] == 0xFF) {
            return String(data: data, encoding: .utf16)
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        return String(data: data, encoding: .utf16)
    }

    private static func asElement(_ node: Node) -> (name: String, children: [Node])? {
        if case .element(let name, let children) = node { return (name, children) }
        return nil
    }

    private static func textContent(_ children: [Node]) -> String {
        children.compactMap { node -> String? in
            if case .text(let value) = node { return value }
            return nil
        }.joined()
    }

    private static func convert(_ element: (name: String, children: [Node]), depth: Int) throws -> PlistValue {
        guard depth <= 128 else { throw APKError.badPlist("plist 嵌套过深") }
        switch element.name {
        case "dict":
            var items: [String: PlistValue] = [:]
            var pendingKey: String?
            for child in element.children.compactMap(asElement) {
                if child.name == "key" {
                    pendingKey = textContent(child.children)
                    continue
                }
                guard let key = pendingKey else { continue }
                items[key] = try convert(child, depth: depth + 1)
                pendingKey = nil
            }
            return .dictionary(items)
        case "array":
            var items: [PlistValue] = []
            for child in element.children.compactMap(asElement) {
                items.append(try convert(child, depth: depth + 1))
            }
            return .array(items)
        case "string":
            return .string(textContent(element.children))
        case "integer":
            let text = textContent(element.children).trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = Int64(text) { return .integer(value) }
            if text.lowercased().hasPrefix("0x"), let value = UInt64(text.dropFirst(2), radix: 16) {
                return .integer(Int64(bitPattern: value))
            }
            if text.hasPrefix("-0x"), let value = UInt64(text.dropFirst(3), radix: 16) {
                return .integer(-Int64(value))
            }
            throw APKError.badPlist("整数无效：\(text)")
        case "real":
            let text = textContent(element.children).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let value = Double(text) else { throw APKError.badPlist("实数无效：\(text)") }
            return .real(value)
        case "true":
            return .boolean(true)
        case "false":
            return .boolean(false)
        case "date":
            return .date(textContent(element.children).trimmingCharacters(in: .whitespacesAndNewlines))
        case "data":
            let text = textContent(element.children)
            guard let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters) else {
                throw APKError.badPlist("data 不是有效的 Base64")
            }
            return .data(data)
        default:
            throw APKError.badPlist("未知的 plist 元素：\(element.name)")
        }
    }

    private struct Scanner {
        let characters: [Character]
        var index = 0

        init(characters: [Character]) {
            self.characters = characters
        }

        mutating func parseNodes(untilClosingTag: Bool, depth: Int) throws -> [Node] {
            guard depth <= 256 else { throw APKError.badPlist("XML 嵌套过深") }
            var nodes: [Node] = []
            var text = ""
            while index < characters.count {
                if characters[index] != "<" {
                    text.append(characters[index])
                    index += 1
                    continue
                }
                if !text.isEmpty {
                    nodes.append(.text(decodeEntities(text)))
                    text = ""
                }
                if matches("<!--") {
                    try skip(past: "-->")
                    continue
                }
                if matches("<![CDATA[") {
                    index += "<![CDATA[".count
                    let start = index
                    try skip(past: "]]>")
                    let end = index - "]]>".count
                    nodes.append(.text(String(characters[start..<end])))
                    continue
                }
                if matches("<?") {
                    try skip(past: "?>")
                    continue
                }
                if matches("<!") {
                    try skipDeclaration()
                    continue
                }
                if matches("</") {
                    index += 2
                    _ = readName()
                    skipSpaces()
                    guard index < characters.count, characters[index] == ">" else {
                        throw APKError.badPlist("XML 结束标签无效")
                    }
                    index += 1
                    if untilClosingTag { return nodes }
                    throw APKError.badPlist("多余的 XML 结束标签")
                }
                index += 1
                let name = readName()
                guard !name.isEmpty else { throw APKError.badPlist("XML 标签名为空") }
                var selfClosing = false
                var quote: Character?
                while index < characters.count {
                    let character = characters[index]
                    if let active = quote {
                        if character == active { quote = nil }
                    } else if character == "\"" || character == "'" {
                        quote = character
                    } else if character == ">" {
                        var back = index - 1
                        while back >= 0, characters[back].isWhitespace { back -= 1 }
                        selfClosing = back >= 0 && characters[back] == "/"
                        index += 1
                        break
                    }
                    index += 1
                }
                if selfClosing {
                    nodes.append(.element(name: name, children: []))
                } else {
                    let children = try parseNodes(untilClosingTag: true, depth: depth + 1)
                    nodes.append(.element(name: name, children: children))
                }
            }
            if !text.isEmpty {
                nodes.append(.text(decodeEntities(text)))
            }
            if untilClosingTag {
                throw APKError.badPlist("XML 缺少结束标签")
            }
            return nodes
        }

        private func matches(_ literal: String) -> Bool {
            let target = Array(literal)
            guard index + target.count <= characters.count else { return false }
            for offset in 0..<target.count where characters[index + offset] != target[offset] {
                return false
            }
            return true
        }

        private mutating func skip(past literal: String) throws {
            while index < characters.count {
                if matches(literal) {
                    index += literal.count
                    return
                }
                index += 1
            }
            throw APKError.badPlist("XML 注释或声明未结束")
        }

        private mutating func skipDeclaration() throws {
            var bracketDepth = 0
            while index < characters.count {
                let character = characters[index]
                if character == "[" { bracketDepth += 1 }
                if character == "]" { bracketDepth = max(0, bracketDepth - 1) }
                if character == ">", bracketDepth == 0 {
                    index += 1
                    return
                }
                index += 1
            }
            throw APKError.badPlist("XML 声明未结束")
        }

        private mutating func readName() -> String {
            let start = index
            while index < characters.count {
                let character = characters[index]
                if character.isWhitespace || character == ">" || character == "/" || character == "<" { break }
                index += 1
            }
            return String(characters[start..<index])
        }

        private mutating func skipSpaces() {
            while index < characters.count, characters[index].isWhitespace { index += 1 }
        }
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var output = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            output += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            guard let semicolon = after.firstIndex(of: ";"),
                  after.distance(from: after.startIndex, to: semicolon) <= 10 else {
                output.append("&")
                rest = after
                continue
            }
            let entity = String(after[..<semicolon])
            if let decoded = decodeEntity(entity) {
                output += decoded
            } else {
                output += "&" + entity + ";"
            }
            rest = after[after.index(after: semicolon)...]
        }
        output += rest
        return output
    }

    private static func decodeEntity(_ entity: String) -> String? {
        switch entity {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        default:
            if entity.hasPrefix("#x") || entity.hasPrefix("#X"),
               let value = UInt32(entity.dropFirst(2), radix: 16),
               let scalar = Unicode.Scalar(value) {
                return String(Character(scalar))
            }
            if entity.hasPrefix("#"),
               let value = UInt32(entity.dropFirst()),
               let scalar = Unicode.Scalar(value) {
                return String(Character(scalar))
            }
            return nil
        }
    }
}
