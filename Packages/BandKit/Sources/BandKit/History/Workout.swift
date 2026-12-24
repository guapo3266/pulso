import Foundation

struct Workout: Codable, Equatable, Identifiable {
    struct Point: Equatable {
        var time: Int           // Unix time
        var heartRate: Int?
        var speed: Int?         // decimetres per second
    }

    var start: Int              // Unix time
    var end: Int
    var kind: Int               // Huawei's number for the sport
    var seconds: Int            // without the pauses
    var calories: Int?
    var distance: Int?          // metres
    var steps: Int?
    var heartRate: ClosedRange<Int>?
    var averageHeartRate: Int?
    // Seconds that each kilometre took
    var kilometres: [Int] = []
    var points: [Point] = []
    // Some of it was refused, or not understood
    var isPartial: Bool?

    var id: Int { start }
    var date: Date { Date(timeIntervalSince1970: TimeInterval(start)) }
    var interval: DateInterval { DateInterval(start: date, end: Date(timeIntervalSince1970: TimeInterval(max(start, end)))) }

    // Seconds per kilometre
    var pace: Int? {
        guard let distance, distance >= 100, seconds > 0 else { return nil }
        return seconds * 1000 / distance
    }

    // The same one read again, or brought by a backup: whichever has more of it
    func isBetter(than other: Workout) -> Bool { size > other.size }
    private var size: (Int, Int, Int, Int) { (end, points.count, kilometres.count, isPartial == true ? 0 : 1) }

    mutating func measureHeartRate() {
        let values = points.compactMap(\.heartRate)
        averageHeartRate = values.average ?? averageHeartRate
        heartRate = values.span ?? heartRate
    }
}

// [time, heart rate, speed], cut after the last value
extension Workout.Point: Codable {
    init(from decoder: Decoder) throws {
        var values = try decoder.unkeyedContainer()
        func next() throws -> Int? { values.isAtEnd ? nil : try values.decodeIfPresent(Int.self) }
        self.init(time: try values.decode(Int.self))
        heartRate = try next()
        speed = try next()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(time)
        guard heartRate != nil || speed != nil else { return }
        if let heartRate { try container.encode(heartRate) } else { try container.encodeNil() }
        if let speed { try container.encode(speed) }
    }
}
