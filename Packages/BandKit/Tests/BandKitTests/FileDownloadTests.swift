import XCTest
@testable import BandKit

@MainActor
final class FileDownloadTests: XCTestCase {
    private let from = date("2026-12-21T10:00:00Z")
    private let to = date("2026-12-22T10:00:00Z")
    private let night = (0..<1000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 / 256) }

    // Downloads, checking that what is kept is what comes back and that the band only hears "complete" afterwards
    private func download(_ band: FakeBand, _ kind: FileDownload.Kind = .sleep) async throws -> [UInt8]? {
        var kept: [UInt8]?
        let data = try await band.session.download(kind, from: from, to: to) { bytes in
            await Task.yield()
            XCTAssertEqual(band.messages(0x2C, 0x06).count, 0)
            kept = bytes
        }
        XCTAssertEqual(data, kept)
        return data
    }

    private func requests(_ band: FakeBand) -> [[Int]] {
        band.messages(0x2C, 0x04).map { [$0.tags.number(0x02) ?? -1, $0.tags.number(0x03) ?? -1] }
    }

    private func assertComplete(_ band: FakeBand, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(band.messages(0x2C, 0x06).map { $0.tags[0x02] }, [[1]], file: file, line: line)
        XCTAssertEqual(band.received.last?.id, [0x2C, 0x06], file: file, line: line)
        XCTAssertEqual(band.complaints, [], file: file, line: line)
    }

    private func assertNotComplete(_ band: FakeBand, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(band.messages(0x2C, 0x06).count, 0, file: file, line: line)
    }

    // MARK: - How a download starts

    func testMetadataWithSuccessIsAFileReadyToDownload() async throws {
        for start in [FakeBand.Start.metadataAndSuccess, .metadata] {
            let band = try await makePairedBand()
            band.files = [.sleep(night, start: start)]
            let data = try await download(band)
            XCTAssertEqual(data, night)
            XCTAssertEqual(band.messages(0x2C, 0x07).count, 0)
            assertComplete(band)
        }
    }

    func testRequestsNameTheFileTheTimesAndTheDictionary() async throws {
        let band = try await makePairedBand()
        band.files = [.sleep(night), .stress(night)]
        _ = try await download(band, .sleep)
        let sleep = try XCTUnwrap(band.messages(0x2C, 0x01).first?.tags)
        XCTAssertEqual(sleep.tags, [0x01, 0x02, 0x05, 0x06, 0x0C])
        XCTAssertEqual(sleep.text(0x01), "sequence_data")
        XCTAssertEqual(sleep[0x02], [0x16])
        XCTAssertEqual(sleep[0x05], Wire.be(unix("2026-12-21T10:00:00Z"), 4))
        XCTAssertEqual(sleep[0x06], Wire.be(unix("2026-12-22T10:00:00Z"), 4))
        XCTAssertEqual(sleep.number(0x0C), 700_013)
        XCTAssertEqual(band.messages(0x2C, 0x03).first?.tags.tags, [1, 2, 3, 4, 5])
        XCTAssertEqual(band.messages(0x2C, 0x04).first?.tags.number(0x04), 700_013)

        band.forgetMessages()
        _ = try await download(band, .stress)
        let stress = try XCTUnwrap(band.messages(0x2C, 0x01).first?.tags)
        XCTAssertEqual(stress.tags, [0x01, 0x02, 0x05, 0x06])
        XCTAssertEqual(stress.text(0x01), "rrisqi_data.bin")
        XCTAssertEqual(stress[0x02], [0x10])
        XCTAssertEqual(band.messages(0x2C, 0x04).first?.tags.tags, [1, 2, 3])
        assertComplete(band)
    }

    func testAnOfferAfterSuccessIsAcknowledgedAndDownloaded() async throws {
        let packages = Wire.tlv([0x07: Array("x".utf8), 0x08: Array("com.a".utf8), 0x09: Array("com.b".utf8)])
        let prints = Wire.tlv([0x0A: Array("F1".utf8), 0x0B: Array("F2".utf8)])
        // Tags the band did not send are not in the answer either
        for (more, expected) in [
            ([], [1, 2, 3, 4, 0x0D]),
            (packages, [1, 2, 3, 4, 8, 9, 0x0D]),
            (packages + prints, [1, 2, 3, 4, 8, 9, 0x0A, 0x0B, 0x0D]),
        ] as [([UInt8], [UInt8])] {
            let band = try await makePairedBand()
            band.files = [.sleep(night, start: .successThenOffer(more))]
            let data = try await download(band)
            XCTAssertEqual(data, night)
            XCTAssertEqual(band.messages(0x2C, 0x07).count, 1)
            let answer = try XCTUnwrap(band.messages(0x2C, 0x07).first?.tags)
            XCTAssertEqual(answer.tags, expected)
            XCTAssertEqual(answer.text(0x01), "sequence_data")
            XCTAssertEqual(answer[0x02], [0x16])
            XCTAssertEqual(answer[0x03], [0x16])
            XCTAssertEqual(answer.number(0x04), night.count)
            XCTAssertEqual(answer[0x0D], [0])
            let offered = try XCTUnwrap(Tags(more))
            for tag in [0x08, 0x09, 0x0A, 0x0B] as [UInt8] { XCTAssertEqual(answer[tag], offered[tag]) }
            assertComplete(band)
        }
    }

    func testAnOfferThatNeverComesIsNotNothingNew() async throws {
        let band = try await makePairedBand(timeScale: 0.02)
        band.files = [.sleep(night, start: .success)]
        do {
            _ = try await download(band)
            XCTFail("No offer, no file")
        } catch is FileDownload.NotOffered {}
        XCTAssertEqual(band.received.map(\.id), [[0x2C, 0x01]])
    }

    func testNothingNewIsNotAnErrorAndCompletesNothing() async throws {
        let band = try await makePairedBand()
        band.files = [.sleep(night, start: .code(0x23281))]
        let data = try await download(band)
        XCTAssertNil(data)
        XCTAssertEqual(band.received.map(\.id), [[0x2C, 0x01]])
    }

    func testAnyOtherCodeIsAnError() async throws {
        let band = try await makePairedBand()
        band.files = [.sleep(night, start: .code(0x186A4))]
        await XCTAssertThrowsAsync({ _ = try await download(band) }) { assertWatchError($0) }
        assertNotComplete(band)
        // And it is over: the next one starts normally
        band.files = [.sleep(night)]
        let data = try await download(band)
        XCTAssertEqual(data, night)
    }

    func testALateAnswerAboutAnotherFileIsNotTaken() async throws {
        let band = try await makePairedBand()
        band.files = [.sleep(night)]
        // On its way since before the question
        band.send(0x2C, 0x01, Wire.tlv([0x01: Array("rrisqi_data.bin".utf8), 0x02: [0x10], 0x03: [0x31], 0x04: Wire.be(500, 4)]))
        let data = try await download(band)
        XCTAssertEqual(data, night)
        XCTAssertEqual(band.messages(0x2C, 0x03).map { $0.tags[0x01] }, [[0x16]])
        assertComplete(band)
    }

    func testAnOfferNobodyAskedForIsReported() async throws {
        let band = try await makePairedBand()
        var offered: [FileDownload.File] = []
        band.session.onFileOffered = { offered.append($0.file) }
        band.send(0x2C, 0x07, Wire.tlv([0x01: Array("sequence_data".utf8), 0x02: [0x16], 0x03: [0x16], 0x04: Wire.be(500, 4)]))
        await band.settle()
        XCTAssertEqual(offered.map(\.name), ["sequence_data"])
        XCTAssertEqual(offered.map(\.type), [0x16])
        XCTAssertEqual(band.received.count, 0)
    }

    // MARK: - Blocks

    func testEncryptedAndPlainBlocksWithEveryCipher() async throws {
        for link in FakeBand.Link.allCases {
            for isPlain in [false, true] {
                let band = try await makePairedBand(link)
                var file = FakeBand.File.sleep(night)
                file.isPlain = isPlain
                band.files = [file]
                let data = try await download(band)
                XCTAssertEqual(data, night, "\(link), plain: \(isPlain)")
                XCTAssertEqual(band.messages(0x2C, 0x04).map(\.isEncrypted), [!isPlain])
                assertComplete(band)
            }
        }
    }

    func testRepeatedDisorderedAndOverlappingBlocks() async throws {
        let band = try await makePairedBand()
        var file = FakeBand.File.sleep(night)
        file.pieces = { _, _, _ in
            [.init(offset: 700, count: 300), .init(offset: 0, count: 300), .init(offset: 700, count: 300), .init(offset: 250, count: 200),
             .init(offset: 0, count: 10), .init(offset: 400, count: 350)]
        }
        band.files = [file]
        let data = try await download(band)
        XCTAssertEqual(data, night)
        XCTAssertEqual(requests(band), [[0, 1000]])
        assertComplete(band)
    }

    func testOnlyTheHoleIsAskedForAgain() async throws {
        let band = try await makePairedBand(timeScale: 0.02)
        var file = FakeBand.File.sleep(night)
        file.pieces = { offset, size, before in
            before == 0 ? [.init(offset: 0, count: 300), .init(offset: 450, count: 550)] : [.init(offset: offset, count: size)]
        }
        band.files = [file]
        let data = try await download(band)
        XCTAssertEqual(data, night)
        XCTAssertEqual(requests(band), [[0, 1000], [300, 150]])
        assertComplete(band)
    }

    func testABandThatFallsSilentIsAnError() async throws {
        let band = try await makePairedBand(timeScale: 0.02)
        var file = FakeBand.File.sleep(night)
        file.pieces = { _, _, _ in [] }
        band.files = [file]
        await XCTAssertThrowsAsync({ _ = try await download(band) }) { assertTimeout($0) }
        XCTAssertEqual(requests(band), [[0, 1000], [0, 1000], [0, 1000]])
        assertNotComplete(band)
    }

    func testBlocksOfAnotherFileAreIgnored() async throws {
        let band = try await makePairedBand()
        var file = FakeBand.File.sleep(night)
        file.pieces = { _, _, _ in
            [.init(offset: 0, count: 500), .init(offset: 500, count: 500, file: 0x31), .init(offset: 0, count: 1000, file: 0x17), .init(offset: 500, count: 500)]
        }
        band.files = [file]
        let data = try await download(band)
        XCTAssertEqual(data, night)
        assertComplete(band)
    }

    func testALargeFileIsAskedForInPartsOfTheAllowedSize() async throws {
        let band = try await makePairedBand()
        let large = (0..<10_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 251) }
        band.files = [.sleep(large)]
        let data = try await download(band)
        XCTAssertEqual(data, large)
        XCTAssertEqual(requests(band), [[0, 4096], [4096, 4096], [8192, 1808]])
        assertComplete(band)
    }

    func testAnErrorToABlockRequestEndsTheDownload() async throws {
        let band = try await makePairedBand()
        var file = FakeBand.File.sleep(night)
        file.requestError = 0x186A9
        band.files = [file]
        await XCTAssertThrowsAsync({ _ = try await download(band) }) { assertWatchError($0) }
        XCTAssertEqual(requests(band).count, 1)
        assertNotComplete(band)
    }

    // MARK: - How it ends

    func testABandIsNotToldThatAFileArrivedWhenItCouldNotBeKept() async throws {
        struct DiskFull: Error {}
        let band = try await makePairedBand()
        band.files = [.sleep(night)]
        await XCTAssertThrowsAsync({
            _ = try await band.session.download(.sleep, from: from, to: to) { _ in throw DiskFull() }
        }) { XCTAssertTrue($0 is DiskFull) }
        await band.settle()
        assertNotComplete(band)
        let data = try await download(band)
        XCTAssertEqual(data, night)
    }

    func testAnEmptyFileIsNothingButIsCompleted() async throws {
        let band = try await makePairedBand()
        band.files = [.sleep([])]
        let data = try await band.session.download(.sleep, from: from, to: to) { _ in XCTFail("nothing to keep") }
        XCTAssertNil(data)
        XCTAssertEqual(band.received.map(\.id), [[0x2C, 0x01], [0x2C, 0x06]])
    }

    func testAnImpossibleSizeIsAnErrorAndReservesNothing() async throws {
        for size in [Int(UInt32.max), FileDownload.largestFile + 1] {
            let band = try await makePairedBand()
            var file = FakeBand.File.sleep(night)
            file.announcedSize = size
            band.files = [file]
            await XCTAssertThrowsAsync({ _ = try await download(band) })
            assertNotComplete(band)
        }
        // Eight bytes that would be a negative number
        let negative = HuaweiTLV().with(0x01, [0x61]).with(0x02, [0x16]).with(0x03, [0x16]).with(0x04, [UInt8](repeating: 0xFF, count: 8))
        XCTAssertNil(FileDownload.File(negative))
    }

    func testLosingTheConnectionHalfwayKeepsNothing() async throws {
        for step in [0x01, 0x03, 0x04] as [UInt8] {
            let band = try await makePairedBand()
            band.files = [.sleep(night)]
            band.goesAwayOn = [0x2C, step]
            await XCTAssertThrowsAsync({
                _ = try await band.session.download(.sleep, from: from, to: to) { _ in XCTFail("half a file") }
            }) { assertDisconnected($0) }
            assertNotComplete(band)
        }
    }

    // Between two messages nobody is waiting: the loss of the connection must not go by unheard
    func testAMailboxRemembersAFailureUntilItIsRead() async throws {
        let box = Mailbox<Int>()
        box.push(1)
        box.fail(HuaweiSessionError.disconnected)
        await XCTAssertThrowsAsync({ _ = try await box.next(timeout: 5) }) { assertDisconnected($0) }
        box.push(2)
        let next = try await box.next(timeout: 5)
        XCTAssertEqual(next, 2)
        box.fail(HuaweiSessionError.disconnected)
        box.clear()
        box.push(3)
        let last = try await box.next(timeout: 5)
        XCTAssertEqual(last, 3)
    }
}
