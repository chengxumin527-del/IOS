import Foundation

public struct XMLNamespace: Equatable, Sendable {
    public var prefix: String
    public var uri: String
}

public struct XMLAttribute: Equatable, Sendable {
    public var namespaceURI: String?
    public var name: String
    public var value: String
    public var resourceID: UInt32?
}

public struct XMLElement: Equatable, Sendable {
    public var name: String
    public var namespaceURI: String?
    public var attributes: [XMLAttribute]
    public var children: [XMLNode]
    public var declaredNamespaces: [XMLNamespace]

    public func attribute(_ localName: String) -> XMLAttribute? {
        attributes.first { $0.name == localName }
    }
}

public enum XMLNode: Equatable, Sendable {
    case element(XMLElement)
    case text(String)
}

public struct XMLDocument: Equatable, Sendable {
    public var root: XMLElement?

    public func prettyPrinted() -> String {
        guard let root else { return "" }
        var lines = ["<?xml version=\"1.0\" encoding=\"utf-8\"?>"]
        write(root, indent: 0, inherited: [:], into: &lines)
        return lines.joined(separator: "\n")
    }

    private func write(
        _ element: XMLElement,
        indent: Int,
        inherited: [String: String],
        into lines: inout [String]
    ) {
        var namespaces = inherited
        for item in element.declaredNamespaces where !item.prefix.isEmpty {
            namespaces[item.prefix] = item.uri
        }
        let pad = String(repeating: "  ", count: indent)
        var open = "\(pad)<\(qualified(element.name, uri: element.namespaceURI, namespaces: namespaces))"
        for item in element.declaredNamespaces where !item.prefix.isEmpty {
            open += "\n\(pad)    xmlns:\(item.prefix)=\"\(xmlEscape(item.uri))\""
        }
        for attribute in element.attributes {
            let prefix = prefixFor(attribute.namespaceURI, namespaces: namespaces)
            let display = prefix.isEmpty ? attribute.name : "\(prefix):\(attribute.name)"
            open += "\n\(pad)    \(display)=\"\(xmlEscape(attribute.value))\""
        }
        let elementChildren = element.children
        if elementChildren.isEmpty {
            open += " />"
            lines.append(open)
            return
        }
        open += ">"
        lines.append(open)
        for child in elementChildren {
            switch child {
            case .element(let childElement):
                write(childElement, indent: indent + 1, inherited: namespaces, into: &lines)
            case .text(let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    lines.append("\(pad)  \(xmlEscape(trimmed))")
                }
            }
        }
        lines.append("\(pad)</\(qualified(element.name, uri: element.namespaceURI, namespaces: namespaces))>")
    }

    private func qualified(_ name: String, uri: String?, namespaces: [String: String]) -> String {
        let prefix = prefixFor(uri, namespaces: namespaces)
        return prefix.isEmpty ? name : "\(prefix):\(name)"
    }

    private func prefixFor(_ uri: String?, namespaces: [String: String]) -> String {
        guard let uri, !uri.isEmpty else { return "" }
        if let prefix = namespaces.first(where: { $0.value == uri })?.key {
            return prefix
        }
        if uri == AndroidValues.androidNamespace { return "android" }
        return "ns"
    }
}

enum AndroidBinaryXML {
    static func parse(data: Data, resources: ResourceTable?) throws -> XMLDocument {
        let bytes = [UInt8](data)
        guard bytes.count >= 8 else { throw APKError.badXML("文件太短") }
        let type = try Bytes.u16(bytes, 0)
        guard type == 0x0003 else { throw APKError.badXML("不是 Android 二进制 XML") }
        let headerSize = Int(try Bytes.u16(bytes, 2))
        let fileSize = Int(try Bytes.u32(bytes, 4))
        let end = min(bytes.count, max(fileSize, headerSize))
        var cursor = headerSize
        var pool: StringPool?
        var resourceMap: [UInt32] = []
        var stack: [XMLElement] = []
        var root: XMLElement?
        var pendingNamespaces: [XMLNamespace] = []

        while cursor + 8 <= end {
            let chunkType = try Bytes.u16(bytes, cursor)
            let chunkHeader = Int(try Bytes.u16(bytes, cursor + 2))
            let chunkSize = Int(try Bytes.u32(bytes, cursor + 4))
            guard chunkSize >= 8, cursor + chunkSize <= end else {
                throw APKError.badXML("块大小无效，偏移 \(cursor)")
            }
            let next = cursor + chunkSize
            switch chunkType {
            case 0x0001:
                pool = try StringPool.parse(bytes: bytes, offset: cursor)
            case 0x0180:
                resourceMap = readMap(bytes: bytes, start: cursor + chunkHeader, end: next)
            case 0x0100:
                if let namespace = readNamespace(bytes, cursor, chunkHeader, pool) {
                    pendingNamespaces.append(namespace)
                }
            case 0x0101:
                _ = readNamespace(bytes, cursor, chunkHeader, pool)
            case 0x0102:
                let element = try readElement(
                    bytes: bytes,
                    chunkStart: cursor,
                    headerSize: chunkHeader,
                    chunkEnd: next,
                    pool: pool,
                    resourceMap: resourceMap,
                    resources: resources,
                    declared: pendingNamespaces
                )
                pendingNamespaces.removeAll()
                stack.append(element)
            case 0x0103:
                guard !stack.isEmpty else { throw APKError.badXML("元素结束标记不匹配") }
                let finished = stack.removeLast()
                if stack.isEmpty {
                    root = finished
                } else {
                    stack[stack.count - 1].children.append(.element(finished))
                }
            case 0x0104:
                if let text = readText(bytes, cursor, chunkHeader, pool), !stack.isEmpty {
                    stack[stack.count - 1].children.append(.text(text))
                }
            default:
                break
            }
            cursor = next
        }
        if root == nil, let leftover = stack.last {
            root = leftover
        }
        return XMLDocument(root: root)
    }

