import Foundation

// Health records on the band (FitnessData, service 0x07). From HuaSideload (AGPL-3.0), ported there from Gadgetbridge
// (AGPL-3.0): packets/FitnessData.java
enum HealthData {
    static let serviceId: UInt8 = 0x07
    static let totalsCommand: UInt8 = 0x03
    static let sampleCountCommand: UInt8 = 0x0A
    static let samplesCommand: UInt8 = 0x0B
    static let sleepCountCommand: UInt8 = 0x0C
    static let sleepCommand: UInt8 = 0x0D

    // 81 { 83 { 05 steps, 06 calories, 07 distance } ... }
    static func totals(_ tlv: HuaweiTLV) -> DayTotals {
        (tlv.nested(0x81)?.all(0x83) ?? []).reduce(into: DayTotals()) { totals, part in
            totals.steps += part.int(0x05) ?? 0
            totals.calories += part.int(0x06) ?? 0
            totals.distance += part.int(0x07) ?? 0
        }
    }

    static func countRequest(from start: Date, to end: Date) -> HuaweiTLV {
        HuaweiTLV().with(0x81)
            .with(0x03, .bigEndian(UInt32(clamping: Int(start.timeIntervalSince1970))))
            .with(0x04, .bigEndian(UInt32(clamping: Int(end.timeIntervalSince1970))))
    }

    static func count(_ tlv: HuaweiTLV) -> Int { tlv.nested(0x81)?.int(0x02) ?? 0 }

    static func recordRequest(_ index: Int) -> HuaweiTLV {
        HuaweiTLV().with(0x81, HuaweiTLV().with(0x02, .bigEndian(UInt16(truncatingIfNeeded: index))).serialize())
    }

    // The index a sample or sleep record answers to
    static func index(_ tlv: HuaweiTLV) -> Int? { tlv.nested(0x81)?.int(0x02) }

    // 81 { 02 index, 03 start time, 84 { 05 minute offset, 06 data } ... }
    static func samples(_ tlv: HuaweiTLV) -> [MinuteSample] {
        guard let container = tlv.nested(0x81), let start = container.int(0x03) else { return [] }
        return container.all(0x84).compactMap { entry in
            entry.value(0x06).flatMap { sample($0, minute: start / 60 + (entry.int(0x05) ?? 0)) }
        }
    }

    // Bitmap 1: 0x02 steps, 0x04 calories, 0x08 distance (2 bytes), 0x20 and 0x40 heart rate (1 byte), others 2 bytes;
    // bit 0x80 means a second bitmap follows: 0x01 SpO2, 0x02 resting heart rate (1 byte each)
    private static func sample(_ data: [UInt8], minute: Int) -> MinuteSample? {
        var rest = data[...]
        guard let bitmap1 = rest.popFirst() else { return nil }
        var bitmap2: UInt8 = 0
        if bitmap1 & 0x80 != 0 {
            guard let next = rest.popFirst() else { return nil }
            bitmap2 = next
        }
        var sample = MinuteSample(minute: minute)
        for bit in (0..<7).map({ UInt8(1) << $0 }) where bitmap1 & bit != 0 {
            guard let first = rest.popFirst() else { return nil }
            var value = Int(first)
            if bit != 0x20 && bit != 0x40 {
                guard let second = rest.popFirst() else { return nil }
                value = value << 8 | Int(second)
            }
            switch bit {
            case 0x02: sample.steps = value > 0 ? value : nil
            case 0x04: sample.calories = value > 0 ? value : nil
            case 0x08: sample.distance = value > 0 ? value : nil
            case 0x40: sample.heartRate = plausibleHeartRate(value)
            default: break
            }
        }
        for bit in (0..<8).map({ UInt8(1) << $0 }) where bitmap2 & bit != 0 {
            guard let next = rest.popFirst() else { break }
            if bit == 0x01 { sample.spo2 = (50...100).contains(next) ? Int(next) : nil }
            if bit == 0x02 { sample.restingHeartRate = plausibleHeartRate(Int(next)) }
        }
        return sample
    }

    private static func plausibleHeartRate(_ value: Int) -> Int? { (25...240).contains(value) ? value : nil }

    // The old sleep records, for a band without sequence_data: 81 { 83 { 04 phase, 05 start (4 bytes) + minutes (2) } ... }
    // Phase 7 is deep sleep, everything else light (HuaweiSampleProvider.RawTypes).
    static func sleepPieces(_ tlv: HuaweiTLV) -> [SleepSession.Segment] {
        (tlv.nested(0x81)?.all(0x83) ?? []).compactMap { piece in
            guard let raw = piece.value(0x05), raw.count >= 6 else { return nil }
            let start = raw[0..<4].reduce(0) { $0 << 8 | Int($1) }
            let minutes = Int(raw[4]) << 8 | Int(raw[5])
            guard start > 0, (1...1440).contains(minutes) else { return nil }
            return SleepSession.Segment(stage: piece.int(0x04) == 7 ? .deep : .light, start: start, minutes: minutes)
        }
    }
}

extension HuaweiSession {
    func dayTotals() async throws -> DayTotals {
        let response = try await request(HealthData.serviceId, HealthData.totalsCommand, HuaweiTLV().with(0x01), label: "Totales de hoy")
        guard let tlv = response.tlv, tlv.value(0x81) != nil else { throw HuaweiAuthError.unexpected("totales") }
        return HealthData.totals(tlv)
    }

    // Records between two dates, in numbered packets. `each` gets them as they come, so an interrupted transfer keeps
    // what already arrived.
    private func records(count countCommand: UInt8, data dataCommand: UInt8, label: String, from start: Date, to end: Date,
                         progress: (Double) -> Void, each: (HuaweiTLV) async throws -> Void) async throws {
        let response = try await request(HealthData.serviceId, countCommand, HealthData.countRequest(from: start, to: end), label: label)
        // Without a count it is a refusal, not an empty answer
        guard let count = response.tlv?.nested(0x81)?.int(0x02) else {
            throw HuaweiAuthError.watchError(String(format: "%@ (0x%X)", label, response.resultCode ?? 0))
        }
        var refused = 0
        for index in 0..<count {
            let record = try await request(HealthData.serviceId, dataCommand, HealthData.recordRequest(index), label: label, quiet: true) {
                // A late answer to an earlier question must not pass for this one
                $0.resultCode != nil || ($0.tlv.flatMap(HealthData.index) ?? index) == index
            }
            // One that always fails must not keep the ones after it from being read
            if let tlv = record.tlv, tlv.value(0x81) != nil { try await each(tlv) } else { refused += 1 }
            progress(Double(index + 1) / Double(count))
        }
        log(.info, "\(label): \(count) paquetes")
        if refused > 0 { throw HuaweiAuthError.watchError("\(label): \(refused) de \(count) paquetes sin datos") }
    }

    func samples(from start: Date, to end: Date, progress: (Double) -> Void = { _ in }, each: ([MinuteSample]) async throws -> Void) async throws {
        try await records(count: HealthData.sampleCountCommand, data: HealthData.samplesCommand, label: "Actividad", from: start, to: end, progress: progress) {
            try await each(HealthData.samples($0))
        }
    }

    func sleepPieces(from start: Date, to end: Date) async throws -> [SleepSession.Segment] {
        var pieces: [SleepSession.Segment] = []
        try await records(count: HealthData.sleepCountCommand, data: HealthData.sleepCommand, label: "Sueño", from: start, to: end, progress: { _ in }) {
            pieces += HealthData.sleepPieces($0)
        }
        return pieces
    }
}
