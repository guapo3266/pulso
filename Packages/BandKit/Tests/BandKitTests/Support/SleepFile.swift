import Foundation

// Builds a sequence_data file the way HuaweiSequenceDataFileParser.java and HuaweiTrueSleepSequenceDataParser.java take
// it apart
struct SleepFile {
    struct Night {
        var start: Int
        var end: Int
        var version: UInt8 = 1
        var summaryType: UInt8 = 2
        // Dictionary number, data type, value as it travels
        var fields: [(id: Int, type: UInt8, value: [UInt8])] = []
        // Seconds and stage
        var stages: [(seconds: Int, stage: UInt8)] = []

        mutating func set(_ id: Int, _ value: Int) { fields.append((id, 1, Wire.be(value, 4))) }

        var summary: [UInt8] {
            let items = fields.flatMap { Wire.tlv([0x82: Wire.tlv([0x03: Wire.be($0.id, 4), 0x04: [$0.type], 0x05: $0.value])]) }
            return Wire.tlv([0x81: items])
        }

        // Little endian, unlike everything else in the file
        var details: [UInt8] {
            stages.flatMap { Array(Wire.be($0.seconds, 4).reversed()) + [$0.stage, 0xAA, 0xBB, 0xCC] }
        }

        var bytes: [UInt8] {
            var out = Wire.be(start, 4) + Wire.be(end, 4)
            out += [version, summaryType]
            out += Wire.be(summary.count, 2) + Wire.be(details.count, 4)
            out += [UInt8](repeating: 0xEE, count: 16)
            if version == 1 { out += summary }
            return out + details
        }
    }

    // Dictionary numbers
    static let fellAsleep = 700_013_686, bedTime = 700_013_298, wokeUp = 700_013_156, validData = 700_013_786
    static let score = 700_013_245, efficiency = 700_013_232, hrv = 700_013_878, hrvLow = 700_013_305, hrvHigh = 700_013_355
    static let heartRate = 700_013_580, lowestHeartRate = 700_013_436, highestHeartRate = 700_013_502
    static let spo2 = 700_013_468, lowestSpO2 = 700_013_340, breathing = 700_013_886, wakeCount = 700_013_635

    var fileType = 1
    var nights: [Night]

    var bytes: [UInt8] {
        let records = nights.flatMap(\.bytes)
        var out = Wire.be(records.count + 32, 4) + Wire.be(700_013, 4)
        out += Wire.be(fileType, 2) + Wire.be(1, 2)
        out += [UInt8](repeating: 0xDD, count: 20)
        return out + records
    }

    // In bed at 23:10, asleep at 23:20:30, up at 6:50 (UTC). The stages add up to the time from falling asleep to
    // waking up.
    static func night(bed: Int = unix("2026-12-22T23:10:00Z")) -> Night {
        var night = Night(start: bed, end: bed + 460 * 60)
        night.set(fellAsleep, bed + 630)
        night.set(bedTime, bed)
        night.set(wokeUp, bed + 460 * 60)
        night.set(validData, 1)
        night.set(score, 81)
        night.set(efficiency, 93)
        night.set(hrv, 47)
        night.set(hrvLow, 35)
        night.set(hrvHigh, 55)
        night.set(heartRate, 56)
        night.set(lowestHeartRate, 48)
        night.set(highestHeartRate, 79)
        night.set(spo2, 96)
        night.fields.append((lowestSpO2, 6, Wire.be(Int(bitPattern: UInt(91.0.bitPattern)), 8)))
        night.set(breathing, 14)
        night.set(wakeCount, 1)
        night.stages = [(120 * 60, 1), (90 * 60, 3), (60 * 60, 2), (5 * 60, 4), (175 * 60, 1)]
        return night
    }

    static func stress(_ readings: [(start: Int, end: Int, score: UInt8)], version: Int = 3) -> [UInt8] {
        var out = Wire.be(48 + readings.count * 66, 8) + Wire.be(7, 2) + Wire.be(version, 2)
        out += [UInt8](repeating: 0xDD, count: 36)
        for reading in readings {
            out += Wire.be(reading.start, 4) + Wire.be(reading.end, 4) + Wire.be(8021, 4)
            out += [reading.score, 2, 1, 1, 1, 1]
            // Twelve floats
            for feature in 0..<12 { out += Wire.be(Int(Float(feature).bitPattern), 4) }
        }
        return out
    }
}
