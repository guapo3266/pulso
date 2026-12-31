import Foundation

// What the watches from before HiChain have in common: the phone makes up the key and hands it over, wrapped, and every
// encrypted packet carries a count that the watch starts. Ported from Gadgetbridge (AGPL-3.0: DeviceConfig.java,
// GetAuthRequest.java, GetBondParamsRequest.java, GetBondRequest.java) and checked against HuaSideload (AGPL-3.0).

// The key of one watch. Saved before it is sent, because the answer may get lost; it counts as a pairing once proven.
struct Bond: Codable, Equatable {
    var pin: [UInt8]?           // HiChain Lite only
    var secret = HCrypto.random(16)
    var isProven = false
    // A legacy watch has said in a later connection that it has the key
    var wasRecognized = false
}

enum Bonding {
    enum Command {
        static let bond: UInt8 = 0x0E
        static let parameters: UInt8 = 0x0F
        static let authenticate: UInt8 = 0x13
    }

    struct Authentication {
        let request: HuaweiTLV
        let answer: [UInt8]
        // Only of use to HiChain Lite, which wraps the key with it (paramsProvider.setFirstKey)
        let wrappingKey: [UInt8]
    }

    // GetAuthRequest: both sides prove with `digest` that they know the same secret
    static func authentication(link: LinkInfo, clientNonce: [UInt8], challenge: [UInt8], algorithm: UInt8? = nil,
                               digest: (_ message: [UInt8], _ nonce: [UInt8]) throws -> [UInt8]) throws -> Authentication {
        guard link.serverNonce.count == 16 else { throw HuaweiAuthError.unexpected("enlace sin nonce") }
        let nonce = link.serverNonce + clientNonce
        let asked = try digest(challenge, nonce)
        let version: [UInt8] = .bigEndian(UInt16(link.authVersion))
        var request = HuaweiTLV().with(0x01, Array(asked[..<32])).with(0x02, version + clientNonce)
        if let algorithm { request = request.with(0x03, [algorithm]) }
        let answer = try digest([0x01, 0x10], nonce)
        return Authentication(request: request, answer: Array(answer[..<32]), wrappingKey: Array(asked[32..<48]))
    }

    // HuaweiSupportProvider.createRandomMacAddress and getSerial: iOS does not tell its own address, and Gadgetbridge makes
    // one up too. Always the same one, because the watch knows the phone by it.
    static func phone(deviceId: [UInt8]) -> (serial: [UInt8], mac: [UInt8]) {
        let tail = HCrypto.sha256(deviceId).prefix(3).map { String(format: "%02X", $0) }
        return (Array(tail.joined().utf8), Array((["FF", "FF", "FF"] + tail).joined(separator: ":").utf8))
    }

    static func parameters(deviceId: [UInt8]) -> HuaweiTLV {
        let phone = phone(deviceId: deviceId)
        return HuaweiTLV().with(0x01).with(0x03, phone.serial).with(0x04, [0x02]).with(0x05).with(0x07, phone.mac).with(0x09)
    }

    static func bond(_ secret: [UInt8], wrappingKey: [UInt8], iv: [UInt8], deviceId: [UInt8], usesGCM: Bool) throws -> HuaweiTLV {
        let wrapped = usesGCM
            ? try HCrypto.gcmSeal(secret, key: wrappingKey, nonce: iv)
            : try HCrypto.cbcEncrypt(secret, key: wrappingKey, iv: iv)
        return HuaweiTLV().with(0x01).with(0x03, [0x00]).with(0x05, phone(deviceId: deviceId).serial).with(0x06, wrapped).with(0x07, iv)
    }

    // HuaweiCrypto.initializationVector: random, and the count in the last four bytes
    static func nextIV(after count: inout UInt32) -> [UInt8] {
        count = count == .max ? 1 : count + 1
        return HCrypto.random(12) + [UInt8].bigEndian(count)
    }
}

extension HuaweiSession {
    func authenticate(_ authentication: Bonding.Authentication) async throws -> Bool {
        let response = try await request(0x01, Bonding.Command.authenticate, authentication.request, label: "Autenticación",
                                         encrypted: false, timeout: 60)
        return response.tlv?.value(0x01) == authentication.answer
    }

    // Whether the watch says that it has this phone's key, and where its count is
    func bondParameters() async throws -> (isBonded: Bool, count: UInt32) {
        let response = try await request(0x01, Bonding.Command.parameters, Bonding.parameters(deviceId: identity.deviceId),
                                         label: "Datos del vínculo", encrypted: false)
        guard let status = response.tlv?.int(0x01), let count = response.tlv?.value(0x09), count.count == 4 else {
            throw HuaweiAuthError.unexpected("datos del vínculo")
        }
        return (status == 1, count.reduce(0) { $0 << 8 | UInt32($1) })
    }
}
