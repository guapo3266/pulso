import XCTest
@testable import BandKit

final class SleepSequenceTests: XCTestCase {
    private let bed = unix("2026-12-22T23:10:00Z")
    // At 23:20:30, on the whole minute
    private let asleep = unix("2026-12-22T23:20:00Z")

    private func one(_ night: SleepFile.Night, fileType: Int = 1) throws -> SleepSession {
        let sessions = SleepSequence.parse(SleepFile(fileType: fileType, nights: [night]).bytes)
        XCTAssertEqual(sessions.count, 1)
        return try XCTUnwrap(sessions.first)
    }

    func testAWholeNight() throws {
        let session = try one(SleepFile.night())
        XCTAssertEqual(session.source, .sequence)
        XCTAssertEqual(session.start, asleep)
        XCTAssertEqual(session.end, unix("2026-12-23T06:50:00Z"))
        XCTAssertEqual(session.segments.map(\.stage), [.light, .deep, .rem, .awake, .light])
        XCTAssertEqual(session.segments.map(\.minutes), [120, 90, 60, 5, 175])
        XCTAssertEqual(session.segments[1].start, unix("2026-12-23T01:20:00Z"))
        XCTAssertEqual(session.asleepMinutes, 445)
        XCTAssertEqual(session.fellAsleep, bed + 630)
        XCTAssertEqual(session.wokeUp, unix("2026-12-23T06:50:00Z"))
        XCTAssertEqual(session.score, 81)
        XCTAssertEqual(session.efficiency, 93)
        XCTAssertEqual(session.hrv, 47)
        XCTAssertEqual(session.hrvBaseline, 35...55)
        XCTAssertEqual(session.heartRate, 56)
        XCTAssertEqual(session.lowestHeartRate, 48)
        XCTAssertEqual(session.highestHeartRate, 79)
        XCTAssertEqual(session.spo2, 96)
        XCTAssertEqual(session.lowestSpO2, 91)
        XCTAssertEqual(session.breathing, 14)
        XCTAssertEqual(session.wakeCount, 1)
        XCTAssertFalse(session.isNap)
    }

    // As a Band 10 sends it: from going to bed to getting up
    func testTheNightIsFromFallingAsleepToWakingUp() throws {
        var night = SleepFile.night()
        night.stages = [(10 * 60, 4)] + night.stages + [(7 * 60, 4)]
        let session = try one(night)
        XCTAssertEqual(session, try one(SleepFile.night()))
        XCTAssertEqual(session.start, asleep)
        XCTAssertEqual(session.end, try XCTUnwrap(session.wokeUp))
        XCTAssertEqual(session.asleepMinutes, 445)
        // The waking in the middle stays
        XCTAssertEqual(session.minutes(.awake), 5)
    }

    func testWithoutTheTimeOfFallingAsleepTheWaitInBedStillCounts() throws {
        var night = SleepFile.night()
        night.fields.removeAll { $0.id == SleepFile.fellAsleep }
        night.stages = [(10 * 60, 4)] + night.stages
        let session = try one(night)
        XCTAssertEqual(session.start, asleep)
        XCTAssertEqual(session.segments.first?.stage, .light)
    }

    func testWithoutTheTimeOfFallingAsleepTheRecordItselfSaysWhereItBegins() throws {
        var night = SleepFile.night()
        night.fields.removeAll { $0.id == SleepFile.fellAsleep }
        XCTAssertEqual(try one(night).start, bed)
    }

    // correctSummary: without validData the bed time and the score are random numbers
    func testWithoutValidDataTheScoreIsNotBelieved() throws {
        for missing in [nil, [0xBF, 0x80, 0x00, 0x00]] as [[UInt8]?] {
            var night = SleepFile.night()
            night.fields.removeAll { [SleepFile.validData, SleepFile.bedTime].contains($0.id) }
            night.set(SleepFile.bedTime, unix("2027-08-01T05:00:00Z"))
            if let missing { night.fields.append((SleepFile.validData, 1, missing)) }
            let session = try one(night)
            XCTAssertEqual(session.start, asleep)
            XCTAssertNil(session.score)
            XCTAssertNil(session.efficiency)
            XCTAssertEqual(session.hrv, 47)
        }
    }

