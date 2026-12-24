import XCTest
@testable import BandKit

@MainActor
final class SetUpTests: XCTestCase {
    private let account = AccountID(FakeBand.account)!

    func testEveryStepArrivesInSlices() async throws {
        for link in FakeBand.Link.allCases {
            let band = try await makePairedBand(link)
            let result = try await band.session.setUp(bandName: FakeBand.name, account: account)

            XCTAssertEqual(result.failed, [])
            XCTAssertEqual(result.battery, 76)
            XCTAssertEqual(result.info, BandInfo(model: "ABC-B99", name: FakeBand.name, firmware: "5.0.0.999", serial: FakeBand.serial))
            XCTAssertEqual(band.complaints, [])
            XCTAssertLessThanOrEqual(band.writes.max() ?? .max, FakeBand.slice)
            // The agreements do not fit in one slice
            let agreements = try XCTUnwrap(band.messages(0x01, 0x30).first)
            XCTAssertGreaterThan(agreements.frames, 1)
            let list = try XCTUnwrap(agreements.tags.inside(0x81))
            XCTAssertEqual(list.items.map { Tags($0.value)?.text(0x03) },
                           ["software_update_service_statement", "device_information_management", "user_license_agreement"])
            XCTAssertEqual(list.items.map { Tags($0.value)?[0x04] }, [[1], [1], [1]])
        }
    }

    func testWhatTheBandOffersIsWhatIsRead() async throws {
        let band = try await makePairedBand()
        for (service, known) in BandCapabilities.knownCommands where band.commands[service] == nil { band.commands[service] = [known[0]] }
        let capabilities = try await band.session.capabilities()
        for (service, commands) in band.commands { XCTAssertEqual(Set(capabilities.commands[service] ?? []), Set(commands), "\(service)") }
        XCTAssertEqual(Set(capabilities.commands.keys), Set(band.commands.keys))
        XCTAssertEqual(Set((0..<400).filter(capabilities.has)), band.capabilities)
        XCTAssertFalse(capabilities.has(-1))
        XCTAssertFalse(capabilities.supports(0x02, 0x04))
        // More commands than fit in one question
        XCTAssertGreaterThan(band.messages(0x01, 0x03).count, 1)
        XCTAssertEqual(band.messages(0x01, 0x03).map(\.frames).max(), 1)
    }

    func testAccountOnlyGoesToABandThatTakesIt() async throws {
        for (offered, bits, expected) in [
            ([0x01, 0x05, 0x06], [], [[0x01]]),
            ([0x01, 0x05, 0x06], [172], [[0x01, 0x03]]),
            ([0x01, 0x05], [172], []),
            ([0x01, 0x06], [172], []),
            ([], [], []),
        ] as [([UInt8], Set<Int>, [[UInt8]])] {
            let band = try await makePairedBand()
            band.commands[0x1A] = offered.isEmpty ? nil : offered
            band.capabilities = bits
            let result = try await band.session.setUp(bandName: "", account: account)
            XCTAssertEqual(result.failed, [])
            let sent = band.received.filter { $0.service == 0x1A }
            XCTAssertEqual(sent.map(\.tags.tags), expected)
            XCTAssertTrue(sent.allSatisfy { $0.command == 0x05 && $0.isEncrypted && $0.tags.text(0x01) == FakeBand.account })
        }
    }

    func testCountryCodeNeverLeavesThePhone() async throws {
        let band = try await makePairedBand()
        band.commands[0x1A] = Array(0x01...0x0F)
        band.capabilities = Set(0..<256)
        _ = try await band.session.setUp(bandName: FakeBand.name, account: account)
        let country = HuaweiTLV().with(0x01, Array("MX".utf8))
        let writes = band.writes.count
        band.session.send(0x1A, 0x0A, country)
        band.session.send(0x1A, 0x0A, country, encrypted: false)
        for encrypted in [true, false] {
            await XCTAssertThrowsAsync({ _ = try await band.session.request(0x1A, 0x0A, country, label: "País", encrypted: encrypted) }) {
                guard case HuaweiSessionError.forbidden = $0 else { return XCTFail("\($0)") }
            }
        }
        await XCTAssertThrowsAsync({ _ = try await band.session.command(0x1A, 0x0A, country, label: "País") })
        XCTAssertEqual(band.writes.count, writes)
        XCTAssertEqual(band.messages(0x1A, 0x0A).count, 0)
    }

    func testConnectStatusGoesOutOncePerConnection() async throws {
        let band = try await makePairedBand()
        _ = try await band.session.setUp(bandName: "", account: account)
        _ = try await band.session.setUp(bandName: "", account: account)
        for _ in 0..<3 { try await band.session.connectStatus() }
        XCTAssertEqual(band.messages(0x01, 0x35).map { $0.tags[0x01] }, [[1]])

        band.reconnect()
        try await band.session.pair(band: "band")
        _ = try await band.session.setUp(bandName: "", account: account)
        XCTAssertEqual(band.messages(0x01, 0x35).count, 2)
    }

