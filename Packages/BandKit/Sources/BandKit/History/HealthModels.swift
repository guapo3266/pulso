import Foundation

// What Pulso keeps. Times are Unix time, so nothing depends on the time zone it was recorded in.

struct DayTotals: Codable, Equatable {
    var steps = 0
    var calories = 0
    var distance = 0    // metres
}

// One minute on the wrist. nil = not measured.
struct MinuteSample: Equatable {
    var minute: Int     // Unix time / 60
    var steps: Int?
    var calories: Int?
    var distance: Int?  // metres
    var heartRate: Int?
    var spo2: Int?
    var restingHeartRate: Int?

    var date: Date { Date(timeIntervalSince1970: TimeInterval(minute) * 60) }

    // A later sync may bring a minute again, more complete or not
    mutating func merge(_ newer: MinuteSample) {
        steps = newer.steps ?? steps
        calories = newer.calories ?? calories
        distance = newer.distance ?? distance
        heartRate = newer.heartRate ?? heartRate
        spo2 = newer.spo2 ?? spo2
        restingHeartRate = newer.restingHeartRate ?? restingHeartRate
    }
}

enum SleepStage: Int, Codable, CaseIterable {
    case light = 1, rem = 2, deep = 3, awake = 4, nap = 5

    var isAsleep: Bool { self != .awake }
}

struct SleepSession: Codable, Equatable {
    enum Source: Int, Codable {
        case records    // the old 0x07 records: only light and deep
        case sequence   // sequence_data: every stage and the night's summary
    }

    struct Segment: Codable, Equatable {
        var stage: SleepStage
        var start: Int      // Unix time
        var minutes: Int

        var end: Int { start + minutes * 60 }
    }

    var source: Source
    var start: Int          // Unix time of falling asleep
    var end: Int
    var segments: [Segment]

    var fellAsleep: Int?
    var wokeUp: Int?
    var score: Int?             // 0...100
    var efficiency: Int?        // %
    var hrv: Int?               // ms
    var hrvBaseline: ClosedRange<Int>?
    var heartRate: Int?
    var lowestHeartRate: Int?
    var highestHeartRate: Int?
    var spo2: Int?
    var lowestSpO2: Int?
    var breathing: Int?         // breaths per minute
    var wakeCount: Int?

    var interval: DateInterval {
        DateInterval(start: Date(timeIntervalSince1970: TimeInterval(start)), end: Date(timeIntervalSince1970: TimeInterval(max(start, end))))
    }

    func minutes(_ stage: SleepStage) -> Int { segments.filter { $0.stage == stage }.reduce(0) { $0 + $1.minutes } }
    var asleepMinutes: Int { segments.filter(\.stage.isAsleep).reduce(0) { $0 + $1.minutes } }
    var isNap: Bool { !segments.isEmpty && segments.allSatisfy { $0.stage == .nap || $0.stage == .awake } }

    // Sleep records come loose; pieces less than 90 minutes apart belong to the same night
    static func sessions(from pieces: [Segment]) -> [SleepSession] {
        var sessions: [SleepSession] = []
        for piece in pieces.sorted(by: { $0.start < $1.start }) {
            if var last = sessions.last, piece.start - last.end < 90 * 60 {
                guard piece.end > last.end else { continue }
                if piece.start > last.end {
                    last.segments.append(Segment(stage: .awake, start: last.end, minutes: (piece.start - last.end) / 60))
                }
                // Only what the earlier pieces did not cover
                let start = max(piece.start, last.end)
                last.segments.append(Segment(stage: piece.stage, start: start, minutes: (piece.end - start) / 60))
                last.end = piece.end
                sessions[sessions.count - 1] = last
            } else {
                sessions.append(SleepSession(source: .records, start: piece.start, end: piece.end, segments: [piece]))
            }
        }
        return sessions
    }
}

struct StressReading: Codable, Equatable {
    var start: Int      // Unix time
    var end: Int
    var score: Int      // 1...100

    var date: Date { Date(timeIntervalSince1970: TimeInterval(end)) }
}

// One local day, for the cards and the week and month charts
struct DaySummary: Equatable, Identifiable {
    var day: Date       // when it starts
    var steps: Int?
    var distance: Int?  // metres
    var heartRate: ClosedRange<Int>?
    var averageHeartRate: Int?
    var restingHeartRate: Int?
    var spo2: ClosedRange<Int>?
    var averageSpO2: Int?
    var stress: ClosedRange<Int>?
    var averageStress: Int?
    // The longest sleep that ended this day, naps aside
    var night: SleepSession?

    var id: Date { day }
}

// Until when each kind of record was read. Kept with the history, so both go together.
struct SyncMarks: Codable, Equatable {
    var activity: Date?
    var sleep: Date?
    var stress: Date?
    var workouts: Date?
    // How the kept sleep files were last read (SleepSequence.reading)
    var sleepReading: Int?
}
