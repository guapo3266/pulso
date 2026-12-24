import XCTest
@testable import BandKit

@MainActor
final class SyncEngineTests: XCTestCase {
    private let ever = DateInterval(start: date("2026-01-01T00:00:00Z"), end: date("2027-12-31T00:00:00Z"))
    private let now = date("2026-12-23T08:00:00Z")
    private let night = SleepFile(nights: [SleepFile.night()]).bytes
    private let noon = unix("2026-12-22T12:00:00Z")

    private var stress: [UInt8] { SleepFile.stress([(noon, noon + 60, 44), (noon + 1800, noon + 1860, 61)]) }

    // A band with a day of walking, a night and two stress readings
    private func bandWithADay(timeScale: Double = 1) async throws -> FakeBand {
        let band = try await makePairedBand(timeScale: timeScale)
        band.totals = (321, 12, 230)
        for i in 0..<25 { band.minutes[noon / 60 + i] = [0x42, 0, 10, UInt8(70 + i)] }
        band.files = [.sleep(night), .stress(stress)]
        return band
    }

    private func sync(_ band: FakeBand, _ store: HistoryStore, at time: Date? = nil, changed: () -> Void = {}) async throws -> SyncEngine.Report {
        let capabilities = try await band.session.capabilities()
        band.forgetMessages()
        return try await SyncEngine(session: band.session, store: store, capabilities: capabilities).run(now: time ?? now, changed: changed)
    }

    // Start and end of the question
    private func period(_ band: FakeBand, _ service: UInt8, _ command: UInt8, _ tags: (UInt8, UInt8)) -> [Int?] {
        let message = band.messages(service, command).first?.tags
        return [message?.number(tags.0), message?.number(tags.1)]
    }

    func testTheFirstReadingBringsEverything() async throws {
        let band = try await bandWithADay()
        let store = HistoryStore(folder: scratchFolder())
        var progress: [Double] = []
        let capabilities = try await band.session.capabilities()
        let report = try await SyncEngine(session: band.session, store: store, capabilities: capabilities).run(now: now, progress: { progress.append($0) })
        XCTAssertTrue(report.isComplete)
        XCTAssertEqual(band.complaints, [])

        let samples = await store.samples(in: ever)
        XCTAssertEqual(samples, (0..<25).map { MinuteSample(minute: noon / 60 + $0, steps: 10, heartRate: 70 + $0) })
        let sleep = await store.sleep(in: ever)
        XCTAssertEqual(sleep.map(\.score), [81])
        XCTAssertEqual(sleep.map(\.start), [unix("2026-12-22T23:20:00Z")])
        let readings = await store.stress(in: ever)
        XCTAssertEqual(readings.map(\.score), [44, 61])
        // Over all the parts, and never back
        XCTAssertEqual(progress, progress.sorted())
        XCTAssertEqual(Set(progress).count, 6)
        XCTAssertEqual(try XCTUnwrap(progress.last), 1, accuracy: 1e-9)
        let marks = await store.marks()
        XCTAssertEqual(marks, SyncMarks(activity: now, sleep: now, stress: now))

        let first = Int(now.timeIntervalSince1970) - 14 * 86400
        XCTAssertEqual(period(band, 0x07, 0x0A, (3, 4)), [first, unix("2026-12-23T08:00:00Z")])
        XCTAssertEqual(band.messages(0x2C, 0x01).map { $0.tags.number(0x05) }, [first, first])
    }

    func testTheNextReadingOverlapsAndChangesNothing() async throws {
        let band = try await bandWithADay()
        let folder = scratchFolder()
        let store = HistoryStore(folder: folder)
        _ = try await sync(band, store)
        let before = contents(folder).filter { $0.key.hasPrefix("dias/") }
        XCTAssertEqual(before.count, 2)

        let later = now.addingTimeInterval(600)
        let report = try await sync(band, store, at: later)
        XCTAssertTrue(report.isComplete)
        XCTAssertEqual(contents(folder).filter { $0.key.hasPrefix("dias/") }, before)
        let mark = Int(now.timeIntervalSince1970)
        XCTAssertEqual(period(band, 0x07, 0x0A, (3, 4)), [mark - 1800, mark + 600])
        XCTAssertEqual(band.messages(0x2C, 0x01).map { [$0.tags.text(0x01), $0.tags.number(0x05).map { "\($0)" }] },
                       [["rrisqi_data.bin", "\(mark - 6 * 3600)"], ["sequence_data", "\(mark - 36 * 3600)"]])
    }

    func testAMarkInTheFutureIsNotBelieved() async throws {
        let band = try await bandWithADay()
        let store = HistoryStore(folder: scratchFolder())
        try await store.set(SyncMarks(activity: now.addingTimeInterval(86400), sleep: nil, stress: nil))
        _ = try await sync(band, store)
        XCTAssertEqual(period(band, 0x07, 0x0A, (3, 4)).first, Int(now.timeIntervalSince1970) - 14 * 86400)
    }

