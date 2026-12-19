import Foundation

/// Raw DEFLATE (RFC 1951) decoder -- the compression method nearly every real EPUB uses for its
/// XHTML/OPF entries. Pure Swift on purpose, same reasoning as `ZipWriter`/`CRC32`: Apple's
/// `Compression` framework doesn't exist on Windows, and this project's only way to actually run
/// code before CI is `swift test` there, so a platform-specific decoder would be untestable.
/// Structured after zlib's reference `puff.c` (canonical-Huffman decode by code length), which
/// trades a little speed for being small and easy to verify.
public enum Inflate {
    public enum InflateError: Error, Equatable {
        case unexpectedEndOfData
        case invalidBlockType
        case storedLengthMismatch
        case invalidHuffmanCode
        case invalidCodeLengths
        case distanceTooFarBack
    }

    public static func inflate(_ data: Data) throws -> Data {
        var state = State(input: [UInt8](data))
        var isLastBlock = false
        while !isLastBlock {
            isLastBlock = try state.bits(1) == 1
            switch try state.bits(2) {
            case 0: try state.stored()
            case 1: try state.codes(lengthCode: fixedTables.length, distanceCode: fixedTables.distance)
            case 2: try state.dynamic()
            default: throw InflateError.invalidBlockType
            }
        }
        return Data(state.output)
    }

    // MARK: - Huffman tables

    /// Canonical Huffman code as `puff.c` represents it: how many codes there are of each bit
    /// length, plus the symbols ordered by (length, symbol value).
    struct Huffman {
        var count: [Int]
        var symbol: [Int]

        /// Returns nil for an over-subscribed code set (more codes than the bit lengths allow),
        /// which is always corrupt input. Incomplete sets are allowed -- RFC 1951 permits a lone
        /// distance code, and decoding simply fails if an unused code is ever actually hit.
        init?(lengths: [Int]) {
            count = Array(repeating: 0, count: 16)
            for length in lengths { count[length] += 1 }
            var left = 1
            for length in 1...15 {
                left <<= 1
                left -= count[length]
                if left < 0 { return nil }
            }
            var offsets = Array(repeating: 0, count: 16)
            for length in 1..<15 { offsets[length + 1] = offsets[length] + count[length] }
            symbol = Array(repeating: 0, count: lengths.count)
            for (value, length) in lengths.enumerated() where length != 0 {
                symbol[offsets[length]] = value
                offsets[length] += 1
            }
        }
    }

