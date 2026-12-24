import XCTest
@testable import BandKit

@MainActor
final class BandAlarmTests: XCTestCase {
    private let school = Wire.tlv([0x03: [1], 0x04: [1], 0x05: [6, 45], 0x06: [0x1F], 0x07: Array("Escuela".utf8)])
    private let once = Wire.tlv([0x03: [4], 0x04: [0], 0x05: [22, 5], 0x06: [0], 0x07: Array("Alarma".utf8)])

    func testReadingThem() async throws {
        let band = try await makePairedBand()
        band.alarms = [school, once]
        let alarms = try await band.session.alarms()
        XCTAssertEqual(alarms, [BandAlarm(id: 1, hour: 6, minute: 45, days: 0x1F, name: "Escuela"),
                                BandAlarm(id: 4, isOn: false, hour: 22, minute: 5, name: "Alarma")])
        XCTAssertEqual(alarms.freePlace, 2)
    }

    func testNoneAndAnEmptyPlace() async throws {
        let band = try await makePairedBand()
        var alarms = try await band.session.alarms()
        XCTAssertEqual(alarms, [])
        band.alarms = [Wire.tlv([0x03: [2]]), Wire.tlv([0x03: [3], 0x05: [25, 0]]), school]
        alarms = try await band.session.alarms()
        XCTAssertEqual(alarms.map(\.id), [1])
    }

    func testWhatIsWrittenIsWhatWasRead() async throws {
        let band = try await makePairedBand()
        band.alarms = [school, once]
        let alarms = try await band.session.alarms()
        try await band.session.set(alarms.reversed())
        XCTAssertEqual(band.alarms, [school, once])
        XCTAssertEqual(band.complaints, [])
    }

    func testFiveWithLongNamesFit() async throws {
        let band = try await makePairedBand()
        let alarms = BandAlarm.places.map { BandAlarm(id: $0, hour: 7, minute: $0, days: 0x7F, name: String(repeating: "ñ", count: 20)) }
        try await band.session.set(alarms)
        XCTAssertGreaterThan(band.messages(0x08, 0x01).first?.frames ?? 0, 1)
        let read = try await band.session.alarms()
        XCTAssertEqual(read, alarms)
        XCTAssertNil(read.freePlace)
        XCTAssertEqual(band.complaints, [])
    }

    func testRemovingTheLastOne() async throws {
        let band = try await makePairedBand()
        band.alarms = [school]
        try await band.session.set([])
        // Gadgetbridge's way of saying none
        XCTAssertEqual(band.messages(0x08, 0x01).first?.tags[0x81], [0x82, 3, 0x03, 1, 1])
        XCTAssertEqual(band.alarms, [])
    }

    func testItSaysWhenTheyChange() async throws {
        let band = try await makePairedBand()
        var changes = 0
        band.session.onAlarmsChanged = { changes += 1 }
        // On its screen
        band.send(0x08, 0x08, Wire.tlv([0x01: [1]]))
        await band.settle()
        XCTAssertEqual(changes, 1)
        // From here
        try await band.session.set([BandAlarm(id: 1, hour: 7, minute: 0)])
        await band.settle()
        XCTAssertEqual(changes, 2)
        // Reading them is not a change, or it would never end
        _ = try await band.session.alarms()
        await band.settle()
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(band.messages(0x08, 0x08).count, 0)
        XCTAssertEqual(band.complaints, [])
    }

    func testWhatIsNotKnownIsWrittenDownOnceWithoutItsValue() async throws {
        let band = try await makePairedBand()
        band.alarms = [once + Wire.tlv([0x08: [0x5D]]), school + Wire.tlv([0x08: [0x5D]])]
        for _ in 0..<2 {
            let alarms = try await band.session.alarms()
            XCTAssertEqual(alarms.map(\.id), [4, 1])
        }
        XCTAssertEqual(band.rawLog.filter { $0.contains("sin conocer") }.map { $0.hasSuffix("Alarmas, sin conocer: 08:1") }, [true])
        band.alarms = [school]
        _ = try await band.session.alarms()
        XCTAssertEqual(band.rawLog.filter { $0.contains("sin conocer") }.count, 1)
    }

    func testOneWithoutANameGetsOne() {
        XCTAssertEqual(BandAlarm(id: 1, hour: 7, minute: 0).tlv.text(0x07), "Alarma")
    }

    func testTheDays() {
        // Calendar counts from Sunday, the band from Monday
        XCTAssertEqual((1...7).map { BandAlarm.bit(weekday: $0) }, [0x40, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20])
    }

    func testWhenItRingsNext() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Mexico_City")!
        func at(_ text: String) -> Date { date(text) }
        // Thursday 24 December 2026, 8:00 there
        let now = at("2026-12-24T14:00:00Z")
        func next(_ alarm: BandAlarm) -> Date? { alarm.next(after: now, calendar: calendar) }
        XCTAssertEqual(next(BandAlarm(id: 1, hour: 6, minute: 45, days: 0x1F)), at("2026-12-25T12:45:00Z"))
        XCTAssertEqual(next(BandAlarm(id: 1, hour: 9, minute: 0, days: 0x1F)), at("2026-12-24T15:00:00Z"))
        // Mondays
        XCTAssertEqual(next(BandAlarm(id: 1, hour: 6, minute: 45, days: 0x01)), at("2026-12-28T12:45:00Z"))
        XCTAssertEqual(next(BandAlarm(id: 1, hour: 6, minute: 45)), at("2026-12-25T12:45:00Z"))
        XCTAssertNil(next(BandAlarm(id: 1, isOn: false, hour: 9, minute: 0)))
    }
}
