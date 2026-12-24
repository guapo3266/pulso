import Foundation

// Live heart rate on a Band 10: service 0x19, hr_type 1, readings in command 0x03.
// Not 0x19/0x05 (hr_type 3, Gadgetbridge's HrRriTest): a Band 10 that was not reset answers 0x0001EC38 to it.
enum HeartRateStream {
    static let serviceId: UInt8 = 0x19
    static let openCloseCommand: UInt8 = 0x01
    static let dataCommand: UInt8 = 0x03

    static let open: UInt8 = 1
    // How this stream is closed is not documented. 2 by analogy with the pair 3/4 of HrRriTest; if readings go on for
    // `patience` seconds, 4.
    static let close: UInt8 = 2
    static let closeFallback: UInt8 = 4
    static let patience: TimeInterval = 5

    struct Sample: Equatable {
        let bpm: Int
        let time: Date?
        // How sure the band is, when it says so
        let confidence: Int?
    }

    struct Closing: Equatable {
        var since: Date
        var usedFallback = false
        var gaveUp = false
    }

    static func request(_ type: UInt8) -> HuaweiTLV { HuaweiTLV().with(0x01, [type]) }

    // 81 { 82 { 03 bpm, 04 time, 05 confidence } ... }; some firmwares use 01/02 for the containers
    static func parse(_ tlv: HuaweiTLV) -> [Sample] {
        guard let container = tlv.nested(0x81) ?? tlv.nested(0x01) else { return [] }
        return (container.all(0x82) + container.all(0x02)).compactMap { item in
            guard let bpm = item.int(0x03), (30...240).contains(bpm) else { return nil }
            let time = item.int(0x04).flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
            return Sample(bpm: bpm, time: time, confidence: item.int(0x05))
        }
    }
}

extension HuaweiSession {
    func startHeartRate() async throws {
        heartRateClosing = nil
        do {
            try await command(HeartRateStream.serviceId, HeartRateStream.openCloseCommand, HeartRateStream.request(HeartRateStream.open),
                              label: "Pulso en vivo", timeout: 8)
        } catch HuaweiSessionError.timeout {
            // The readings themselves tell whether it opened
        }
    }

    func stopHeartRate(now: Date = Date()) {
        guard isPaired, heartRateClosing == nil else { return }
        heartRateClosing = HeartRateStream.Closing(since: now)
        send(HeartRateStream.serviceId, HeartRateStream.openCloseCommand, HeartRateStream.request(HeartRateStream.close))
    }

    // Both ways of closing at once, for when there is no time to see whether the first one worked
    func stopHeartRateForGood() {
        guard isPaired, heartRateClosing?.usedFallback == false else { return }
        heartRateClosing?.usedFallback = true
        send(HeartRateStream.serviceId, HeartRateStream.openCloseCommand, HeartRateStream.request(HeartRateStream.closeFallback))
    }

    func handleHeartRate(_ packet: HuaweiPacket, now: Date = Date()) {
        guard let tlv = packet.tlv, tlv.value(0x7F) == nil else { return }
        guard var closing = heartRateClosing else {
            HeartRateStream.parse(tlv).forEach { onHeartRate?($0) }
            return
        }
        guard now.timeIntervalSince(closing.since) >= HeartRateStream.patience else { return }
        if !closing.usedFallback {
            closing = HeartRateStream.Closing(since: now, usedFallback: true)
            log(.info, "El pulso en vivo sigue abierto: segundo cierre")
            send(HeartRateStream.serviceId, HeartRateStream.openCloseCommand, HeartRateStream.request(HeartRateStream.closeFallback))
        } else if !closing.gaveUp {
            closing.gaveUp = true
            log(.error, "El pulso en vivo no se cierra")
            heartRateClosing = closing
            onHeartRateStuck?()
            return
        }
        heartRateClosing = closing
    }
}
