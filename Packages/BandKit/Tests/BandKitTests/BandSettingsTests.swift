import XCTest
@testable import BandKit

@MainActor
final class BandSettingsTests: XCTestCase {
    func testEachSettingIsItsOwnCommand() async throws {
        let band = try await makePairedBand()
        band.forgetMessages()
        for setting in BandSetting.allCases {
            try await band.session.set(setting, true)
            try await band.session.set(setting, false)
        }
        XCTAssertEqual(band.received.map(\.id), [[1, 9], [1, 9], [1, 4], [1, 4], [7, 0x17], [7, 0x17], [7, 0x24], [7, 0x24], [7, 0x16], [7, 0x16]])
        for (service, command) in [(UInt8(1), UInt8(9)), (7, 0x17), (7, 0x24), (7, 0x16)] {
            XCTAssertEqual(band.messages(service, command).map { $0.tags[0x01] }, [[1], [0]])
        }
        XCTAssertEqual(band.messages(1, 4).map { $0.tags.inside(0x81)?[0x03] }, [[2], [1]])
        XCTAssertEqual(band.complaints, [])
    }

    func testTheOrderOfTheDateIsThePhones() {
        XCTAssertEqual(BandSetting.dateOrder(Locale(identifier: "es_MX")), 3)
        XCTAssertEqual(BandSetting.dateOrder(Locale(identifier: "en_US")), 2)
        XCTAssertEqual(BandSetting.dateOrder(Locale(identifier: "ja_JP")), 1)
        XCTAssertEqual(BandSetting.clock24.message(true, locale: Locale(identifier: "en_US")).serialize(), [0x81, 6, 0x02, 1, 2, 0x03, 1, 2])
    }

    func testOneItRefusesIsAnError() async throws {
        let band = try await makePairedBand()
        band.refused = [[7, 0x24]: 0x186A6]
        await XCTAssertThrowsAsync({ try await band.session.set(.oxygen, true) }) { self.assertWatchError($0) }
    }

    func testOnlyWhatItAnnouncesIsOffered() {
        let some = BandCapabilities(commands: [0x01: [0x09], 0x07: [0x24]])
        XCTAssertEqual(BandSetting.allCases.filter(some.supports), [.liftToWake, .oxygen])
        XCTAssertFalse(some.canBeFound)
        // What a real Band 10 says
        let real = BandCapabilities(expanded: [UInt8](hex: "FF3F014006C0784000A6BC420269820F8782A1150C2DC40A8C410000010C000008")!)
        XCTAssertTrue(real.canBeFound)
        XCTAssertTrue(real.has(BandCapabilities.Bit.ultraviolet))
    }

    // MARK: - Finding

    func testLookingForTheBand() async throws {
        let band = try await makePairedBand()
        band.session.findBand(true)
        band.session.findBand(false)
        await band.settle()
        let sent = band.messages(0x37, 0x01).map(\.tags)
        XCTAssertEqual(sent.map { $0.text(0x01) }, ["hw.unitedevice.finddevice", "hw.unitedevice.finddevice"])
        XCTAssertEqual(sent.map { $0.text(0x02) }, ["findDevice", "findDevice"])
        let items = sent.compactMap { $0.inside(0x83)?.inside(0x84) }
        XCTAssertEqual(items.map { $0.number(0x05) }, [900_100_002, 900_100_002])
        XCTAssertEqual(items.map { $0[0x06] }, [[2], [1]])
    }

    func testTheBandLooksForThePhone() async throws {
        let band = try await makePairedBand()
        var calls: [Bool] = []
        band.session.onFindPhone = { calls.append($0) }
        band.send(0x0B, 0x01, Wire.tlv([0x01: [1]]))
        band.send(0x0B, 0x01, Wire.tlv([0x01: [0]]))
        band.send(0x0B, 0x01, [])
        await band.settle()
        XCTAssertEqual(calls, [true, false, false])
        band.session.stopFindingPhone()
        await band.settle()
        XCTAssertEqual(band.messages(0x0B, 0x02).map { $0.tags[0x01] }, [[2]])
    }

    // MARK: - Messages between apps

    func testWhoTalksIsWrittenDownOnce() async throws {
        let band = try await makePairedBand()
        let message = Wire.tlv([0x01: Array("hw.watch.example\0".utf8), 0x02: Array("hw.phone.example\0".utf8), 0x03: Wire.be(5, 4), 0x05: [1, 2, 3]])
        for _ in 0..<3 { band.send(0x37, 0x02, message) }
        await band.settle()
        XCTAssertEqual(band.rawLog.filter { $0.contains("hw.watch.example → hw.phone.example") }.count, 1)
    }

    func testNothingThatCouldBeANumberIsWrittenDown() async throws {
        let band = try await makePairedBand()
        for name in [FakeBand.serial, FakeBand.mac, FakeBand.account, FakeBand.udid, "hw.watch.1234567", "contraseña"] {
            band.send(0x37, 0x02, Wire.tlv([0x01: Array(name.utf8), 0x02: Array("hw.phone.example".utf8)]))
            band.send(0x37, 0x02, Wire.tlv([0x01: Array(name.utf8), 0x02: Array(name.utf8)]))
        }
        await band.settle()
        XCTAssertEqual(band.rawLog.filter { $0.contains("→") && $0.contains("hw.") }, ["37/02: ? → hw.phone.example"])
        for secret in [FakeBand.serial, FakeBand.mac, FakeBand.account, FakeBand.udid, "1234567"] {
            XCTAssertFalse(band.rawLog.contains { $0.contains(secret) })
        }
    }
}
