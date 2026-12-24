import XCTest
@testable import BandKit

@MainActor
final class WorkoutTests: XCTestCase {
    private let now = date("2026-12-23T20:00:00Z")
    private let start = unix("2026-12-23T16:00:00Z")

    private func header(at time: Int, interval: UInt8, count: Int, length: UInt8, bitmap: Int) -> [UInt8] {
        var bytes: [UInt8] = [0, 1, 0, 0]
        bytes += Wire.be(time, 4)
        bytes.append(interval)
        bytes += Wire.be(count, 2)
        bytes.append(length)
        bytes += Wire.be(bitmap, 2)
        return bytes
    }

    // A packet of points: heart rate, speed, step rate and two things Pulso does not know
    private func packet(at time: Int, _ values: [(heart: UInt8, speed: Int)], interval: UInt8 = 5) -> [UInt8] {
        var records: [UInt8] = []
        for value in values {
            records.append(value.heart)
            records += Wire.be(value.speed, 2)
            records += [80, 1, 2, 3, 4, 5]
        }
        let header = header(at: time, interval: interval, count: values.count, length: 9, bitmap: 0b100_0111)
        return Wire.tlv([0x04: header, 0x05: records, 0x08: [5], 0x09: Wire.be(0x3F, 4)])
    }

    private func pace(_ blocks: [(seconds: Int, part: Int?, kind: UInt8)]) -> [UInt8] {
        blocks.enumerated().reduce([UInt8]()) { list, block in
            var one = Wire.tlv([0x04: Wire.be(block.offset + 1, 2), 0x05: [block.element.kind], 0x06: Wire.be(block.element.seconds, 4), 0x07: [0, 9]])
            if let part = block.element.part { one += Wire.tlv([0x09: Wire.be(part, 2)]) }
            return list + Wire.tlv([0x83: one])
        }
    }

    private var run: FakeBand.Workout {
        FakeBand.Workout(start: start, end: start + 1900,
                         more: Wire.tlv([0x03: [1], 0x06: Wire.be(180, 4), 0x07: Wire.be(3100, 4), 0x08: Wire.be(3900, 4), 0x09: Wire.be(1900, 4), 0x0C: [90, 171], 0x12: Wire.be(1800, 4), 0x14: [1]]),
                         packets: [packet(at: start, [(100, 25), (0, 0xFFFF), (120, 28)]), packet(at: start + 15, [(140, 30)])],
                         paces: [pace([(590, nil, 0), (610, 10_000, 0), (940, nil, 1)]), pace([(700, 1000, 0)])])
    }

    private func band(_ workouts: [FakeBand.Workout]) async throws -> FakeBand {
        let band = try await makePairedBand()
        band.commands[0x17] = [0x01, 0x07]
        band.workouts = workouts
        return band
    }

    private func sync(_ band: FakeBand, _ store: HistoryStore) async throws -> SyncEngine.Report {
        let capabilities = try await band.session.capabilities()
        band.forgetMessages()
        return try await SyncEngine(session: band.session, store: store, capabilities: capabilities).run(now: now)
    }

    func testAWholeWorkout() async throws {
        let band = try await band([run])
        let folder = scratchFolder()
        let store = HistoryStore(folder: folder)
        let report = try await sync(band, store)
        XCTAssertTrue(report.isComplete)
        XCTAssertEqual(band.complaints, [])
        let expected = Workout(start: start, end: start + 1900, kind: 1, seconds: 1800, calories: 180, distance: 3100, steps: 3900, heartRate: 100...140,
                               averageHeartRate: 120, kilometres: [590, 610],
                               points: [.init(time: start, heartRate: 100, speed: 25), .init(time: start + 5), .init(time: start + 10, heartRate: 120, speed: 28),
                                        .init(time: start + 15, heartRate: 140, speed: 30)])
        let read = await store.workouts()
        XCTAssertEqual(read, [expected])
        XCTAssertEqual(expected.pace, 580)
        let again = await HistoryStore(folder: folder).workouts()
        XCTAssertEqual(again, [expected])

        // The second time only what is needed to recognise it
        let before = contents(folder).filter { $0.key.hasPrefix("entrenamientos/") }
        XCTAssertEqual(before.count, 1)
        _ = try await sync(band, store)
        XCTAssertEqual(band.messages(0x17, 0x08).count, 1)
        XCTAssertEqual(band.messages(0x17, 0x0A).count + band.messages(0x17, 0x0C).count, 0)
        XCTAssertEqual(contents(folder).filter { $0.key.hasPrefix("entrenamientos/") }, before)
    }

    func testABandThatCannotIsNotAsked() async throws {
        let band = try await band([run])
        band.commands[0x17] = nil
        let store = HistoryStore(folder: scratchFolder())
        _ = try await sync(band, store)
        XCTAssertEqual(band.messages(0x17, 0x07).count, 0)
    }

    func testTooManyForOneAnswer() async throws {
        let all = (0..<9).map { FakeBand.Workout(start: start - $0 * 86400, end: start - $0 * 86400 + 600) }
        let band = try await band(all)
        band.listsWorkouts = 2
        let store = HistoryStore(folder: scratchFolder())
        let report = try await sync(band, store)
        XCTAssertTrue(report.isComplete)
        let read = await store.workouts()
        XCTAssertEqual(read.map(\.start), all.map(\.start))
        XCTAssertEqual(read.first, Workout(start: start, end: start + 600, kind: 255, seconds: 600))
    }