    private static func readMap(bytes: [UInt8], start: Int, end: Int) -> [UInt32] {
        guard start <= end else { return [] }
        var values: [UInt32] = []
        var cursor = start
        while cursor + 4 <= end {
            if let value = try? Bytes.u32(bytes, cursor) {
                values.append(value)
            }
            cursor += 4
        }
        return values
    }

    private static func readNamespace(
        _ bytes: [UInt8],
        _ chunkStart: Int,
        _ headerSize: Int,
        _ pool: StringPool?
    ) -> XMLNamespace? {
        let base = chunkStart + headerSize
        guard let prefixIndex = try? Bytes.u32(bytes, base),
              let uriIndex = try? Bytes.u32(bytes, base + 4) else { return nil }
        let prefix = pool?.get(prefixIndex) ?? ""
        let uri = pool?.get(uriIndex) ?? ""
        if prefix.isEmpty && uri.isEmpty { return nil }
        return XMLNamespace(prefix: prefix, uri: uri)
    }

    private static func readText(
        _ bytes: [UInt8],
        _ chunkStart: Int,
        _ headerSize: Int,
        _ pool: StringPool?
    ) -> String? {
        let base = chunkStart + headerSize
        guard let index = try? Bytes.u32(bytes, base) else { return nil }
        return pool?.get(index)
    }

    private static func readElement(
        bytes: [UInt8],
        chunkStart: Int,
        headerSize: Int,
        chunkEnd: Int,
        pool: StringPool?,
        resourceMap: [UInt32],
        resources: ResourceTable?,
        declared: [XMLNamespace]
    ) throws -> XMLElement {
        let base = chunkStart + headerSize
        guard base + 20 <= chunkEnd else { throw APKError.badXML("元素头被截断") }
        let namespaceIndex = try Bytes.u32(bytes, base)
        let nameIndex = try Bytes.u32(bytes, base + 4)
        let attributeStart = Int(try Bytes.u16(bytes, base + 8))
        let attributeSize = Int(try Bytes.u16(bytes, base + 10))
        let attributeCount = Int(try Bytes.u16(bytes, base + 12))
        let stride = attributeSize >= 20 ? attributeSize : 20
        // aapt writes attributeStart as an offset that is not consistent across
        // versions. Attributes always follow the 20-byte extension; honor a larger
        // absolute offset only when it still points at that array.
        var attributeCursor = base + 20
        let absolute = chunkStart + attributeStart
        if attributeStart > 20, absolute >= attributeCursor, absolute + stride <= chunkEnd {
            attributeCursor = absolute
        }
        var attributes: [XMLAttribute] = []
        attributes.reserveCapacity(attributeCount)
        for _ in 0..<attributeCount {
            guard attributeCursor + 20 <= chunkEnd else { break }
            let attributeNS = try Bytes.u32(bytes, attributeCursor)
            let attributeName = try Bytes.u32(bytes, attributeCursor + 4)
            let rawValue = try Bytes.u32(bytes, attributeCursor + 8)
            let packedType = try Bytes.u32(bytes, attributeCursor + 12)
            let data = try Bytes.u32(bytes, attributeCursor + 16)
            let dataType = UInt8((packedType >> 24) & 0xFF)
            attributes.append(makeAttribute(
                namespaceIndex: attributeNS,
                nameIndex: attributeName,
                rawValue: rawValue,
                dataType: dataType,
                data: data,
                pool: pool,
                resourceMap: resourceMap,
                resources: resources
            ))
            attributeCursor += stride
        }
        let name = pool?.get(nameIndex) ?? "element"
        let namespace = pool?.get(namespaceIndex)
        return XMLElement(
            name: name,
            namespaceURI: namespace,
            attributes: attributes,
            children: [],
            declaredNamespaces: declared
        )
    }

    private static func makeAttribute(
        namespaceIndex: UInt32,
        nameIndex: UInt32,
        rawValue: UInt32,
        dataType: UInt8,
        data: UInt32,
        pool: StringPool?,
        resourceMap: [UInt32],
        resources: ResourceTable?
    ) -> XMLAttribute {
        let namePosition = Int(nameIndex)
        let mappedID: UInt32? = (namePosition >= 0 && namePosition < resourceMap.count) ? resourceMap[namePosition] : nil
        var localName = pool?.get(nameIndex) ?? ""
        if localName.isEmpty {
            if let mappedID, let known = AndroidAttributes.name(for: mappedID) {
                localName = known
            } else if let mappedID, mappedID != 0 {
                localName = String(format: "attr_%08x", mappedID)
            } else {
                localName = "attr"
            }
        }
        var namespace = pool?.get(namespaceIndex)
        if (namespace == nil || namespace?.isEmpty == true), let mappedID, mappedID & 0xFF000000 == 0x01000000 {
            namespace = AndroidValues.androidNamespace
        }
        let rawString = pool?.get(rawValue)
        let value = AndroidValues.format(
            type: dataType,
            data: data,
            rawString: rawString,
            attribute: localName,
            resources: resources
        )
        let reference: UInt32? = (dataType == 0x01 || dataType == 0x07) ? data : nil
        return XMLAttribute(namespaceURI: namespace, name: localName, value: value, resourceID: reference)
    }
}

func xmlEscape(_ text: String) -> String {
    var output = ""
    output.reserveCapacity(text.count)
    for character in text {
        switch character {
        case "&": output += "&amp;"
        case "<": output += "&lt;"
        case ">": output += "&gt;"
        case "\"": output += "&quot;"
        case "'": output += "&apos;"
        default: output.append(character)
        }
    }
    return output
}
