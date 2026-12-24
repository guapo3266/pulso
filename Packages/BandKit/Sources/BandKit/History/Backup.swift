import Foundation

// The whole history in one file: JSON, or a zip of CSV tables for a spreadsheet. Both can be read back. It has nothing of the
// pairing, the account or the place.
struct Backup: Equatable {
    var samples: [MinuteSample] = []
    var stress: [StressReading] = []
    var sleep: [SleepSession] = []
    var workouts: [Workout] = []
    var totals: [String: DayTotals] = [:]

    var isEmpty: Bool { samples.isEmpty && stress.isEmpty && sleep.isEmpty && workouts.isEmpty && totals.isEmpty }

    enum Problem: Error, Equatable {
        case notABackup, fromANewerPulso
    }

    // Either kind, by what it is and not by its name
    init(file: Data) throws {
        if file.starts(with: [0x50, 0x4B]) {
            guard let zip = try? ZipArchive([UInt8](file)) else { throw Problem.notABackup }
            try self.init(tables: zip)
            return
        }
        guard let version = try? JSONDecoder().decode(Version.self, from: file) else { throw Problem.notABackup }
        guard version.pulso <= Self.version else { throw Problem.fromANewerPulso }
        guard let backup = try? JSONDecoder().decode(Backup.self, from: file) else { throw Problem.notABackup }
        self = backup
    }

    init(samples: [MinuteSample] = [], stress: [StressReading] = [], sleep: [SleepSession] = [], workouts: [Workout] = [], totals: [String: DayTotals] = [:]) {
        self.samples = samples
        self.stress = stress
        self.sleep = sleep
        self.workouts = workouts
        self.totals = totals
    }

    private struct Version: Decodable { let pulso: Int }
    fileprivate static let version = 1

    var json: Data {
        get throws { try JSONEncoder().encode(self) }
    }

    // Without what cannot be: a file from outside may say anything, and years or sums out of range would stop the app
    var sensible: Backup {
        func value(_ value: Int?, _ range: ClosedRange<Int> = 0...1_000_000) -> Int? { value.flatMap { range.contains($0) ? $0 : nil } }
        func heart(_ rate: Int?) -> Int? { value(rate, 1...255) }
        func isTime(_ time: Int) -> Bool { Self.times.contains(time) }
        func isPeriod(_ start: Int, _ end: Int) -> Bool { isTime(start) && isTime(end) && end > start && end - start < 7 * 86400 }

        var result = Backup()
        result.samples = samples.filter { (Self.times.lowerBound / 60...Self.times.upperBound / 60).contains($0.minute) }.map {
            MinuteSample(minute: $0.minute, steps: value($0.steps), calories: value($0.calories), distance: value($0.distance),
                         heartRate: heart($0.heartRate), spo2: value($0.spo2, 1...100), restingHeartRate: heart($0.restingHeartRate))
        }
        result.stress = stress.filter { isTime($0.start) && isTime($0.end) && $0.end >= $0.start && (0...100).contains($0.score) }
        func range(_ range: ClosedRange<Int>?, in limits: ClosedRange<Int>) -> ClosedRange<Int>? {
            range.flatMap { limits.contains($0.lowerBound) && limits.contains($0.upperBound) ? $0 : nil }
        }
        result.sleep = sleep.filter { night in
            isPeriod(night.start, night.end) && night.segments.allSatisfy { isTime($0.start) && (0...2880).contains($0.minutes) }
        }.map {
            var night = $0
            night.fellAsleep = night.fellAsleep.flatMap { isTime($0) ? $0 : nil }
            night.wokeUp = night.wokeUp.flatMap { isTime($0) ? $0 : nil }
            night.score = value(night.score, 0...100)
            night.efficiency = value(night.efficiency, 0...100)
            night.hrv = value(night.hrv, 0...1000)
            night.hrvBaseline = range(night.hrvBaseline, in: 0...1000)
            night.heartRate = heart(night.heartRate)
            night.lowestHeartRate = heart(night.lowestHeartRate)
            night.highestHeartRate = heart(night.highestHeartRate)
            night.spo2 = value(night.spo2, 0...100)
            night.lowestSpO2 = value(night.lowestSpO2, 0...100)
            night.breathing = value(night.breathing, 0...1000)
            night.wakeCount = value(night.wakeCount, 0...1000)
            return night
        }
        result.workouts = workouts.filter { workout in
            isPeriod(workout.start, workout.end) && (0...7 * 86400).contains(workout.seconds) && workout.points.allSatisfy { isTime($0.time) }
        }.map {
            var workout = $0
            workout.calories = value(workout.calories)
            workout.distance = value(workout.distance)
            workout.steps = value(workout.steps)
            workout.averageHeartRate = heart(workout.averageHeartRate)
            workout.heartRate = range(workout.heartRate, in: 1...255)
            workout.kilometres = workout.kilometres.filter { (1...7200).contains($0) }
            workout.points = workout.points.map { Workout.Point(time: $0.time, heartRate: heart($0.heartRate), speed: value($0.speed)) }
            return workout
        }
        result.totals = totals.filter { day, totals in
            HistoryFiles.key(named: day) != nil && [totals.steps, totals.calories, totals.distance].allSatisfy { value($0) != nil }
        }
        return result
    }

