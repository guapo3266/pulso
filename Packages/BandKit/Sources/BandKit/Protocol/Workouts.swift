import Foundation

// Workouts recorded on the band (service 0x17). Ported from Gadgetbridge (AGPL-3.0): packets/Workout.java,
// HuaweiWorkoutSyncManager.java and HuaweiWorkoutGbParser.java
enum Workouts {
    static let serviceId: UInt8 = 0x17

    enum Command {
        static let list: UInt8 = 0x07, totals: UInt8 = 0x08, data: UInt8 = 0x0A, pace: UInt8 = 0x0C
    }

    // One in the band's list: its number, and in how many packets its data comes
    struct Entry: Equatable {
        var number: Int
        var dataCount: Int
        var paceCount: Int
    }

    static func listRequest(from start: Int, to end: Int) -> HuaweiTLV {
        HuaweiTLV().with(0x81, HuaweiTLV().with(0x03, .bigEndian(UInt32(clamping: start))).with(0x04, .bigEndian(UInt32(clamping: end))).serialize())
    }

    // nil when it is not all there: the answer is an error, or was cut
    static func list(_ tlv: HuaweiTLV) -> [Entry]? {
        guard let container = tlv.nested(0x81), let count = container.int(0x02) else { return nil }
        // A Band 10 with none still sends one entry, a blank one
        guard count > 0 else { return [] }
        let entries = container.all(0x85).compactMap { entry in
            entry.int(0x06).map { Entry(number: $0, dataCount: entry.int(0x07) ?? 0, paceCount: entry.int(0x08) ?? 0) }
        }
        return entries.count == count ? entries.sorted { $0.number < $1.number } : nil
    }

    static func request(_ number: Int, packet: (tag: UInt8, index: Int)? = nil) -> HuaweiTLV {
        var body = HuaweiTLV().with(0x02, .bigEndian(UInt16(truncatingIfNeeded: number)))
        if let packet { body = body.with(packet.tag, .bigEndian(UInt16(truncatingIfNeeded: packet.index))) }
        if packet?.tag == dataIndex { body = body.with(0x07) }
        return HuaweiTLV().with(0x81, body.serialize())
    }

    static let dataIndex: UInt8 = 0x03, paceIndex: UInt8 = 0x08

    static func totals(_ tlv: HuaweiTLV) -> Workout? {
        guard let box = tlv.nested(0x81), let start = box.int(0x04), let end = box.int(0x05), start > 0, end > start, end - start < 7 * 86400 else { return nil }
        func positive(_ tag: UInt8) -> Int? { box.int(tag).flatMap { $0 > 0 && $0 < 10_000_000 ? $0 : nil } }
        // Not longer than from beginning to end
        let seconds = [positive(0x12), positive(0x09)].compactMap { $0 }.first { $0 <= end - start + 60 } ?? end - start
        var workout = Workout(start: start, end: end, kind: box.int(0x14) ?? 255, seconds: seconds,
                              calories: positive(0x06), distance: positive(0x07), steps: positive(0x08))
        if let peaks = box.value(0x0C), peaks.count >= 2, peaks[0] >= 25, peaks[1] >= peaks[0], peaks[1] <= 240 {
            workout.heartRate = Int(peaks[0])...Int(peaks[1])
        }
        return workout
    }

    // 81 { 04 header, 05 records }. Every record has the values its bitmap names, in this order: heart rate (1 byte), speed (2),
    // and others that Pulso does not use. The header says how long one is, so none of the others has to be understood.
    static func points(_ tlv: HuaweiTLV) -> [Workout.Point]? {
        guard let box = tlv.nested(0x81), let header = box.value(0x04), header.count == 14, let data = box.value(0x05) else { return nil }
        func number(_ range: Range<Int>) -> Int { header[range].reduce(0) { $0 << 8 | Int($1) } }
        let start = number(4..<8), interval = number(8..<9), count = number(9..<11), length = number(11..<12), bitmap = number(12..<14)
        guard count * length == data.count, start > 0 else { return nil }
        let hasHeartRate = bitmap & 1 != 0, hasSpeed = bitmap & 2 != 0
        guard length >= (hasHeartRate ? 1 : 0) + (hasSpeed ? 2 : 0) else { return nil }
        return (0..<count).map { i in
            var point = Workout.Point(time: start + i * interval)
            var at = i * length
            if hasHeartRate {
                if (25...240).contains(data[at]) { point.heartRate = Int(data[at]) }
                at += 1
            }
            if hasSpeed {
                let speed = Int(data[at]) << 8 | Int(data[at + 1])
                if speed < 1000 { point.speed = speed }
            }
            return point
        }
    }

