import Foundation

// Where the connection stands. "Ready" only after the handshake finished and the setup went out.
enum PairingStage: Equatable {
    case none
    case negotiating
    case confirmOnBand      // first pairing: the band may ask for a confirmation on its screen
    case authenticating
    case settingUp
    case ready
}

// The Huawei account ID the band was set up with. There is no value for "none" on purpose: an empty or wrong ID can make
// a band that was set up with Huawei Health ask for a factory reset, so nothing can send one.
struct AccountID: Equatable {
    let digits: String

    init?(_ text: String) {
        let digits = text.filter { !$0.isWhitespace }
        guard (6...32).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              digits.contains(where: { $0 != "0" }) else { return nil }
        self.digits = digits
    }

    // 1234 5678 9012 3456 7, to check it against Huawei Health
    var grouped: String { Self.group(digits) }

    static func group(_ digits: String) -> String {
        stride(from: 0, to: digits.count, by: 4).map { start in
            let from = digits.index(digits.startIndex, offsetBy: start)
            return String(digits[from..<(digits.index(from, offsetBy: 4, limitedBy: digits.endIndex) ?? digits.endIndex)])
        }.joined(separator: " ")
    }
}

// The messages after pairing. Ported from Gadgetbridge (AGPL-3.0: HuaweiSupportProvider.initializeDeviceConfigure and
// initializeDynamicServices) by way of HuaSideload (AGPL-3.0). Each goes out only when the band lists its command or
// capability.
enum PairingSetup {
    // DeviceConfig.TimeRequest: Unix time, then the UTC offset as hours (+128 when negative) and minutes
    static func time(_ date: Date, timeZone: TimeZone) -> HuaweiTLV {
        let offset = timeZone.secondsFromGMT(for: date)
        let hours = UInt8(truncatingIfNeeded: offset < 0 ? -offset / 3600 + 128 : offset / 3600)
        let minutes = UInt8(truncatingIfNeeded: offset / 60 % 60)
        return HuaweiTLV()
            .with(0x01, .bigEndian(UInt32(truncatingIfNeeded: Int(date.timeIntervalSince1970))))
            .with(0x02, [hours, minutes])
    }

    // AccountRelated.SendExtendedAccountToDevice; 03 = 1 asks for the different-account path when the band offers it
    static func account(_ account: AccountID, differentAccount: Bool) -> HuaweiTLV {
        let tlv = HuaweiTLV().with(0x01, Array(account.digits.utf8))
        return differentAccount ? tlv.with(0x03, [0x01]) : tlv
    }

    // DeviceConfig.AcceptAgreement: the three statements Gadgetbridge accepts, with its version string
    static func agreements(_ date: Date) -> HuaweiTLV {
        let timestamp = Array(String(Int64(date.timeIntervalSince1970 * 1000)).utf8)
        var list = HuaweiTLV()
        for name in ["software_update_service_statement", "device_information_management", "user_license_agreement"] {
            list = list.with(0x82, HuaweiTLV()
                .with(0x03, Array(name.utf8))
                .with(0x04, [0x01])
                .with(0x05, Array("20230508-20230508-0-0".utf8))
                .with(0x06, timestamp)
                .serialize())
        }
        return HuaweiTLV().with(0x81, list.serialize())
    }

    // DeviceConfig.SetUpDeviceStatusRequest: this phone is the main device (relationship 1)
    static func deviceStatus(bandName: String) -> HuaweiTLV {
        HuaweiTLV().with(0x01, [0x01]).with(0x02, Array(bandName.utf8)).with(0x03, [0x00])
    }

    static let settingRelated = (UInt8(0x01)...0x06).reduce(HuaweiTLV()) { $0.with($1) }
    static let reverseCapabilities = HuaweiTLV().with(0x01, [0xFD, 0xF7, 0x73, 0x7A])
}

struct SetupResult {
    var info: BandInfo?
    var battery: Int?
    var capabilities: BandCapabilities?
    // Steps the band refused or did not answer
    var failed: [String] = []
    // Of those, the ones it refused
    var refused: [String] = []

    static let account = "Cuenta"
    static let time = "Hora"
}

extension HuaweiSession {
    func sendTime() async throws {
        try await command(0x01, 0x05, PairingSetup.time(Date(), timeZone: .current), label: SetupResult.time)
    }

    // Runs after every connection. A step that fails is reported and the others still go out, like in Gadgetbridge;
    // only losing the connection ends it. `known` is what the band said last time, for when it does not say it now.
    func setUp(bandName: String, account: AccountID, known: BandCapabilities? = nil) async throws -> SetupResult {
        onSecret?(account.digits)
        var result = SetupResult()

        @discardableResult
        func step<T>(_ name: String, _ work: () async throws -> T) async throws -> T? {
            do {
                return try await work()
            } catch HuaweiSessionError.disconnected, HuaweiSessionError.notPaired {
                throw HuaweiSessionError.disconnected
            } catch {
                result.failed.append(name)
                if case HuaweiAuthError.watchError = error { result.refused.append(name) }
                log(.error, "\(name): \(error)")
                return nil
            }
        }

        result.info = try await step("Modelo") { try await bandInfo() }
        try await step(SetupResult.time) { try await sendTime() }
        result.battery = try await step("Batería") { try await battery() }
        // Everything after this depends on it, so it gets a second try
        result.capabilities = try await step("Capacidades") {
            do { return try await self.capabilities() } catch HuaweiSessionError.timeout { return try await self.capabilities() }
        }
        guard let capabilities = result.capabilities ?? known else { return result }
        capabilities.summary.forEach { log(.info, $0) }

        // The account is a matter of HiChain
        if !isBonded, capabilities.supports(0x1A, 0x05), capabilities.supports(0x1A, 0x06) {
            try await step(SetupResult.account) {
                try await command(0x1A, 0x05, PairingSetup.account(account, differentAccount: capabilities.has(BandCapabilities.Bit.differentAccount)),
                                  label: SetupResult.account)
            }
        }
        if capabilities.supports(0x01, 0x31) {
            try await step("Ajustes") { try await command(0x01, 0x31, PairingSetup.settingRelated, label: "Ajustes") }
        }
        if capabilities.supports(0x01, 0x30) {
            try await step("Acuerdos") { try await command(0x01, 0x30, PairingSetup.agreements(Date()), label: "Acuerdos") }
        }
        if capabilities.has(BandCapabilities.Bit.reverseCapabilities) {
            try await step("Capacidades del teléfono") {
                try await command(0x01, 0x3F, PairingSetup.reverseCapabilities, label: "Capacidades del teléfono", timeout: 5)
            }
        }
        if capabilities.has(BandCapabilities.Bit.multiDevice) {
            // The band applies this one without answering
            send(0x01, 0x3E, PairingSetup.deviceStatus(bandName: bandName))
            try await step("Estado de uso") {
                _ = try await request(0x01, 0x3D, HuaweiTLV().with(0x01), label: "Estado de uso", timeout: 5)
            }
        }
        if capabilities.supports(0x01, 0x35) {
            try await step("Estado de conexión") { try await connectStatus() }
        }
        return result
    }
}
