import XCTest
@testable import BandKit

// The watches from before HiChain: HiChain Lite and the legacy pairing
@MainActor
final class BondingTests: XCTestCase {
    private let account = AccountID(FakeBand.account)!
    private let mac = MACAddress(FakeBand.mac)!
    private static let older: [FakeBand.Link] = [.lite, .legacy, .legacyGCM]

    // One that has all it needs to pair
    private func makeOlder(_ link: FakeBand.Link, timeScale: Double = 1) -> FakeBand {
        let band = makeBand(link, timeScale: timeScale)
        if link.isLegacy { band.identity.setMAC(mac, for: "band") }
        return band
    }

    private func pair(_ band: FakeBand) async throws { try await band.session.pair(band: "band") }

    private func ids(_ band: FakeBand) -> [UInt8] {
        XCTAssertTrue(band.received.allSatisfy { $0.service == 0x01 })
        return band.received.map(\.command)
    }

    private func assertNeedsMAC(_ error: Error, isWrong: Bool, file: StaticString = #filePath, line: UInt = #line) {
        guard case HuaweiSessionError.needsMAC(isWrong: isWrong) = error else { return XCTFail("\(error)", file: file, line: line) }
    }

    private func assertMismatch(_ error: Error, file: StaticString = #filePath, line: UInt = #line) {
        guard case HuaweiAuthError.tokenMismatch = error else { return XCTFail("\(error)", file: file, line: line) }
    }

    // MARK: - First pairing

    func testFirstPairingInEveryVariant() async throws {
        let variants: [(FakeBand.Link, UInt8, UInt8)] = [(.lite, 1, 0), (.lite, 1, 1), (.legacy, 1, 0), (.legacy, 2, 0), (.legacy, 3, 0), (.legacy, 4, 0),
                                                         (.legacyGCM, 1, 0), (.legacyGCM, 3, 0)]
        for (link, version, algorithm) in variants {
            let band = makeOlder(link)
            band.authVersion = version
            band.authAlgorithm = algorithm
            XCTAssertFalse(band.session.hasPairing(for: "band"))
            try await pair(band)

            XCTAssertTrue(band.session.isPaired)
            XCTAssertTrue(band.session.isBonded)
            XCTAssertTrue(band.session.hasPairing(for: "band"))
            XCTAssertNil(band.identity.authToken(for: "band"))
            XCTAssertEqual(band.identity.bond(for: "band")?.secret, band.key)
            XCTAssertEqual(ids(band), link == .lite ? [0x01, 0x33, 0x2C, 0x13, 0x0F, 0x0E, 0x08] : [0x01, 0x13, 0x0F, 0x0E, 0x08])
            XCTAssertEqual(band.stages, [.negotiating, .confirmOnBand, .authenticating])
            let level = try await band.session.battery()
            XCTAssertEqual(level, 76)
            XCTAssertEqual(band.complaints, [], "\(link) \(version) \(algorithm)")
        }
    }

    func testTheKeyIsNotGivenToAWatchThatCannotAnswer() async throws {
        for link in Self.older {
            let band = makeOlder(link)
            band.lastStepIsWrong = true
            await XCTAssertThrowsAsync({ try await pair(band) }) { assertMismatch($0) }
            XCTAssertEqual(ids(band).last, 0x13)
            XCTAssertNil(band.identity.bond(for: "band"))
            XCTAssertFalse(band.session.isPaired)
        }
    }

    func testAFirstPairingThatFailsIsNotAReplacedOne() async throws {
        for link in Self.older {
            for step in [0x13, 0x0F, 0x0E, 0x08] as [UInt8] {
                for isSilent in [true, false] {
                    let band = makeOlder(link, timeScale: 0.02)
                    if isSilent { band.silent = [[0x01, step]] } else { band.refused = [[0x01, step]: 0x186A4] }
                    await XCTAssertThrowsAsync({ try await pair(band) }) {
                        if case HuaweiAuthError.pairingReplaced = $0 { XCTFail("\(link) \(step)") }
                        if link.isLegacy, step == 0x0E || step == 0x08 { assertNeedsMAC($0, isWrong: true) }
                    }
                    XCTAssertFalse(band.session.isPaired)
                    XCTAssertFalse(band.session.isBonded)
                    XCTAssertFalse(band.session.hasPairing(for: "band"))

                    band.silent = []
                    band.refused = [:]
                    band.reconnect()
                    try await pair(band)
                    XCTAssertTrue(band.session.hasPairing(for: "band"))
                }
            }
        }
    }

