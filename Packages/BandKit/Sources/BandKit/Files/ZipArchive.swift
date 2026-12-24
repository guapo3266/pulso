import Compression
import Foundation

// Zip files, the little that a watch face and a backup need: entries stored or deflated, no zip64, no encryption.
// The reader comes from HuaSideload (AGPL-3.0, WatchFacePackage.swift).
struct ZipArchive {
    enum Problem: Error { case notZip }

    // Nothing Pulso opens is near this; a damaged file may claim any size
    static let largest = 256 << 20

    private let bytes: [UInt8]
    private var entries: [String: (method: Int, compressed: Int, size: Int, offset: Int, crc: UInt32)] = [:]

    init(_ bytes: [UInt8]) throws {
        self.bytes = bytes
        // The end record, searched from the end: a comment of up to 64 KB may follow it
        guard bytes.count >= 22,
              let end = stride(from: bytes.count - 22, through: max(0, bytes.count - 22 - 65_535), by: -1).first(where: { Self.u32(bytes, $0) == 0x0605_4B50 })
        else { throw Problem.notZip }
        var p = Self.u32(bytes, end + 16)
        for _ in 0..<Self.u16(bytes, end + 10) {
            guard p + 46 <= bytes.count, Self.u32(bytes, p) == 0x0201_4B50 else { throw Problem.notZip }
            let nameLength = Self.u16(bytes, p + 28)
            guard p + 46 + nameLength <= bytes.count else { throw Problem.notZip }
            let name = String(decoding: bytes[(p + 46)..<(p + 46 + nameLength)], as: UTF8.self)
            entries[name] = (Self.u16(bytes, p + 10), Self.u32(bytes, p + 20), Self.u32(bytes, p + 24), Self.u32(bytes, p + 42), UInt32(Self.u32(bytes, p + 16)))
            p += 46 + nameLength + Self.u16(bytes, p + 30) + Self.u16(bytes, p + 32)
        }
    }

    var names: [String] { entries.keys.sorted() }

    // nil when it is missing, damaged or bigger than it should be
    func file(_ name: String, atMost limit: Int = largest) -> [UInt8]? {
        guard let entry = entries[name], entry.offset + 30 <= bytes.count, Self.u32(bytes, entry.offset) == 0x0403_4B50 else { return nil }
        let start = entry.offset + 30 + Self.u16(bytes, entry.offset + 26) + Self.u16(bytes, entry.offset + 28)
        guard start + entry.compressed <= bytes.count, entry.size <= min(limit, Self.largest) else { return nil }
        let data = Array(bytes[start..<(start + entry.compressed)])
        let content: [UInt8]?
        switch entry.method {
        case 0: content = data
        case 8: content = Self.inflate(data, size: entry.size)
        default: content = nil
        }
        guard let content, content.count == entry.size, CRC32.compute(content) == entry.crc else { return nil }
        return content
    }

    private static func inflate(_ data: [UInt8], size: Int) -> [UInt8]? {
        guard size > 0 else { return [] }
        guard !data.isEmpty else { return nil }
        // COMPRESSION_ZLIB is raw DEFLATE (RFC 1951), which is what zip uses
        return [UInt8](unsafeUninitializedCapacity: size) { target, count in
            count = compression_decode_buffer(target.baseAddress!, size, data, data.count, nil, COMPRESSION_ZLIB)
        }
    }

    private static func u16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
    private static func u32(_ b: [UInt8], _ i: Int) -> Int { u16(b, i) | u16(b, i + 2) << 16 }

    // MARK: - Writing

    static func make(_ files: [(name: String, data: [UInt8])]) -> [UInt8] {
        func little(_ value: Int, _ size: Int) -> [UInt8] { (0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        var out: [UInt8] = [], directory: [UInt8] = []
        for file in files {
            let packed = deflate(file.data)
            let body = packed ?? file.data
            let name = Array(file.name.utf8)
            // Version 2.0, names in UTF-8, dated 1 January 1980
            let common = little(20, 2) + little(0x0800, 2) + little(packed == nil ? 0 : 8, 2) + little(0, 2) + little(0x21, 2)
                + little(Int(CRC32.compute(file.data)), 4) + little(body.count, 4) + little(file.data.count, 4) + little(name.count, 2) + little(0, 2)
            directory += little(0x0201_4B50, 4) + little(20, 2) + common + little(0, 2) + little(0, 2) + little(0, 2) + little(0, 4) + little(out.count, 4) + name
            out += little(0x0403_4B50, 4) + common + name + body
        }
        let start = out.count
        return out + directory + little(0x0605_4B50, 4) + little(0, 4) + little(files.count, 2) + little(files.count, 2)
            + little(directory.count, 4) + little(start, 4) + little(0, 2)
    }

    // nil when it would not get smaller
    private static func deflate(_ data: [UInt8]) -> [UInt8]? {
        guard data.count > 64 else { return nil }
        let packed = [UInt8](unsafeUninitializedCapacity: data.count) { target, count in
            count = compression_encode_buffer(target.baseAddress!, data.count, data, data.count, nil, COMPRESSION_ZLIB)
        }
        return packed.isEmpty ? nil : packed
    }
}

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { i in (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 } }

    static func compute(_ data: [UInt8]) -> UInt32 {
        ~data.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) }
    }
}