    // BF800000 is -1 as a float: "none"
    func testNullValuesAreNotReadings() throws {
        var night = SleepFile.night()
        night.fields = night.fields.map { field in
            [SleepFile.fellAsleep, SleepFile.validData].contains(field.id) ? field : (id: field.id, type: 1, value: [0xBF, 0x80, 0x00, 0x00])
        }
        let session = try one(night)
        XCTAssertEqual(session.start, asleep)
        XCTAssertNil(session.wokeUp)
        XCTAssertNil(session.score)
        XCTAssertNil(session.efficiency)
        XCTAssertNil(session.hrv)
        XCTAssertNil(session.hrvBaseline)
        XCTAssertNil(session.heartRate)
        XCTAssertNil(session.lowestHeartRate)
        XCTAssertNil(session.highestHeartRate)
        XCTAssertNil(session.spo2)
        XCTAssertNil(session.lowestSpO2)
        XCTAssertNil(session.breathing)
        XCTAssertNil(session.wakeCount)
        XCTAssertEqual(session.asleepMinutes, 445)
    }

    // getValueAsLong / getValueAsDouble: 1, 2, 4 whole numbers of up to 4 bytes; 3 long; 5 text; 6 double
    func testDataTypes() throws {
        func hrv(_ type: UInt8, _ value: [UInt8]) throws -> Int? {
            var night = SleepFile.night()
            night.fields.removeAll { $0.id == SleepFile.hrv }
            night.fields.append((SleepFile.hrv, type, value))
            return try one(night).hrv
        }
        XCTAssertEqual(try hrv(2, [48]), 48)
        XCTAssertEqual(try hrv(4, [0, 48]), 48)
        XCTAssertEqual(try hrv(3, Wire.be(48, 8)), 48)
        XCTAssertEqual(try hrv(6, Wire.be(Int(bitPattern: UInt((48.0).bitPattern)), 8)), 48)
        XCTAssertNil(try hrv(5, Array("48".utf8)))
        XCTAssertNil(try hrv(1, Wire.be(48, 5)))
        XCTAssertNil(try hrv(1, []))
        XCTAssertNil(try hrv(6, Wire.be(Int(bitPattern: UInt(Double.nan.bitPattern)), 8)))
        XCTAssertNil(try hrv(6, Wire.be(Int(bitPattern: UInt(Double.infinity.bitPattern)), 8)))
        XCTAssertNil(try hrv(3, [UInt8](repeating: 0xFF, count: 8)))
        XCTAssertNil(try hrv(1, Wire.be(201, 4)))
    }

    func testANapHasNoHRVInsteadOfZero() throws {
        let start = unix("2026-12-22T15:00:00Z")
        var nap = SleepFile.Night(start: start, end: start + 2400)
        nap.set(SleepFile.fellAsleep, start)
        nap.set(SleepFile.hrv, 0)
        nap.set(SleepFile.hrvLow, 0)
        nap.set(SleepFile.hrvHigh, 0)
        nap.stages = [(2400, 5)]
        let session = try one(nap)
        XCTAssertTrue(session.isNap)
        XCTAssertNil(session.hrv)
        XCTAssertNil(session.hrvBaseline)
        XCTAssertEqual(session.minutes(.nap), 40)
        XCTAssertEqual(session.end, start + 2400)
    }

    func testAnUnknownStageTakesItsTimeWithoutShiftingTheRest() throws {
        var night = SleepFile.night()
        night.stages = [(600, 1), (1200, 9), (600, 3)]
        let session = try one(night)
        XCTAssertEqual(session.segments, [.init(stage: .light, start: asleep, minutes: 10), .init(stage: .deep, start: asleep + 1800, minutes: 10)])
    }

    // parseSleepDetails skips records of no time, no stage, a broken minute or more than a day
    func testImpossibleStagesTakeNoTime() throws {
        var night = SleepFile.night()
        night.stages = [(600, 1), (0, 3), (600, 0), (90, 3), (1441 * 60, 3), (600, 1), (600, 2)]
        let session = try one(night)
        XCTAssertEqual(session.segments, [.init(stage: .light, start: asleep, minutes: 20), .init(stage: .rem, start: asleep + 1200, minutes: 10)])
    }