    func testAPacketThatIsRefusedDoesNotTakeTheRestWithIt() async throws {
        let band = try await band([run])
        band.refused = [[0x17, 0x0A]: 0x186AA]
        let store = HistoryStore(folder: scratchFolder())
        let report = try await sync(band, store)
        XCTAssertTrue(report.isComplete)
        let read = await store.workouts()
        XCTAssertEqual(read.map(\.kilometres), [[590, 610]])
        // What its totals say, with no points to measure
        XCTAssertEqual(read.first?.heartRate, 90...171)
        XCTAssertNil(read.first?.averageHeartRate)

        // The next time it is asked for what was missing, and then no more
        band.refused = [:]
        _ = try await sync(band, store)
        let whole = await store.workouts()
        XCTAssertEqual(whole.map(\.points.count), [4])
        XCTAssertNil(whole.first?.isPartial)
        _ = try await sync(band, store)
        XCTAssertEqual(band.messages(0x17, 0x0A).count, 0)
    }

    func testOneThatStaysIncompleteIsLeftAfterAWeek() async throws {
        let store = HistoryStore(folder: scratchFolder())
        var workout = Workout(start: start, end: start + 600, kind: 1, seconds: 600)
        workout.isPartial = true
        try await store.add([workout])
        let days = [0, 6, 8].map { now.addingTimeInterval(TimeInterval($0) * 86400) }
        var known: [Bool] = [], starts: [Int] = []
        for day in days {
            known.append(await store.has(workout, at: day))
            starts.append(Int(await store.workoutsStart(at: day).timeIntervalSince1970))
        }
        XCTAssertEqual(known, [false, false, true])
        XCTAssertEqual(starts, [1_654_819_200, 1_654_819_200, start + 600 - 86400])
        // A whole one with nothing more in it settles it too
        workout.isPartial = nil
        try await store.add([workout])
        let isKnown = await store.has(workout, at: now)
        XCTAssertTrue(isKnown)
    }

    func testOldOnesAreReadToo() async throws {
        let old = FakeBand.Workout(start: start - 40 * 86400, end: start - 40 * 86400 + 600)
        let band = try await band([old, run])
        let store = HistoryStore(folder: scratchFolder())
        _ = try await sync(band, store)
        let read = await store.workouts()
        XCTAssertEqual(read.map(\.start), [run.start, old.start])
        // From then on only from the last one
        _ = try await sync(band, store)
        XCTAssertEqual(band.messages(0x17, 0x08).count, 1)
    }

    func testNoWorkouts() async throws {
        let store = HistoryStore(folder: scratchFolder())
        let band = try await band([])
        let report = try await sync(band, store)
        XCTAssertTrue(report.isComplete)
        XCTAssertEqual(band.messages(0x17, 0x07).count, 1)
        XCTAssertEqual(band.messages(0x17, 0x08).count, 0)
    }

    func testTheListHasToBeWhole() throws {
        func list(_ count: Int, _ numbers: [Int]) throws -> [Workouts.Entry]? {
            let entries = numbers.reduce(Wire.tlv([0x02: Wire.be(count, 2)])) { $0 + Wire.tlv([0x85: Wire.tlv([0x06: Wire.be($1, 2), 0x07: Wire.be(1, 2)])]) }
            return Workouts.list(try HuaweiTLV.parse(Wire.tlv([0x81: entries])))
        }
        XCTAssertEqual(try list(2, [8, 7])?.map(\.number), [7, 8])
        XCTAssertNil(try list(2, [7]))
        XCTAssertEqual(try list(0, [0]), [])
        XCTAssertEqual(try list(0, []), [])
    }

    func testTheBetterOfTwoIsKept() async throws {
        let store = HistoryStore(folder: scratchFolder())
        let whole = Workout(start: 1000, end: 2000, kind: 2, seconds: 900, points: [.init(time: 1000, heartRate: 90)])
        var bare = whole
        bare.points = []
        try await store.add([bare])
        try await store.add([whole])
        try await store.add([bare])
        let read = await store.workouts()
        XCTAssertEqual(read, [whole])
    }

    func testDamagedPackets() {
        var random = SeededRandom(77)
        for _ in 0..<5000 {
            let body = random.bytes(Int.random(in: 0...60, using: &random))
            guard let tlv = try? HuaweiTLV.parse(Wire.tlv([0x81: body])) else { continue }
            _ = Workouts.list(tlv)
            _ = Workouts.totals(tlv)
            _ = Workouts.points(tlv)
            _ = Workouts.kilometres(tlv)
        }
        // A header that promises more than there is, or records too short for what they should hold
        func points(_ count: Int, _ length: UInt8, _ bitmap: Int, _ data: [UInt8]) -> [Workout.Point]? {
            let header = header(at: 1000, interval: 5, count: count, length: length, bitmap: bitmap)
            return (try? HuaweiTLV.parse(Wire.tlv([0x81: Wire.tlv([0x04: header, 0x05: data])]))).flatMap(Workouts.points)
        }
        XCTAssertNil(points(3, 1, 1, [70, 71]))
        XCTAssertNil(points(1, 2, 3, [70, 0]))
        XCTAssertEqual(points(2, 1, 1, [70, 71]), [.init(time: 1000, heartRate: 70), .init(time: 1005, heartRate: 71)])
        XCTAssertEqual(points(0, 0, 0, []), [])
    }
}
