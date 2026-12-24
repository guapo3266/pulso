import XCTest
@testable import BandKit

final class HistoryStoreTests: XCTestCase {
    private let folderOfDays = "dias/"

    private func minute(_ text: String) -> Int { unix(text) / 60 }

    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func night(_ source: SleepSession.Source, _ start: String, _ end: String, stage: SleepStage = .light) -> SleepSession {
        let from = unix(start), to = unix(end)
        return SleepSession(source: source, start: from, end: to, segments: [.init(stage: stage, start: from, minutes: (to - from) / 60)])
    }

    private let ever = DateInterval(start: date("2026-01-01T00:00:00Z"), end: date("2027-12-31T00:00:00Z"))

    // Two days with a bit of everything
    private func fill(_ store: HistoryStore) async throws {
        let start = minute("2026-12-22T20:00:00Z")
        try await store.add((0..<600).map { MinuteSample(minute: start + $0, steps: $0 % 3 == 0 ? 20 : nil, distance: 14, heartRate: 60 + $0 % 30) })
        try await store.add([StressReading(start: start * 60, end: start * 60 + 60, score: 30),
                             StressReading(start: start * 60 + 18000, end: start * 60 + 18060, score: 70)])
        try await store.add([night(.sequence, "2026-12-22T23:10:00Z", "2026-12-23T06:50:00Z"), night(.sequence, "2026-12-23T15:00:00Z", "2026-12-23T15:40:00Z", stage: .nap)])
        try await store.add([night(.records, "2026-12-20T23:10:00Z", "2026-12-21T06:50:00Z")])
    }

    // MARK: - Merging

    func testReadingTheSameTwiceLeavesTheSameBytes() async throws {
        let folder = scratchFolder()
        let store = HistoryStore(folder: folder)
        try await fill(store)
        let before = contents(folder)
        XCTAssertEqual(Set(before.keys), ["dias/2026-12-21.json", "dias/2026-12-22.json", "dias/2026-12-23.json"])

        try await fill(store)
        XCTAssertEqual(contents(folder), before)
        // Also after closing the app
        try await fill(HistoryStore(folder: folder))
        XCTAssertEqual(contents(folder), before)
    }

    func testANewLaunchReadsWhatWasWritten() async throws {
        let folder = scratchFolder()
        let store = HistoryStore(folder: folder)
        try await fill(store)
        let marks = SyncMarks(activity: date("2026-12-23T07:00:00Z"), sleep: nil, stress: date("2026-12-22T07:00:00Z"))
        try await store.set(marks)
        let again = HistoryStore(folder: folder)
        let samples = await (store.samples(in: ever), again.samples(in: ever))
        XCTAssertEqual(samples.0.count, 600)
        XCTAssertEqual(samples.0, samples.1)
        let sleep = await (store.sleep(in: ever), again.sleep(in: ever))
        XCTAssertEqual(sleep.0.count, 3)
        XCTAssertEqual(sleep.0, sleep.1)
        let stress = await (store.stress(in: ever), again.stress(in: ever))
        XCTAssertEqual(stress.0.map(\.score), [30, 70])
        XCTAssertEqual(stress.0, stress.1)
        let read = await again.marks()
        XCTAssertEqual(read, marks)
    }

    func testAMinuteKeepsWhatALaterReadingDoesNotBring() async throws {
        let store = HistoryStore(folder: scratchFolder())
        let noon = minute("2026-12-22T12:00:00Z")
        try await store.add([MinuteSample(minute: noon, steps: 10, heartRate: 70), MinuteSample(minute: noon + 1, spo2: 97)])
        // The same minute twice in one packet, too
        try await store.add([MinuteSample(minute: noon, steps: 25, calories: 1), MinuteSample(minute: noon, restingHeartRate: 55), MinuteSample(minute: noon + 1)])
        let samples = await store.samples(in: ever)
        XCTAssertEqual(samples, [MinuteSample(minute: noon, steps: 25, calories: 1, heartRate: 70, restingHeartRate: 55), MinuteSample(minute: noon + 1, spo2: 97)])
    }

    func testTheOrderOfArrivalDoesNotMatter() async throws {
        var random = SeededRandom(7)
        let start = minute("2026-12-22T22:00:00Z")
        let all = (0..<300).map { MinuteSample(minute: start + $0, steps: $0 + 1) }
        let store = HistoryStore(folder: scratchFolder())
        for sample in all.shuffled(using: &random) { try await store.add([sample]) }
        let samples = await store.samples(in: ever)
        XCTAssertEqual(samples, all)
    }

    // MARK: - Sleep