    func testRecordsOfAnotherKindAreSkippedAndTheNextOnesRead() {
        var version2 = SleepFile.night(bed: bed - 86400)
        version2.version = 2
        var plain = SleepFile.night(bed: bed - 2 * 86400)
        plain.summaryType = 1
        let file = SleepFile(nights: [version2, plain, SleepFile.night()])
        XCTAssertEqual(SleepSequence.parse(file.bytes).map(\.start), [asleep])
        XCTAssertEqual(SleepSequence.parse(SleepFile(fileType: 2, nights: [SleepFile.night()]).bytes), [])
    }

    func testAFileCutAnywhereGivesOnlyWholeNights() {
        let first = SleepFile.night(), second = SleepFile.night(bed: bed + 86400)
        let file = SleepFile(nights: [first, second]).bytes
        let whole = SleepSequence.parse(file)
        XCTAssertEqual(whole.count, 2)
        let endOfFirst = 32 + first.bytes.count
        for count in 0..<file.count {
            XCTAssertEqual(SleepSequence.parse(Array(file.prefix(count))), count < endOfFirst ? [] : [whole[0]], "\(count) B")
        }
    }

    func testLyingLengthsAndDamagedSummariesAreNotFollowed() {
        let file = SleepFile(nights: [SleepFile.night()]).bytes
        for (offset, size) in [(32 + 10, 2), (32 + 12, 4)] {
            for value in [0, 1, 7, 0x7FFF, 0xFFFF, 0x7FFF_FFFF, 0xFFFF_FFFF] {
                var lying = file
                lying.replaceSubrange(offset..<(offset + size), with: Wire.be(value, size))
                XCTAssertLessThanOrEqual(SleepSequence.parse(lying).count, 1)
            }
        }
        for i in 32..<file.count {
            var damaged = file
            damaged[i] ^= 0xFF
            for session in SleepSequence.parse(damaged) {
                XCTAssertGreaterThan(session.end, session.start)
                XCTAssertLessThanOrEqual(session.end - session.start, 48 * 3600)
            }
        }
    }
}

final class StressFileTests: XCTestCase {
    private let noon = unix("2026-12-22T12:00:00Z")

    func testReadings() {
        let file = SleepFile.stress([(noon, noon + 60, 44), (noon + 1800, noon + 1860, 99), (noon + 3600, noon + 3660, 1)])
        XCTAssertEqual(StressFile.parse(file), [
            StressReading(start: noon, end: noon + 60, score: 44),
            StressReading(start: noon + 1800, end: noon + 1860, score: 99),
            StressReading(start: noon + 3600, end: noon + 3660, score: 1),
        ])
    }

    func testReadingsWithoutTimeOrScoreAreLeftOut() {
        let file = SleepFile.stress([(0, noon, 44), (noon, 0, 44), (noon, noon + 60, 0), (noon, noon + 60, 101), (noon, noon + 60, 255), (noon, noon + 60, 50)])
        XCTAssertEqual(StressFile.parse(file).map(\.score), [50])
    }

    func testAnotherVersionIsNotGuessed() {
        for version in [0, 1, 2, 4, 0x0300] { XCTAssertEqual(StressFile.parse(SleepFile.stress([(noon, noon + 60, 44)], version: version)), []) }
    }

    func testAFileCutAnywhereGivesOnlyWholeReadings() {
        let file = SleepFile.stress([(noon, noon + 60, 44), (noon + 1800, noon + 1860, 60)])
        XCTAssertEqual(file.count, 48 + 2 * 66)
        for count in 0...file.count { XCTAssertEqual(StressFile.parse(Array(file.prefix(count))).count, max(0, count - 48) / 66, "\(count) B") }
    }
}

final class HealthDataTests: XCTestCase {
    private let minute = unix("2026-12-22T12:00:00Z") / 60

    private func packet(_ entries: [(offset: Int, data: [UInt8])]) throws -> HuaweiTLV {
        var inside = Wire.tlv([0x02: [0, 0], 0x03: Wire.be(minute * 60, 4)])
        for entry in entries { inside += Wire.tlv([0x84: Wire.tlv([0x05: [UInt8(entry.offset)], 0x06: entry.data])]) }
        return try HuaweiTLV.parse(Wire.tlv([0x81: inside]))
    }

    private func sample(_ data: [UInt8]) throws -> MinuteSample? { HealthData.samples(try packet([(0, data)])).first }

