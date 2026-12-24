import Foundation

// sequence_data, dictionary 700013: the nights with every stage and their summary. Ported from Gadgetbridge (AGPL-3.0):
// HuaweiSequenceDataFileParser.java, HuaweiSequenceDataParserBase.java, HuaweiTrueSleepSequenceDataParser.java
enum SleepSequence {
    private enum Field: Int {
        case fellAsleep = 700_013_686
        case wokeUp = 700_013_156
        case validData = 700_013_786
        case score = 700_013_245
        case efficiency = 700_013_232
        case hrv = 700_013_878
        case hrvBaselineLow = 700_013_305
        case hrvBaselineHigh = 700_013_355
        case heartRate = 700_013_580
        case lowestHeartRate = 700_013_436
        case highestHeartRate = 700_013_502
        case spo2 = 700_013_468
        case lowestSpO2 = 700_013_340
        case breathing = 700_013_886
        case wakeCount = 700_013_635
    }

    // Goes up when the same file is read in another way, so the ones that are kept get read again
    static let reading = 2

    static func parse(_ file: [UInt8]) -> [SleepSession] {
        var reader = ByteReader(file)
        // Header: size, dictionary, file type, version, 20 reserved bytes
        guard reader.skip(8), let fileType = reader.uint(2), reader.skip(22) else { return [] }
        var sessions: [SleepSession] = []
        // Records: start, end, data version, summary type, summary length, detail length, 16 reserved bytes
        while let start = reader.uint(4), let end = reader.uint(4), let version = reader.uint(1), let summaryType = reader.uint(1),
              let summaryLength = reader.uint(2), let detailLength = reader.uint(4), reader.skip(16) {
            var summary: [UInt8] = []
            if version == 1 {
                guard let bytes = reader.bytes(summaryLength) else { break }
                summary = bytes
            }
            guard let details = reader.bytes(detailLength) else { break }
            guard version == 1, summaryType == 2, fileType != 2, let fields = fields(summary) else { continue }
            if let session = session(fields, details: details, start: start, end: end) { sessions.append(session) }
        }
        return sessions
    }

    // container { item { 03 field, 04 data type, 05 value } ... }
    private static func fields(_ summary: [UInt8]) -> [Field: Double]? {
        guard let tlv = try? HuaweiTLV.parse(summary) else { return nil }
        var result: [Field: Double] = [:]
        for container in tlv.items where container.tag & 0x80 != 0 {
            guard let items = try? HuaweiTLV.parse(container.value) else { continue }
            for item in items.items where item.tag & 0x80 != 0 {
                guard let entry = try? HuaweiTLV.parse(item.value), let field = entry.int(0x03).flatMap(Field.init), let type = entry.int(0x04),
                      let raw = entry.value(0x05), let value = number(raw, type: type) else { continue }
                result[field] = value
            }
        }
        return result
    }

    // Types 1, 2, 4: whole number up to 4 bytes, where BF800000 (-1 as a float) means "none"; 3: 8 bytes; 6: double
    private static func number(_ raw: [UInt8], type: Int) -> Double? {
        guard !raw.isEmpty, raw.count <= 8 else { return nil }
        let bits = raw.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        switch type {
        case 1, 2, 4: return raw.count > 4 || raw == [0xBF, 0x80, 0x00, 0x00] ? nil : Double(bits)
        case 3: return Double(bits)
        case 6:
            guard raw.count == 8 else { return nil }
            let value = Double(bitPattern: bits)
            return value.isFinite ? value : nil
        default: return nil
        }
    }

