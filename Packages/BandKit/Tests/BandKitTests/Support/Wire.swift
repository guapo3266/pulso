import CommonCrypto
import CryptoKit
import Foundation

// The band's side of the wire, read a second time from Gadgetbridge (HuaweiPacket.java, HuaweiTLV.java,
// HuaweiCrypto.java) and from what a Band 10 was seen to send. Nothing here uses the app's own encoders and parsers:
// a mistake in them must not cancel itself out in a test.
enum Wire {
    // Big-endian
    static func be(_ value: Int, _ size: Int) -> [UInt8] {
        (0..<size).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }

    // CRC-16/XMODEM, one bit at a time
    static func crc(_ bytes: [UInt8]) -> [UInt8] {
        var crc: UInt16 = 0
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                let carry = crc & 0x8000 != 0
                crc <<= 1
                if carry { crc ^= 0x1021 }
            }
        }
        return be(Int(crc), 2)
    }

    // 126 -> 7E, 128 -> 81 00, 671 -> 85 1F
    static func length(_ count: Int) -> [UInt8] {
        var out = [UInt8(count & 0x7F)]
        var rest = count >> 7
        while rest > 0 {
            out.insert(UInt8(rest & 0x7F) | 0x80, at: 0)
            rest >>= 7
        }
        return out
    }

    // Tags may repeat, so this is not a Dictionary
    static func tlv(_ items: KeyValuePairs<UInt8, [UInt8]>) -> [UInt8] {
        var out: [UInt8] = []
        for (tag, value) in items {
            out.append(tag)
            out += length(value.count)
            out += value
        }
        return out
    }

    static func frame(_ service: UInt8, _ command: UInt8, _ body: [UInt8]) -> [UInt8] {
        var bytes: [UInt8] = [0x5A]
        bytes += be(body.count + 3, 2)
        bytes += [0x00, service, command]
        bytes += body
        return bytes + crc(bytes)
    }

    // One frame if it fits, or slices 1, 2, 2 ... 3 with a counter
    static func frames(_ service: UInt8, _ command: UInt8, _ body: [UInt8], slice: Int) -> [[UInt8]] {
        let room = slice - 7
        let payload = [service, command] + body
        guard payload.count > room else { return [frame(service, command, body)] }
        let starts = Array(stride(from: 0, to: payload.count, by: room))
        return starts.enumerated().map { i, start in
            let piece = Array(payload[start..<min(start + room, payload.count)])
            let kind: UInt8 = i == 0 ? 1 : (i == starts.count - 1 ? 3 : 2)
            var bytes: [UInt8] = [0x5A]
            bytes += be(piece.count + 2, 2)
            bytes += [kind, UInt8(truncatingIfNeeded: i)]
            bytes += piece
            return bytes + crc(bytes)
        }
    }

    // MARK: - Cryptography

    static func sha256(_ data: [UInt8]) -> [UInt8] { Array(SHA256.hash(data: data)) }

    static func hmac(_ key: [UInt8], _ parts: [UInt8]...) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: parts.flatMap { $0 }, using: SymmetricKey(data: key)))
    }

    // RFC 5869 with 32 bytes of output: one round
    static func hkdf(_ key: [UInt8], salt: [UInt8], info: String) -> [UInt8] {
        hmac(hmac(salt, key), Array(info.utf8), [1])
    }

    // RFC 8018 with 32 bytes of output: one block
    static func pbkdf2(_ password: [UInt8], salt: [UInt8], rounds: Int) -> [UInt8] {
        var last = hmac(password, salt, [0, 0, 0, 1])
        var key = last
        for _ in 1..<rounds {
            last = hmac(password, last)
            key = zip(key, last).map { $0 ^ $1 }
        }
        return key
    }

    static func gcmSeal(_ plain: [UInt8], _ key: [UInt8], _ iv: [UInt8], aad: [UInt8] = []) -> [UInt8] {
        guard let nonce = try? AES.GCM.Nonce(data: iv),
              let box = try? AES.GCM.seal(plain, using: SymmetricKey(data: key), nonce: nonce, authenticating: aad) else { return [] }
        return Array(box.ciphertext) + Array(box.tag)
    }

    static func gcmOpen(_ data: [UInt8], _ key: [UInt8], _ iv: [UInt8], aad: [UInt8] = []) -> [UInt8]? {
        guard data.count >= 16, let nonce = try? AES.GCM.Nonce(data: iv),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: data.dropLast(16), tag: data.suffix(16)),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: aad) else { return nil }
        return Array(plain)
    }

    static func cbcSeal(_ plain: [UInt8], _ key: [UInt8], _ iv: [UInt8]) -> [UInt8] { cbc(kCCEncrypt, plain, key, iv) ?? [] }
    static func cbcOpen(_ data: [UInt8], _ key: [UInt8], _ iv: [UInt8]) -> [UInt8]? { cbc(kCCDecrypt, data, key, iv) }

    private static func cbc(_ operation: Int, _ data: [UInt8], _ key: [UInt8], _ iv: [UInt8]) -> [UInt8]? {
        guard [16, 24, 32].contains(key.count), iv.count == 16 else { return nil }
        var out = [UInt8](repeating: 0, count: data.count + 16)
        var count = 0
        let status = CCCrypt(CCOperation(operation), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                             key, key.count, iv, data, data.count, &out, out.count, &count)
        return status == Int32(kCCSuccess) ? Array(out.prefix(count)) : nil
    }

    static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined() }

    static func bytes(_ hex: String) -> [UInt8] {
        let digits = hex.compactMap(\.hexDigitValue)
        return stride(from: 0, to: digits.count - 1, by: 2).map { UInt8(digits[$0] * 16 + digits[$0 + 1]) }
    }
}

// Tags and values of a message as it arrived
struct Tags {
    private(set) var items: [(tag: UInt8, value: [UInt8])] = []

    init?(_ bytes: [UInt8]) {
        var i = 0
        while i < bytes.count {
            let tag = bytes[i]
            i += 1
            var count = 0
            while true {
                guard i < bytes.count, count < 1 << 24 else { return nil }
                let byte = Int(bytes[i])
                i += 1
                count = count * 128 + byte % 128
                if byte < 128 { break }
            }
            guard i + count <= bytes.count else { return nil }
            items.append((tag, Array(bytes[i..<(i + count)])))
            i += count
        }
    }

    subscript(_ tag: UInt8) -> [UInt8]? { items.first { $0.tag == tag }?.value }
    func inside(_ tag: UInt8) -> Tags? { self[tag].flatMap { Tags($0) } }
    func number(_ tag: UInt8) -> Int? { self[tag]?.reduce(0) { $0 * 256 + Int($1) } }
    func text(_ tag: UInt8) -> String? { self[tag].map { String(decoding: $0, as: UTF8.self) } }
    var tags: [UInt8] { items.map(\.tag) }
}
