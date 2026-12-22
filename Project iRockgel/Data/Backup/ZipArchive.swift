//
//  ZipArchive.swift
//  Project iRockgel
//

import Foundation

/// Reads and writes the small .zip files that backups are (SRS R10.1,
/// docs/backup-format.md in the Android repository).
///
/// iOS has no public API for .zip files, so this is a minimal one: it writes
/// entries uncompressed ("stored"), which every zip reader opens, and reads
/// stored and deflated entries, which is what the Android app writes. It
/// uses the central directory at the end of the file, so it also reads
/// entries whose sizes come after their data (Java's `ZipOutputStream`
/// writes those).
///
/// Only Foundation, so it builds and is tested on any platform.
enum ZipArchive {
    struct Entry: Equatable {
        var name: String
        var data: Data
    }

    enum ZipError: Error, Equatable {
        /// Not a zip file at all.
        case notAZip
        /// A zip file, but cut off or broken.
        case damaged
        /// An entry, or the number of entries, is over the reader's limit.
        case tooLarge
        /// Compressed in a way this reader doesn't know.
        case unsupported
    }

    // MARK: Writing

    /// A zip file holding `entries`, uncompressed, in that order.
    static func write(_ entries: [Entry], modified: Date = Date()) -> Data {
        let (dosTime, dosDate) = dosDateTime(modified)
        var output = Data()
        var central = Data()

        for entry in entries {
            let name = Data(entry.name.utf8)
            let crc = CRC32.checksum(entry.data)
            let size = UInt32(entry.data.count)
            let offset = UInt32(output.count)

            // Local file header.
            output.appendUInt32(0x0403_4B50)
            output.appendUInt16(20)            // version needed: 2.0
            output.appendUInt16(0x0800)        // flags: names are UTF-8
            output.appendUInt16(0)             // method: stored
            output.appendUInt16(dosTime)
            output.appendUInt16(dosDate)
            output.appendUInt32(crc)
            output.appendUInt32(size)          // compressed size
            output.appendUInt32(size)          // uncompressed size
            output.appendUInt16(UInt16(name.count))
            output.appendUInt16(0)             // extra field length
            output.append(name)
            output.append(entry.data)

            // Its central directory record.
            central.appendUInt32(0x0201_4B50)
            central.appendUInt16(20)           // made by: 2.0, MS-DOS
            central.appendUInt16(20)
            central.appendUInt16(0x0800)
            central.appendUInt16(0)
            central.appendUInt16(dosTime)
            central.appendUInt16(dosDate)
            central.appendUInt32(crc)
            central.appendUInt32(size)
            central.appendUInt32(size)
            central.appendUInt16(UInt16(name.count))
            central.appendUInt16(0)            // extra field length
            central.appendUInt16(0)            // comment length
            central.appendUInt16(0)            // disk number
            central.appendUInt16(0)            // internal attributes
            central.appendUInt32(0)            // external attributes
            central.appendUInt32(offset)
            central.append(name)
        }

        let centralOffset = UInt32(output.count)
        output.append(central)

        // End of central directory.
        output.appendUInt32(0x0605_4B50)
        output.appendUInt16(0)
        output.appendUInt16(0)
        output.appendUInt16(UInt16(entries.count))
        output.appendUInt16(UInt16(entries.count))
        output.appendUInt32(UInt32(central.count))
        output.appendUInt32(centralOffset)
        output.appendUInt16(0)                 // comment length
        return output
    }

    // MARK: Reading

