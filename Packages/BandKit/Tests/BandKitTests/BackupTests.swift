import XCTest
@testable import BandKit

final class BackupTests: XCTestCase {
    // Anything the history could hold, made up
    private func random(_ random: inout SeededRandom) -> Backup {
        func maybe(_ range: ClosedRange<Int>) -> Int? { Bool.random(using: &random) ? Int.random(in: range, using: &random) : nil }
        let noon = unix("2026-12-22T12:00:00Z")
        var backup = Backup()
        for i in 0..<Int.random(in: 0...300, using: &random) {
            backup.samples.append(MinuteSample(minute: noon / 60 + i * 7, steps: maybe(1...200), calories: maybe(1...20), distance: maybe(1...150),
                                               heartRate: maybe(40...200), spo2: maybe(80...100), restingHeartRate: maybe(45...80)))
        }
        for i in 0..<Int.random(in: 0...20, using: &random) {
            backup.stress.append(StressReading(start: noon + i * 1800, end: noon + i * 1800 + 60, score: Int.random(in: 1...99, using: &random)))
        }
        for i in 0..<Int.random(in: 0...4, using: &random) {
            let start = noon + i * 86400 + 43
            var night = SleepSession(source: Bool.random(using: &random) ? .sequence : .records, start: start, end: start + 30_000, segments: [])
            for stage in SleepStage.allCases { night.segments.append(.init(stage: stage, start: start + stage.rawValue * 600, minutes: stage.rawValue)) }
            night.fellAsleep = maybe(start...start + 100)
            night.wokeUp = maybe(start + 200...start + 300)
            night.score = maybe(0...100)
            night.efficiency = maybe(0...100)
            night.hrv = maybe(10...90)
            night.hrvBaseline = Bool.random(using: &random) ? 30...50 : nil
            night.heartRate = maybe(40...80)
            night.lowestHeartRate = maybe(40...50)
            night.highestHeartRate = maybe(80...90)
            night.spo2 = maybe(90...99)
            night.lowestSpO2 = maybe(80...90)
            night.breathing = maybe(10...20)
            night.wakeCount = maybe(0...9)
            backup.sleep.append(night)
        }
        for i in 0..<Int.random(in: 0...4, using: &random) {
            let start = noon + i * 90_000
            var workout = Workout(start: start, end: start + 3000, kind: Sport.all.keys.sorted()[i * 9], seconds: 2900, calories: maybe(1...900), distance: maybe(1...9000), steps: maybe(1...9000))
            workout.heartRate = Bool.random(using: &random) ? 80...170 : nil
            workout.averageHeartRate = maybe(90...160)
            workout.kilometres = (0..<Int.random(in: 0...3, using: &random)).map { 300 + $0 }
            workout.points = (0..<Int.random(in: 0...50, using: &random)).map { .init(time: start + $0 * 5, heartRate: maybe(60...190), speed: maybe(0...99)) }
            backup.workouts.append(workout)
        }
        backup.totals = ["2026-12-22": DayTotals(steps: 8000, calories: 300, distance: 5600), "2026-12-23": DayTotals(steps: 1)]
        return backup
    }

    func testWhatGoesOutComesBack() async throws {
        var seed = SeededRandom(41)
        for _ in 0..<40 {
            let backup = random(&seed)
            XCTAssertEqual(backup.sensible, backup)
            XCTAssertEqual(try Backup(file: backup.json), backup)
            XCTAssertEqual(try Backup(file: backup.tables), backup)
            // Into an empty history and out again, twice
            let folder = scratchFolder()
            let store = HistoryStore(folder: folder)
            try await store.restore(backup)
            let first = try await store.backup(), files = contents(folder)
            XCTAssertEqual(first, backup)
            try await store.restore(backup)
            XCTAssertEqual(contents(folder), files)
            let again = try await HistoryStore(folder: folder).backup()
            XCTAssertEqual(again, backup)
        }
    }

    func testWhatIsHereStays() async throws {
        let start = unix("2026-12-22T23:00:00Z")
        func night(_ source: SleepSession.Source, from: Int = 0, score: Int? = nil) -> SleepSession {
            var night = SleepSession(source: source, start: start + from, end: start + 28_800, segments: [.init(stage: .deep, start: start + from, minutes: 60)])
            night.score = score
            return night
        }
        let store = HistoryStore(folder: scratchFolder())
        try await store.add([MinuteSample(minute: start / 60, steps: 10)])
        try await store.add([StressReading(start: start, end: start + 60, score: 50)])
        try await store.add([night(.sequence, score: 80)])
        try await store.restore(Backup(samples: [MinuteSample(minute: start / 60, steps: 3, heartRate: 60), MinuteSample(minute: start / 60 + 1, steps: 4)],
                                       stress: [StressReading(start: start, end: start + 60, score: 10), StressReading(start: start + 600, end: start + 660, score: 20)],
                                       sleep: [night(.sequence, from: 300, score: 10), night(.records)]))
        let all = try await store.backup()
        XCTAssertEqual(all.samples, [MinuteSample(minute: start / 60, steps: 10, heartRate: 60), MinuteSample(minute: start / 60 + 1, steps: 4)])
        XCTAssertEqual(all.stress.map(\.score), [50, 20])
        XCTAssertEqual(all.sleep, [night(.sequence, score: 80)])

        // Only the old records of a night, and a backup with the whole of it
        let poor = HistoryStore(folder: scratchFolder())
        try await poor.add([night(.records)])
        try await poor.restore(Backup(sleep: [night(.sequence, from: 300, score: 70)]))
        let better = try await poor.backup()
        XCTAssertEqual(better.sleep.map(\.score), [70])
    }

