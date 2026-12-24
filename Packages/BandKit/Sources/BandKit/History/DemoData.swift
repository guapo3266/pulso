#if DEBUG
import Foundation

// Thirty made-up days, always the same ones, for the screenshots
enum DemoData {
    static func fill(_ folder: URL, now: Date = Date(), calendar: Calendar = .current) {
        var random = Repeatable()
        var days: [Int: HistoryFiles.Day] = [:]
        let today = calendar.startOfDay(for: now)
        for back in (0..<30).reversed() {
            guard let day = calendar.date(byAdding: .day, value: -back, to: today) else { continue }
            let start = Int(day.timeIntervalSince1970)
            let night = night(wakingUpOn: start, &random)
            days[HistoryFiles.key(night.end), default: .init()].sleep.append(night)

            let resting = Int.random(in: 52...58, using: &random)
            let weekend = calendar.isDateInWeekend(day)
            for minute in 0..<1440 where start + minute * 60 <= Int(now.timeIntervalSince1970) {
                let time = start + minute * 60
                let hour = Double(minute) / 60
                let asleep = time < night.end
                var sample = MinuteSample(minute: time / 60)
                // Two walks and an active afternoon, later on weekends
                let walks = weekend ? [11.5, 18.0] : [8.2, 14.0, 19.0]
                let effort = asleep ? 0 : walks.map { exp(-pow((hour - $0) / 0.35, 2)) }.max() ?? 0
                if !asleep {
                    let steps = Int(effort * Double.random(in: 60...115, using: &random)) + (Int.random(in: 0..<9, using: &random) == 0 ? Int.random(in: 5...40, using: &random) : 0)
                    if steps > 0 {
                        sample.steps = steps
                        sample.distance = steps * 7 / 10
                    }
                }
                if minute % 5 == 0 {
                    let base = asleep ? Double(resting) - 2 + 3 * sin(hour * 2) : Double(resting) + 14 + 6 * sin(hour)
                    sample.heartRate = Int(base + effort * 48 + Double.random(in: -3...3, using: &random))
                    sample.restingHeartRate = resting
                }
                if minute % 30 == 0 { sample.spo2 = Int.random(in: asleep ? 94...98 : 96...99, using: &random) }
                if sample != MinuteSample(minute: sample.minute) { days[HistoryFiles.key(time), default: .init()].samples.append(sample) }
                if minute % 30 == 0, !asleep {
                    let score = Int(28 + 22 * exp(-pow((hour - 12) / 3, 2)) + Double.random(in: -9...14, using: &random))
                    days[HistoryFiles.key(time), default: .init()].stress.append(StressReading(start: time - 60, end: time, score: score))
                }
            }
        }
        let files = HistoryFiles(folder: folder)
        for (key, day) in days { try? files.write(day, key) }
        for workout in workouts(now: now) { try? files.write(workout) }
    }

    // A run, a walk and so on, newest first
    static func workouts(now: Date = Date()) -> [Workout] {
        var random = Repeatable()
        let hour = Int(now.timeIntervalSince1970) / 3600 * 3600
        return [(3, 1, 32), (51, 2, 47), (98, 140, 41), (171, 1, 28), (430, 3, 63), (790, 21, 12)].map { hoursAgo, kind, minutes in
            let start = hour - hoursAgo * 3600 + 420, seconds = minutes * 60
            var workout = Workout(start: start, end: start + seconds + 40, kind: kind, seconds: seconds, calories: minutes * 9)
            let speed = [1: 27, 2: 14, 3: 55][kind] ?? 0
            if speed > 0 { workout.distance = seconds * speed / 10 }
            if kind != 3, kind != 140 { workout.steps = minutes * (kind == 2 ? 112 : 158) }
            if kind == 1 { workout.kilometres = (0..<(workout.distance ?? 0) / 1000).map { _ in Int.random(in: 345...395, using: &random) } }
            workout.points = stride(from: 0, to: seconds, by: 5).map { time in
                let warm = 1 - exp(-Double(time) / 260)
                let rate = 84 + (kind == 2 ? 28 : 68) * warm + 7 * sin(Double(time) / 170) + Double.random(in: -2...2, using: &random)
                return Workout.Point(time: start + time, heartRate: Int(rate), speed: speed > 0 ? speed : nil)
            }
            workout.measureHeartRate()
            return workout
        }
    }

    private static func night(wakingUpOn day: Int, _ random: inout Repeatable) -> SleepSession {
        let start = day - Int.random(in: 5...80, using: &random) * 60
        var segments: [SleepSession.Segment] = []
        var time = start
        func add(_ stage: SleepStage, _ minutes: ClosedRange<Int>) {
            let segment = SleepSession.Segment(stage: stage, start: time, minutes: Int.random(in: minutes, using: &random))
            segments.append(segment)
            time = segment.end
        }
        let cycles = Int.random(in: 4...5, using: &random)
        for cycle in 0..<cycles {
            add(.light, 14...34)
            // Deep sleep comes early in the night, REM late
            if cycle < 3 { add(.deep, (26 - cycle * 8)...(40 - cycle * 10)) }
            add(.light, 12...24)
            add(.rem, (6 + cycle * 4)...(12 + cycle * 7))
            if cycle % 2 == 1 { add(.awake, 2...7) }
        }
        add(.light, 8...20)
        var session = SleepSession(source: .sequence, start: start, end: time, segments: segments)
        session.fellAsleep = start
        session.wokeUp = time
        session.score = Int.random(in: 71...92, using: &random)
        session.efficiency = Int.random(in: 88...97, using: &random)
        session.hrv = Int.random(in: 38...58, using: &random)
        session.hrvBaseline = 36...56
        session.heartRate = Int.random(in: 54...59, using: &random)
        session.spo2 = Int.random(in: 95...97, using: &random)
        session.lowestSpO2 = Int.random(in: 90...93, using: &random)
        session.breathing = Int.random(in: 13...16, using: &random)
        session.wakeCount = segments.filter { $0.stage == .awake }.count
        return session
    }

    // SplitMix64 with a fixed seed
    private struct Repeatable: RandomNumberGenerator {
        private var state: UInt64 = 10

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
#endif
