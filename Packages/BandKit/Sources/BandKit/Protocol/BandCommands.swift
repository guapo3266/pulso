import Foundation

// Commands every session needs. Ported from Gadgetbridge (AGPL-3.0): packets/DeviceConfig.java

struct BandInfo: Codable, Equatable {
    var model: String?
    var name: String?
    var firmware: String?
    var serial: String?
    // What it is called over Bluetooth: "HUAWEI WATCH GT 4"
    var advertised: String?

    // A Band 10 gives its model number for a name, and others may too
    var title: String? { name?.hasPrefix("NOR-B") == true ? "HUAWEI Band 10" : advertised ?? name }

    // Without the end of its address, "-1A2"
    static func advertised(_ name: String?) -> String? {
        name?.replacingOccurrences(of: "-[0-9A-F]{3}$", with: "", options: [.regularExpression, .caseInsensitive])
    }
}

extension HuaweiSession {
    func battery() async throws -> Int {
        let response = try await request(0x01, 0x08, HuaweiTLV().with(0x01), label: "Batería")
        guard let level = response.tlv?.value(0x01)?.first, level <= 100 else { throw HuaweiAuthError.unexpected("batería") }
        return Int(level)
    }

    func bandInfo() async throws -> BandInfo {
        let tags: [UInt8] = [0x01, 0x02, 0x07, 0x09, 0x0A, 0x11, 0x12, 0x16, 0x1A, 0x1D, 0x1E, 0x1F, 0x20, 0x21, 0x22, 0x23]
        let response = try await request(0x01, 0x07, tags.reduce(HuaweiTLV()) { $0.with($1) }, label: "Modelo")
        guard let tlv = response.tlv else { throw HuaweiAuthError.unexpected("modelo") }
        let info = BandInfo(model: tlv.text(0x0A), name: tlv.text(0x11), firmware: tlv.text(0x07), serial: tlv.text(0x09))
        info.serial.map { onSecret?($0) }
        return info
    }
}

// What the band says it can do (DeviceConfig.SupportedServices, SupportedCommands, ExpandCapability)
struct BandCapabilities: Codable, Equatable {
    var services: [UInt8] = []
    var commands: [UInt8: [UInt8]] = [:]
    var expanded: [UInt8] = []

    enum Bit {
        static let multiDevice = 109
        static let sequenceSleep = 143
        static let differentAccount = 172
        static let reverseCapabilities = 182
        static let findBand = 79
        static let appConfig = 83
        static let ultraviolet = 47
    }

    func supports(_ service: UInt8, _ command: UInt8) -> Bool { commands[service]?.contains(command) == true }

    // HuaweiState.supportsExpandCapability: bit (which % 8) of byte (which / 8)
    func has(_ which: Int) -> Bool {
        guard which >= 0, which / 8 < expanded.count else { return false }
        return expanded[which / 8] & (1 << (which % 8)) != 0
    }

    // For the technical log. Nothing here identifies the band or its owner.
    var summary: [String] {
        func list(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }
        return ["Servicios: " + list(services.sorted())]
            + commands.keys.sorted().map { String(format: "%02X: ", $0) + list(commands[$0] ?? []) }
            + ["Capacidades: " + expanded.hexCompact]
    }

    static let knownServices: [UInt8] = [
        0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A,
        0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x10, 0x11, 0x12, 0x13, 0x14,
        0x15, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x1B, 0x1D, 0x20,
        0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2A, 0x2B, 0x2D, 0x2E,
        0x30, 0x32, 0x33, 0x34, 0x35,
    ]

    // DeviceConfig.SupportedCommands.commandsPerService
    static let knownCommands: [UInt8: [UInt8]] = [
        0x01: [0x04, 0x07, 0x08, 0x09, 0x0A, 0x0D, 0x0E, 0x10, 0x11, 0x12, 0x13, 0x14, 0x1B, 0x1A, 0x1D, 0x21, 0x22, 0x23, 0x24, 0x29,
               0x2A, 0x2B, 0x32, 0x2E, 0x31, 0x30, 0x35, 0x36, 0x37, 0x2F],
        0x02: [0x01, 0x04, 0x05, 0x06, 0x07, 0x08],
        0x07: [0x01, 0x03, 0x05, 0x07, 0x08, 0x09, 0x0A, 0x0E, 0x10, 0x13, 0x16, 0x15, 0x17, 0x18, 0x1B, 0x1C, 0x1D, 0x1E, 0x21, 0x22,
               0x23, 0x24, 0x25, 0x28, 0x29, 0x06, 0x1F],
        0x08: [0x01, 0x02, 0x03],
        0x0B: [0x01, 0x03],
        0x0F: [0x01, 0x03, 0x05, 0x06, 0x07, 0x08, 0x0A, 0x0B, 0x0C],
        0x17: [0x01, 0x04, 0x06, 0x07, 0x0B, 0x0C, 0x10, 0x12, 0x15, 0x17],
        0x18: [0x01, 0x02, 0x04, 0x05, 0x06, 0x09],
        0x19: [0x01, 0x04],
        0x1A: [0x01, 0x03, 0x07, 0x05, 0x06],
        0x20: [0x01, 0x02, 0x03, 0x04, 0x09, 0x0A],
        0x27: [0x01, 0x0E],
        0x2D: [0x01],
    ]
}

