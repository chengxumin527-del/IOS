import Foundation

/// Raw DEFLATE (RFC 1951), the compression ZIP uses for method 8.
/// No zlib wrapper. Output is capped so a hostile archive cannot expand without bound.
public enum Inflate {
    public static func decompress(_ data: Data, maxOutput: Int = 64 * 1024 * 1024) throws -> Data {
        Data(try decompress(bytes: [UInt8](data), maxOutput: maxOutput, reserve: 0, truncateAt: nil))
    }

    static func decompress(
        bytes: [UInt8],
        maxOutput: Int,
        reserve: Int,
        truncateAt: Int?
    ) throws -> [UInt8] {
        var stream = Bitstream(bytes: bytes)
        var output: [UInt8] = []
        if reserve > 0 {
            output.reserveCapacity(min(reserve, maxOutput))
        }
        let limit = truncateAt ?? maxOutput
        var final = false
        while !final {
            final = try stream.bitsLSB(1) == 1
            let kind = try stream.bitsLSB(2)
            switch kind {
            case 0:
                try stored(&stream, into: &output, limit: limit, truncate: truncateAt != nil)
            case 1:
                try codes(
                    literal: FixedTrees.literal,
                    distance: FixedTrees.distance,
                    stream: &stream,
                    into: &output,
                    limit: limit,
                    truncate: truncateAt != nil
                )
            case 2:
                let trees = try dynamicTrees(&stream)
                try codes(
                    literal: trees.literal,
                    distance: trees.distance,
                    stream: &stream,
                    into: &output,
                    limit: limit,
                    truncate: truncateAt != nil
                )
            default:
                throw APKError.inflateFailed("无效的块类型")
            }
            if truncateAt != nil, output.count >= limit {
                return Array(output.prefix(limit))
            }
        }
        return output
    }
}

private struct Bitstream {
    let bytes: [UInt8]
    var bitPos = 0

    var bitsRemaining: Int { bytes.count * 8 - bitPos }

    mutating func alignToByte() {
        if bitPos & 7 != 0 {
            bitPos = (bitPos + 7) & ~7
        }
    }

    mutating func bit() throws -> Int {
        guard bitPos < bytes.count * 8 else { throw APKError.inflateFailed("数据提前结束") }
        let value = Int(bytes[bitPos >> 3])
        let bit = (value >> (bitPos & 7)) & 1
        bitPos += 1
        return bit
    }

    mutating func bitsLSB(_ count: Int) throws -> Int {
        var value = 0
        for shift in 0..<count {
            value |= try bit() << shift
        }
        return value
    }

    func peekMSB(_ count: Int) -> Int? {
        guard bitPos + count <= bytes.count * 8 else { return nil }
        var value = 0
        var position = bitPos
        for _ in 0..<count {
            let byte = Int(bytes[position >> 3])
            let bit = (byte >> (position & 7)) & 1
            value = (value << 1) | bit
            position += 1
        }
        return value
    }

    mutating func skip(_ count: Int) throws {
        guard bitPos + count <= bytes.count * 8 else { throw APKError.inflateFailed("数据提前结束") }
        bitPos += count
    }
}

private struct Huffman {
    private let symbols: [Int]
    private let lengths: [UInt8]

    init(codeLengths: [Int]) throws {
        guard codeLengths.allSatisfy({ $0 >= 0 && $0 <= 15 }) else {
            throw APKError.inflateFailed("Huffman 码长无效")
        }
        var counts = [Int](repeating: 0, count: 16)
        for length in codeLengths where length > 0 {
            counts[length] += 1
        }
        var remaining = 1
        for length in 1...15 {
            remaining <<= 1
            remaining -= counts[length]
            if remaining < 0 {
                throw APKError.inflateFailed("Huffman 表溢出")
            }
        }

        var nextCode = [Int](repeating: 0, count: 16)
        var code = 0
        for bits in 1...15 {
            code = (code + counts[bits - 1]) << 1
            nextCode[bits] = code
        }

        let width = 15
        var symbols = [Int](repeating: -1, count: 1 << width)
        var lengths = [UInt8](repeating: 0, count: 1 << width)
        for (symbol, length) in codeLengths.enumerated() where length > 0 {
            let assigned = nextCode[length]
            nextCode[length] = assigned + 1
            if assigned >= (1 << length) {
                throw APKError.inflateFailed("Huffman 编码超出范围")
            }
            let fillBits = width - length
            let base = assigned << fillBits
            let fill = 1 << fillBits
            for index in 0..<fill {
                symbols[base + index] = symbol
                lengths[base + index] = UInt8(length)
            }
        }
        self.symbols = symbols
        self.lengths = lengths
    }

    func decode(_ stream: inout Bitstream) throws -> Int {
        let available = stream.bitsRemaining
        if available <= 0 { throw APKError.inflateFailed("数据提前结束") }
        let count = min(15, available)
        guard let peeked = stream.peekMSB(count) else { throw APKError.inflateFailed("数据提前结束") }
        let index = count == 15 ? peeked : (peeked << (15 - count))
        guard index >= 0, index < symbols.count else { throw APKError.inflateFailed("Huffman 解码失败") }
        let symbol = symbols[index]
        let length = Int(lengths[index])
        if symbol < 0 || length == 0 || length > available {
            throw APKError.inflateFailed("Huffman 解码失败")
        }
        try stream.skip(length)
        return symbol
    }
}

