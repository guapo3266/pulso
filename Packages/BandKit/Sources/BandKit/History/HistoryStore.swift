import Foundation

// The history on disk
actor HistoryStore {
    init(folder: URL) {}

    func add(_ samples: [MinuteSample]) throws {}
    func add(_ sessions: [SleepSession]) throws {}
    func add(_ readings: [StressReading]) throws {}
    func set(_ totals: DayTotals, at date: Date) throws {}
    func set(_ marks: SyncMarks) throws {}
    func marks() -> SyncMarks { SyncMarks() }
    func keepRaw(_ bytes: [UInt8], name: String, at date: Date) throws {}

    func samples(in interval: DateInterval) -> [MinuteSample] { [] }
    func sleep(in interval: DateInterval) -> [SleepSession] { [] }
    func stress(in interval: DateInterval) -> [StressReading] { [] }
    func days(in interval: DateInterval, calendar: Calendar = .current) -> [DaySummary] { [] }
}