    private static let fixedTables: (length: Huffman, distance: Huffman) = {
        var lengths = Array(repeating: 8, count: 288)
        for i in 144..<256 { lengths[i] = 9 }
        for i in 256..<280 { lengths[i] = 7 }
        // Both tables are statically valid, so these force-unwraps can't fail.
        return (Huffman(lengths: lengths)!, Huffman(lengths: Array(repeating: 5, count: 30))!)
    }()

    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
                                     35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
                                      3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
                                       257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
                                       8193, 12289, 16385, 24577]
    private static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
                                        7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    /// Order the code-length-code lengths are transmitted in for a dynamic block.
    private static let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    // MARK: - Decoder state

    private struct State {
        let input: [UInt8]
        var position = 0
        var bitBuffer = 0
        var bitCount = 0
        var output: [UInt8] = []

        init(input: [UInt8]) {
            self.input = input
            output.reserveCapacity(input.count * 4)
        }

        /// Reads `need` bits, least-significant bit first (DEFLATE's bit order).
        mutating func bits(_ need: Int) throws -> Int {
            var value = bitBuffer
            while bitCount < need {
                guard position < input.count else { throw InflateError.unexpectedEndOfData }
                value |= Int(input[position]) << bitCount
                position += 1
                bitCount += 8
            }
            bitBuffer = value >> need
            bitCount -= need
            return value & ((1 << need) - 1)
        }

        mutating func stored() throws {
            // A stored block starts on a byte boundary: discard whatever's left of the current byte.
            bitBuffer = 0
            bitCount = 0
            guard position + 4 <= input.count else { throw InflateError.unexpectedEndOfData }
            let length = Int(input[position]) | Int(input[position + 1]) << 8
            let complement = Int(input[position + 2]) | Int(input[position + 3]) << 8
            position += 4
            guard length == (~complement & 0xFFFF) else { throw InflateError.storedLengthMismatch }
            guard position + length <= input.count else { throw InflateError.unexpectedEndOfData }
            output.append(contentsOf: input[position..<position + length])
            position += length
        }

        mutating func decode(_ huffman: Huffman) throws -> Int {
            var code = 0
            var first = 0
            var index = 0
            for length in 1...15 {
                code |= try bits(1)
                let count = huffman.count[length]
                if code - count < first {
                    return huffman.symbol[index + (code - first)]
                }
                index += count
                first += count
                first <<= 1
                code <<= 1
            }
            throw InflateError.invalidHuffmanCode
        }

        mutating func codes(lengthCode: Huffman, distanceCode: Huffman) throws {
            while true {
                let symbol = try decode(lengthCode)
                if symbol < 256 {
                    output.append(UInt8(symbol))
                } else if symbol == 256 {
                    return
                } else {
                    let lengthIndex = symbol - 257
                    guard lengthIndex < Inflate.lengthBase.count else { throw InflateError.invalidHuffmanCode }
                    let length = Inflate.lengthBase[lengthIndex] + (try bits(Inflate.lengthExtra[lengthIndex]))
                    let distanceSymbol = try decode(distanceCode)
                    guard distanceSymbol < Inflate.distanceBase.count else { throw InflateError.invalidHuffmanCode }
                    let distance = Inflate.distanceBase[distanceSymbol] + (try bits(Inflate.distanceExtra[distanceSymbol]))
                    guard distance <= output.count else { throw InflateError.distanceTooFarBack }
                    // Byte-by-byte on purpose: a match may overlap the bytes it's producing
                    // (distance < length is how DEFLATE encodes runs).
                    let start = output.count - distance
                    for i in 0..<length {
                        output.append(output[start + i])
                    }
                }
            }
        }

        mutating func dynamic() throws {
            let literalCount = try bits(5) + 257
            let distanceCount = try bits(5) + 1
            let codeLengthCount = try bits(4) + 4
            guard literalCount <= 286, distanceCount <= 30 else { throw InflateError.invalidCodeLengths }

            var codeLengthLengths = Array(repeating: 0, count: 19)
            for i in 0..<codeLengthCount {
                codeLengthLengths[Inflate.codeLengthOrder[i]] = try bits(3)
            }
            guard let codeLengthCode = Huffman(lengths: codeLengthLengths) else {
                throw InflateError.invalidCodeLengths
            }

            var lengths: [Int] = []
            lengths.reserveCapacity(literalCount + distanceCount)
            while lengths.count < literalCount + distanceCount {
                let symbol = try decode(codeLengthCode)
                switch symbol {
                case 0..<16:
                    lengths.append(symbol)
                case 16:
                    guard let previous = lengths.last else { throw InflateError.invalidCodeLengths }
                    lengths.append(contentsOf: repeatElement(previous, count: 3 + (try bits(2))))
                case 17:
                    lengths.append(contentsOf: repeatElement(0, count: 3 + (try bits(3))))
                default:
                    lengths.append(contentsOf: repeatElement(0, count: 11 + (try bits(7))))
                }
            }
            guard lengths.count == literalCount + distanceCount, lengths[256] != 0 else {
                throw InflateError.invalidCodeLengths
            }
            guard let lengthCode = Huffman(lengths: Array(lengths[0..<literalCount])),
                  let distanceCode = Huffman(lengths: Array(lengths[literalCount...])) else {
                throw InflateError.invalidCodeLengths
            }
            try codes(lengthCode: lengthCode, distanceCode: distanceCode)
        }
    }
}