    // From 2010 to 2100
    private static let times = 1_262_304_000...4_102_444_800
}

extension Backup: Codable {
    private enum Key: String, CodingKey {
        case version = "pulso", samples = "actividad", stress = "estres", sleep = "sueno", workouts = "entrenamientos", totals = "totales"
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Key.self)
        samples = try box.decodeIfPresent([MinuteSample].self, forKey: .samples) ?? []
        stress = try box.decodeIfPresent([StressReading].self, forKey: .stress) ?? []
        sleep = try box.decodeIfPresent([SleepSession].self, forKey: .sleep) ?? []
        workouts = try box.decodeIfPresent([Workout].self, forKey: .workouts) ?? []
        totals = try box.decodeIfPresent([String: DayTotals].self, forKey: .totals) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: Key.self)
        try box.encode(Self.version, forKey: .version)
        try box.encode(samples, forKey: .samples)
        try box.encode(stress, forKey: .stress)
        try box.encode(sleep, forKey: .sleep)
        try box.encode(workouts, forKey: .workouts)
        try box.encode(totals, forKey: .totals)
    }
}

// MARK: - Tables

extension Backup {
    private enum Name {
        static let samples = "actividad.csv", stress = "estres.csv", nights = "sueno.csv", stages = "fases.csv"
        static let workouts = "entrenamientos.csv", points = "puntos.csv", totals = "totales.csv"
        static let all = [samples, stress, nights, stages, workouts, points, totals]
    }

    var tables: Data {
        var stamp = Stamp()
        var samples = Table(["fecha", "pasos", "kcal", "metros", "pulso", "oxigeno", "reposo"])
        for sample in self.samples {
            samples.add([stamp.text(sample.minute * 60)], [sample.steps, sample.calories, sample.distance, sample.heartRate, sample.spo2, sample.restingHeartRate])
        }
        var stress = Table(["inicio", "fin", "estres"])
        for reading in self.stress { stress.add([stamp.text(reading.start), stamp.text(reading.end)], [reading.score]) }

        var nights = Table(["inicio", "fin", "completo", "dormido", "despierto", "puntuacion", "eficiencia", "hrv", "hrv_min", "hrv_max", "pulso", "pulso_min",
                            "pulso_max", "oxigeno", "oxigeno_min", "respiracion", "despertares"])
        var stages = Table(["sueno", "inicio", "minutos", "fase"])
        for night in sleep {
            nights.add([stamp.text(night.start), stamp.text(night.end), night.source == .sequence ? "1" : "0",
                        night.fellAsleep.map { stamp.text($0) } ?? "", night.wokeUp.map { stamp.text($0) } ?? ""],
                       [night.score, night.efficiency, night.hrv, night.hrvBaseline?.lowerBound, night.hrvBaseline?.upperBound, night.heartRate,
                        night.lowestHeartRate, night.highestHeartRate, night.spo2, night.lowestSpO2, night.breathing, night.wakeCount])
            for segment in night.segments {
                stages.add([stamp.text(night.start), stamp.text(segment.start), "\(segment.minutes)", segment.stage.word], [])
            }
        }

        var workouts = Table(["inicio", "fin", "deporte", "tipo", "segundos", "kcal", "metros", "pasos", "pulso", "pulso_min", "pulso_max", "kilometros"])
        var points = Table(["entrenamiento", "fecha", "pulso", "velocidad"])
        for workout in self.workouts {
            var row: [String] = [stamp.text(workout.start), stamp.text(workout.end), workout.sport.name]
            row += [workout.kind, workout.seconds, workout.calories, workout.distance, workout.steps, workout.averageHeartRate, workout.heartRate?.lowerBound,
                    workout.heartRate?.upperBound].map { (value: Int?) in value.map { "\($0)" } ?? "" }
            workouts.add(row + [workout.kilometres.map { "\($0)" }.joined(separator: " ")], [])
            for point in workout.points {
                // Metres per second
                let speed = point.speed.map { "\($0 / 10).\($0 % 10)" } ?? ""
                points.add([stamp.text(workout.start), stamp.text(point.time), point.heartRate.map { "\($0)" } ?? "", speed], [])
            }
        }

        var totals = Table(["dia", "pasos", "kcal", "metros"])
        for (day, total) in self.totals.sorted(by: { $0.key < $1.key }) { totals.add([day], [total.steps, total.calories, total.distance]) }

        return Data(ZipArchive.make(zip(Name.all, [samples, stress, nights, stages, workouts, points, totals]).map { (name: $0, data: $1.bytes) }))
    }

