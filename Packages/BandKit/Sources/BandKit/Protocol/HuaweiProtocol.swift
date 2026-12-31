import Foundation

// Huawei watch protocol. From HuaSideload (AGPL-3.0, github.com/burak4arslan/huawei-watch-sideload-ios, fe26eb1),
// which ported it from Gadgetbridge (AGPL-3.0, codeberg.org/Freeyourgadget/Gadgetbridge): HuaweiPacket.java, HuaweiTLV.java

enum HuaweiUUID {
    static let service = "FE86"
    static let write = "FE01"
    static let notify = "FE02"
}

// By its name, for the ones that do not say it otherwise. HONOR also makes phones and earbuds; its bands and watches are
// all called that (HuaweiConstants.HO_*).
func isWatchName(_ name: String) -> Bool {
    func has(_ word: String) -> Bool { name.localizedCaseInsensitiveContains(word) }
    return has("huawei") || (has("honor") && (has("band") || has("watch")))
}

enum HuaweiError: Error, CustomStringConvertible {
    case badMagic(UInt8)
    case badLength(Int)
    case badChecksum(expected: UInt16, actual: UInt16)
    case malformedTLV

    var description: String {
        switch self {
        case .badMagic(let b): return String(format: "Byte inicial inesperado: 0x%02X", b)
        case .badLength(let n): return "Longitud de paquete inválida: \(n)"
        case .badChecksum(let e, let a): return String(format: "CRC incorrecto: 0x%04X en vez de 0x%04X", a, e)
        case .malformedTLV: return "TLV mal formado"
        }
    }
}


extension Array where Element == UInt8 {
    var hex: String { map { String(format: "%02X", $0) }.joined(separator: " ") }
    var hexCompact: String { map { String(format: "%02X", $0) }.joined() }

    init?(hex: String) {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let b = UInt8(String(decoding: chars[i..<(i + 2)], as: UTF8.self), radix: 16) else { return nil }
            bytes.append(b)
            i += 2
        }
        self = bytes
    }

    static func bigEndian<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        Swift.withUnsafeBytes(of: value.bigEndian) { Array($0) }
    }
}

// CheckSums.getCRC16(seq, 0x0000) — CRC-16/XMODEM
enum CRC16 {
    static func compute<S: Sequence>(_ data: S) -> UInt16 where S.Element == UInt8 {
        var crc: UInt32 = 0
        for b in data {
            crc = ((crc >> 8) | (crc << 8)) & 0xFFFF
            crc ^= UInt32(b)
            crc ^= (crc & 0xFF) >> 4
            crc ^= (crc << 12) & 0xFFFF
            crc ^= ((crc & 0xFF) << 5) & 0xFFFF
        }
        return UInt16(crc & 0xFFFF)
    }
}

// Big-endian variable-length integer, 7 bits per byte
enum VarInt {
    static func encode(_ value: Int) -> [UInt8] {
        var size = 0
        var v = value
        repeat { size += 1; v >>= 7 } while v != 0

        var out = [UInt8](repeating: 0, count: size)
        v = value
        out[size - 1] = UInt8(v & 0x7F)
        var i = size - 2
        while i >= 0 {
            v >>= 7
            out[i] = UInt8((v & 0x7F) | 0x80)
            i -= 1
        }
        return out
    }

    static func decode(_ bytes: [UInt8], at offset: Int) -> (value: Int, size: Int)? {
        var result = 0
        var i = offset
        while i < bytes.count {
            let b = bytes[i]
            result += Int(b & 0x7F)
            if b & 0x80 == 0 { return (result, i - offset + 1) }
            result <<= 7
            i += 1
        }
        return nil
    }
}

struct HuaweiTLV {
    private(set) var items: [(tag: UInt8, value: [UInt8])] = []

    func with(_ tag: UInt8, _ value: [UInt8] = []) -> HuaweiTLV {
        var copy = self
        copy.items.append((tag, value))
        return copy
    }

    func serialize() -> [UInt8] {
        items.flatMap { [$0.tag] + VarInt.encode($0.value.count) + $0.value }
    }