    // 81 { 83 { 04 kilometre, 05 kind (0 = kilometres, 1 = miles), 06 seconds, 09 part of it that was run, of 10000 } ... }
    static func kilometres(_ tlv: HuaweiTLV) -> [Int]? {
        guard let box = tlv.nested(0x81) else { return nil }
        return box.all(0x83).compactMap { block in
            // The last one is seldom whole
            guard block.int(0x05) == 0, let pace = block.int(0x06), (60..<7200).contains(pace), (block.int(0x09) ?? 10_000) >= 10_000 else { return nil }
            return pace
        }
    }
}

extension HuaweiSession {
    // What was recorded between two moments. `each` gets one as soon as it is complete; the ones already known are not read again.
    func workouts(from start: Date, to end: Date, isKnown: (Workout) async -> Bool, each: (Workout) async throws -> Void) async throws {
        // Enough of them to get from years to hours
        let entries = try await workoutList(from: Int(start.timeIntervalSince1970), to: Int(end.timeIntervalSince1970), halvings: 12)
        var refused = 0
        for entry in entries {
            guard let answer = try await workoutPacket(Workouts.Command.totals, Workouts.request(entry.number), number: entry.number),
                  var workout = Workouts.totals(answer) else {
                refused += 1
                continue
            }
            if await isKnown(workout) { continue }
            let before = refused
            for index in 0..<entry.dataCount {
                let packet = try await workoutPacket(Workouts.Command.data, Workouts.request(entry.number, packet: (Workouts.dataIndex, index)),
                                                     number: entry.number, packet: (Workouts.dataIndex, index))
                if let points = packet.flatMap(Workouts.points) { workout.points += points } else { refused += 1 }
            }
            for index in 0..<entry.paceCount {
                let packet = try await workoutPacket(Workouts.Command.pace, Workouts.request(entry.number, packet: (Workouts.paceIndex, index)),
                                                     number: entry.number, packet: (Workouts.paceIndex, index))
                if let kilometres = packet.flatMap(Workouts.kilometres) { workout.kilometres += kilometres } else { refused += 1 }
            }
            workout.points.sort { $0.time < $1.time }
            workout.measureHeartRate()
            if refused > before { workout.isPartial = true }
            try await each(workout)
        }
        log(.info, "Entrenamientos: \(entries.count)")
        if refused > 0 { log(.error, "Entrenamientos: \(refused) paquetes sin datos") }
    }

    // When they are too many for one answer the band refuses: then each half of the time by itself
    private func workoutList(from start: Int, to end: Int, halvings: Int) async throws -> [Workouts.Entry] {
        let response = try await request(Workouts.serviceId, Workouts.Command.list, Workouts.listRequest(from: start, to: end), label: "Entrenamientos")
        if let entries = response.tlv.flatMap(Workouts.list) { return entries }
        guard halvings > 0, end - start > 1 else {
            // Without a code, how many came of how many: the log has the lengths but not the values
            let list = response.tlv?.nested(0x81)
            let reason = response.resultCode.map { String(format: "0x%X", $0) } ?? "\(list?.all(0x85).count ?? 0) de \(list?.int(0x02) ?? 0)"
            throw HuaweiAuthError.watchError("Entrenamientos (\(reason))")
        }
        let half = start + (end - start) / 2
        let first = try await workoutList(from: start, to: half, halvings: halvings - 1)
        // One that goes on past the middle may be in both
        return first + (try await workoutList(from: half + 1, to: end, halvings: halvings - 1)).filter { !first.contains($0) }
    }

    // nil when the band refuses it, three times
    private func workoutPacket(_ command: UInt8, _ tlv: HuaweiTLV, number: Int, packet: (tag: UInt8, index: Int)? = nil) async throws -> HuaweiTLV? {
        for _ in 0..<3 {
            let response = try await request(Workouts.serviceId, command, tlv, label: "Entrenamiento", quiet: true) {
                // A late answer to an earlier question must not pass for this one
                guard let box = $0.tlv?.nested(0x81) else { return true }
                return box.int(0x02) == number && packet.map { box.int($0.tag) == $0.index } ?? true
            }
            if let tlv = response.tlv, tlv.value(0x81) != nil { return tlv }
        }
        return nil
    }
}