    func testAFullNightReplacesTheOldRecordsAndIsNeverReplacedByThem() async throws {
        let old = night(.records, "2026-12-22T23:30:00Z", "2026-12-23T06:00:00Z")
        let full = night(.sequence, "2026-12-22T23:10:00Z", "2026-12-23T06:50:00Z", stage: .deep)
        for order in [[old, full], [full, old]] {
            let store = HistoryStore(folder: scratchFolder())
            for session in order { try await store.add([session]) }
            let sleep = await store.sleep(in: ever)
            XCTAssertEqual(sleep, [full])
        }
    }

    func testALaterVersionOfTheNightReplacesEveryPieceItOverlaps() async throws {
        let folder = scratchFolder()
        let store = HistoryStore(folder: folder)
        // Read before midnight UTC, so it lies in the day before
        try await store.add([night(.sequence, "2026-12-22T21:00:00Z", "2026-12-22T22:30:00Z"), night(.sequence, "2026-12-22T23:00:00Z", "2026-12-23T01:00:00Z")])
        let whole = night(.sequence, "2026-12-22T21:00:00Z", "2026-12-23T05:00:00Z")
        try await store.add([whole])
        let sleep = await store.sleep(in: ever)
        XCTAssertEqual(sleep, [whole])
        let reopened = await HistoryStore(folder: folder).sleep(in: ever)
        XCTAssertEqual(reopened, [whole])
    }

    func testSleepThatOnlyTouchesIsNotOverlapping() async throws {
        let store = HistoryStore(folder: scratchFolder())
        let first = night(.sequence, "2026-12-22T21:00:00Z", "2026-12-23T01:00:00Z"), second = night(.sequence, "2026-12-23T01:00:00Z", "2026-12-23T06:00:00Z")
        try await store.add([second, first])
        let sleep = await store.sleep(in: ever)
        XCTAssertEqual(sleep, [first, second])
    }

    // The second reading starts 36 h before the first one ended, which may be in the middle of a night
    func testOldRecordsThatBeginInTheMiddleOfANightDoNotCutIt() async throws {
        let store = HistoryStore(folder: scratchFolder())
        let whole = night(.records, "2026-12-22T23:00:00Z", "2026-12-23T07:00:00Z")
        try await store.add([whole])
        try await store.add([night(.records, "2026-12-23T02:00:00Z", "2026-12-23T07:00:00Z")])
        var sleep = await store.sleep(in: ever)
        XCTAssertEqual(sleep, [whole])
        // While a night that went on does replace its beginning
        let longer = night(.records, "2026-12-22T23:00:00Z", "2026-12-23T08:00:00Z")
        try await store.add([longer])
        sleep = await store.sleep(in: ever)
        XCTAssertEqual(sleep, [longer])
    }

    func testANightBelongsToTheLocalDayOneWakesUp() async throws {
        let store = HistoryStore(folder: scratchFolder())
        // 22:00 to 5:30 in Mexico City (UTC-6), and a nap that crosses midnight UTC but not the local one
        let slept = night(.sequence, "2026-12-22T04:00:00Z", "2026-12-22T11:30:00Z")
        let nap = night(.sequence, "2026-12-22T23:40:00Z", "2026-12-23T00:20:00Z", stage: .nap)
        // Ends at 23:50 local time, the day after in UTC
        let early = night(.sequence, "2026-12-24T02:00:00Z", "2026-12-24T05:50:00Z")
        try await store.add([slept, nap, early])
        let mexico = calendar("America/Mexico_City")
        let days = await store.days(in: ever, calendar: mexico)
        XCTAssertEqual(days.map(\.day), [date("2026-12-22T06:00:00Z"), date("2026-12-23T06:00:00Z")])
        XCTAssertEqual(days.map(\.night), [slept, early])
        let utc = await store.days(in: ever, calendar: calendar("UTC"))
        XCTAssertEqual(utc.map(\.night), [slept, early])
        XCTAssertEqual(utc.last?.day, date("2026-12-24T00:00:00Z"))
    }

    // MARK: - Days

    func testAnotherTimeZoneMovesTheDaysAndLosesNothing() async throws {
        let store = HistoryStore(folder: scratchFolder())
        let start = minute("2026-12-20T00:00:00Z")
        try await store.add((0..<(3 * 1440)).map { MinuteSample(minute: start + $0, steps: 1) })
        let utc = await store.days(in: ever, calendar: calendar("UTC"))
        XCTAssertEqual(utc.map(\.steps), [1440, 1440, 1440])
        let tokyo = await store.days(in: ever, calendar: calendar("Asia/Tokyo"))
        XCTAssertEqual(tokyo.map(\.steps), [900, 1440, 1440, 540])
        let kathmandu = await store.days(in: ever, calendar: calendar("Asia/Kathmandu"))
        XCTAssertEqual(kathmandu.map(\.steps), [1095, 1440, 1440, 345])
        let mexico = await store.days(in: ever, calendar: calendar("America/Mexico_City"))
        XCTAssertEqual(mexico.map(\.steps), [360, 1440, 1440, 1080])
    }