    private static func session(_ fields: [Field: Double], details: [UInt8], start: Int, end: Int) -> SleepSession? {
        func value(_ field: Field, _ range: ClosedRange<Double>) -> Int? {
            fields[field].flatMap { range.contains($0) ? Int($0.rounded()) : nil }
        }
        let time = 1_000_000_000.0...4_294_967_295.0
        let fellAsleep = value(.fellAsleep, time)
        // Without validData the band fills the score with random numbers (correctSummary)
        let isValid = value(.validData, 0...Double(Int32.max)) != nil
        guard fellAsleep != nil || start > 0 else { return nil }

        let segments = night(segments(details), fellAsleep: fellAsleep, start: start)
        let first = segments.first?.start ?? start
        let last = segments.last?.end ?? end
        guard first > 0, last > first, last - first <= 48 * 3600 else { return nil }

        var session = SleepSession(source: .sequence, start: first, end: last, segments: segments)
        session.fellAsleep = fellAsleep
        session.wokeUp = value(.wokeUp, time)
        if isValid {
            session.score = value(.score, 1...100)
            session.efficiency = value(.efficiency, 1...100)
        }
        // A nap comes with 0 where a night has a reading
        session.hrv = value(.hrv, 1...200)
        if let low = value(.hrvBaselineLow, 1...200), let high = value(.hrvBaselineHigh, 1...200), low <= high {
            session.hrvBaseline = low...high
        }
        session.heartRate = value(.heartRate, 25...240)
        session.lowestHeartRate = value(.lowestHeartRate, 25...240)
        session.highestHeartRate = value(.highestHeartRate, 25...240)
        session.spo2 = value(.spo2, 50...100)
        session.lowestSpO2 = value(.lowestSpO2, 50...100)
        session.breathing = value(.breathing, 1...80)
        session.wakeCount = value(.wakeCount, 0...500)
        return session
    }

    // A Band 10 lists the stages from going to bed, with the time awake before falling asleep and after waking up. The
    // night is only what lies between: its first sleep begins at the time of falling asleep. Compared with Huawei Health.
    private static func night(_ all: [SleepSession.Segment], fellAsleep: Int?, start: Int) -> [SleepSession.Segment] {
        let first = all.firstIndex(where: \.stage.isAsleep), last = all.lastIndex(where: \.stage.isAsleep)
        let slept = first.flatMap { first in last.map { Array(all[first...$0]) } } ?? all
        // On the whole minute
        let shift = fellAsleep.map { $0 / 60 * 60 - (slept.first?.start ?? 0) } ?? start / 60 * 60
        return slept.map { SleepSession.Segment(stage: $0.stage, start: $0.start + shift, minutes: $0.minutes) }
    }

    // 8 bytes each: duration in seconds (little endian), stage, 3 unknown bytes. Counted from 0.
    private static func segments(_ details: [UInt8]) -> [SleepSession.Segment] {
        var segments: [SleepSession.Segment] = []
        var time = 0
        for i in stride(from: 0, to: details.count - details.count % 8, by: 8) {
            let seconds = Int(details[i]) | Int(details[i + 1]) << 8 | Int(details[i + 2]) << 16 | Int(details[i + 3]) << 24
            guard seconds > 0, seconds % 60 == 0, seconds / 60 <= 1440, details[i + 4] != 0 else { continue }
            // An unknown stage still takes its time, or everything after it would shift
            if let stage = SleepStage(rawValue: Int(details[i + 4])) {
                if let last = segments.last, last.stage == stage, last.end == time {
                    segments[segments.count - 1].minutes += seconds / 60
                } else {
                    segments.append(SleepSession.Segment(stage: stage, start: time, minutes: seconds / 60))
                }
            }
            time += seconds
        }
        return segments
    }
}

// Big-endian reads that fail instead of running past the end
struct ByteReader {
    private var rest: ArraySlice<UInt8>

    init(_ bytes: [UInt8]) { rest = bytes[...] }

    mutating func bytes(_ count: Int) -> [UInt8]? {
        guard count >= 0, rest.count >= count else { return nil }
        defer { rest = rest.dropFirst(count) }
        return Array(rest.prefix(count))
    }

    mutating func skip(_ count: Int) -> Bool { bytes(count) != nil }

    mutating func uint(_ size: Int) -> Int? { bytes(size).map { $0.reduce(0) { $0 << 8 | Int($1) } } }
}