    init(tables zip: ZipArchive) throws {
        // A spreadsheet or a compressor may have put them in a folder
        func rows(_ name: String) throws -> [Table.Row] {
            guard let path = zip.names.first(where: { $0 == name || $0.hasSuffix("/" + name) && !$0.hasPrefix("__MACOSX") }) else { return [] }
            guard let data = zip.file(path) else { throw Problem.notABackup }
            return Table.rows(data)
        }
        // A row may be odd. A whole table of them is a damaged one, or one whose dates a spreadsheet wrote its own way: better
        // to say so than to pass for restored.
        func read<T>(_ name: String, _ row: (Table.Row) -> T?) throws -> [T] {
            let all = try rows(name)
            let result = all.compactMap(row)
            if result.isEmpty, !all.isEmpty { throw Problem.notABackup }
            return result
        }
        guard zip.names.contains(where: { path in Name.all.contains { path == $0 || path.hasSuffix("/" + $0) } }) else { throw Problem.notABackup }
        self.init()
        var stamp = Stamp()

        samples = try read(Name.samples) { row in
            stamp.time(row["fecha"]).map {
                MinuteSample(minute: $0.flooredDivision(by: 60), steps: row.int("pasos"), calories: row.int("kcal"), distance: row.int("metros"),
                             heartRate: row.int("pulso"), spo2: row.int("oxigeno"), restingHeartRate: row.int("reposo"))
            }
        }
        stress = try read(Name.stress) { row in
            guard let start = stamp.time(row["inicio"]), let end = stamp.time(row["fin"]), let score = row.int("estres") else { return nil }
            return StressReading(start: start, end: end, score: score)
        }

        var stages: [Int: [SleepSession.Segment]] = [:]
        let segments: [(night: Int, segment: SleepSession.Segment)] = try read(Name.stages) { row in
            guard let night = stamp.time(row["sueno"]), let start = stamp.time(row["inicio"]), let minutes = row.int("minutos"),
                  let stage = SleepStage.allCases.first(where: { $0.word == row["fase"] }) else { return nil }
            return (night, .init(stage: stage, start: start, minutes: minutes))
        }
        for item in segments { stages[item.night, default: []].append(item.segment) }
        sleep = try read(Name.nights) { row in
            guard let start = stamp.time(row["inicio"]), let end = stamp.time(row["fin"]) else { return nil }
            var night = SleepSession(source: row["completo"] == "0" ? .records : .sequence, start: start, end: end, segments: stages[start] ?? [])
            night.fellAsleep = stamp.time(row["dormido"])
            night.wokeUp = stamp.time(row["despierto"])
            night.score = row.int("puntuacion")
            night.efficiency = row.int("eficiencia")
            night.hrv = row.int("hrv")
            night.hrvBaseline = row.range("hrv_min", "hrv_max")
            night.heartRate = row.int("pulso")
            night.lowestHeartRate = row.int("pulso_min")
            night.highestHeartRate = row.int("pulso_max")
            night.spo2 = row.int("oxigeno")
            night.lowestSpO2 = row.int("oxigeno_min")
            night.breathing = row.int("respiracion")
            night.wakeCount = row.int("despertares")
            return night
        }

        var points: [Int: [Workout.Point]] = [:]
        let beats: [(workout: Int, point: Workout.Point)] = try read(Name.points) { row in
            guard let workout = stamp.time(row["entrenamiento"]), let time = stamp.time(row["fecha"]) else { return nil }
            let speed = Double(row["velocidad"].replacingOccurrences(of: ",", with: ".")).flatMap { (0...1000).contains($0) ? Int(($0 * 10).rounded()) : nil }
            return (workout, .init(time: time, heartRate: row.int("pulso"), speed: speed))
        }
        for item in beats { points[item.workout, default: []].append(item.point) }
        workouts = try read(Name.workouts) { row in
            guard let start = stamp.time(row["inicio"]), let end = stamp.time(row["fin"]) else { return nil }
            return Workout(start: start, end: end, kind: row.int("tipo") ?? 255, seconds: row.int("segundos") ?? max(0, end - start), calories: row.int("kcal"),
                           distance: row.int("metros"), steps: row.int("pasos"), heartRate: row.range("pulso_min", "pulso_max"),
                           averageHeartRate: row.int("pulso"), kilometres: row["kilometros"].split(separator: " ").compactMap { Int($0) }, points: points[start] ?? [])
        }

        for row in try rows(Name.totals) where !row["dia"].isEmpty {
            totals[row["dia"]] = DayTotals(steps: row.int("pasos") ?? 0, calories: row.int("kcal") ?? 0, distance: row.int("metros") ?? 0)
        }
    }
}