    func testEveryValueOfBothBitmaps() throws {
        // Unknown values (01, 10, 20) take their place too
        let data: [UInt8] = [0xFF, 0x07, 9, 9, 0x01, 0x02, 0x00, 0x0C, 0x00, 0xC8, 8, 8, 7, 131, 97, 55, 6]
        XCTAssertEqual(try sample(data), MinuteSample(minute: minute, steps: 258, calories: 12, distance: 200, heartRate: 131, spo2: 97, restingHeartRate: 55))
    }

    func testOnlyWhatTheBitmapsAnnounce() throws {
        XCTAssertEqual(try sample([0x40, 72]), MinuteSample(minute: minute, heartRate: 72))
        XCTAssertEqual(try sample([0x02, 0, 9]), MinuteSample(minute: minute, steps: 9))
        XCTAssertEqual(try sample([0x80, 0x01, 98]), MinuteSample(minute: minute, spo2: 98))
        XCTAssertEqual(try sample([0x80, 0x02, 51]), MinuteSample(minute: minute, restingHeartRate: 51))
        XCTAssertEqual(try sample([0x4A, 0, 9, 0, 7, 88]), MinuteSample(minute: minute, steps: 9, distance: 7, heartRate: 88))
    }

    func testZeroAndAbsurdReadingsAreNotMeasured() throws {
        XCTAssertEqual(try sample([0xCE, 0x03, 0, 0, 0, 0, 0, 0, 0, 0, 0]), MinuteSample(minute: minute))
        XCTAssertEqual(try sample([0xC0, 0x03, 255, 255, 255]), MinuteSample(minute: minute))
        XCTAssertEqual(try sample([0xC0, 0x03, 12, 30, 5]), MinuteSample(minute: minute))
    }

    func testOffsetsAreMinutesFromTheStart() throws {
        let samples = HealthData.samples(try packet([(0, [0x40, 60]), (1, [0x40, 61]), (59, [0x40, 62])]))
        XCTAssertEqual(samples.map(\.minute), [minute, minute + 1, minute + 59])
        XCTAssertEqual(samples.map(\.heartRate), [60, 61, 62])
    }

    func testDataThatEndsEarlyLosesOnlyItsMinute() throws {
        let whole: [UInt8] = [0xCE, 0x03, 0, 9, 0, 1, 0, 7, 88, 97, 55]
        for count in 0..<whole.count {
            let samples = HealthData.samples(try packet([(0, Array(whole.prefix(count))), (1, [0x40, 61])]))
            XCTAssertEqual(samples.last, MinuteSample(minute: minute + 1, heartRate: 61))
            // Never a value made of half of its bytes
            for sample in samples.dropLast() { XCTAssertEqual([sample.steps, sample.calories, sample.distance, sample.heartRate], [9, 1, 7, 88]) }
        }
    }

    func testTotalsAddUpWalkingRunningAndTheRest() throws {
        let walk = Wire.tlv([0x03: [1], 0x05: Wire.be(70_000, 4), 0x06: Wire.be(300, 2), 0x07: Wire.be(52_000, 4)])
        let run = Wire.tlv([0x03: [2], 0x05: Wire.be(500, 4), 0x07: Wire.be(450, 4)])
        let climb = Wire.tlv([0x03: [3], 0x06: Wire.be(4, 2)])
        let tlv = try HuaweiTLV.parse(Wire.tlv([0x81: Wire.tlv([0x02: [1], 0x83: walk, 0x83: run, 0x83: climb])]))
        XCTAssertEqual(HealthData.totals(tlv), DayTotals(steps: 70_500, calories: 304, distance: 52_450))
    }

    func testAbsurdNumbersNeitherOverflowNorTurnNegative() throws {
        for value in [[UInt8](repeating: 0xFF, count: 8), [0x7F] + [UInt8](repeating: 0xFF, count: 7), [UInt8](repeating: 0xFF, count: 7)] as [[UInt8]] {
            let part = Wire.tlv([0x05: value, 0x06: value, 0x07: value])
            let totals = HealthData.totals(try HuaweiTLV.parse(Wire.tlv([0x81: Wire.tlv([0x83: part, 0x83: part])])))
            XCTAssertGreaterThanOrEqual(min(totals.steps, totals.calories, totals.distance), 0)
            XCTAssertGreaterThanOrEqual(HealthData.count(try HuaweiTLV.parse(Wire.tlv([0x81: Wire.tlv([0x02: value])]))), 0)
            let entry = Wire.tlv([0x05: value, 0x06: [0x40, 72]])
            _ = HealthData.samples(try HuaweiTLV.parse(Wire.tlv([0x81: Wire.tlv([0x03: value, 0x84: entry])])))
        }
    }