    func testTablesThatWentThroughASpreadsheet() throws {
        let files: [(name: String, data: [UInt8])] = [
            ("Pulso/actividad.csv", Array("\u{FEFF}\"fecha\";\"pulso\";\"pasos\"\r\n2026-12-22T12:00:00Z;71;\r\n\r\n2026-12-22T12:01:00Z;;15\r\nayer;1;1\r\n".utf8)),
            ("__MACOSX/Pulso/actividad.csv", [0, 1]),
        ]
        let backup = try Backup(file: Data(ZipArchive.make(files)))
        let noon = unix("2026-12-22T12:00:00Z") / 60
        XCTAssertEqual(backup, Backup(samples: [MinuteSample(minute: noon, heartRate: 71), MinuteSample(minute: noon + 1, steps: 15)]))
    }

    // It must not pass for restored
    func testADamagedTable() throws {
        let noon = unix("2026-12-22T12:00:00Z")
        let backup = Backup(samples: (0..<200).map { MinuteSample(minute: noon / 60 + $0, steps: $0 * 7919 % 97 + 1) }, stress: [StressReading(start: noon, end: noon + 60, score: 9)])
        let whole = backup.tables
        // The first table is actividad.csv, right after its header
        var broken = whole
        broken[60] ^= 0x5A
        XCTAssertThrowsError(try Backup(file: broken)) { XCTAssertEqual($0 as? Backup.Problem, .notABackup) }
        // Dates as a spreadsheet likes them
        let zip = ZipArchive.make([("actividad.csv", Array("fecha,pasos\n22/12/26 12:00,15\n22/12/26 12:01,20\n".utf8))])
        XCTAssertThrowsError(try Backup(file: Data(zip))) { XCTAssertEqual($0 as? Backup.Problem, .notABackup) }
    }

    func testWhatIsNotABackup() {
        func problem(_ data: Data) -> Backup.Problem? {
            do { _ = try Backup(file: data) } catch { return error as? Backup.Problem }
            return nil
        }
        XCTAssertEqual(problem(Data()), .notABackup)
        XCTAssertEqual(problem(Data("{}".utf8)), .notABackup)
        XCTAssertEqual(problem(Data("[1]".utf8)), .notABackup)
        XCTAssertEqual(problem(Data(ZipArchive.make([("foto.jpg", [1])]))), .notABackup)
        XCTAssertEqual(problem(Data(#"{"pulso":1,"actividad":"no"}"#.utf8)), .notABackup)
        XCTAssertEqual(problem(Data(#"{"pulso":2}"#.utf8)), .fromANewerPulso)
        XCTAssertNil(problem(Data(#"{"pulso":1}"#.utf8)))
    }

    // Numbers no history can have must not stop the app, now or when the charts add them up
    func testAbsurdValues() async throws {
        let json = """
        {"pulso":1,"actividad":[[9223372036854775807,1],[29000000,9223372036854775807,null,-5,300],[-3,1]],
         "estres":[{"start":0,"end":9223372036854775807,"score":5},{"start":1766600000,"end":1766600060,"score":900}],
         "sueno":[{"source":1,"start":1766600000,"end":1766610000,"segments":[{"stage":1,"start":1766600000,"minutes":9223372036854775807}]}],
         "entrenamientos":[{"start":-9223372036854775808,"end":5,"kind":1,"seconds":1,"kilometres":[],"points":[]}],
         "totales":{"ayer":{"steps":1,"calories":1,"distance":1},"2026-12-22":{"steps":9223372036854775807,"calories":1,"distance":1}}}
        """
        let store = HistoryStore(folder: scratchFolder())
        try await store.restore(try Backup(file: Data(json.utf8)))
        let all = try await store.backup()
        XCTAssertEqual(all, Backup(samples: [MinuteSample(minute: 29_000_000)]))

        // A night that may be one, with figures that may not
        let night = #"{"pulso":1,"sueno":[{"source":1,"start":1766600000,"end":1766610000,"segments":[],"hrv":9223372036854775807,"hrvBaseline":[-10,50],"heartRate":-9223372036854775808,"spo2":101,"score":88,"fellAsleep":9223372036854775807}]}"#
        try await store.restore(try Backup(file: Data(night.utf8)))
        let sleep = try await store.backup().sleep
        var expected = SleepSession(source: .sequence, start: 1_766_600_000, end: 1_766_610_000, segments: [])
        expected.score = 88
        XCTAssertEqual(sleep, [expected])
        _ = await store.days(in: DateInterval(start: date("2020-01-01T00:00:00Z"), end: date("2027-01-01T00:00:00Z")))
    }

    func testOnlyTheHistoryIsInIt() throws {
        let object = try JSONSerialization.jsonObject(with: Backup().json) as? [String: Any]
        XCTAssertEqual(Set(try XCTUnwrap(object).keys), ["pulso", "actividad", "estres", "sueno", "entrenamientos", "totales"])
        XCTAssertEqual(try ZipArchive([UInt8](Backup().tables)).names,
                       ["actividad.csv", "entrenamientos.csv", "estres.csv", "fases.csv", "puntos.csv", "sueno.csv", "totales.csv"])
    }
}