    // The watch may have taken the key when the connection goes: the next time it has to be the same one
    func testTheKeyIsSavedBeforeItIsSent() async throws {
        for link in Self.older {
            let band = makeOlder(link)
            band.goesAwayOn = [0x01, 0x0E]
            await XCTAssertThrowsAsync({ try await pair(band) }) { assertDisconnected($0) }
            let saved = try XCTUnwrap(band.identity.bond(for: "band"))
            XCTAssertFalse(saved.isProven)
            XCTAssertFalse(band.session.hasPairing(for: "band"))

            band.reconnect()
            try await pair(band)
            XCTAssertEqual(band.key, saved.secret)
        }
    }

    func testWithoutTheKeychainThereIsNoPairing() async throws {
        final class Refusing: SecretBackend {
            func read(_ key: String) -> String? { nil }
            func write(_ value: String, for key: String) -> Bool { false }
            func delete(_ key: String) {}
        }
        for link in Self.older {
            let defaults = scratchDefaults()
            let band = FakeBand(link, identity: BandIdentityStore(credentials: CredentialStore(secure: Refusing(), legacy: defaults)))
            band.session.advertisedMAC = mac
            await XCTAssertThrowsAsync({ try await pair(band) }) {
                guard case HuaweiAuthError.crypto = $0 else { return XCTFail("\($0)") }
            }
            XCTAssertEqual(band.messages(0x01, 0x0E).count, 0)
            XCTAssertEqual(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("bond.") || $0.hasPrefix("mac.") }, [])
        }
    }

    // MARK: - With a saved key

    func testReconnectingAsksForNothing() async throws {
        for link in Self.older {
            let band = makeOlder(link)
            try await pair(band)
            let key = band.key
            // The address is only for handing the key over
            band.identity.forgetMAC(for: "band")
            for _ in 0..<3 {
                band.reconnect()
                XCTAssertFalse(band.session.isBonded)
                band.forgetMessages()
                try await pair(band)
                XCTAssertEqual(ids(band), link == .lite ? [0x01, 0x33, 0x13, 0x0F, 0x0E, 0x08] : [0x01, 0x13, 0x0F, 0x08])
                XCTAssertEqual(band.stages, [.negotiating, .authenticating])
                XCTAssertEqual(band.key, key)
            }
            XCTAssertEqual(band.complaints, [])
        }
    }

    func testAWatchThatLostTheKeyMeansPairingReplaced() async throws {
        // Another phone paired it, or it was reset: a new PIN for one, no bond for the other
        for link in Self.older {
            let band = makeOlder(link)
            try await pair(band)
            // The legacy one says now that it has it
            band.reconnect()
            try await pair(band)
            XCTAssertEqual(band.identity.bond(for: "band")?.wasRecognized, link.isLegacy)
            band.reconnect()
            band.forgetMessages()
            let old = band.key
            band.key = nil
            (band.pinInside, band.pinOnTheWire) = ("775533", "775533")
            await XCTAssertThrowsAsync({ try await pair(band) }) { assertPairingReplaced($0) }
            XCTAssertFalse(band.session.isPaired)
            XCTAssertFalse(band.session.isBonded)
            XCTAssertEqual(band.messages(0x01, 0x0E).count, 0)

            // Once forgotten, it starts over by itself: the address is still there
            band.session.forgetPairing(for: "band")
            XCTAssertFalse(band.session.hasPairing(for: "band"))
            band.reconnect()
            try await pair(band)
            XCTAssertNotEqual(band.key, old)
            XCTAssertEqual(band.identity.bond(for: "band")?.secret, band.key)
            XCTAssertEqual(band.complaints, [])
        }
    }

    func testAWatchThatNeverSaysItHasTheKeyGetsItAgain() async throws {
        for link in [FakeBand.Link.legacy, .legacyGCM] {
            let band = makeOlder(link)
            band.neverSaysBonded = true
            try await pair(band)
            let key = band.key
            for _ in 0..<2 {
                band.reconnect()
                band.forgetMessages()
                try await pair(band)
                XCTAssertEqual(ids(band), [0x01, 0x13, 0x0F, 0x0E, 0x08])
                XCTAssertEqual(band.stages, [.negotiating, .authenticating])
                XCTAssertEqual(band.key, key)
                XCTAssertEqual(band.identity.bond(for: "band")?.wasRecognized, false)
            }
            XCTAssertEqual(band.complaints, [])
        }
    }

    func testAKeyThatCannotBeGivenAgainMeansPairingReplaced() async throws {
        for badKey in FakeBand.BadKey.allCases where badKey != .hangsUp {
            let band = makeOlder(.legacy, timeScale: 0.02)
            band.neverSaysBonded = true
            band.badKey = badKey
            try await pair(band)
            band.reconnect()
            band.identity.setMAC(MACAddress("02:5E:10:9B:C4:7B")!, for: "band")
            await XCTAssertThrowsAsync({ try await pair(band) }) { assertPairingReplaced($0) }
            XCTAssertFalse(band.session.isPaired)

            band.reconnect()
            band.forgetMessages()
            band.identity.forgetMAC(for: "band")
            await XCTAssertThrowsAsync({ try await pair(band) }) { assertPairingReplaced($0) }
            XCTAssertEqual(ids(band), [0x01, 0x13, 0x0F])
        }
    }

    func testAWatchWithAnotherKeyMeansPairingReplaced() async throws {
        for link in [FakeBand.Link.legacy, .legacyGCM] {
            let band = makeOlder(link, timeScale: 0.02)
            try await pair(band)
            band.reconnect()
            band.key = [UInt8](repeating: 3, count: 16)
            await XCTAssertThrowsAsync({ try await pair(band) }) { assertPairingReplaced($0) }
            XCTAssertFalse(band.session.isPaired)
        }
        let band = makeOlder(.lite)
        try await pair(band)
        band.reconnect()
        band.refused = [[0x01, 0x0E]: 0x186A4]
        await XCTAssertThrowsAsync({ try await pair(band) }) { assertPairingReplaced($0) }
    }

    func testLosingTheConnectionSaysNothingAboutTheSavedKey() async throws {
        for link in Self.older {
            let band = makeOlder(link)
            try await pair(band)
            for step in [0x01, 0x13, 0x0F, 0x08] as [UInt8] {
                band.reconnect()
                band.goesAwayOn = [0x01, step]
                await XCTAssertThrowsAsync({ try await pair(band) }) { assertDisconnected($0) }
                XCTAssertTrue(band.session.hasPairing(for: "band"))
            }
        }
    }

    // MARK: - The address

    func testWithoutTheAddressNothingIsTried() async throws {
        let band = makeBand(.legacy)
        await XCTAssertThrowsAsync({ try await pair(band) }) { assertNeedsMAC($0, isWrong: false) }
        XCTAssertEqual(ids(band), [0x01])

        band.reconnect()
        band.identity.setMAC(mac, for: "band")
        try await pair(band)
        XCTAssertTrue(band.session.isPaired)
    }

    func testAWrongAddressIsAskedForAgain() async throws {
        for link in [FakeBand.Link.legacy, .legacyGCM] {
            for badKey in [FakeBand.BadKey.refuses, .saysNothing, .takesRubbish] {
                let band = makeBand(link, timeScale: 0.02)
                band.badKey = badKey
                band.identity.setMAC(MACAddress("02:5E:10:9B:C4:7B")!, for: "band")
                await XCTAssertThrowsAsync({ try await pair(band) }) { assertNeedsMAC($0, isWrong: true) }
                XCTAssertFalse(band.session.isPaired)
                XCTAssertFalse(band.session.hasPairing(for: "band"))

                // With rubbish for a key the watch says that it is bonded, and is given the good one all the same
                band.reconnect()
                band.identity.setMAC(mac, for: "band")
                try await pair(band)
                XCTAssertEqual(band.identity.bond(for: "band")?.secret, band.key)
            }
        }
    }

    // The app tells it from any other cut by this
    func testHangingUpOnTheKeyIsKnownAsSuch() async throws {
        let band = makeOlder(.legacy)
        band.silent = [[0x01, 0x0E]]
        let pairing = Task { try await pair(band) }
        while band.messages(0x01, 0x0E).isEmpty { await Task.yield() }
        XCTAssertTrue(band.session.isTryingMAC)
        band.disconnect()
        XCTAssertFalse(band.session.isTryingMAC)
        await XCTAssertThrowsAsync({ try await pairing.value }) { assertDisconnected($0) }

        band.reconnect()
        band.silent = []
        band.badKey = .hangsUp
        band.identity.setMAC(MACAddress("02:5E:10:9B:C4:7B")!, for: "band")
        await XCTAssertThrowsAsync({ try await pair(band) }) { assertDisconnected($0) }
    }

    func testAnAdvertisedAddressIsKeptOnceItHasWorked() async throws {
        let band = makeBand(.legacy)
        band.session.advertisedMAC = mac
        try await pair(band)
        XCTAssertEqual(band.identity.mac(for: "band"), mac)
        band.disconnect()
        XCTAssertNil(band.session.advertisedMAC)
        band.identity.forgetMAC(for: "band")
        XCTAssertNil(band.identity.mac(for: "band"))
    }

    func testAnAddressHoweverItIsWritten() {
        for text in ["9C:56:36:D0:CC:B8", "9c5636d0ccb8", " 9C-56-36-d0-CC-B8\n", "9c 56 36 d0 cc b8"] {
            XCTAssertEqual(MACAddress(text)?.text, "9C:56:36:D0:CC:B8", text)
        }
        for text in ["", "9C:56:36:D0:CC", "9C:56:36:D0:CC:B8:00", "9C:56:36:D0:CC:BG", "+C:56:36:D0:CC:B8", "９C5636D0CCB8", "9C.56.36.D0.CC.B8"] {
            XCTAssertNil(MACAddress(text), text)
        }
    }

    func testAnAddressIsToldByTheEndOfTheName() {
        let address = Wire.bytes("9C5636D0CCB8")
        let name = "HUAWEI WATCH GT-CB8"
        XCTAssertEqual(MACAddress(advertised: [0x7D, 0x02, 0x01] + address + [0xFF], name: name)?.bytes, address)
        XCTAssertEqual(MACAddress(advertised: [0x7D, 0x02] + address.reversed(), name: name)?.bytes, address)
        for (data, name) in [([0x7D, 0x02] + address, "HUAWEI WATCH GT-CB9"), ([0x7D, 0x02] + address, "HUAWEI WATCH GT"), ([0x7D, 0x02] + address, "CB8"),
                             ([0x7D, 0x02] + address, nil), (Array(address.prefix(5)), name), ([], name)] as [([UInt8], String?)] {
            XCTAssertNil(MACAddress(advertised: data, name: name))
        }
    }

    // MARK: - After pairing

    func testTheSetupLeavesTheAccountOutAndFitsInSlices() async throws {
        for link in Self.older {
            let band = makeOlder(link)
            try await pair(band)
            let result = try await band.session.setUp(bandName: FakeBand.name, account: account)
            XCTAssertEqual(result.failed, [])
            XCTAssertTrue(try XCTUnwrap(result.capabilities).supports(0x1A, 0x05))
            XCTAssertEqual(band.received.filter { $0.service == 0x1A }.count, 0)
            XCTAssertGreaterThan(band.messages(0x01, 0x30).first?.frames ?? 0, 1)
            XCTAssertLessThanOrEqual(band.writes.max() ?? .max, FakeBand.slice)
            XCTAssertEqual(band.complaints, [])
        }
    }

    // The band complains about any IV it has seen, and about any that does not follow the one before
    func testEveryPacketCounts() async throws {
        for link in Self.older {
            let band = makeOlder(link)
            band.ivCount = .max - 3
            for _ in 0..<3 {
                try await pair(band)
                for _ in 0..<4 { _ = try await band.session.battery() }
                band.reconnect()
            }
            XCTAssertLessThan(band.ivCount, 30)
            XCTAssertEqual(band.complaints, [])
        }
        var count: UInt32 = 0x0102_0303
        let ivs = (0..<200).map { _ in Bonding.nextIV(after: &count) }
        XCTAssertEqual(ivs[0].suffix(4), [1, 2, 3, 4])
        XCTAssertEqual(Set(ivs.map { Array($0[..<12]) }).count, 200)
    }

    func testNoSecretInTheLog() async throws {
        for link in Self.older {
            let band = makeOlder(link, timeScale: 0.02)
            try await pair(band)
            let key = try XCTUnwrap(band.key)
            _ = try await band.session.setUp(bandName: FakeBand.name, account: account)
            band.reconnect()
            try await pair(band)
            band.reconnect()
            band.key = nil
            band.pinInside = "775533"
            await XCTAssertThrowsAsync({ try await pair(band) }) { band.session.log(.error, "\($0)") }
            band.session.forgetPairing(for: "band")
            band.reconnect()
            band.refused = [[0x01, 0x0E]: 0x186A4]
            await XCTAssertThrowsAsync({ try await pair(band) }) { band.session.log(.error, "\($0)") }

            let phone = Bonding.phone(deviceId: band.identity.deviceId)
            let secrets = [key, Wire.bytes(FakeBand.mac), Array(FakeBand.mac.utf8), Array(FakeBand.pin.utf8), Array(FakeBand.udid.utf8), phone.serial, phone.mac,
                           band.identity.deviceId, Array(FakeBand.serial.utf8), Array(FakeBand.account.utf8)]
            for text in [band.log.text, band.rawLog.joined(separator: "\n")] {
                for secret in secrets {
                    let hex = secret.map { String(format: "%02X", $0) }
                    for form in ["", " ", ":", "-"].map({ hex.joined(separator: $0) }) + [String(decoding: secret, as: UTF8.self)] where form.count > 3 {
                        XCTAssertFalse(text.localizedCaseInsensitiveContains(form), form)
                    }
                }
            }
            XCTAssertGreaterThan(band.log.entries.count, 40)
        }
    }

    // MARK: - Which way

    func testAWatchOfAnUnknownKindIsLeftAlone() async throws {
        let band = makeBand(.unknown)
        await XCTAssertThrowsAsync({ try await pair(band) }) {
            guard case HuaweiSessionError.unsupported = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(ids(band), [0x01])
    }

    func testABand10HearsWhatItAlwaysDid() async throws {
        let band = makeBand()
        // Things of the older ones make no difference to it
        band.identity.setMAC(mac, for: "band")
        band.session.advertisedMAC = mac
        try await pair(band)
        XCTAssertEqual(ids(band), [0x01, 0x33, 0x2C] + [UInt8](repeating: 0x28, count: 7))
        XCTAssertEqual(band.messages(0x01, 0x33).first?.tags.tags, [0x01, 0x02, 0x05, 0x03, 0x04, 0x06, 0x07])
        XCTAssertEqual(band.messages(0x01, 0x2C).first?.tags.tags, [0x01])
        XCTAssertEqual(band.messages(0x01, 0x28).map { $0.tags[0x02] }, [[1], [1], [1], [1], [2], [2], [2]])
        XCTAssertFalse(band.session.isBonded)
        XCTAssertNil(band.identity.bond(for: "band"))
        _ = try await band.session.setUp(bandName: FakeBand.name, account: account)
        XCTAssertEqual(band.messages(0x1A, 0x05).count, 1)

        band.reconnect()
        band.forgetMessages()
        try await pair(band)
        XCTAssertEqual(ids(band), [0x01, 0x33, 0x28, 0x28, 0x28])
        XCTAssertEqual(band.complaints, [])
    }

    func testLiteOnlyWhereItWasSeenToWork() {
        func link(version: UInt8 = 1, type: UInt8 = 2, algorithm: UInt8 = 0, encryption: UInt8 = 0) -> LinkInfo {
            LinkInfo(HuaweiTLV().with(0x05, [1, version] + Self.server).with(0x07, [type]).with(0x08, [algorithm]).with(0x0C, [encryption]))
        }
        XCTAssertTrue(HiChainLite.supports(link(), authType: 1))
        XCTAssertTrue(HiChainLite.supports(link(algorithm: 1), authType: 2))
        for authType in [-1, 0, 3, 5, 6, 8, 0x186A0] { XCTAssertFalse(HiChainLite.supports(link(), authType: authType)) }
        for other in [link(version: 2), link(type: 1), link(type: 4), link(algorithm: 2), link(encryption: 1)] {
            XCTAssertFalse(HiChainLite.supports(other, authType: 1))
        }
    }

    // MARK: - Numbers worked out apart, with Python's hashlib and hmac from HuaweiCrypto.java

    private static let server = Array(UInt8(16)...31), client = Array(UInt8(32)...47)

    func testLiteNumbers() throws {
        for (algorithm, challenge, key, answer) in [
            (0, "E2A4D416D9534E59910A53D4D0179E3175EDF3C9D8B63A53DC557DFF95A7F937", "4AD1B01315107C2A4744446DA9F5E1AE",
             "8039871590527405CE2800CE48686B53CA405D38EA91F8D89697378E466B9FE3"),
            (1, "86C94EAAB1B88AA6C3910864D7020C3A856D72C2E4669445D524B8493640EB1B", "214E812571DE5DD5D375597214ADACC6",
             "BD43757BD303C5BD4C1DEEB2C540855EBE47ED4E3F28DA687E908B927C21671E"),
        ] as [(UInt8, String, String, String)] {
            let link = LinkInfo(HuaweiTLV().with(0x05, [0, 1] + Self.server).with(0x07, [2]).with(0x08, [algorithm]))
            let result = try HiChainLite.authentication(link: link, pin: Array(0...15), clientNonce: Self.client)
            XCTAssertEqual(result.request.value(0x01), Wire.bytes(challenge))
            XCTAssertEqual(result.request.value(0x02), [0, 1] + Self.client)
            XCTAssertEqual(result.request.value(0x03), [algorithm])
            XCTAssertEqual(result.wrappingKey, Wire.bytes(key))
            XCTAssertEqual(result.answer, Wire.bytes(answer))
        }
    }

    func testLegacyNumbers() throws {
        for (version, challenge, answer, key) in [
            (1, "0E83BCC873E077A462310A4C5BE473F301F1DA87E010C01DB124F15D71842586", "F05A47884B08C5205467E15A5E40BA4D2689383D4094AEF5B39D23F54005FFE7",
             "D55ED91F38F5A1AF182CB374A884B474"),
            (2, "55B17CC36E6E7035A1019DBEE2501C0D7360D352D2A1750B58CB09CD768C2B1B", "C0607FA0251BBF4A4D26BA8D489FAD55A30B53965B8C5406FD3B6F9A605FC23B",
             "CCCDF82EECD3EC5DC8CA0C166C737DDF"),
            (3, "8F5A7E39C89D28E2288ED32E30F653EB15E3E938E8323D2E28E809B5DAD86AA8", "874B026DBF236B50B9D4F9C8BA9095CDBF5621BF3CD22644252D76EEC3CCBAE5",
             "CCCDF82EECD3EC5DC8CA0C166C737DDF"),
            (4, "F0B91FCCB6E5DD01F70C876CF4B094B0F0C5E495A4EADC9402E1D668486A843D", "F05A47884B08C5205467E15A5E40BA4D2689383D4094AEF5B39D23F54005FFE7",
             "CCCDF82EECD3EC5DC8CA0C166C737DDF"),
        ] as [(UInt8, String, String, String)] {
            let link = LinkInfo(HuaweiTLV().with(0x05, [0, version] + Self.server))
            let result = try LegacyPairing.authentication(link: link, clientNonce: Self.client)
            XCTAssertEqual(result.request.serialize(), Wire.tlv([0x01: Wire.bytes(challenge), 0x02: [0, version] + Self.client]))
            XCTAssertEqual(result.answer, Wire.bytes(answer))
            XCTAssertEqual(LegacyPairing.wrappingKey(mac: mac, authVersion: Int(version)), Wire.bytes(key))
        }
        XCTAssertThrowsError(try LegacyPairing.authentication(link: LinkInfo(HuaweiTLV().with(0x05, [0, 1])), clientNonce: Self.client))
    }

    // MARK: - Finding them

    func testBandsAndWatchesAreToldByTheirNames() {
        for name in ["HUAWEI Band 10-1A2", "Huawei Watch GT-CB8", "HONOR Band 5-1A2", "honor band 7-0F3", "HONOR MagicWatch 2-AB1", "HONOR Watch GS 3-12C",
                     "HONOR Watch 4 Pro-9D0"] {
            XCTAssertTrue(isWatchName(name), name)
        }
        for name in ["HONOR 90", "HONOR Magic6 Pro", "HONOR Earbuds X5", "HONOR CHOICE Earbuds", "Mi Band 7", "Apple Watch", ""] {
            XCTAssertFalse(isWatchName(name), name)
        }
    }
}
