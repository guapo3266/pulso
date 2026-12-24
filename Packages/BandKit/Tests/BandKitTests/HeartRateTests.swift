import XCTest
@testable import BandKit

@MainActor
final class HeartRateTests: XCTestCase {
    private func reading(_ values: [[UInt8]], outer: UInt8 = 0x81, inner: UInt8 = 0x82) -> [UInt8] {
        Wire.tlv([outer: values.flatMap { value in Wire.tlv([inner: Wire.tlv([0x03: value, 0x04: Wire.be(unix("2026-12-22T12:00:00Z"), 4), 0x05: [99]])]) }])
    }

    private func types(_ band: FakeBand) -> [[UInt8]?] { band.messages(0x19, 0x01).map { $0.tags[0x01] } }

    func testOpensWithTypeOneAndReadsBothContainers() async throws {
        let band = try await makePairedBand()
        var samples: [HeartRateStream.Sample] = []
        band.session.onHeartRate = { samples.append($0) }
        try await band.session.startHeartRate()
        band.send(0x19, 0x03, reading([[72], [0, 73]]))
        band.send(0x19, 0x03, reading([[180]], outer: 0x01, inner: 0x02))
        await band.settle()

        XCTAssertEqual(types(band), [[1]])
        XCTAssertEqual(samples.map(\.bpm), [72, 73, 180])
        XCTAssertEqual(samples.first, HeartRateStream.Sample(bpm: 72, time: date("2026-12-22T12:00:00Z"), confidence: 99))
        // 0x05 is the RR stream, which a Band 10 answers with an error
        XCTAssertEqual(Set(band.received.map(\.id)), [[0x19, 0x01]])
        XCTAssertEqual(band.complaints, [])
    }

    func testAbsurdValuesAreLeftOut() async throws {
        let band = try await makePairedBand()
        var beats: [Int] = []
        band.session.onHeartRate = { beats.append($0.bpm) }
        try await band.session.startHeartRate()
        band.send(0x19, 0x03, reading([[0], [29], [241], [255], [1, 0x2C], [], [60]]))
        band.send(0x19, 0x03, Wire.tlv([0x81: [0x82, 0x7F, 0x03]]))
        band.send(0x19, 0x03, Wire.tlv([0x7F: Wire.be(FakeBand.success, 4)]))
        // No time: the moment it arrives counts
        band.send(0x19, 0x03, Wire.tlv([0x81: Wire.tlv([0x82: Wire.tlv([0x03: [61], 0x04: Wire.be(0, 4)])])]))
        await band.settle()
        XCTAssertEqual(beats, [60, 61])
    }

    func testARefusalIsAnErrorButSilenceIsNot() async throws {
        let refusing = try await makePairedBand()
        refusing.refused = [[0x19, 0x01]: 0x1EC38]
        await XCTAssertThrowsAsync({ try await refusing.session.startHeartRate() }) { assertWatchError($0) }

        let silent = try await makePairedBand(timeScale: 0.01)
        silent.silent = [[0x19, 0x01]]
        try await silent.session.startHeartRate()
    }

    func testClosesWithTwoAndOnceWithFourIfReadingsGoOn() async throws {
        let band = try await makePairedBand()
        var beats: [Int] = []
        band.session.onHeartRate = { beats.append($0.bpm) }
        try await band.session.startHeartRate()
        let packet = HuaweiPacket(serviceId: 0x19, commandId: 0x03, body: reading([[70]]))
        let closed = Date()
        band.session.stopHeartRate(now: closed)
        band.session.stopHeartRate(now: closed.addingTimeInterval(1))
        for second in stride(from: 0.0, through: 4.9, by: 0.7) { band.session.handleHeartRate(packet, now: closed.addingTimeInterval(second)) }
        XCTAssertEqual(types(band), [[1], [2]])
        for second in 5...60 { band.session.handleHeartRate(packet, now: closed.addingTimeInterval(TimeInterval(second))) }
        XCTAssertEqual(types(band), [[1], [2], [4]])
        XCTAssertEqual(beats, [])
        await band.settle()
        XCTAssertEqual(band.complaints, [])
    }

    func testSecondCloseComesFromTheReadingsThemselves() async throws {
        let band = try await makePairedBand()
        try await band.session.startHeartRate()
        band.session.stopHeartRate(now: Date().addingTimeInterval(-6))
        band.send(0x19, 0x03, reading([[70]]))
        band.send(0x19, 0x03, reading([[71]]))
        await band.settle()
        XCTAssertEqual(types(band), [[1], [2], [4]])
    }

    func testABandThatClosesIsAskedOnlyOnceAndCanBeOpenedAgain() async throws {
        let band = try await makePairedBand()
        var beats: [Int] = []
        band.session.onHeartRate = { beats.append($0.bpm) }
        try await band.session.startHeartRate()
        band.session.stopHeartRate()
        await band.settle()
        try await band.session.startHeartRate()
        band.send(0x19, 0x03, reading([[66]]))
        await band.settle()
        XCTAssertEqual(types(band), [[1], [2], [1]])
        XCTAssertEqual(beats, [66])
    }

    func testBothClosingsGoOutWhenThereIsNoTimeToWait() async throws {
        let band = try await makePairedBand()
        band.session.stopHeartRateForGood()
        try await band.session.startHeartRate()
        band.session.stopHeartRate()
        band.session.stopHeartRateForGood()
        band.session.stopHeartRateForGood()
        await band.settle()
        XCTAssertEqual(types(band), [[1], [2], [4]])
    }

    func testABandThatNeverClosesIsReportedOnce() async throws {
        let band = try await makePairedBand()
        var stuck = 0
        band.session.onHeartRateStuck = { stuck += 1 }
        let packet = HuaweiPacket(serviceId: 0x19, commandId: 0x03, body: reading([[70]]))
        let closed = Date()
        band.session.stopHeartRate(now: closed)
        for second in 0...60 { band.session.handleHeartRate(packet, now: closed.addingTimeInterval(TimeInterval(second))) }
        XCTAssertEqual(stuck, 1)
        XCTAssertEqual(types(band), [[2], [4]])
    }

    func testNothingIsClosedWithoutAConnection() {
        let band = makeBand()
        band.session.stopHeartRate()
        XCTAssertEqual(band.writes, [])
    }
}