private enum FixedTrees {
    static let literal: Huffman = {
        var lengths = [Int](repeating: 0, count: 288)
        for index in 0...143 { lengths[index] = 8 }
        for index in 144...255 { lengths[index] = 9 }
        for index in 256...279 { lengths[index] = 7 }
        for index in 280...287 { lengths[index] = 8 }
        return try! Huffman(codeLengths: lengths)
    }()

    static let distance: Huffman = {
        try! Huffman(codeLengths: [Int](repeating: 5, count: 32))
    }()
}

private let lengthBase = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
]
private let lengthExtra = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
]
private let distanceBase = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
    8193, 12289, 16385, 24577
]
private let distanceExtra = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
]

private func stored(
    _ stream: inout Bitstream,
    into output: inout [UInt8],
    limit: Int,
    truncate: Bool
) throws {
    stream.alignToByte()
    let length = try stream.bitsLSB(16)
    let complement = try stream.bitsLSB(16)
    guard length ^ 0xFFFF == complement else {
        throw APKError.inflateFailed("存储块长度校验失败")
    }
    let start = stream.bitPos >> 3
    guard start + length <= stream.bytes.count else { throw APKError.inflateFailed("数据提前结束") }
    let room = limit - output.count
    if length > room {
        if truncate, room > 0 {
            output.append(contentsOf: stream.bytes[start..<(start + room)])
        }
        if truncate { return }
        throw APKError.inflateFailed("解压结果超过大小上限")
    }
    if length > 0 {
        output.append(contentsOf: stream.bytes[start..<(start + length)])
    }
    stream.bitPos += length * 8
}

private func dynamicTrees(_ stream: inout Bitstream) throws -> (literal: Huffman, distance: Huffman) {
    let literalCount = try stream.bitsLSB(5) + 257
    let distanceCount = try stream.bitsLSB(5) + 1
    let codeLengthCount = try stream.bitsLSB(4) + 4
    let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
    var codeLengths = [Int](repeating: 0, count: 19)
    for index in 0..<codeLengthCount {
        codeLengths[order[index]] = try stream.bitsLSB(3)
    }
    let decoder = try Huffman(codeLengths: codeLengths)
    var lengths: [Int] = []
    lengths.reserveCapacity(literalCount + distanceCount)
    let total = literalCount + distanceCount
    while lengths.count < total {
        let symbol = try decoder.decode(&stream)
        switch symbol {
        case 0...15:
            lengths.append(symbol)
        case 16:
            guard let previous = lengths.last else { throw APKError.inflateFailed("重复码长缺少前值") }
            let count = try stream.bitsLSB(2) + 3
            guard lengths.count + count <= total else { throw APKError.inflateFailed("码长表过长") }
            lengths.append(contentsOf: repeatElement(previous, count: count))
        case 17:
            let count = try stream.bitsLSB(3) + 3
            guard lengths.count + count <= total else { throw APKError.inflateFailed("码长表过长") }
            lengths.append(contentsOf: repeatElement(0, count: count))
        case 18:
            let count = try stream.bitsLSB(7) + 11
            guard lengths.count + count <= total else { throw APKError.inflateFailed("码长表过长") }
            lengths.append(contentsOf: repeatElement(0, count: count))
        default:
            throw APKError.inflateFailed("码长符号无效")
        }
    }
    let literal = try Huffman(codeLengths: Array(lengths[0..<literalCount]))
    let distance = try Huffman(codeLengths: Array(lengths[literalCount...]))
    return (literal, distance)
}

private func codes(
    literal: Huffman,
    distance: Huffman,
    stream: inout Bitstream,
    into output: inout [UInt8],
    limit: Int,
    truncate: Bool
) throws {
    while true {
        if truncate, output.count >= limit { return }
        let symbol = try literal.decode(&stream)
        if symbol < 256 {
            if output.count >= limit {
                if truncate { return }
                throw APKError.inflateFailed("解压结果超过大小上限")
            }
            output.append(UInt8(symbol))
        } else if symbol == 256 {
            return
        } else if symbol <= 285 {
            let index = symbol - 257
            guard index < lengthBase.count else { throw APKError.inflateFailed("长度码无效") }
            let extra = lengthExtra[index]
            let length = lengthBase[index] + (extra > 0 ? try stream.bitsLSB(extra) : 0)
            let distanceSymbol = try distance.decode(&stream)
            guard distanceSymbol >= 0, distanceSymbol < distanceBase.count else {
                throw APKError.inflateFailed("距离码无效")
            }
            let distanceExtraBits = distanceExtra[distanceSymbol]
            let distance = distanceBase[distanceSymbol] + (distanceExtraBits > 0 ? try stream.bitsLSB(distanceExtraBits) : 0)
            try copy(distance: distance, length: length, into: &output, limit: limit, truncate: truncate)
            if truncate, output.count >= limit { return }
        } else {
            throw APKError.inflateFailed("字面量码无效")
        }
    }
}

private func copy(distance: Int, length: Int, into output: inout [UInt8], limit: Int, truncate: Bool) throws {
    guard distance > 0, distance <= output.count, length >= 0 else {
        throw APKError.inflateFailed("回引距离无效")
    }
    var remaining = length
    if output.count + remaining > limit {
        if !truncate { throw APKError.inflateFailed("解压结果超过大小上限") }
        remaining = limit - output.count
    }
    output.reserveCapacity(output.count + remaining)
    for _ in 0..<remaining {
        output.append(output[output.count - distance])
    }
}