    func testARefusedOrUnansweredStepDoesNotStopTheOthers() async throws {
        let band = try await makePairedBand(timeScale: 0.05)
        band.refused = [[0x01, 0x05]: 0x186A3, [0x01, 0x31]: 0x186A4]
        band.silent = [[0x01, 0x30]]
        let result = try await band.session.setUp(bandName: "", account: account)
        XCTAssertEqual(result.failed, ["Hora", "Ajustes", "Acuerdos"])
        XCTAssertNotNil(result.capabilities)
        let sent = band.received.map(\.id)
        for step in [[0x1A, 0x05], [0x01, 0x3F], [0x01, 0x3E], [0x01, 0x3D], [0x01, 0x35]] as [[UInt8]] { XCTAssertTrue(sent.contains(step), "\(step)") }
        XCTAssertTrue(band.session.isPaired)
    }

    func testSilenceIsNotARefusalOfTheAccount() async throws {
        for isSilent in [true, false] {
            let band = try await makePairedBand(timeScale: 0.02)
            if isSilent { band.silent = [[0x1A, 0x05]] } else { band.refused = [[0x1A, 0x05]: 0x186A4] }
            let result = try await band.session.setUp(bandName: "", account: account)
            XCTAssertEqual(result.failed, [SetupResult.account])
            XCTAssertEqual(result.refused, isSilent ? [] : [SetupResult.account])
        }
    }

    func testRefusedCapabilitiesAreNotABandThatCanDoNothing() async throws {
        let teller = try await makePairedBand()
        let known = try await teller.session.capabilities()
        for question in [[0x01, 0x02], [0x01, 0x03]] as [[UInt8]] {
            let band = try await makePairedBand()
            band.refused = [question: 0x186A4]
            let result = try await band.session.setUp(bandName: "", account: account, known: known)
            XCTAssertEqual(result.failed, ["Capacidades"])
            XCTAssertNil(result.capabilities)
            XCTAssertEqual(band.messages(0x1A, 0x05).count, 1)
        }
    }

    func testWhatTheBandSaidLastTimeServesWhenItDoesNotSayItNow() async throws {
        let teller = try await makePairedBand()
        let known = try await teller.session.capabilities()
        for (capabilities, isSent) in [(known, true), (nil, false)] as [(BandCapabilities?, Bool)] {
            let band = try await makePairedBand(timeScale: 0.02)
            band.silent = [[0x01, 0x02]]
            let result = try await band.session.setUp(bandName: "", account: account, known: capabilities)
            XCTAssertEqual(result.failed.first, "Capacidades")
            XCTAssertNil(result.capabilities)
            XCTAssertEqual(band.messages(0x01, 0x02).count, 2)
            XCTAssertEqual(band.messages(0x1A, 0x05).count, isSent ? 1 : 0)
        }
    }

    func testLosingTheConnectionStopsTheSetup() async throws {
        for step in [[0x01, 0x07], [0x01, 0x03], [0x1A, 0x05], [0x01, 0x31], [0x01, 0x35]] as [[UInt8]] {
            let band = try await makePairedBand()
            band.goesAwayOn = step
            await XCTAssertThrowsAsync({ _ = try await band.session.setUp(bandName: "", account: account) }) { assertDisconnected($0) }
            XCTAssertEqual(band.received.last?.id, step)
        }
    }

    // HuaweiUtil.getTimeAndZoneId
    func testTimeCarriesTheOffsetAsTheBandReadsIt() throws {
        let noon = date("2026-12-22T12:00:00Z")
        for (seconds, expected) in [(0, [0, 0]), (3600, [1, 0]), (19800, [5, 30]), (-21600, [134, 0]), (-12600, [131, 0xE2])] as [(Int, [UInt8])] {
            let tlv = PairingSetup.time(noon, timeZone: TimeZone(secondsFromGMT: seconds)!)
            let tags = try XCTUnwrap(Tags(tlv.serialize()))
            XCTAssertEqual(tags.number(0x01), unix("2026-12-22T12:00:00Z"))
            XCTAssertEqual(tags[0x02], expected, "\(seconds)")
        }
    }

    func testTheBandsOwnQuestionsAreAnswered() async throws {
        let band = try await makePairedBand()
        band.send(0x01, 0x10, Wire.tlv([0x08: [], 0x11: [], 0x0F: []]))
        band.send(0x01, 0x38, Wire.tlv([0x01: [0, 1]]))
        await band.settle()
        let phone = try XCTUnwrap(band.messages(0x01, 0x10).first?.tags)
        XCTAssertEqual(phone.tags, [0x08, 0x11])
        XCTAssertEqual(phone.text(0x08), "14")
        let permission = try XCTUnwrap(band.messages(0x01, 0x38).first?.tags)
        XCTAssertEqual(permission[0x01], [0, 1])
        XCTAssertEqual(permission[0x02], [0, 0])

        // Its acknowledgements are not questions: an answer would go back and forth for ever
        band.send(0x01, 0x10, Wire.tlv([0x7F: Wire.be(FakeBand.success, 4)]))
        band.send(0x01, 0x38, Wire.tlv([0x7F: Wire.be(0x186A4, 4)]))
        await band.settle()
        XCTAssertEqual(band.received.count, 2)
        XCTAssertEqual(band.complaints, [])
    }
}