    // One step a minute: a day has as many as minutes
    func testDaysOfAClockChangeHave23And25Hours() async throws {
        for (zone, from, to, short, long) in [
            ("Europe/Madrid", "2026-03-27T23:00:00Z", "2026-03-30T22:00:00Z", 1380, 0),
            ("Europe/Madrid", "2026-10-23T22:00:00Z", "2026-10-26T23:00:00Z", 0, 1500),
            // Here the clocks change at midnight: that day begins at 1:00, and the next one at 0:00 again
            ("America/Santiago", "2026-09-04T04:00:00Z", "2026-09-10T03:00:00Z", 1380, 0),
            ("America/Santiago", "2026-04-02T03:00:00Z", "2026-04-08T04:00:00Z", 0, 1500),
        ] {
            let store = HistoryStore(folder: scratchFolder())
            try await store.add((minute(from)..<minute(to)).map { MinuteSample(minute: $0, steps: 1) })
            let calendar = calendar(zone)
            let days = await store.days(in: ever, calendar: calendar)
            XCTAssertEqual(days.reduce(0) { $0 + ($1.steps ?? 0) }, minute(to) - minute(from), zone)
            XCTAssertEqual(days.filter { $0.steps != 1440 }.map(\.steps), [short + long], zone)
            for day in days { XCTAssertEqual(day.day, calendar.startOfDay(for: day.day.addingTimeInterval(12 * 3600)), zone) }
        }
    }

    func testTotalsOfTheBandCountWhenTheyAreMoreThanTheMinutes() async throws {
        let store = HistoryStore(folder: scratchFolder())
        let now = Date()
        let start = Calendar.current.startOfDay(for: now)
        let day = DateInterval(start: start, duration: 3600)
        try await store.set(DayTotals(steps: 5000, calories: 90, distance: 3500), at: now)
        var days = await store.days(in: day)
        XCTAssertEqual(days.map(\.steps), [5000])
        XCTAssertEqual(days.map(\.distance), [3500])

        try await store.add([MinuteSample(minute: Int(start.timeIntervalSince1970) / 60, steps: 5200, distance: 100)])
        days = await store.days(in: day)
        XCTAssertEqual(days.map(\.steps), [5200])
        XCTAssertEqual(days.map(\.distance), [3500])
        // Yesterday's are not today's
        let yesterday = await store.days(in: DateInterval(start: start.addingTimeInterval(-7200), duration: 3600))
        XCTAssertEqual(yesterday, [])
    }

    func testADayIsSummedUpFromItsMinutes() async throws {
        let store = HistoryStore(folder: scratchFolder())
        let noon = minute("2026-12-22T12:00:00Z")
        try await store.add([MinuteSample(minute: noon, heartRate: 60, spo2: 95, restingHeartRate: 52), MinuteSample(minute: noon + 1, heartRate: 90),
                             MinuteSample(minute: noon + 2, heartRate: 75, spo2: 98, restingHeartRate: 54)])
        try await store.add([StressReading(start: noon * 60, end: noon * 60 + 60, score: 20), StressReading(start: noon * 60 + 60, end: noon * 60 + 120, score: 41)])
        let days = await store.days(in: ever, calendar: calendar("UTC"))
        let day = try XCTUnwrap(days.first)
        XCTAssertEqual(days.count, 1)
        XCTAssertEqual(day.heartRate, 60...90)
        XCTAssertEqual(day.averageHeartRate, 75)
        XCTAssertEqual(day.restingHeartRate, 54)
        XCTAssertEqual(day.spo2, 95...98)
        XCTAssertEqual(day.averageSpO2, 97)
        XCTAssertEqual(day.stress, 20...41)
        XCTAssertEqual(day.averageStress, 31)
        XCTAssertNil(day.steps)
        XCTAssertNil(day.distance)
        XCTAssertNil(day.night)
    }

    // MARK: - Files

    func testADamagedFileIsPutAsideAndTheDayGoesOn() async throws {
        let folder = scratchFolder()
        let days = folder.appending(path: "dias")
        try FileManager.default.createDirectory(at: days, withIntermediateDirectories: true)
        let damaged = Data("{\"samples\":[[1,2".utf8)
        try damaged.write(to: days.appending(path: "2026-12-22.json"))

        let store = HistoryStore(folder: folder)
        let sample = MinuteSample(minute: minute("2026-12-22T12:00:00Z"), heartRate: 60)
        try await store.add([sample])
        let files = contents(folder)
        XCTAssertEqual(files.count, 2)
        XCTAssertEqual(files.filter { $0.key != "dias/2026-12-22.json" }.values.first, damaged)
        let read = await HistoryStore(folder: folder).samples(in: ever)
        XCTAssertEqual(read, [sample])
    }

