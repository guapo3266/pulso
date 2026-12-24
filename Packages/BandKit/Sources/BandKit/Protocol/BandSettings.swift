import Foundation

// What the person can choose for the band. Ported from Gadgetbridge (AGPL-3.0): packets/DeviceConfig.java
// (ActivateOnLiftRequest, DateFormat) and packets/FitnessData.java (EnableAutomaticHeartrate, EnableAutomaticSpo, TruSleep).
// The band does not say how any of them stands, so Pulso only knows what was chosen in it.
enum BandSetting: String, CaseIterable, Codable, Identifiable {
    case liftToWake
    case clock24
    case heartRate
    case oxygen
    case sleep

    var id: Self { self }

    var serviceId: UInt8 {
        switch self {
        case .liftToWake, .clock24: 0x01
        case .heartRate, .oxygen, .sleep: 0x07
        }
    }

    var commandId: UInt8 {
        switch self {
        case .liftToWake: 0x09
        case .clock24: 0x04
        case .heartRate: 0x17
        case .oxygen: 0x24
        case .sleep: 0x16
        }
    }

    // The clock and the order of the date go together: the phone's order is sent with it
    func message(_ isOn: Bool, locale: Locale = .current) -> HuaweiTLV {
        guard self == .clock24 else { return HuaweiTLV().with(0x01, [isOn ? 1 : 0]) }
        return HuaweiTLV().with(0x81, HuaweiTLV().with(0x02, [Self.dateOrder(locale)]).with(0x03, [isOn ? 2 : 1]).serialize())
    }

    // DeviceConfig.Date: 1 year first, 2 month first, 3 day first
    static func dateOrder(_ locale: Locale) -> UInt8 {
        let format = DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: locale) ?? ""
        switch format.first(where: { "yMd".contains($0) }) {
        case "y": return 1
        case "M": return 2
        default: return 3
        }
    }
}

extension BandCapabilities {
    func supports(_ setting: BandSetting) -> Bool { supports(setting.serviceId, setting.commandId) }
}

extension HuaweiSession {
    func set(_ setting: BandSetting, _ isOn: Bool) async throws {
        try await command(setting.serviceId, setting.commandId, setting.message(isOn), label: "Ajuste")
    }
}
