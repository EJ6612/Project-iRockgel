//
//  ZipArchive.swift
//  Project iRockgel
//

import Compression
import Foundation

/// Just enough of the .zip format for backups (SRS R10.1): iOS has no
/// public API for it.
///
/// Writing stores each file as it is (no compression), with its size and
/// checksum in the local header, which every zip reader, including Android's
/// `ZipInputStream`, can read. Reading goes by the central directory at the
/// end and accepts stored and deflated files, which is what Android writes.
nonisolated enum ZipArchive {
    enum Problem: Error, Equatable {
        /// Not a zip file at all.
        case notAZip
        /// A zip file that is cut off or broken.
        case damaged
        /// More files than allowed.
        case tooManyEntries
        /// A file bigger than its limit.
        case tooLarge
    }

    struct Entry {
        let name: String
        let data: Data
    }

    // MARK: Writing

    /// A zip file holding `entries`, in order.
    static func write(_ entries: [Entry], modified: Date = .now) -> Data {
        let (dosTime, dosDate) = dosDateTime(modified)
        var output = Data()
        var directory = Data()

        for entry in entries {
            let name = Data(entry.name.utf8)
            let crc = CRC32.checksum(entry.data)
            let size = UInt32(entry.data.count)
            let offset = UInt32(output.count)

            // Local file header.
            output.appendLE(UInt32(0x0403_4B50))
            output.appendLE(UInt16(20))       // version needed: 2.0
            output.appendLE(UInt16(0x0800))   // flags: UTF-8 names
            output.appendLE(UInt16(0))        // stored
            output.appendLE(dosTime)
            output.appendLE(dosDate)
            output.appendLE(crc)
            output.appendLE(size)             // compressed size
            output.appendLE(size)             // uncompressed size
            output.appendLE(UInt16(name.count))
            output.appendLE(UInt16(0))        // extra field length
            output.append(name)
            output.append(entry.data)

            // Its central directory record.
            directory.appendLE(UInt32(0x0201_4B50))
            directory.appendLE(UInt16(20))    // version made by
            directory.appendLE(UInt16(20))    // version needed
            directory.appendLE(UInt16(0x0800))
            directory.appendLE(UInt16(0))
            directory.appendLE(dosTime)
            directory.appendLE(dosDate)
            directory.appendLE(crc)
            directory.appendLE(size)
            directory.appendLE(size)
            directory.appendLE(UInt16(name.count))
            directory.appendLE(UInt16(0))     // extra field length
            directory.appendLE(UInt16(0))     // comment length
            directory.appendLE(UInt16(0))     // disk number
            directory.appendLE(UInt16(0))     // internal attributes
            directory.appendLE(UInt32(0))     // external attributes
            directory.appendLE(offset)
            directory.append(name)
        }

        let directoryOffset = UInt32(output.count)
        output.append(directory)

        // End of central directory.
        output.appendLE(UInt32(0x0605_4B50))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(entries.count))
        output.appendLE(UInt16(entries.count))
        output.appendLE(UInt32(directory.count))
        output.appendLE(directoryOffset)
        output.appendLE(UInt16(0))            // comment length
        return output
    }

    /// The time and date in the zip format's MS-DOS form, in local time.
    private static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        let parts = Calendar(identifier: .gregorian).dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date
        )
        // Separate, typed steps: as one expression this is too slow to type-check.
        let year: Int = max((parts.year ?? 1980) - 1980, 0)
        let month: Int = parts.month ?? 1
        let dayOfMonth: Int = parts.day ?? 1
        let hour: Int = parts.hour ?? 0
        let minute: Int = parts.minute ?? 0
        let second: Int = parts.second ?? 0
        let timeBits: Int = (hour << 11) | (minute << 5) | (second / 2)
        let dayBits: Int = (year << 9) | (month << 5) | dayOfMonth
        return (UInt16(truncatingIfNeeded: timeBits), UInt16(truncatingIfNeeded: dayBits))
    }

    // MARK: Reading

    /// Reads the files named in `limits` from a zip file, each up to its
    /// limit in bytes. Other files are skipped without being unpacked.
    ///
    /// - Parameter maxEntries: more files than this is refused.
    /// - Throws: a `Problem`.
    static func read(_ archive: Data, limits: [String: Int], maxEntries: Int) throws -> [String: Data] {
        let bytes = [UInt8](archive)
        guard let end = findEndOfDirectory(bytes) else {
            // A file that starts like a zip but has no end was cut off.
            if bytes.count >= 4, bytes.readLE32(at: 0) == 0x0403_4B50 {
                throw Problem.damaged
            }
            throw Problem.notAZip
        }

        let count = Int(bytes.readLE16(at: end + 10))
        let directorySize = Int(bytes.readLE32(at: end + 12))
        let directoryOffset = Int(bytes.readLE32(at: end + 16))
        guard count <= maxEntries else { throw Problem.tooManyEntries }
        guard directoryOffset + directorySize <= end else { throw Problem.damaged }

        var files: [String: Data] = [:]
        var position = directoryOffset
        for _ in 0..<count {
            guard position + 46 <= end, bytes.readLE32(at: position) == 0x0201_4B50 else {
                throw Problem.damaged
            }
            let flags = bytes.readLE16(at: position + 8)
            let method = bytes.readLE16(at: position + 10)
            let crc = bytes.readLE32(at: position + 16)
            let compressedSize = Int(bytes.readLE32(at: position + 20))
            let size = Int(bytes.readLE32(at: position + 24))
            let nameLength = Int(bytes.readLE16(at: position + 28))
            let extraLength = Int(bytes.readLE16(at: position + 30))
            let commentLength = Int(bytes.readLE16(at: position + 32))
            let localOffset = Int(bytes.readLE32(at: position + 42))
            guard position + 46 + nameLength <= end else { throw Problem.damaged }
            let name = String(decoding: bytes[(position + 46)..<(position + 46 + nameLength)], as: UTF8.self)
            position += 46 + nameLength + extraLength + commentLength

            guard let limit = limits[name] else { continue }
            guard size <= limit else { throw Problem.tooLarge }
            // Encrypted zip entries aren't something either app writes.
            guard flags & 0x0001 == 0 else { throw Problem.damaged }

            // The local header, whose name and extra field may differ in
            // length from the directory's.
            guard localOffset + 30 <= bytes.count, bytes.readLE32(at: localOffset) == 0x0403_4B50 else {
                throw Problem.damaged
            }
            let dataStart = localOffset + 30
                + Int(bytes.readLE16(at: localOffset + 26))
                + Int(bytes.readLE16(at: localOffset + 28))
            guard dataStart + compressedSize <= bytes.count else { throw Problem.damaged }
            let stored = Data(bytes[dataStart..<(dataStart + compressedSize)])

            let contents: Data
            switch method {
            case 0:
                contents = stored
            case 8:
                contents = try inflate(stored, size: size)
            default:
                throw Problem.damaged
            }
            guard contents.count == size, CRC32.checksum(contents) == crc else { throw Problem.damaged }
            files[name] = contents
        }
        return files
    }

    /// The position of the "end of central directory" record, searching
    /// back past any comment at the end of the file.
    private static func findEndOfDirectory(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 22 else { return nil }
        let lowest = max(0, bytes.count - 22 - 0xFFFF)
        var position = bytes.count - 22
        while position >= lowest {
            if bytes.readLE32(at: position) == 0x0605_4B50 {
                return position
            }
            position -= 1
        }
        return nil
    }

    /// Unpacks deflated data that should be exactly `size` bytes.
    /// `COMPRESSION_ZLIB` is raw deflate, as zip files hold it.
    private static func inflate(_ data: Data, size: Int) throws -> Data {
        if size == 0 {
            return Data()
        }
        guard !data.isEmpty else { throw Problem.damaged }
        // One byte more than expected, to notice data that unpacks to more.
        let capacity = size + 1
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                compression_decode_buffer(
                    destination.bindMemory(to: UInt8.self).baseAddress!, capacity,
                    source.bindMemory(to: UInt8.self).baseAddress!, data.count,
                    nil, COMPRESSION_ZLIB
                )
            }
        }
        guard written == size else { throw Problem.damaged }
        return output.prefix(size)
    }
}

/// CRC-32 as zip files use it (the IEEE polynomial).
nonisolated enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            let shifted: UInt32 = value >> 1
            value = (value & 1) == 1 ? shifted ^ 0xEDB8_8320 : shifted
        }
        return value
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            let index = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = table[index] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}

private extension Data {
    nonisolated mutating func appendLE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8(value >> 8))
    }

    nonisolated mutating func appendLE(_ value: UInt32) {
        for shift in stride(from: 0, to: 32, by: 8) {
            append(UInt8((value >> UInt32(shift)) & 0xFF))
        }
    }
}

private extension Array where Element == UInt8 {
    /// A little-endian number at `index`; zero past the end.
    nonisolated func readLE16(at index: Int) -> UInt16 {
        guard index >= 0, index + 2 <= count else { return 0 }
        let low = UInt16(self[index])
        let high = UInt16(self[index + 1])
        return low | (high << 8)
    }

    nonisolated func readLE32(at index: Int) -> UInt32 {
        guard index >= 0, index + 4 <= count else { return 0 }
        var value: UInt32 = 0
        for offset in 0..<4 {
            value |= UInt32(self[index + offset]) << UInt32(8 * offset)
        }
        return value
    }
}