    func testABandWithoutSequenceDataGivesItsOldSleepRecords() async throws {
        let band = try await bandWithADay()
        band.capabilities = []
        let start = unix("2026-12-22T23:00:00Z")
        band.oldSleep = [(7, start, 60), (6, start + 3600, 300), (7, start + 22800, 45)]
        let store = HistoryStore(folder: scratchFolder())
        let report = try await sync(band, store)
        XCTAssertTrue(report.isComplete)
        XCTAssertEqual(band.messages(0x2C, 0x01).map { $0.tags.text(0x01) }, ["rrisqi_data.bin"])
        let sleep = await store.sleep(in: ever)
        XCTAssertEqual(sleep.map(\.source), [.records])
        XCTAssertEqual(sleep.first?.segments.map(\.stage), [.deep, .light, .awake, .deep])
        XCTAssertEqual(sleep.first?.segments.map(\.minutes), [60, 300, 20, 45])
        XCTAssertEqual(band.complaints, [])
    }

    // 199 is the bed time capability
    func testTheStagesBeginAtFallingAsleepWhateverTheBandAnnounces() async throws {
        for bits in [[143, 199], [143]] as [Set<Int>] {
            let band = try await bandWithADay()
            band.capabilities = bits
            let store = HistoryStore(folder: scratchFolder())
            _ = try await sync(band, store)
            let sleep = await store.sleep(in: ever)
            XCTAssertEqual(sleep.map(\.start), [unix("2026-12-22T23:20:00Z")])
        }
    }

    func testABandWithoutStressIsNotAskedForIt() async throws {
        let band = try await bandWithADay()
        band.commands[0x20] = nil
        let report = try await sync(band, HistoryStore(folder: scratchFolder()))
        XCTAssertTrue(report.isComplete)
        XCTAssertEqual(band.messages(0x2C, 0x01).map { $0.tags.text(0x01) }, ["sequence_data"])
    }

    func testAPartThatFailsDoesNotStopTheOthersAndIsReadAgain() async throws {
        let band = try await bandWithADay(timeScale: 0.03)
        band.refused = [[0x07, 0x03]: 0x186A4]
        band.silent = [[0x07, 0x0B]]
        band.files[1].start = .code(0x186A4)
        let store = HistoryStore(folder: scratchFolder())
        let report = try await sync(band, store)
        XCTAssertEqual(report.failed, ["Pasos", "Actividad", "Estrés"])
        let sleep = await store.sleep(in: ever)
        XCTAssertEqual(sleep.count, 1)
        let marks = await store.marks()
        XCTAssertEqual(marks, SyncMarks(activity: nil, sleep: now, stress: nil))

        band.refused = [:]
        band.silent = []
        band.files[1].start = .metadataAndSuccess
        let second = try await sync(band, store, at: now.addingTimeInterval(60))
        XCTAssertTrue(second.isComplete)
        XCTAssertEqual(period(band, 0x07, 0x0A, (3, 4)).first, Int(now.timeIntervalSince1970) + 60 - 14 * 86400)
        let samples = await store.samples(in: ever)
        XCTAssertEqual(samples.count, 25)
    }

    func testLosingTheConnectionHalfwayKeepsWhatArrivedAndMovesNoMark() async throws {
        for (step, saved) in [([0x07, 0x03], 0), ([0x07, 0x0B], 0), ([0x2C, 0x04], 25)] as [([UInt8], Int)] {
            let band = try await bandWithADay()
            let store = HistoryStore(folder: scratchFolder())
            band.goesAwayOn = step
            await XCTAssertThrowsAsync({ _ = try await sync(band, store) }) { assertDisconnected($0) }
            let samples = await store.samples(in: ever)
            XCTAssertEqual(samples.count, saved)
            let marks = await store.marks()
            XCTAssertEqual(marks, SyncMarks(activity: saved > 0 ? now : nil, sleep: nil, stress: nil))

            band.reconnect()
            try await band.session.pair(band: "band")
            let report = try await sync(band, store)
            XCTAssertTrue(report.isComplete)
        }
    }

    // While the phone is writing nobody waits for the band, so nobody is told either
    func testLosingTheConnectionBetweenTwoQuestionsAlsoEndsTheReading() async throws {
        let band = try await bandWithADay()
        let store = HistoryStore(folder: scratchFolder())
        await XCTAssertThrowsAsync({ _ = try await sync(band, store, changed: { band.disconnect() }) }) { assertDisconnected($0) }
        let marks = await store.marks()
        XCTAssertEqual(marks, SyncMarks())
    }

    func testWhatTheBandDidNotHandOverIsAskedForAgain() async throws {
        let refusals: [[[UInt8]: Int]] = [[[0x07, 0x0A]: 0x186A4], [[0x07, 0x0B]: 0x186A4]]
        for refused in refusals {
            let band = try await bandWithADay()
            band.refused = refused
            let store = HistoryStore(folder: scratchFolder())
            let report = try await sync(band, store)
            XCTAssertEqual(report.failed, ["Actividad"])
            let marks = await store.marks()
            XCTAssertNil(marks.activity)
        }

        let band = try await bandWithADay(timeScale: 0.02)
        band.minutes = [:]
        band.files = [.sleep(night, start: .success)]
        let store = HistoryStore(folder: scratchFolder())
        let report = try await sync(band, store)
        XCTAssertTrue(report.isComplete)
        let marks = await store.marks()
        XCTAssertNil(marks.activity)
        XCTAssertNil(marks.sleep)
    }