    func testRequestsAreTheOnesOfGadgetbridge() throws {
        let from = date("2026-12-21T10:00:00Z"), to = date("2026-12-22T10:00:00Z")
        XCTAssertEqual(HealthData.countRequest(from: from, to: to).serialize(),
                       [0x81, 0x00, 0x03, 0x04] + Wire.be(unix("2026-12-21T10:00:00Z"), 4) + [0x04, 0x04] + Wire.be(unix("2026-12-22T10:00:00Z"), 4))
        XCTAssertEqual(HealthData.recordRequest(258).serialize(), [0x81, 0x04, 0x02, 0x02, 0x01, 0x02])
    }

    // MARK: - Old sleep records

    private func pieces(_ list: [(phase: UInt8, start: Int, minutes: Int)]) throws -> [SleepSession.Segment] {
        let inside = list.flatMap { Wire.tlv([0x83: Wire.tlv([0x04: [$0.phase], 0x05: Wire.be($0.start, 4) + Wire.be($0.minutes, 2)])]) }
        return HealthData.sleepPieces(try HuaweiTLV.parse(Wire.tlv([0x81: Wire.tlv([0x02: [0, 0]]) + inside])))
    }

    func testOldRecordsBecomeOneNightWithItsWakings() throws {
        let start = unix("2026-12-22T23:00:00Z")
        // Out of order, one repeated, 89 minutes awake, and a nap 90 minutes after waking up
        let list = try pieces([(6, start + 3600, 30), (7, start, 60), (7, start, 60), (6, start + (90 + 89) * 60, 200), (6, start + (379 + 90) * 60, 25)])
        XCTAssertEqual(list.map(\.stage), [.light, .deep, .deep, .light, .light])
        let sessions = SleepSession.sessions(from: list)
        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sessions[0].source, .records)
        XCTAssertEqual(sessions[0].segments, [
            .init(stage: .deep, start: start, minutes: 60), .init(stage: .light, start: start + 3600, minutes: 30),
            .init(stage: .awake, start: start + 5400, minutes: 89), .init(stage: .light, start: start + 179 * 60, minutes: 200),
        ])
        XCTAssertEqual(sessions[0].end, start + 379 * 60)
        XCTAssertEqual(sessions[1].asleepMinutes, 25)
    }

    func testOldRecordsWithoutTimeAreLeftOut() throws {
        let start = unix("2026-12-22T23:00:00Z")
        XCTAssertEqual(try pieces([(7, 0, 60), (7, start, 0), (7, start, 1441)]), [])
        let short = Wire.tlv([0x81: Wire.tlv([0x83: Wire.tlv([0x04: [7], 0x05: [1, 2, 3]])])])
        XCTAssertEqual(HealthData.sleepPieces(try HuaweiTLV.parse(short)), [])
    }

    func testNightsFromAnyPiecesHaveNoMinuteTwice() {
        continueAfterFailure = false
        var random = SeededRandom(6)
        for _ in 0..<500 {
            let pieces = (0..<Int.random(in: 0...12, using: &random)).map { _ in
                SleepSession.Segment(stage: Bool.random(using: &random) ? .deep : .light, start: Int.random(in: 1000...2500, using: &random) * 60,
                                     minutes: Int.random(in: 1...200, using: &random))
            }
            let sessions = SleepSession.sessions(from: pieces)
            var end = 0
            for session in sessions {
                XCTAssertGreaterThanOrEqual(session.start - end, end == 0 ? 0 : 90 * 60)
                var time = session.start
                for segment in session.segments {
                    XCTAssertEqual(segment.start, time)
                    time = segment.end
                }
                XCTAssertEqual(session.end, time)
                end = session.end
            }
            // Every recorded minute is in one of them
            for piece in pieces { XCTAssertTrue(sessions.contains { $0.start <= piece.start && piece.end <= $0.end }) }
        }
    }
}
