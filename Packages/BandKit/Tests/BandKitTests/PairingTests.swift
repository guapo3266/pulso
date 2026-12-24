import XCTest
@testable import BandKit

@MainActor
final class PairingTests: XCTestCase {
    func testTheFirstPacketIsTheOneABand10Accepts() async throws {
        let band = makeBand()
        try await band.session.pair(band: "band")
        // Known-good packet of FINDINGS.md, 6.1
        XCTAssertEqual(band.firstWrite, Wire.bytes("5a000b0001010100020003000400f13b"))
    }

    func testFirstPairingEndsInAnEncryptedSessionWithEveryCipher() async throws {
        for link in FakeBand.Link.allCases {
            let band = makeBand(link)
            XCTAssertFalse(band.session.hasPairing(for: "band"))
            try await band.session.pair(band: "band")

            XCTAssertTrue(band.session.isPaired)
            XCTAssertEqual(band.identity.authToken(for: "band"), FakeBand.newKey)
            XCTAssertEqual(band.stages, [.negotiating, .confirmOnBand, .authenticating])
            // The ID is 32 upper-case hexadecimal digits in text, not 16 bytes
            XCTAssertNotNil(String(decoding: band.phoneId, as: UTF8.self).range(of: "^[0-9A-F]{32}$", options: .regularExpression))
            // Both directions
            let level = try await band.session.battery()
            XCTAssertEqual(level, 76)
            XCTAssertEqual(band.messages(0x01, 0x08).map(\.isEncrypted), [true])
            XCTAssertEqual(band.complaints, [], "\(link)")
        }
    }

    func testHandshakeGoesOutInSlicesTheBandAccepts() async throws {
        let band = makeBand()
        try await band.session.pair(band: "band")
        XCTAssertGreaterThan(band.messages(0x01, 0x28).map(\.frames).max() ?? 0, 1)
        XCTAssertLessThanOrEqual(band.writes.max() ?? .max, FakeBand.slice)
    }

    func testReconnectingUsesTheSavedKeyAndAsksForNoPIN() async throws {
        for link in FakeBand.Link.allCases {
            let band = makeBand(link)
            try await band.session.pair(band: "band")
            let phone = band.phoneId
            let firstKey = band.sessionKey
            band.reconnect()
            band.forgetMessages()
            XCTAssertFalse(band.session.isPaired)

            try await band.session.pair(band: "band")
            XCTAssertEqual(band.messages(0x01, 0x2C).count, 0)
            XCTAssertEqual(band.messages(0x01, 0x28).map { $0.tags[0x02] }, [[2], [2], [2]])
            XCTAssertEqual(band.stages, [.negotiating, .authenticating])
            XCTAssertEqual(band.phoneId, phone)
            XCTAssertNotEqual(band.sessionKey, firstKey)
            let level = try await band.session.battery()
            XCTAssertEqual(level, 76)
            XCTAssertEqual(band.complaints, [])
        }
    }

    func testABandThatForgotThisPhoneMeansPairingReplaced() async throws {
        let band = makeBand()
        try await band.session.pair(band: "band")
        band.reconnect()
        band.key = nil
        band.saysGroupError = true
        await XCTAssertThrowsAsync({ try await band.session.pair(band: "band") }) { assertPairingReplaced($0) }
        XCTAssertFalse(band.session.isPaired)
    }

    func testABandWithAnotherKeyMeansPairingReplaced() async throws {
        let band = makeBand()
        try await band.session.pair(band: "band")
        band.reconnect()
        band.key = [UInt8](repeating: 3, count: 32)
        await XCTAssertThrowsAsync({ try await band.session.pair(band: "band") }) { assertPairingReplaced($0) }
        XCTAssertFalse(band.session.isPaired)

        // Once forgotten, pairing starts over with the PIN
        band.session.forgetPairing(for: "band")
        band.reconnect()
        try await band.session.pair(band: "band")
        XCTAssertTrue(band.session.isPaired)
        XCTAssertEqual(band.identity.authToken(for: "band"), FakeBand.newKey)
    }

    // Link, negotiation, PIN, four steps to authenticate, three to bind: the band goes away at each of them
    func testAKeyFromAnUnfinishedPairingIsNotSaved() async throws {
        for last in 1...10 {
            let band = makeBand()
            band.goesAwayAfter = last
            await XCTAssertThrowsAsync({ try await band.session.pair(band: "band") }) { assertDisconnected($0) }
            XCTAssertEqual(band.received.count, last)
            XCTAssertFalse(band.session.hasPairing(for: "band"), "after message \(last)")
            XCTAssertFalse(band.session.isPaired)

            band.reconnect()
            try await band.session.pair(band: "band")
            XCTAssertEqual(band.identity.authToken(for: "band"), FakeBand.newKey)
        }
    }

    func testABandThatDoesNotKnowThePINIsRejected() async throws {
        let band = makeBand()
        band.pinOnTheWire = "111111"
        await XCTAssertThrowsAsync({ try await band.session.pair(band: "band") }) {
            guard case HuaweiAuthError.tokenMismatch = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertFalse(band.session.hasPairing(for: "band"))
    }

    func testABandThatCannotProveTheKeyInStepTwoIsRejected() async throws {
        let band = makeBand()
        band.lastStepIsWrong = true
        await XCTAssertThrowsAsync({ try await band.session.pair(band: "band") }) {
            guard case HuaweiAuthError.tokenMismatch = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertFalse(band.session.hasPairing(for: "band"))
    }

    func testASilentBandEndsInATimeoutAtEveryStep() async throws {
        for step in [[0x01, 0x01], [0x01, 0x33], [0x01, 0x2C], [0x01, 0x28]] as [[UInt8]] {
            let band = makeBand(timeScale: 0.005)
            band.silent = [step]
            await XCTAssertThrowsAsync({ try await band.session.pair(band: "band") }) { assertTimeout($0) }
            XCTAssertFalse(band.session.isPaired)
        }
    }

    func testNothingIsSentEncryptedBeforePairing() async throws {
        let band = makeBand()
        await XCTAssertThrowsAsync({ _ = try await band.session.battery() })
        XCTAssertEqual(band.writes, [])
    }
}
