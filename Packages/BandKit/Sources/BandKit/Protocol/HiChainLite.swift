import CommonCrypto
import Foundation

// Watches between the oldest ones and HiChain, e.g. the Watch GT 2 Pro: a PIN that the watch gives once goes into the
// built-in secret. Ported from Gadgetbridge (AGPL-3.0: HuaweiCrypto.computeDigestHiChainLite and
// HuaweiSupportProvider.initializeDeviceHiChainLiteMode) and checked against HuaSideload (AGPL-3.0).
enum HiChainLite {
    // Only what HuaSideload saw work on a real watch
    static func supports(_ link: LinkInfo, authType: Int) -> Bool {
        link.authVersion == 1 && link.deviceSupportType == 2 && !link.usesGCM && [0, 1].contains(link.authAlgo) && [1, 2].contains(authType)
    }

    static func authentication(link: LinkInfo, pin: [UInt8], clientNonce: [UInt8]) throws -> Bonding.Authentication {
        try Bonding.authentication(link: link, clientNonce: clientNonce, challenge: [0x01, 0x00], algorithm: UInt8(link.authAlgo)) { message, nonce in
            // The PIN goes in as the text of its bytes in hexadecimal
            let hash = HCrypto.sha256(Array(pin.hexCompact.utf8))
            let key = zip(PinCode.digestSecret(authVersion: link.authVersion), hash).map { $0 ^ $1 } + message
            let first = link.authAlgo == 1 ? try pbkdf2(key.hexCompact, salt: nonce.hexCompact) : HCrypto.hmac(key: key, nonce)
            return HCrypto.hmac(key: first, nonce) + first
        }
    }

    private static func pbkdf2(_ password: String, salt: String) throws -> [UInt8] {
        let salt = Array(salt.utf8)
        var key = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, password.utf8.count, salt, salt.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 1000, &key, 32)
        guard status == kCCSuccess else { throw HuaweiAuthError.crypto("PBKDF2 status \(status)") }
        return key
    }
}

extension HuaweiSession {
    // PinCode (the first time) -> Auth -> BondParams -> Bond, which these watches want in every connection
    func pairLite(band: String, link: LinkInfo) async throws {
        log(.info, "Emparejamiento HiChain Lite")
        var bond = identity.bond(for: band) ?? Bond()
        if bond.pin == nil { bond.isProven = false }
        if bond.isProven {
            onPairingStage?(.authenticating)
        } else {
            let response = try await request(0x01, PinCode.commandId, HuaweiTLV().with(0x01), label: "PIN", encrypted: false, timeout: 60)
            guard let tlv = response.tlv else { throw HuaweiAuthError.unexpected("PIN") }
            bond.pin = try PinCode.decrypt(tlv, link: link)
            onPairingStage?(.confirmOnBand)
        }
        guard let pin = bond.pin, !pin.isEmpty else { throw HuaweiAuthError.unexpected("PIN") }

        let authentication = try HiChainLite.authentication(link: link, pin: pin, clientNonce: HCrypto.random(16))
        guard try await authenticate(authentication) else {
            if bond.isProven { throw HuaweiAuthError.pairingReplaced("PIN") }
            throw HuaweiAuthError.tokenMismatch("PIN")
        }
        let count = try await bondParameters().count
        try await openChannel(bond, count: count, for: band, wrappingKey: authentication.wrappingKey)
    }
}