    static func parse(_ bytes: [UInt8]) throws -> HuaweiTLV {
        var tlv = HuaweiTLV()
        var i = 0
        while i < bytes.count {
            let tag = bytes[i]
            i += 1
            // Encrypted payloads may end with one extra 0x00
            if i == bytes.count && tag == 0 { break }
            guard let size = VarInt.decode(bytes, at: i) else { throw HuaweiError.malformedTLV }
            i += size.size
            guard size.value >= 0, size.value <= bytes.count - i else { throw HuaweiError.malformedTLV }
            tlv.items.append((tag, Array(bytes[i..<(i + size.value)])))
            i += size.value
        }
        return tlv
    }

    func value(_ tag: UInt8) -> [UInt8]? {
        items.first { $0.tag == tag }?.value
    }

    // Below 2^56: anything larger is garbage, and would turn negative or overflow in the first sum
    func int(_ tag: UInt8) -> Int? {
        guard let v = value(tag), !v.isEmpty, v.count < 8 || (v.count == 8 && v[0] == 0) else { return nil }
        return v.reduce(0) { $0 << 8 | Int($1) }
    }

    // Tags and lengths only. Values never get a text form, so no log or error message can carry a key, the account
    // ID, the MAC or a health reading by accident.
    var description: String {
        items.map { String(format: "%02X:%d", $0.tag, $0.value.count) }.joined(separator: " ")
    }

    // The TLV nested in the first `tag`, nil when it is missing or malformed
    func nested(_ tag: UInt8) -> HuaweiTLV? {
        value(tag).flatMap { try? HuaweiTLV.parse($0) }
    }

    // Every TLV nested in a `tag`
    func all(_ tag: UInt8) -> [HuaweiTLV] {
        items.filter { $0.tag == tag }.compactMap { try? HuaweiTLV.parse($0.value) }
    }

    func text(_ tag: UInt8) -> String? {
        guard let v = value(tag), !v.isEmpty else { return nil }
        let text = String(decoding: v, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        return text.isEmpty ? nil : text
    }
}

struct HuaweiPacket {
    static let magic: UInt8 = 0x5A
    static let resultSuccess = 0x186A0

    // Commands whose body is not TLV (HuaweiPacket.parseData)
    private static let nonTLVCommands: Set<[UInt8]> = [[0x0A, 0x05], [0x28, 0x06], [0x2C, 0x05], [0x1C, 0x05]]

    let serviceId: UInt8
    let commandId: UInt8
    let body: [UInt8]
    let tlv: HuaweiTLV?

    init(serviceId: UInt8, commandId: UInt8, body: [UInt8]) {
        self.serviceId = serviceId
        self.commandId = commandId
        self.body = body
        self.tlv = Self.nonTLVCommands.contains([serviceId, commandId]) ? nil : try? HuaweiTLV.parse(body)
    }

    // File blocks (0x2C/0x05) are not TLV, yet they come wrapped in the same encrypted TLV as everything else
    // (Gadgetbridge FileDownloadService2C.BlockResponse): 7C 01 01 is what tells them apart from a plain block.
    var envelope: HuaweiTLV? {
        if let tlv { return tlv }
        guard body.starts(with: [0x7C, 0x01, 0x01]) else { return nil }
        return try? HuaweiTLV.parse(body)
    }

    var isEncrypted: Bool { envelope?.value(0x7C)?.first == 1 }
    var resultCode: Int? { tlv?.int(0x7F) }

    // HuaweiPacket.serializeUnsliced
    static func serialize(serviceId: UInt8, commandId: UInt8, body: [UInt8]) -> [UInt8] {
        let length = UInt16(2 + body.count + 1)
        var bytes: [UInt8] = [magic, UInt8(length >> 8), UInt8(length & 0xFF), 0x00, serviceId, commandId] + body
        let crc = CRC16.compute(bytes)
        bytes += [UInt8(crc >> 8), UInt8(crc & 0xFF)]
        return bytes
    }

