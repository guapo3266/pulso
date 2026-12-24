import Foundation

// The band looking for the phone. Ported from Gadgetbridge (AGPL-3.0): packets/FindPhone.java
enum FindPhone {
    static let serviceId: UInt8 = 0x0B
    static let callCommand: UInt8 = 0x01
    static let stopCommand: UInt8 = 0x02

    // Without a value it stops
    static func isCalling(_ tlv: HuaweiTLV) -> Bool { tlv.int(0x01) == 1 }
}

// Messages between an app in the band and one in the phone. Ported from Gadgetbridge (AGPL-3.0): packets/DataSync.java and
// datasync/HuaweiDataSyncFindDevice.java
enum DataSync {
    static let serviceId: UInt8 = 0x37
    static let configCommand: UInt8 = 0x01
    static let eventCommand: UInt8 = 0x02

    static let findBand = 900_100_002
    static let findBandPhoneApp = "hw.unitedevice.finddevice"
    static let findBandApp = "findDevice"

    static func find(_ isOn: Bool) -> HuaweiTLV {
        let item = HuaweiTLV().with(0x05, .bigEndian(UInt32(findBand))).with(0x06, [isOn ? 2 : 1])
        return HuaweiTLV()
            .with(0x01, Array(findBandPhoneApp.utf8))
            .with(0x02, Array(findBandApp.utf8))
            .with(0x83, HuaweiTLV().with(0x84, item.serialize()).serialize())
    }

    // Who is talking to whom, for the log: the one thing worth reading in a message nobody here understands. Only names
    // made of letters and dots, which no key, account, address or serial number is.
    static func parties(_ tlv: HuaweiTLV) -> String? {
        let names = [UInt8(0x01), 0x02].map { tag -> String in
            guard let name = tlv.text(tag), name.count <= 60,
                  name.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == ".") }) else { return "?" }
            return name
        }
        guard names != ["?", "?"] else { return nil }
        return names.joined(separator: " → ")
    }
}

extension BandCapabilities {
    var canBeFound: Bool { has(Bit.findBand) && has(Bit.appConfig) }
}

extension HuaweiSession {
    // The band rings and shakes until it is told to stop, there or here
    func findBand(_ isOn: Bool) { send(DataSync.serviceId, DataSync.configCommand, DataSync.find(isOn)) }

    func stopFindingPhone() { send(FindPhone.serviceId, FindPhone.stopCommand, HuaweiTLV().with(0x01, [0x02])) }
}
