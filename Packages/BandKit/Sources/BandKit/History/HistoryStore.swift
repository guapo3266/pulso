import Foundation

// The history: what the band measured, merged by minute, so reading the same records twice changes nothing.
actor HistoryStore {
    private let files: HistoryFiles
    private var cache: [Int: HistoryFiles.Day] = [:]
    private var workoutCache: [Int: Workout]?

    init(folder: URL) { files = HistoryFiles(folder: folder) }

    // MARK: - Writing

    func add(_ samples: [MinuteSample]) throws {
        let byDay = Dictionary(grouping: samples) { HistoryFiles.key($0.minute * 60) }
        for (key, new) in byDay {
            try update(key) { day in
                var minutes = Dictionary(day.samples.map { ($0.minute, $0) }) { $1 }
                for sample in new { minutes[sample.minute, default: sample].merge(sample) }
                day.samples = minutes.values.sorted { $0.minute < $1.minute }
            }
        }
    }

    func add(_ readings: [StressReading]) throws {
        for (key, new) in Dictionary(grouping: readings, by: { HistoryFiles.key($0.end) }) {
            try update(key) { day in
                var byStart = Dictionary(day.stress.map { ($0.start, $0) }) { $1 }
                for reading in new { byStart[reading.start] = reading }
                day.stress = byStart.values.sorted { ($0.end, $0.start) < ($1.end, $1.start) }
            }
        }
    }

    // A session replaces the ones it overlaps, except that the old records never replace a full night, nor a night they
    // only bring a part of: a reading may begin in the middle of one
    func add(_ sessions: [SleepSession]) throws {
        for session in sessions where session.end > session.start {
            let overlapping = try overlapping(session)
            guard session.source == .sequence || !overlapping.contains(where: {
                $0.source == .sequence || ($0.start <= session.start && session.end <= $0.end)
            }) else { continue }
            let home = HistoryFiles.key(session.end)
            for key in Self.nearby(session) {
                try update(key) { day in
                    day.sleep.removeAll { overlapping.contains($0) }
                    if key == home { day.sleep = (day.sleep + [session]).sorted { $0.start < $1.start } }
                }
            }
        }
    }

    // The files where sleep that overlaps this one may be
    private static func nearby(_ session: SleepSession) -> ClosedRange<Int> {
        (HistoryFiles.key(session.start) - 1)...(HistoryFiles.key(session.end) + 2)
    }

    private func overlapping(_ session: SleepSession) throws -> [SleepSession] {
        try Self.nearby(session).flatMap { try day($0).sleep }.filter { $0.start < session.end && session.start < $0.end }
    }

    func add(_ workouts: [Workout]) throws {
        var all = try allWorkouts()
        for workout in workouts where all[workout.start].map(workout.isBetter) ?? true {
            try files.write(workout)
            all[workout.start] = workout
            workoutCache = all
        }
    }

    // The band counts the day itself; at any moment that is at least as complete as its minutes
    func set(_ totals: DayTotals, at date: Date) throws {
        var all = try files.totals()
        all[Self.dayName(date, .current)] = totals
        try files.write(totals: all)
    }

    func marks() -> SyncMarks { (try? files.marks()) ?? SyncMarks() }
    func set(_ marks: SyncMarks) throws { try files.write(marks) }

    func keepRaw(_ bytes: [UInt8], name: String, at date: Date) throws { try files.keepRaw(bytes, name: name, at: date) }

    func lastRaw(_ name: String) -> [UInt8]? { files.lastRaw(name) }

    // The nights again, from the files of the band that are kept, once after a change in how they are read. True when it
    // was done.
    func rereadSleep() throws -> Bool {
        var marks = try files.marks()
        guard marks.sleepReading != SleepSequence.reading else { return false }
        for file in try files.allRaw(FileDownload.Kind.sleep.name) { try add(SleepSequence.parse(file)) }
        marks.sleepReading = SleepSequence.reading
        try files.write(marks)
        return true
    }

    // MARK: - Backups

    func backup() throws -> Backup {
        var backup = Backup(workouts: try allWorkouts().values.sorted { $0.start < $1.start }, totals: try files.totals())
        for key in try files.dayKeys() {
            // Not through the cache: this is all there is
            let day = try cache[key] ?? files.day(key)
            backup.samples += day.samples
            backup.stress += day.stress
            backup.sleep += day.sleep
        }
        return backup
    }

    // What the backup has and the history does not. What is in both stays as it is here, so nothing is ever there twice.
    func restore(_ backup: Backup) throws {
        let backup = backup.sensible
        for (key, old) in Dictionary(grouping: backup.samples, by: { HistoryFiles.key($0.minute * 60) }) {
            try update(key) { day in
                var minutes = Dictionary(old.map { ($0.minute, $0) }) { $1 }
                for sample in day.samples { minutes[sample.minute, default: sample].merge(sample) }
                day.samples = minutes.values.sorted { $0.minute < $1.minute }
            }
        }
        for (key, old) in Dictionary(grouping: backup.stress, by: { HistoryFiles.key($0.end) }) {
            try update(key) { day in
                let known = Set(day.stress.map(\.start))
                var new = Dictionary(old.map { ($0.start, $0) }) { $1 }
                new = new.filter { !known.contains($0.key) }
                day.stress = (day.stress + new.values).sorted { ($0.end, $0.start) < ($1.end, $1.start) }
            }
        }
        for session in backup.sleep {
            let there = try overlapping(session)
            // A full night is better than the old records of it
            if there.allSatisfy({ session.source == .sequence && $0.source == .records }) { try add([session]) }
        }
        try add(backup.workouts)
        let totals = try files.totals()
        let all = totals.merging(backup.totals) { $0.steps >= $1.steps ? $0 : $1 }
        if all != totals { try files.write(totals: all) }
    }

    // MARK: - Reading

    func samples(in interval: DateInterval) -> [MinuteSample] {
        let range = Self.seconds(interval)
        return Self.keys(range).flatMap { readable($0).samples }.filter { range.contains($0.minute * 60) }
    }

    func stress(in interval: DateInterval) -> [StressReading] {
        let range = Self.seconds(interval)
        return Self.keys(range).flatMap { readable($0).stress }.filter { range.contains($0.end) }
    }

    // The sleep that ended in the interval: a night belongs to the day one wakes up
    func sleep(in interval: DateInterval) -> [SleepSession] {
        let range = Self.seconds(interval)
        return Self.keys(range).flatMap { readable($0).sleep }.filter { range.contains($0.end) }
    }

    // Newest first
    func workouts() -> [Workout] { ((try? allWorkouts()) ?? [:]).values.sorted { $0.start > $1.start } }

    func has(_ workout: Workout, at now: Date) -> Bool {
        guard let known = (try? allWorkouts())?[workout.start] else { return false }
        return known.end == workout.end && Self.isSettled(known, now)
    }

    // Where to go on reading them: a day before the end of the last one, however long ago that was. With none, from June 2022,
    // like Gadgetbridge: before any of these bands.
    func workoutsStart(at now: Date) -> Date {
        let ends = ((try? allWorkouts()) ?? [:]).values.filter { Self.isSettled($0, now) }.map { TimeInterval($0.end) }
        return Date(timeIntervalSince1970: ends.filter { $0 <= now.timeIntervalSince1970 }.max().map { $0 - 86400 } ?? 1_654_819_200)
    }

    // One that came incomplete is asked for again for a week
    private static func isSettled(_ workout: Workout, _ now: Date) -> Bool { workout.isPartial != true || workout.interval.end < now.addingTimeInterval(-7 * 86400) }

    private func allWorkouts() throws -> [Int: Workout] {
        if let workoutCache { return workoutCache }
        let all = try files.workouts()
        workoutCache = all
        return all
    }

    // One summary per local day that has anything, oldest first
    func days(in interval: DateInterval, calendar: Calendar = .current) -> [DaySummary] {
        let totals = (try? files.totals()) ?? [:]
        var result: [DaySummary] = []
        var start = calendar.startOfDay(for: interval.start)
        // startOfDay again: where the clocks change at midnight a day begins at 1:00, and the ones after it must not
        while start < interval.end, let next = calendar.date(byAdding: .day, value: 1, to: start).map({ calendar.startOfDay(for: $0) }) {
            let day = DateInterval(start: start, end: next)
            let summary = DaySummary(day: start, samples: samples(in: day), stress: stress(in: day), sleep: sleep(in: day),
                                     totals: totals[Self.dayName(start, calendar)])
            if let summary { result.append(summary) }
            start = next
        }
        return result
    }

    // The day the history begins, so going back ends there
    func firstDay() -> Date? { dayNames.min().flatMap(Self.date) }

    // The local day of the last thing in it. The files are days in UTC.
    func lastDay(calendar: Calendar = .current) -> Date? {
        dayNames.max().flatMap(Self.date).map { calendar.startOfDay(for: $0.addingTimeInterval(86399)) }
    }

    private var dayNames: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: files.folder.appending(path: "dias").path)) ?? []
    }

    private static func date(_ name: String) -> Date? { try? Date(String(name.prefix(10)), strategy: .iso8601.year().month().day()) }

    // MARK: - Files

    private func day(_ key: Int) throws -> HistoryFiles.Day {
        if let day = cache[key] { return day }
        let day = try files.day(key)
        cache[key] = day
        return day
    }

    private func readable(_ key: Int) -> HistoryFiles.Day { (try? day(key)) ?? HistoryFiles.Day() }

    private func update(_ key: Int, _ change: (inout HistoryFiles.Day) -> Void) throws {
        let old = try day(key)
        var new = old
        change(&new)
        guard new != old else { return }
        try files.write(new, key)
        cache[key] = new
    }

    private static func seconds(_ interval: DateInterval) -> Range<Int> {
        let start = Int(interval.start.timeIntervalSince1970.rounded(.up))
        return start..<max(start, Int(interval.end.timeIntervalSince1970.rounded(.up)))
    }

    private static func keys(_ range: Range<Int>) -> ClosedRange<Int> {
        HistoryFiles.key(range.lowerBound)...HistoryFiles.key(range.upperBound)
    }

    static func dayName(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

extension DaySummary {
    // nil when there is nothing to tell about the day
    init?(day: Date, samples: [MinuteSample], stress readings: [StressReading], sleep: [SleepSession], totals: DayTotals?) {
        self.init(day: day)
        func positive(_ value: Int) -> Int? { value > 0 ? value : nil }
        steps = positive(max(samples.reduce(0) { $0 + ($1.steps ?? 0) }, totals?.steps ?? 0))
        distance = positive(max(samples.reduce(0) { $0 + ($1.distance ?? 0) }, totals?.distance ?? 0))
        let heart = samples.compactMap(\.heartRate)
        heartRate = heart.span
        averageHeartRate = heart.average
        restingHeartRate = samples.last { $0.restingHeartRate != nil }?.restingHeartRate
        let oxygen = samples.compactMap(\.spo2)
        spo2 = oxygen.span
        averageSpO2 = oxygen.average
        let scores = readings.map(\.score)
        stress = scores.span
        averageStress = scores.average
        night = sleep.filter { !$0.isNap }.max { $0.asleepMinutes < $1.asleepMinutes }
        if self == DaySummary(day: day) { return nil }
    }
}

extension [Int] {
    var average: Int? { isEmpty ? nil : Int((Double(reduce(0, +)) / Double(count)).rounded()) }
    var span: ClosedRange<Int>? { self.min().flatMap { low in self.max().map { low...$0 } } }
}