    func testSleepWaitsUntilTheBandHasToldItsCapabilities() async throws {
        let teller = try await bandWithADay()
        let told = try await teller.session.capabilities()
        var halfTold = told
        halfTold.expanded = []
        for capabilities in [nil, halfTold] as [BandCapabilities?] {
            let band = try await bandWithADay()
            let store = HistoryStore(folder: scratchFolder())
            let report = try await SyncEngine(session: band.session, store: store, capabilities: capabilities).run(now: now)
            XCTAssertEqual(report.failed, ["Sueño"])
            XCTAssertEqual(band.messages(0x07, 0x0C).count, 0)
            let marks = await store.marks()
            XCTAssertNil(marks.sleep)
            XCTAssertEqual(marks.activity, now)
        }
    }

    func testTheFilesAreLeftOutWhenTheyWereReadALittleAgo() async throws {
        let band = try await bandWithADay()
        let store = HistoryStore(folder: scratchFolder())
        let capabilities = try await band.session.capabilities()
        let engine = SyncEngine(session: band.session, store: store, capabilities: capabilities)
        for (minutes, files) in [(0, 2), (30, 0), (121, 2)] {
            band.forgetMessages()
            let report = try await engine.run(now: now.addingTimeInterval(TimeInterval(minutes) * 60), filesEvery: 7200)
            XCTAssertTrue(report.isComplete)
            XCTAssertEqual(band.messages(0x2C, 0x01).count, files, "\(minutes) min")
        }
    }

    func testABandThatNoLongerListensIsToldFromOneThatRefuses() async throws {
        let commands = [[0x07, 0x03], [0x07, 0x0A], [0x2C, 0x01]] as [[UInt8]]
        for isSilent in [true, false] {
            let band = try await bandWithADay(timeScale: 0.02)
            if isSilent { band.silent = Set(commands) } else { band.refused = Dictionary(uniqueKeysWithValues: commands.map { ($0, 0x186A4) }) }
            let report = try await sync(band, HistoryStore(folder: scratchFolder()))
            XCTAssertTrue(report.isEmpty)
            XCTAssertEqual(report.isDead, isSilent)
        }
    }

    func testNothingNewErasesNothing() async throws {
        let band = try await bandWithADay()
        let folder = scratchFolder()
        let store = HistoryStore(folder: folder)
        _ = try await sync(band, store)
        let before = contents(folder).filter { $0.key.hasPrefix("dias/") || $0.key.hasPrefix("crudos/") }
        XCTAssertEqual(before.count, 4)

        band.files = []
        band.minutes = [:]
        let report = try await sync(band, store, at: now.addingTimeInterval(3600))
        XCTAssertTrue(report.isComplete)
        XCTAssertEqual(contents(folder).filter { $0.key.hasPrefix("dias/") || $0.key.hasPrefix("crudos/") }, before)
    }

    func testAFileNobodyUnderstandsIsStillKept() async throws {
        let band = try await bandWithADay()
        let strange = (0..<777).map { UInt8(truncatingIfNeeded: $0 &* 13) }
        band.files = [.sleep(strange)]
        let folder = scratchFolder()
        let store = HistoryStore(folder: folder)
        let report = try await sync(band, store)
        XCTAssertEqual(report.failed, ["Sueño"])
        let marks = await store.marks()
        XCTAssertNil(marks.sleep)
        XCTAssertEqual(contents(folder).filter { $0.key.hasPrefix("crudos/") }.map(\.value), [Data(strange)])
        XCTAssertEqual(band.messages(0x2C, 0x06).count, 1)
        let sleep = await store.sleep(in: ever)
        XCTAssertEqual(sleep, [])

        // The band does not hand it out again, and that must not pass for a night that was read
        band.files = []
        let again = try await sync(band, store, at: now.addingTimeInterval(3600))
        XCTAssertEqual(again.failed, ["Sueño"])
        let later = await store.marks()
        XCTAssertNil(later.sleep)
    }

    func testAKeptFileIsReadAgainWhenThereIsNothingNew() async throws {
        let store = HistoryStore(folder: scratchFolder())
        // Kept by a version that did not understand it
        try await store.keepRaw(night, name: "sequence_data", at: now)
        let band = try await bandWithADay()
        band.files = []
        let report = try await sync(band, store)
        XCTAssertTrue(report.isComplete)
        let sleep = await store.sleep(in: ever)
        XCTAssertEqual(sleep.map(\.start), [unix("2026-12-22T23:20:00Z")])
    }

    func testAFileThatCannotBeKeptStaysOnTheBand() async throws {
        let band = try await bandWithADay()
        let folder = scratchFolder()
        // A file where the folder should go
        try Data().write(to: folder)
        let report = try await sync(band, HistoryStore(folder: folder))
        XCTAssertEqual(report.failed, ["Pasos", "Actividad", "Estrés", "Sueño"])
        XCTAssertEqual(band.messages(0x2C, 0x06).count, 0)
    }
}
