import Foundation

// The first Watch GT, the Honor Band 5 and older bands ("normal mode" in Gadgetbridge): the key travels wrapped with one
// made from the watch's own Bluetooth address. Ported from Gadgetbridge (AGPL-3.0: HuaweiCrypto.computeDigest and
// createSecretKey, HuaweiSupportProvider.initializeDeviceNormalMode) and checked against HuaSideload (AGPL-3.0).
enum LegacyPairing {
    // HuaweiCrypto.SECRET_KEY_*
    private static let keysV1: ([UInt8], [UInt8]) = (
        [0x6F, 0x75, 0x6A, 0x79, 0x6D, 0x77, 0x71, 0x34, 0x63, 0x6C, 0x76, 0x39, 0x33, 0x37, 0x38, 0x79],
        [0x62, 0x31, 0x30, 0x6A, 0x67, 0x66, 0x64, 0x39, 0x79, 0x37, 0x76, 0x73, 0x75, 0x64, 0x61, 0x39])
    private static let keysV2: ([UInt8], [UInt8]) = (
        [0x55, 0x53, 0x86, 0xFC, 0x63, 0x20, 0x07, 0xAA, 0x86, 0x49, 0x35, 0x22, 0xB8, 0x6A, 0xE2, 0x5C],
        [0x33, 0x07, 0x9B, 0xC5, 0x7A, 0x88, 0x6D, 0x3C, 0xF5, 0x61, 0x37, 0x09, 0x6F, 0x22, 0x80, 0x00])

    static func authentication(link: LinkInfo, clientNonce: [UInt8]) throws -> Bonding.Authentication {
        try Bonding.authentication(link: link, clientNonce: clientNonce, challenge: [link.authVersion == 4 ? 0x04 : 0x01, 0x00]) { message, nonce in
            let first = HCrypto.hmac(key: PinCode.digestSecret(authVersion: link.authVersion) + message, nonce)
            return HCrypto.hmac(key: first, nonce) + first
        }
    }

    static func wrappingKey(mac: MACAddress, authVersion: Int) -> [UInt8] {
        let keys = authVersion == 1 ? keysV1 : keysV2
        let mixed = HCrypto.sha256(zip(keys.0, keys.1).map { a, b in (a << 4) ^ b })
        let address = Array((mac.bytes.hexCompact + "0000").utf8)
        return Array(HCrypto.sha256(zip(mixed, address).map { a, b in (a >> 6) ^ b })[..<16])
    }
}

// The Bluetooth address of a watch, which iOS does not tell
struct MACAddress: Equatable {
    let bytes: [UInt8]

    var text: String { bytes.map { String(format: "%02X", $0) }.joined(separator: ":") }

    // 9C:56:36:D0:CC:B8, 9c5636d0ccb8, 9C-56-36-D0-CC-B8
    init?(_ text: String) {
        let digits = text.filter { !$0.isWhitespace && $0 != ":" && $0 != "-" }
        guard digits.count == 12, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }), let bytes = [UInt8](hex: digits) else { return nil }
        self.bytes = bytes
    }

    // Some watches put it in the manufacturer data of what they advertise, in either order. Their names end in its last
    // three digits ("HUAWEI WATCH GT-CB8"), and that is how it is told from everything else there.
    init?(advertised data: [UInt8], name: String?) {
        guard let parts = name?.split(separator: "-"), parts.count > 1, let tail = parts.last?.uppercased(), tail.count == 3,
              tail.allSatisfy({ $0.isASCII && $0.isHexDigit }), data.count >= 6 else { return nil }
        let windows = (0...(data.count - 6)).flatMap { start -> [[UInt8]] in
            let window = Array(data[start..<(start + 6)])
            return [window, window.reversed()]
        }
        guard let bytes = windows.first(where: { $0.hexCompact.hasSuffix(tail) }) else { return nil }
        self.bytes = bytes
    }
}

extension HuaweiSession {
    // Auth -> BondParams -> Bond, unless the watch says that it has the key
    func pairLegacy(band: String, link: LinkInfo) async throws {
        log(.info, "Emparejamiento sin HiChain")
        var bond = identity.bond(for: band) ?? Bond()
        let mac = identity.mac(for: band) ?? advertisedMAC
        if let mac { onSecret?(mac.text) }
        guard bond.isProven || mac != nil else { throw HuaweiSessionError.needsMAC(isWrong: false) }

        // No key of ours goes into this step: a wrong answer says nothing about the saved one
        guard try await authenticate(LegacyPairing.authentication(link: link, clientNonce: HCrypto.random(16))) else {
            throw HuaweiAuthError.tokenMismatch("autenticación")
        }
        if bond.isProven { onPairingStage?(.authenticating) }
        let (isBonded, count) = try await bondParameters()
        if bond.isProven {
            if isBonded {
                if !bond.wasRecognized {
                    bond.wasRecognized = true
                    _ = identity.setBond(bond, for: band)
                }
                return try await openChannel(bond, count: count, for: band)
            }
            // One that used to say it has lost the key: another app may have the watch now. One that never did may just not
            // tell, and gets the same key again.
            guard !bond.wasRecognized, let mac else { throw HuaweiAuthError.pairingReplaced("vínculo") }
            return try await openChannel(bond, count: count, for: band, wrappingKey: LegacyPairing.wrappingKey(mac: mac, authVersion: link.authVersion))
        }

        guard let mac else { throw HuaweiSessionError.needsMAC(isWrong: false) }
        onPairingStage?(.confirmOnBand)
        isTryingMAC = true
        defer { isTryingMAC = false }
        do {
            try await openChannel(bond, count: count, for: band, wrappingKey: LegacyPairing.wrappingKey(mac: mac, authVersion: link.authVersion))
        } catch {
            switch error {
            // With another address the watch cannot read the key: it says so, or nothing at all
            case HuaweiSessionError.timeout, HuaweiAuthError.watchError, HuaweiAuthError.unexpected:
                log(.error, "\(error)")
                throw HuaweiSessionError.needsMAC(isWrong: true)
            default: throw error
            }
        }
        // An advertised one is worth keeping now
        identity.setMAC(mac, for: band)
    }
}