private extension SleepStage {
    var word: String {
        switch self {
        case .light: "ligero"
        case .rem: "rem"
        case .deep: "profundo"
        case .awake: "despierto"
        case .nap: "siesta"
        }
    }
}

// Comma-separated values
private struct Table {
    private(set) var bytes: [UInt8]

    init(_ columns: [String]) { bytes = Array((columns.joined(separator: ",") + "\n").utf8) }

    mutating func add(_ texts: [String], _ numbers: [Int?]) {
        for (i, text) in texts.enumerated() {
            if i > 0 { bytes.append(UInt8(ascii: ",")) }
            bytes += Array(text.utf8)
        }
        for number in numbers {
            bytes.append(UInt8(ascii: ","))
            if let number { bytes += Array(String(number).utf8) }
        }
        bytes.append(UInt8(ascii: "\n"))
    }

    struct Row {
        fileprivate let columns: [String: Int]
        fileprivate let values: [Substring]

        subscript(_ name: String) -> String {
            guard let i = columns[name], i < values.count else { return "" }
            return values[i].trimmingCharacters(in: CharacterSet(charactersIn: " \""))
        }

        func int(_ name: String) -> Int? { Int(self[name]) }

        func range(_ low: String, _ high: String) -> ClosedRange<Int>? {
            guard let low = int(low), let high = int(high), low <= high else { return nil }
            return low...high
        }
    }

    // None of the values has a comma, a semicolon or a line break in it. A spreadsheet may have changed the commas into semicolons.
    static func rows(_ data: [UInt8]) -> [Row] {
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard let first = lines.first else { return [] }
        let separator: Character = first.contains(";") ? ";" : ","
        let names = first.split(separator: separator, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"\u{FEFF}")) }
        let columns = Dictionary(names.enumerated().map { ($1, $0) }) { first, _ in first }
        return lines.dropFirst().map { Row(columns: columns, values: $0.split(separator: separator, omittingEmptySubsequences: false)) }
    }
}

// 2026-12-23T07:05:00Z. Remembers the last day: the tables are in order, and there is one for every minute of the year.
private struct Stamp {
    private var written: (key: Int, name: String)?
    private var read: (name: Substring, key: Int)?

    mutating func text(_ time: Int) -> String {
        let key = HistoryFiles.key(time), rest = time - key * 86400
        if written?.key != key { written = (key, HistoryFiles.name(key)) }
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return "\(written?.name ?? "")T\(two(rest / 3600)):\(two(rest / 60 % 60)):\(two(rest % 60))Z"
    }

    mutating func time(_ text: String) -> Int? {
        guard text.utf8.count == 20, text.last == "Z" else { return nil }
        let day = text.prefix(10)
        if read?.name != day {
            guard let key = HistoryFiles.key(named: String(day)) else { return nil }
            read = (day, key)
        }
        let clock = text.dropFirst(11).dropLast().split(separator: ":").compactMap { Int($0) }
        guard let key = read?.key, clock.count == 3, (0..<24).contains(clock[0]), (0..<60).contains(clock[1]), (0..<60).contains(clock[2]) else { return nil }
        return key * 86400 + clock[0] * 3600 + clock[1] * 60 + clock[2]
    }
}