    func testAFileThatCannotBeOpenedIsNotOverwritten() async throws {
        let folder = scratchFolder()
        let first = MinuteSample(minute: minute("2026-12-22T12:00:00Z"), heartRate: 60)
        let session = night(.sequence, "2026-12-22T02:00:00Z", "2026-12-22T08:00:00Z")
        try await HistoryStore(folder: folder).add([first])
        let path = folder.appending(path: "dias/2026-12-22.json").path
        let before = contents(folder)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        try XCTSkipIf(FileManager.default.isReadableFile(atPath: path), "root reads everything")

        let store = HistoryStore(folder: folder)
        let second = MinuteSample(minute: first.minute + 1, heartRate: 61)
        let hidden = await store.samples(in: ever)
        XCTAssertEqual(hidden, [])
        do {
            try await store.add([second])
            XCTFail("written over a file nobody could read")
        } catch {}
        do {
            try await store.add([session])
            XCTFail("written over a file nobody could read")
        } catch {}
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        XCTAssertEqual(contents(folder), before)

        // Once the phone is unlocked the same store goes on
        try await store.add([second])
        let samples = await store.samples(in: ever)
        XCTAssertEqual(samples, [first, second])
    }

    // The file of the 23rd in UTC reaches into the 24th where the day begins earlier
    func testTheFirstAndLastDayOfTheHistory() async throws {
        let store = HistoryStore(folder: scratchFolder())
        let none = await store.lastDay()
        XCTAssertNil(none)
        try await store.add([night(.sequence, "2026-12-20T23:10:00Z", "2026-12-21T06:50:00Z"), night(.sequence, "2026-12-22T23:10:00Z", "2026-12-23T06:50:00Z")])
        for hours in [-6, 0, 9] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: hours * 3600)!
            let last = await store.lastDay(calendar: calendar)
            XCTAssertEqual(last.map { calendar.component(.day, from: $0) }, hours > 0 ? 24 : 23, "\(hours)")
        }
        let first = await store.firstDay()
        XCTAssertEqual(first, date("2026-12-21T00:00:00Z"))
    }

    func testOnlyTheNewestRawFilesOfEachKindAreKept() async throws {
        let folder = scratchFolder()
        let store = HistoryStore(folder: folder)
        let start = date("2026-12-01T00:00:00Z")
        let stress = 0..<(HistoryFiles.rawFilesKept + 5)
        try await store.keepRaw([1, 2, 3], name: "sequence_data", at: start)
        for i in stress { try await store.keepRaw([UInt8(i / 256), UInt8(i % 256)], name: "rrisqi_data.bin", at: start.addingTimeInterval(TimeInterval(i) * 60)) }
        // The same file again, as when nothing happened between two readings
        try await store.keepRaw([1, 2, 3], name: "sequence_data", at: start.addingTimeInterval(86400))
        let kept = contents(folder)
        XCTAssertEqual(Set(kept.values), Set(stress.dropFirst(5).map { Data([UInt8($0 / 256), UInt8($0 % 256)]) } + [Data([1, 2, 3])]))
        XCTAssertEqual(kept.count, HistoryFiles.rawFilesKept + 1)
        XCTAssertTrue(kept.keys.allSatisfy { $0.hasPrefix("crudos/") && $0.hasSuffix(".bin") })
    }

    // An update that reads the nights in another way corrects the ones that are already there, once
    func testNightsAreReadAgainFromTheKeptFiles() async throws {
        let store = HistoryStore(folder: scratchFolder())
        let file = SleepFile(nights: [SleepFile.night()]).bytes
        let right = try XCTUnwrap(SleepSequence.parse(file).first)
        var old = right
        old.segments = [.init(stage: .awake, start: right.start, minutes: 10)]
            + right.segments.map { .init(stage: $0.stage, start: $0.start + 600, minutes: $0.minutes) }
        old.end += 600
        try await store.keepRaw(file, name: FileDownload.Kind.sleep.name, at: date("2026-12-23T07:00:00Z"))
        try await store.add([old])

        let whole = DateInterval(start: date("2026-12-20T00:00:00Z"), end: date("2026-12-26T00:00:00Z"))
        let first = try await store.rereadSleep()
        XCTAssertTrue(first)
        let nights = await store.sleep(in: whole)
        XCTAssertEqual(nights, [right])
        let second = try await store.rereadSleep()
        XCTAssertFalse(second)
    }

    func testWithoutKeptFilesThereIsNothingToReadAgain() async throws {
        let store = HistoryStore(folder: scratchFolder())
        let done = try await store.rereadSleep()
        XCTAssertTrue(done)
        let marks = await store.marks()
        XCTAssertEqual(marks, SyncMarks(sleepReading: SleepSequence.reading))
    }
}