extension HuaweiSession {
    func capabilities() async throws -> BandCapabilities {
        var result = BandCapabilities()
        let services = try await request(0x01, 0x02, HuaweiTLV().with(0x01, BandCapabilities.knownServices), label: "Servicios")
        // A refusal is not a band that can do nothing
        guard let flags = services.tlv?.value(0x02) else { throw HuaweiAuthError.unexpected("Servicios") }
        result.services = [0x01] + zip(BandCapabilities.knownServices, flags).filter { $0.1 == 1 }.map(\.0)

        // As many services per question as fit in one slice (SupportedCommands.Request.addCommandsForService)
        let asked = result.services.sorted().compactMap { service in BandCapabilities.knownCommands[service].map { (service, $0) } }
        var question = HuaweiTLV()
        var questions: [HuaweiTLV] = []
        for (service, commands) in asked {
            let entry = question.with(0x02, [service]).with(0x03, commands)
            if entry.serialize().count > 170, !question.items.isEmpty {
                questions.append(question)
                question = HuaweiTLV().with(0x02, [service]).with(0x03, commands)
            } else {
                question = entry
            }
        }
        if !question.items.isEmpty { questions.append(question) }
        for question in questions {
            let response = try await request(0x01, 0x03, HuaweiTLV().with(0x81, question.serialize()), label: "Comandos")
            guard let tlv = response.tlv, tlv.value(0x81) != nil else { throw HuaweiAuthError.unexpected("Comandos") }
            result.commands.merge(Self.supportedCommands(tlv)) { $1 }
        }
        if result.supports(0x01, 0x37) {
            result.expanded = try await request(0x01, 0x37, HuaweiTLV().with(0x01), label: "Capacidades").tlv?.value(0x01) ?? []
        }
        return result
    }

    // 81 { 02 service, 04 one flag per asked command, 02 service, ... }
    nonisolated static func supportedCommands(_ tlv: HuaweiTLV) -> [UInt8: [UInt8]] {
        var result: [UInt8: [UInt8]] = [:]
        var service: UInt8?
        for item in tlv.nested(0x81)?.items ?? [] {
            if item.tag == 0x02 {
                service = item.value.first
            } else if item.tag == 0x04, let current = service {
                let known = BandCapabilities.knownCommands[current] ?? []
                result[current] = zip(known, item.value).filter { $0.1 == 1 }.map(\.0)
                service = nil
            }
        }
        return result
    }
}

// The band asking "who is the phone?" (DeviceConfig.PhoneInfo 0x01/0x10). It sends the tags it wants; like
// Gadgetbridge we answer as Android 14 + Huawei Health 16.1.3.320.
enum PhoneInfo {
    static let commandId: UInt8 = 0x10
    static let phoneModel = "SM-S918B"

    // A packet holding only 0x7F=success is an acknowledgement and needs no reply
    static func requestedTags(_ tlv: HuaweiTLV) -> [UInt8]? {
        if tlv.items.count == 1, tlv.int(0x7F) == HuaweiPacket.resultSuccess { return nil }
        return tlv.items.map(\.tag)
    }

    static func answer(_ tags: [UInt8]) -> HuaweiTLV {
        var tlv = HuaweiTLV()
        for tag in tags {
            switch tag {
            case 0x00, 0x0F: break
            case 0x02, 0x04, 0x15: tlv = tlv.with(tag)                        // manufacturer, model, OS platform version: empty
            case 0x08: tlv = tlv.with(tag, Array("14".utf8))                  // Android version
            case 0x11: tlv = tlv.with(tag, .bigEndian(UInt32(1_600_103_320))) // Huawei Health 16.1.3.320
            default: tlv = tlv.with(tag, [0x00])
            }
        }
        return tlv
    }
}

// The band asking whether the phone may do something (DeviceConfig.PermissionCheck 0x01/0x38). Status 0, like Gadgetbridge.
enum PermissionCheck {
    static let commandId: UInt8 = 0x38

    static func reply(to tlv: HuaweiTLV) -> HuaweiTLV? {
        guard tlv.value(0x7F) == nil, let permission = tlv.int(0x01), permission > 0 else { return nil }
        return HuaweiTLV().with(0x01, .bigEndian(UInt16(truncatingIfNeeded: permission))).with(0x02, [0x00, 0x00])
    }
}
