import Foundation

// How the history lies on disk: one JSON file per UTC day (dias/2026-12-23.json) with its minutes, stress readings and
// the sleep that ended that day. UTC, so a trip to another time zone never moves a record from one file to another;
// what a "day" is for the person is decided when reading. Workouts have a file each (entrenamientos/01766600000.json),
// named after when they began.
struct HistoryFiles {
    struct Day: Codable, Equatable {
        var samples: [MinuteSample] = []        // sorted, one per minute
        var stress: [StressReading] = []        // sorted by end, one per start
        var sleep: [SleepSession] = []          // sorted by start, without overlaps

        var isEmpty: Bool { samples.isEmpty && stress.isEmpty && sleep.isEmpty }
    }

    let folder: URL

    // MARK: - Days

    static func key(_ unixTime: Int) -> Int { unixTime.flooredDivision(by: 86400) }

    private func url(_ key: Int) -> URL {
        folder.appending(path: "dias").appending(path: Self.name(key) + ".json")
    }

    // 2026-12-23 for the number of days since 1970
    static func name(_ key: Int) -> String {
        Date(timeIntervalSince1970: TimeInterval(key) * 86400).formatted(.iso8601.year().month().day())
    }

    func day(_ key: Int) throws -> Day { try read(Day.self, url(key)) ?? Day() }

    func write(_ day: Day, _ key: Int) throws { try write(day, to: url(key)) }

    // The days there are, oldest first
    func dayKeys() throws -> [Int] {
        let folder = folder.appending(path: "dias")
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.count == 15 }
            .compactMap { Self.key(named: String($0.prefix(10))) }.sorted()
    }

    static func key(named name: String) -> Int? {
        (try? Date(name, strategy: .iso8601.year().month().day())).map { key(Int($0.timeIntervalSince1970)) }
    }

    // MARK: - Workouts

    private var workoutFolder: URL { folder.appending(path: "entrenamientos") }

    func workouts() throws -> [Int: Workout] {
        guard FileManager.default.fileExists(atPath: workoutFolder.path) else { return [:] }
        return try FileManager.default.contentsOfDirectory(atPath: workoutFolder.path).filter { $0.count == 16 && $0.hasSuffix(".json") }
            .compactMap { try read(Workout.self, workoutFolder.appending(path: $0)) }
            .reduce(into: [:]) { $0[$1.start] = $1 }
    }

    func write(_ workout: Workout) throws {
        try write(workout, to: workoutFolder.appending(path: String(format: "%011d.json", workout.start)))
    }

    // MARK: - Totals and marks

    // Today's totals as the band counts them, by local day ("2026-12-23")
    func totals() throws -> [String: DayTotals] { try read([String: DayTotals].self, folder.appending(path: "totales.json")) ?? [:] }

    func write(totals: [String: DayTotals]) throws { try write(totals, to: folder.appending(path: "totales.json")) }

    func marks() throws -> SyncMarks { try read(SyncMarks.self, folder.appending(path: "marcas.json")) ?? SyncMarks() }

    func write(_ marks: SyncMarks) throws { try write(marks, to: folder.appending(path: "marcas.json")) }

    // MARK: - Raw files from the band

    // Of each kind. A sleep file is about 2 KB.
    static let rawFilesKept = 200

    private var raw: URL { folder.appending(path: "crudos") }

    private func ending(_ name: String) -> String { "-\(name.replacingOccurrences(of: ".bin", with: "")).bin" }

    private func rawFiles(_ name: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: raw.path).filter { $0.hasSuffix(ending(name)) }.sorted()
    }

    func lastRaw(_ name: String) -> [UInt8]? {
        guard let last = try? rawFiles(name).last, let data = try? Data(contentsOf: raw.appending(path: last)) else { return nil }
        return [UInt8](data)
    }

    // Oldest first. One that cannot be opened yet is an error.
    func allRaw(_ name: String) throws -> [[UInt8]] {
        guard FileManager.default.fileExists(atPath: raw.path) else { return [] }
        return try rawFiles(name).map { [UInt8](try Data(contentsOf: raw.appending(path: $0))) }
    }

    func keepRaw(_ bytes: [UInt8], name: String, at date: Date) throws {
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        let stamp = String(format: "%011d", Int(date.timeIntervalSince1970))
        let kept = try rawFiles(name)
        let data = Data(bytes)
        // Readings overlap: often it is the same file again
        if let last = kept.last, (try? Data(contentsOf: raw.appending(path: last))) == data { return }
        try data.write(to: raw.appending(path: stamp + ending(name)), options: Self.options)
        for old in kept.dropLast(Self.rawFilesKept - 1) { try? FileManager.default.removeItem(at: raw.appending(path: old)) }
    }

    // MARK: - JSON

    // Readable while the phone is locked: iOS wakes the app for the band at any time
    private static let options: Data.WritingOptions = {
#if os(iOS)
        [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
#else
        [.atomic]
#endif
    }()

    // nil without a file. One that is there but cannot be opened (the phone was not unlocked yet) is an error, or it
    // would pass for an empty day and be overwritten; one that makes no sense is put aside.
    private func read<T: Decodable>(_ type: T.Type, _ url: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        if let value = try? JSONDecoder().decode(type, from: data) { return value }
        let aside = url.deletingPathExtension().appendingPathExtension("danado-\(Int(Date().timeIntervalSince1970)).json")
        try FileManager.default.moveItem(at: url, to: aside)
        return nil
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: Self.options)
    }
}

extension Int {
    func flooredDivision(by divisor: Int) -> Int {
        let (quotient, remainder) = quotientAndRemainder(dividingBy: divisor)
        return remainder < 0 ? quotient - 1 : quotient
    }
}

// [minute, steps, calories, distance, heart rate, SpO2, resting heart rate], cut after the last value. A full day of
// minutes is about 30 KB this way.
extension MinuteSample: Codable {
    init(from decoder: Decoder) throws {
        var values = try decoder.unkeyedContainer()
        func next() throws -> Int? { values.isAtEnd ? nil : try values.decodeIfPresent(Int.self) }
        self.init(minute: try values.decode(Int.self))
        steps = try next()
        calories = try next()
        distance = try next()
        heartRate = try next()
        spo2 = try next()
        restingHeartRate = try next()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(minute)
        var values = [steps, calories, distance, heartRate, spo2, restingHeartRate]
        while let last = values.last, last == nil { values.removeLast() }
        for value in values {
            if let value { try container.encode(value) } else { try container.encodeNil() }
        }
    }
}