    // HuaweiPacket.serializeSliced: every slice is at most sliceSize bytes
    static func serializeSliced(serviceId: UInt8, commandId: UInt8, body: [UInt8], sliceSize: Int) -> [[UInt8]] {
        let headerLength = 5
        let footerLength = 2
        let maxBodySize = sliceSize - headerLength - footerLength
        let packetCount = (body.count + 2 + maxBodySize - 1) / maxBodySize
        if packetCount <= 1 {
            return [serialize(serviceId: serviceId, commandId: commandId, body: body)]
        }

        var frames: [[UInt8]] = []
        var offset = 0
        var slice: UInt8 = 0x01
        var flag: UInt8 = 0x00
        for i in 0..<packetCount {
            let packetSize = min(sliceSize, body.count - offset + headerLength + footerLength)
            var contentSize = packetSize - headerLength - footerLength
            if i == packetCount - 1 { slice = 0x03 }

            var frame: [UInt8] = [magic] + .bigEndian(UInt16(packetSize - headerLength)) + [slice, flag]
            flag &+= 1
            if slice == 0x01 {
                frame += [serviceId, commandId]
                slice = 0x02
                contentSize -= 2
            }
            frame += body[offset..<(offset + contentSize)]
            offset += contentSize

            let crc = CRC16.compute(frame)
            frames.append(frame + .bigEndian(crc))
        }
        return frames
    }
}

// Reassembles notification bytes into complete packets (HuaweiPacket.parseData)
final class HuaweiPacketParser {
    private var pending: [UInt8] = []
    private var slices: [UInt8] = []

    func reset() {
        pending.removeAll()
        slices.removeAll()
    }

    func feed(_ data: [UInt8]) -> [Result<HuaweiPacket, HuaweiError>] {
        pending += data
        var results: [Result<HuaweiPacket, HuaweiError>] = []

        while !pending.isEmpty {
            guard pending[0] == HuaweiPacket.magic else {
                results.append(.failure(.badMagic(pending[0])))
                reset()
                break
            }
            guard pending.count >= 3 else { break }

            let expected = Int(pending[1]) << 8 | Int(pending[2])
            guard expected >= 1, expected <= 0x7FFF else {
                results.append(.failure(.badLength(expected)))
                reset()
                break
            }
            let frameLength = 3 + expected + 2
            guard pending.count >= frameLength else { break }

            let frame = Array(pending[0..<frameLength])
            pending.removeFirst(frameLength)

            let sliceFlag = frame[3]
            let isSliced = (1...3).contains(sliceFlag)
            let headerExtra = isSliced ? 2 : 1
            guard expected >= headerExtra else {
                results.append(.failure(.badLength(expected)))
                continue
            }

            let expectedCRC = UInt16(frame[3 + expected]) << 8 | UInt16(frame[4 + expected])
            let actualCRC = CRC16.compute(frame[0..<(3 + expected)])
            guard expectedCRC == actualCRC else {
                results.append(.failure(.badChecksum(expected: expectedCRC, actual: actualCRC)))
                slices.removeAll()
                continue
            }

            var payload = Array(frame[(3 + headerExtra)..<(3 + expected)])
            if isSliced {
                if sliceFlag == 1 {
                    slices.removeAll()
                } else if slices.isEmpty {
                    // Its beginning was lost: the rest would pass for another message
                    results.append(.failure(.badLength(payload.count)))
                    continue
                }
                slices += payload
                guard sliceFlag == 3 else { continue }
                payload = slices
                slices.removeAll()
            }

            guard payload.count >= 2 else {
                results.append(.failure(.badLength(payload.count)))
                continue
            }
            results.append(.success(HuaweiPacket(serviceId: payload[0], commandId: payload[1], body: Array(payload.dropFirst(2)))))
        }
        return results
    }
}

// First step of every connection: unencrypted, no pairing needed (DeviceConfig.LinkParams)
enum LinkParams {
    static let serviceId: UInt8 = 0x01
    static let commandId: UInt8 = 0x01

    static let request = HuaweiTLV().with(0x01).with(0x02).with(0x03).with(0x04)
}
