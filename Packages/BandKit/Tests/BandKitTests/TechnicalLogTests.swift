import XCTest
@testable import BandKit

final class TechnicalLogTests: XCTestCase {
    // The ways a value could show up: as it is, and its bytes in hexadecimal
    private static func forms(_ text: String) -> [String] { [text] + forms(Array(text.utf8)) }

    private static func forms(_ bytes: [UInt8]) -> [String] {
        ["", " ", ":", "-", ", "].map { separator in bytes.map { String(format: "%02X", $0) }.joined(separator: separator) }
    }

    @MainActor
    func testAWholeConnectionLeavesNoSecretInTheLog() async throws {
        let band = makeBand()
        try await band.session.pair(band: "band")
        let firstSession = try XCTUnwrap(band.sessionKey)
        let account = try XCTUnwrap(AccountID(FakeBand.account))
        let setup = try await band.session.setUp(bandName: FakeBand.name, account: account)
        band.minutes = [unix("2026-12-22T12:00:00Z") / 60: [0x42, 0, 10, 77]]
        band.files = [.sleep(SleepFile(nights: [SleepFile.night()]).bytes), .stress([])]
        let engine = SyncEngine(session: band.session, store: HistoryStore(folder: scratchFolder()), capabilities: try XCTUnwrap(setup.capabilities))
        _ = try await engine.run(now: date("2026-12-23T08:00:00Z"))
        try await band.session.startHeartRate()
        // Again with the saved key, and with one that is not good any more
        band.reconnect()
        try await band.session.pair(band: "band")
        let secondSession = try XCTUnwrap(band.sessionKey)
        band.reconnect()
        band.key = [UInt8](repeating: 3, count: 32)
        await XCTAssertThrowsAsync({ try await band.session.pair(band: "band") }) { band.session.log(.error, "\($0)") }

        XCTAssertGreaterThan(band.log.entries.count, 60)
        let macBytes = Wire.bytes(FakeBand.mac)
        let secrets: [(String, [String])] = [
            ("account", Self.forms(FakeBand.account) + [account.grouped]),
            ("MAC", Self.forms(FakeBand.mac) + Self.forms(macBytes) + Self.forms(Wire.hex(macBytes))),
            ("serial", Self.forms(FakeBand.serial)),
            ("UDID", Self.forms(FakeBand.udid) + Self.forms(Wire.bytes(FakeBand.udid))),
            ("phone ID", Self.forms(String(decoding: band.phoneId, as: UTF8.self)) + Self.forms(Wire.bytes(String(decoding: band.phoneId, as: UTF8.self)))),
            ("PIN", Self.forms(FakeBand.pin)),
            ("permanent key", Self.forms(FakeBand.newKey) + Self.forms(Wire.hex(FakeBand.newKey))),
            ("session key", Self.forms(firstSession) + Self.forms(secondSession)),
        ]
        // Neither in what is stored nor in what was handed to the log: masking is the second line of defence
        for (place, text) in [("masked", band.log.text), ("raw", band.rawLog.joined(separator: "\n"))] {
            let text = text.lowercased()
            for (name, forms) in secrets {
                for form in forms { XCTAssertFalse(text.contains(form.lowercased()), "\(name) in the \(place) log as \(form)") }
            }
        }
        XCTAssertEqual(band.complaints, [])
    }

    func testAHiddenValueIsMaskedHoweverItIsWritten() {
        let account = FakeAccount.digits
        for text in Self.forms(account).prefix(3) + [AccountID.group(account)] {
            var log = TechnicalLog()
            log.hide(account)
            for written in [text, text.lowercased(), text.uppercased()] { log.append(.info, "x=\(written).") }
            XCTAssertEqual(log.entries.map(\.text), Array(repeating: "x=\(TechnicalLog.mask).", count: 3), text)
        }
    }

    func testAMACIsMaskedWithAnySeparator() {
        let written = ["02:5E:10:9B:C4:7A", "02-5E-10-9B-C4-7A", "025E109BC47A", "02 5E 10 9B C4 7A", "7AC49B105E02"]
        for told in written.prefix(3) {
            var log = TechnicalLog()
            log.hide(told)
            for form in written + written.map({ $0.lowercased() }) { log.append(.info, "MAC \(form)") }
            XCTAssertEqual(Set(log.entries.map(\.text)), ["MAC \(TechnicalLog.mask)"], told)
        }
        // With separators, even before anyone said which one is ours
        var log = TechnicalLog()
        log.append(.info, "02:5e:10:9b:c4:7a y 02-5E-10-9B-C4-7B")
        XCTAssertEqual(log.entries.map(\.text), ["\(TechnicalLog.mask) y \(TechnicalLog.mask)"])
    }

    func testWhatIsAlreadyWrittenIsMaskedWhenAValueBecomesSecret() {
        var log = TechnicalLog()
        log.append(.info, "serie XQ7PB24C18000347")
        log.append(.info, "serie 58513750423234433138303030333437")
        log.append(.info, "nada")
        log.hide("XQ7PB24C18000347")
        XCTAssertEqual(log.entries.map(\.text), ["serie \(TechnicalLog.mask)", "serie \(TechnicalLog.mask)", "nada"])
        XCTAssertFalse(log.text.contains("XQ7PB24C18000347"))
        // Still after saving and opening again
        let copy = TechnicalLog(entries: log.entries)
        XCTAssertEqual(copy.text, log.text)
    }

    func testOrdinaryLinesAreLeftAlone() {
        var log = TechnicalLog()
        log.hide("")
        log.hide("  1 ")
        log.hide(FakeAccount.digits)
        for line in ["→ 01/33 01:1 02:1 05:32", "← 2C/01 7F:4 → 0x23281", "Servicios: 01 02 07 1A", "12:30:45"] {
            log.append(.info, line)
            XCTAssertEqual(log.entries.last?.text, line)
        }
    }

    func testTheOldestLinesGoFirst() {
        var log = TechnicalLog(limit: 3)
        for i in 0..<5 { log.append(.info, "\(i)") }
        XCTAssertEqual(log.entries.map(\.text), ["2", "3", "4"])
    }

    private enum FakeAccount { static let digits = "260086000123456789" }
}