    /// Reads the entries named in `wanted` (others are skipped without being
    /// unpacked).
    ///
    /// - Parameters:
    ///   - limits: the largest size, unpacked, allowed for each wanted entry.
    ///   - maxEntries: the most entries the file may have.
    /// - Throws: `ZipError`.
    static func read(
        _ data: Data,
        wanted limits: [String: Int],
        maxEntries: Int
    ) throws -> [String: Data] {
        let bytes = [UInt8](data)
        guard bytes.count >= 22, bytes.starts(with: [0x50, 0x4B]) else { throw ZipError.notAZip }

        // The end of central directory record is in the last 22 + 65,535 bytes.
        let searchStart = max(0, bytes.count - 22 - 0xFFFF)
        var endIndex: Int?
        var index = bytes.count - 22
        while index >= searchStart {
            if bytes.uint32(at: index) == 0x0605_4B50 {
                endIndex = index
                break
            }
            index -= 1
        }
        // A zip that was cut off has lost its end record.
        guard let end = endIndex else { throw ZipError.damaged }

        let count = Int(bytes.uint16(at: end + 10))
        let centralSize = Int(bytes.uint32(at: end + 12))
        let centralOffset = Int(bytes.uint32(at: end + 16))
        guard count <= maxEntries else { throw ZipError.tooLarge }
        guard centralOffset + centralSize <= end else { throw ZipError.damaged }

        var result: [String: Data] = [:]
        var cursor = centralOffset
        for _ in 0..<count {
            guard cursor + 46 <= end, bytes.uint32(at: cursor) == 0x0201_4B50 else {
                throw ZipError.damaged
            }
            let flags = bytes.uint16(at: cursor + 8)
            let method = bytes.uint16(at: cursor + 10)
            let crc = bytes.uint32(at: cursor + 16)
            let compressedSize = Int(bytes.uint32(at: cursor + 20))
            let size = Int(bytes.uint32(at: cursor + 24))
            let nameLength = Int(bytes.uint16(at: cursor + 28))
            let extraLength = Int(bytes.uint16(at: cursor + 30))
            let commentLength = Int(bytes.uint16(at: cursor + 32))
            let localOffset = Int(bytes.uint32(at: cursor + 42))
            let nameEnd = cursor + 46 + nameLength
            guard nameEnd <= end else { throw ZipError.damaged }
            let name = String(decoding: bytes[(cursor + 46)..<nameEnd], as: UTF8.self)
            cursor = nameEnd + extraLength + commentLength

            guard let limit = limits[name] else { continue }
            // Encrypted zip entries (not backup encryption) aren't used.
            guard flags & 0x0001 == 0 else { throw ZipError.unsupported }
            guard size <= limit, compressedSize <= limit + 1024 else { throw ZipError.tooLarge }

            // The local header repeats the name and may have its own extra field.
            guard localOffset + 30 <= centralOffset,
                  bytes.uint32(at: localOffset) == 0x0403_4B50
            else { throw ZipError.damaged }
            let localName = Int(bytes.uint16(at: localOffset + 26))
            let localExtra = Int(bytes.uint16(at: localOffset + 28))
            let dataStart = localOffset + 30 + localName + localExtra
            guard dataStart + compressedSize <= centralOffset else { throw ZipError.damaged }
            let stored = Array(bytes[dataStart..<(dataStart + compressedSize)])

            let unpacked: [UInt8]
            switch method {
            case 0:
                unpacked = stored
            case 8:
                do {
                    unpacked = try Inflate.inflate(stored, limit: limit)
                } catch Inflate.InflateError.tooLarge {
                    throw ZipError.tooLarge
                } catch {
                    throw ZipError.damaged
                }
            default:
                throw ZipError.unsupported
            }
            guard unpacked.count == size, CRC32.checksum(unpacked) == crc else {
                throw ZipError.damaged
            }
            result[name] = Data(unpacked)
        }
        return result
    }

    // MARK: Helpers

    /// The time and date in the MS-DOS form zip headers use, in UTC.
    private static func dosDateTime(_ date: Date) -> (UInt16, UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, parts.year ?? 1980))
        let hour: Int = parts.hour ?? 0
        let minute: Int = parts.minute ?? 0
        let second: Int = parts.second ?? 0
        let month: Int = parts.month ?? 1
        let dayOfMonth: Int = parts.day ?? 1
        let time = UInt16((hour << 11) | (minute << 5) | (second / 2))
        let day = UInt16(((year - 1980) << 9) | (month << 5) | dayOfMonth)
        return (time, day)
    }
}

/// The CRC-32 checksum that zip files use (the same as zlib's).
enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 {
            crc = crc & 1 == 1 ? 0xEDB8_8320 ^ (crc >> 1) : crc >> 1
        }
        return crc
    }

    static func checksum<Bytes: Sequence>(_ bytes: Bytes) -> UInt32 where Bytes.Element == UInt8 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func appendUInt16(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8(value >> 8))
    }

    mutating func appendUInt32(_ value: UInt32) {
        appendUInt16(UInt16(value & 0xFFFF))
        appendUInt16(UInt16(value >> 16))
    }
}

private extension Array where Element == UInt8 {
    /// A little-endian number, or 0 past the end, which the callers' checks catch.
    func uint16(at index: Int) -> UInt16 {
        guard index >= 0, index + 2 <= count else { return 0 }
        return UInt16(self[index]) | UInt16(self[index + 1]) << 8
    }

    func uint32(at index: Int) -> UInt32 {
        guard index >= 0, index + 4 <= count else { return 0 }
        return UInt32(uint16(at: index)) | UInt32(uint16(at: index + 2)) << 16
    }
}
