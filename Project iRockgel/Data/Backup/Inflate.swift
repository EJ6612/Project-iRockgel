//
//  Inflate.swift
//  Project iRockgel
//

import Foundation

/// Unpacks raw DEFLATE data (RFC 1951), the compression in .zip files, so the
/// app can read backups made on Android (SRS R10.8).
///
/// A small, plain decoder in the style of zlib's "puff", with no platform
/// parts, so the same code is tested on any platform. Backups are at most a
/// few megabytes, so speed hardly matters.
enum Inflate {
    enum InflateError: Error {
        case damaged
        /// The output would be larger than the caller's limit.
        case tooLarge
    }

    /// The unpacked bytes.
    static func inflate(_ input: [UInt8], limit: Int) throws -> [UInt8] {
        var state = State(input: input, limit: limit)
        var last = false
        while !last {
            last = try state.bits(1) == 1
            switch try state.bits(2) {
            case 0: try state.stored()
            case 1: try state.codes(lengths: Fixed.lengths, distances: Fixed.distances)
            case 2: try state.dynamic()
            default: throw InflateError.damaged
            }
        }
        return state.output
    }

    /// A canonical Huffman code: how many codes of each length, and the
    /// symbols in code order.
    fileprivate struct Huffman {
        var counts = [Int](repeating: 0, count: 16)
        var symbols: [Int]

        /// - Throws: if the lengths over-subscribe the code.
        init(lengths: [Int]) throws {
            symbols = [Int](repeating: 0, count: lengths.count)
            for length in lengths { counts[length] += 1 }
            var left = 1
            for length in 1..<16 {
                left = left << 1 - counts[length]
                if left < 0 { throw InflateError.damaged }
            }
            var offsets = [Int](repeating: 0, count: 16)
            for length in 1..<15 { offsets[length + 1] = offsets[length] + counts[length] }
            for (symbol, length) in lengths.enumerated() where length != 0 {
                symbols[offsets[length]] = symbol
                offsets[length] += 1
            }
        }
    }

    private enum Fixed {
        static let lengths: Huffman = {
            var lengths = [Int](repeating: 8, count: 288)
            for symbol in 144..<256 { lengths[symbol] = 9 }
            for symbol in 256..<280 { lengths[symbol] = 7 }
            return try! Huffman(lengths: lengths)
        }()
        static let distances = try! Huffman(lengths: [Int](repeating: 5, count: 30))
    }

    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
                                     35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
                                      3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
                                       257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
                                       8193, 12289, 16385, 24577]
    private static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
                                        7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    private static let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    private struct State {
        let input: [UInt8]
        let limit: Int
        var position = 0
        var bitBuffer = 0
        var bitCount = 0
        var output: [UInt8] = []

        init(input: [UInt8], limit: Int) {
            self.input = input
            self.limit = limit
        }

        mutating func bits(_ needed: Int) throws -> Int {
            var value = bitBuffer
            while bitCount < needed {
                guard position < input.count else { throw InflateError.damaged }
                value |= Int(input[position]) << bitCount
                position += 1
                bitCount += 8
            }
            bitBuffer = value >> needed
            bitCount -= needed
            return value & (1 << needed - 1)
        }

        mutating func append(_ byte: UInt8) throws {
            guard output.count < limit else { throw InflateError.tooLarge }
            output.append(byte)
        }

        mutating func stored() throws {
            bitBuffer = 0
            bitCount = 0
            guard position + 4 <= input.count else { throw InflateError.damaged }
            let length = Int(input[position]) | Int(input[position + 1]) << 8
            let check = Int(input[position + 2]) | Int(input[position + 3]) << 8
            position += 4
            guard length == ~check & 0xFFFF, position + length <= input.count else {
                throw InflateError.damaged
            }
            guard output.count + length <= limit else { throw InflateError.tooLarge }
            output.append(contentsOf: input[position..<(position + length)])
            position += length
        }

        mutating func decode(_ huffman: Huffman) throws -> Int {
            var code = 0
            var first = 0
            var index = 0
            for length in 1..<16 {
                code |= try bits(1)
                let count = huffman.counts[length]
                if code - count < first {
                    return huffman.symbols[index + (code - first)]
                }
                index += count
                first += count
                first <<= 1
                code <<= 1
            }
            throw InflateError.damaged
        }

        mutating func codes(lengths: Huffman, distances: Huffman) throws {
            while true {
                var symbol = try decode(lengths)
                if symbol < 256 {
                    try append(UInt8(symbol))
                } else if symbol == 256 {
                    return
                } else {
                    symbol -= 257
                    guard symbol < 29 else { throw InflateError.damaged }
                    let length = Inflate.lengthBase[symbol] + (try bits(Inflate.lengthExtra[symbol]))
                    let distanceSymbol = try decode(distances)
                    guard distanceSymbol < 30 else { throw InflateError.damaged }
                    let distance = Inflate.distanceBase[distanceSymbol]
                        + (try bits(Inflate.distanceExtra[distanceSymbol]))
                    guard distance <= output.count else { throw InflateError.damaged }
                    guard output.count + length <= limit else { throw InflateError.tooLarge }
                    let start = output.count - distance
                    for offset in 0..<length {
                        output.append(output[start + offset])
                    }
                }
            }
        }

        mutating func dynamic() throws {
            let literalCount = try bits(5) + 257
            let distanceCount = try bits(5) + 1
            let codeCount = try bits(4) + 4
            guard literalCount <= 286, distanceCount <= 30 else { throw InflateError.damaged }

            var codeLengths = [Int](repeating: 0, count: 19)
            for index in 0..<codeCount {
                codeLengths[Inflate.codeLengthOrder[index]] = try bits(3)
            }
            let lengthCode = try Huffman(lengths: codeLengths)

            var lengths: [Int] = []
            while lengths.count < literalCount + distanceCount {
                let symbol = try decode(lengthCode)
                switch symbol {
                case 0..<16:
                    lengths.append(symbol)
                case 16:
                    guard let previous = lengths.last else { throw InflateError.damaged }
                    lengths.append(contentsOf: repeatElement(previous, count: 3 + (try bits(2))))
                case 17:
                    lengths.append(contentsOf: repeatElement(0, count: 3 + (try bits(3))))
                default:
                    lengths.append(contentsOf: repeatElement(0, count: 11 + (try bits(7))))
                }
            }
            guard lengths.count == literalCount + distanceCount, lengths[256] != 0 else {
                throw InflateError.damaged
            }
            let literal = try Huffman(lengths: Array(lengths[0..<literalCount]))
            let distance = try Huffman(lengths: Array(lengths[literalCount...]))
            try codes(lengths: literal, distances: distance)
        }
    }
}
