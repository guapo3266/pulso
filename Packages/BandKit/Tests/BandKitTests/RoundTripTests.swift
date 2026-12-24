import XCTest
@testable import BandKit

// Fixed seeds: a failure can be repeated
final class RoundTripTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func randomTLV(_ random: inout SeededRandom, items: Int = 8, largest: Int = 300) -> [(UInt8, [UInt8])] {
        (0..<Int.random(in: 1...items, using: &random)).map { _ in
            // Tag 0 at the very end would pass for padding
            (UInt8.random(in: 1...255, using: &random), random.bytes(Int.random(in: 0...largest, using: &random)))
        }
    }

    private func bytes(_ items: [(UInt8, [UInt8])]) -> [UInt8] { items.flatMap { Wire.tlv([$0.0: $0.1]) } }

    func testKnownValues() throws {
        XCTAssertEqual(CRC16.compute(Array("123456789".utf8)), 0x31C3)
        XCTAssertEqual(Wire.crc(Array("123456789".utf8)), [0x31, 0xC3])
        for (value, encoded) in [(0, [0]), (126, [0x7E]), (127, [0x7F]), (128, [0x81, 0]), (671, [0x85, 0x1F]), (16384, [0x81, 0x80, 0])] as [(Int, [UInt8])] {
            XCTAssertEqual(VarInt.encode(value), encoded)
            XCTAssertEqual(Wire.length(value), encoded)
        }
        let key = [UInt8](repeating: 0x0B, count: 22), salt = (0..<13).map { UInt8($0) }
        XCTAssertEqual(HCrypto.hkdf(key, salt: salt, info: "hichain_return_key", count: 32), Wire.hkdf(key, salt: salt, info: "hichain_return_key"))
    }

    func testVarInt() {
        var random = SeededRandom(1)
        for _ in 0..<5000 {
            let value = Int.random(in: 0...(1 << Int.random(in: 1...40, using: &random)), using: &random)
            let before = random.bytes(Int.random(in: 0...3, using: &random))
            let encoded = VarInt.encode(value)
            XCTAssertEqual(encoded, Wire.length(value))
            let decoded = VarInt.decode(before + encoded + [0x55], at: before.count)
            XCTAssertEqual(decoded?.value, value)
            XCTAssertEqual(decoded?.size, encoded.count)
            XCTAssertNil(VarInt.decode(Array(encoded.dropLast()), at: 0))
        }
    }

    func testTLV() throws {
        var random = SeededRandom(2)
        for _ in 0..<1000 {
            let items = randomTLV(&random)
            let tlv = items.reduce(HuaweiTLV()) { $0.with($1.0, $1.1) }
            let written = tlv.serialize()
            XCTAssertEqual(written, bytes(items))
            // A trailing NUL is padding of the encryption
            for text in [written, written + [0]] {
                let read = try HuaweiTLV.parse(text)
                XCTAssertEqual(read.items.map(\.tag), items.map { $0.0 })
                XCTAssertEqual(read.items.map(\.value), items.map { $0.1 })
            }
        }
    }

    // Messages of any size in slices of any size, arriving in pieces of any size
    func testFramesInAnyPieces() {
        var random = SeededRandom(3)
        for _ in 0..<150 {
            let slice = Int.random(in: 32...512, using: &random)
            let parser = HuaweiPacketParser()
            var messages: [(UInt8, UInt8, [UInt8])] = []
            var stream: [UInt8] = []
            for _ in 0..<Int.random(in: 1...4, using: &random) {
                // Around the limits of one and two slices, too
                let size = Bool.random(using: &random) ? Int.random(in: 0...2000, using: &random) : slice * Int.random(in: 1...2, using: &random) + Int.random(in: -16...4, using: &random)
                let message = (UInt8.random(in: 0...255, using: &random), UInt8.random(in: 0...255, using: &random), random.bytes(size))
                let frames = HuaweiPacket.serializeSliced(serviceId: message.0, commandId: message.1, body: message.2, sliceSize: slice)
                XCTAssertEqual(frames, Wire.frames(message.0, message.1, message.2, slice: slice))
                XCTAssertLessThanOrEqual(frames.map(\.count).max() ?? 0, slice)
                messages.append(message)
                stream += frames.joined()
            }
            var read: [HuaweiPacket] = []
            while !stream.isEmpty {
                let count = min(stream.count, Int.random(in: 1...300, using: &random))
                for result in parser.feed(Array(stream.prefix(count))) {
                    switch result {
                    case .success(let packet): read.append(packet)
                    case .failure(let error): XCTFail("\(error)")
                    }
                }
                stream.removeFirst(count)
            }
            XCTAssertEqual(read.map(\.serviceId), messages.map { $0.0 })
            XCTAssertEqual(read.map(\.commandId), messages.map { $0.1 })
            XCTAssertEqual(read.map(\.body), messages.map { $0.2 })
        }
    }

    // Whatever slice is lost or damaged, the rest of its message does not pass for another one
    func testAMessageWithoutOneOfItsSlicesIsDropped() {
        var random = SeededRandom(4)
        let body = random.bytes(1000)
        let frames = Wire.frames(0x07, 0x0B, body, slice: 244)
        XCTAssertEqual(frames.count, 5)
        for i in frames.indices {
            for isDamaged in [true, false] {
                var arriving = frames
                if isDamaged { arriving[i][20] ^= 1 } else { arriving.remove(at: i) }
                let parser = HuaweiPacketParser()
                var read: [HuaweiPacket] = []
                for frame in arriving + Wire.frames(0x01, 0x08, body, slice: 244) {
                    for case .success(let packet) in parser.feed(frame) { read.append(packet) }
                }
                // Nobody looks at the counter of the slices (Gadgetbridge neither): one missing in the middle leaves a
                // shorter message, which then cannot be decrypted
                XCTAssertEqual(read.last?.serviceId, 0x01, "slice \(i), damaged: \(isDamaged)")
                XCTAssertEqual(read.last?.body, body, "slice \(i), damaged: \(isDamaged)")
                if isDamaged || i == 0 { XCTAssertEqual(read.count, 1, "slice \(i), damaged: \(isDamaged)") }
                XCTAssertTrue(read.dropLast().allSatisfy { $0.serviceId == 0x07 && $0.commandId == 0x0B && $0.body != body })
            }
        }
    }

    func testEncryptionAgreesWithTheBandInBothDirections() throws {
        var random = SeededRandom(5)
        for _ in 0..<500 {
            let plain = random.bytes(Int.random(in: 0...400, using: &random))
            let key = random.bytes(Bool.random(using: &random) ? 16 : 32), iv = random.bytes(16)
            XCTAssertEqual(Wire.gcmOpen(try HCrypto.gcmSeal(plain, key: key, nonce: iv), key, iv), plain)
            XCTAssertEqual(try HCrypto.gcmOpen(Wire.gcmSeal(plain, key, iv), key: key, nonce: iv), plain)
            XCTAssertEqual(Wire.cbcOpen(try HCrypto.cbcEncrypt(plain, key: key, iv: iv), key, iv), plain)
            XCTAssertEqual(try HCrypto.cbcDecrypt(Wire.cbcSeal(plain, key, iv), key: key, iv: iv), plain)
            var damaged = Wire.gcmSeal(plain, key, iv)
            damaged[Int.random(in: 0..<damaged.count, using: &random)] ^= 1
            XCTAssertThrowsError(try HCrypto.gcmOpen(damaged, key: key, nonce: iv))
        }
    }

    func testAnIVOfAnotherSizeIsAnErrorInCBC() {
        let key = [UInt8](repeating: 1, count: 16), cipher = [UInt8](repeating: 2, count: 32)
        for count in [0, 3, 15, 17] { XCTAssertThrowsError(try HCrypto.cbcDecrypt(cipher, key: key, iv: [UInt8](repeating: 0, count: count)), "\(count) B") }
    }

    @MainActor
    func testMessagesOfAnySizeReachTheBandWhole() async throws {
        var random = SeededRandom(9)
        for link in FakeBand.Link.allCases {
            let band = try await makePairedBand(link)
            for i in 0..<40 {
                let items = randomTLV(&random, items: 5, largest: 400)
                band.session.send(0x33, UInt8(i), items.reduce(HuaweiTLV()) { $0.with($1.0, $1.1) })
                XCTAssertEqual(band.received.last?.command, UInt8(i))
                XCTAssertEqual(band.received.last?.tags.items.map(\.value), items.map { $0.1 })
            }
            await band.settle()
            XCTAssertEqual(band.complaints, [])
        }
    }

    // MARK: - JSON

    func testMinutesAndDaysInJSON() throws {
        var random = SeededRandom(6)
        func maybe(_ range: ClosedRange<Int>) -> Int? { Bool.random(using: &random) ? Int.random(in: range, using: &random) : nil }
        for _ in 0..<60 {
            var day = HistoryFiles.Day()
            day.samples = (0..<Int.random(in: 0...60, using: &random)).map {
                MinuteSample(minute: 29_000_000 + $0, steps: maybe(1...300), calories: maybe(1...30), distance: maybe(1...300), heartRate: maybe(25...240),
                             spo2: maybe(50...100), restingHeartRate: maybe(25...240))
            }
            day.stress = (0..<Int.random(in: 0...5, using: &random)).map { StressReading(start: $0 * 1800, end: $0 * 1800 + 60, score: Int.random(in: 1...100, using: &random)) }
            day.sleep = (0..<Int.random(in: 0...3, using: &random)).map { i in
                var session = SleepSession(source: Bool.random(using: &random) ? .records : .sequence, start: i * 40_000 + 60, end: i * 40_000 + 30_000, segments: SleepStage.allCases.map {
                    SleepSession.Segment(stage: $0, start: i * 40_000 + $0.rawValue * 600, minutes: 10)
                })
                session.fellAsleep = maybe(1...9)
                session.wokeUp = maybe(1...9)
                session.score = maybe(1...100)
                session.efficiency = maybe(1...100)
                session.hrv = maybe(1...200)
                session.hrvBaseline = maybe(1...50).map { $0...($0 + 20) }
                session.heartRate = maybe(25...240)
                session.lowestHeartRate = maybe(25...240)
                session.highestHeartRate = maybe(25...240)
                session.spo2 = maybe(50...100)
                session.lowestSpO2 = maybe(50...100)
                session.breathing = maybe(1...80)
                session.wakeCount = maybe(0...9)
                return session
            }
            let data = try JSONEncoder().encode(day)
            XCTAssertEqual(try JSONDecoder().decode(HistoryFiles.Day.self, from: data), day)
        }
        // Short: the values at the end that were not measured are not written
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(MinuteSample(minute: 7, calories: 3)), as: UTF8.self), "[7,null,3]")
    }

    // MARK: - Downloads

    func testAFileIsPutTogetherFromAnyBlocks() {
        var random = SeededRandom(8)
        for _ in 0..<200 {
            let file = random.bytes(Int.random(in: 1...3000, using: &random))
            let limit = Int.random(in: 1...1500, using: &random)
            var assembly = FileDownload.Assembly(size: file.count)
            var requests = 0
            while let gap = assembly.nextGap(limit: limit) {
                XCTAssertFalse(gap.isEmpty)
                XCTAssertLessThanOrEqual(gap.count, limit)
                XCTAssertFalse(assembly.has(gap))
                requests += 1
                guard requests < 10_000 else { return XCTFail("it never ends") }
                // At least one byte of what was asked, and something else anywhere, even past the end
                for (from, count) in [(gap.lowerBound, Int.random(in: 1...gap.count, using: &random)), (Int.random(in: 0..<file.count, using: &random), 100)] {
                    let end = min(from + count, file.count)
                    var body: [UInt8] = [1]
                    body += Wire.be(from, 4)
                    body.append(0)
                    body += file[from..<end]
                    if from + count > file.count { body += [0xEE, 0xEE] }
                    guard let block = FileDownload.Block(body) else { return XCTFail("no block") }
                    assembly.add(block)
                }
            }
            XCTAssertTrue(assembly.isComplete)
            XCTAssertEqual(assembly.data, file)
        }
    }

    // MARK: - Garbage

    // Containers inside containers with the tags that mean something, sometimes damaged
    private func nonsense(_ random: inout SeededRandom, depth: Int = 0) -> [UInt8] {
        let kind = Int.random(in: 0...9, using: &random)
        if kind == 0 { return random.bytes(Int.random(in: 0...80, using: &random)) }
        var out: [UInt8] = []
        for _ in 0..<Int.random(in: 1...5, using: &random) {
            let known: [UInt8] = [0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x7F, 0x81, 0x82, 0x83, 0x84]
            let tag = known[Int.random(in: 0..<known.count, using: &random)]
            let isContainer = tag >= 0x81 && depth < 3
            let value: [UInt8]
            if isContainer {
                value = nonsense(&random, depth: depth + 1)
            } else if Bool.random(using: &random) {
                value = [UInt8](repeating: 0xFF, count: Int.random(in: 0...9, using: &random))
            } else {
                value = random.bytes(Int.random(in: 0...12, using: &random))
            }
            out += Wire.tlv([tag: value])
        }
        if kind == 1, !out.isEmpty { out[Int.random(in: 0..<out.count, using: &random)] ^= UInt8.random(in: 1...255, using: &random) }
        if kind == 2 { out.removeLast(Int.random(in: 0...out.count, using: &random)) }
        return out
    }

    func testGarbageBreaksNoParser() {
        var random = SeededRandom(10)
        let capabilities = BandCapabilities(expanded: random.bytes(20))
        for _ in 0..<4000 {
            let bytes = nonsense(&random)
            _ = VarInt.decode(bytes, at: 0)
            _ = [UInt8](hex: String(decoding: bytes, as: UTF8.self))
            _ = FileDownload.Block(bytes)
            _ = SleepSequence.parse(bytes, countsFromBed: true)
            _ = StressFile.parse(bytes)
            _ = capabilities.has(Int(bytes.first ?? 0) * 3)
            for command in [0x03, 0x05] as [UInt8] {
                let packet = HuaweiPacket(serviceId: 0x2C, commandId: command, body: bytes)
                _ = (packet.isEncrypted, packet.resultCode, packet.envelope?.description)
            }
            guard let tlv = try? HuaweiTLV.parse(bytes) else { continue }
            XCTAssertGreaterThanOrEqual(HealthData.count(tlv), 0)
            for tag in tlv.items.map(\.tag) { XCTAssertGreaterThanOrEqual(tlv.int(tag) ?? 0, 0) }
            _ = HealthData.totals(tlv)
            _ = HealthData.samples(tlv)
            _ = HealthData.index(tlv)
            _ = SleepSession.sessions(from: HealthData.sleepPieces(tlv))
            _ = HeartRateStream.parse(tlv)
            _ = FileDownload.Offer(tlv)?.acknowledgement()
            _ = PhoneInfo.requestedTags(tlv).map(PhoneInfo.answer)
            _ = PermissionCheck.reply(to: tlv)
            _ = SecurityNegotiation.authType(tlv)
            _ = HuaweiSession.supportedCommands(tlv)
            _ = try? PinCode.decrypt(tlv, link: LinkInfo(tlv))
            _ = try? HiChainMessage.parseResponse(tlv)
        }
    }

    // The headers are right and what follows is not
    func testGarbageInsideAFileBreaksNoParser() {
        var random = SeededRandom(11)
        let night = SleepFile(nights: [SleepFile.night(), SleepFile.night(bed: unix("2026-12-23T23:00:00Z"))]).bytes
        let stress = SleepFile.stress((0..<5).map { (1_700_000_000 + $0 * 60, 1_700_000_060 + $0 * 60, 50) })
        for _ in 0..<1500 {
            var damaged = random.next() % 2 == 0 ? night : stress
            for _ in 0..<Int.random(in: 1...8, using: &random) { damaged[Int.random(in: 0..<damaged.count, using: &random)] = UInt8.random(in: 0...255, using: &random) }
            _ = SleepSequence.parse(damaged, countsFromBed: random.next() % 2 == 0)
            _ = StressFile.parse(damaged)
        }
    }

    func testGarbageInTheStreamIsLeftBehind() {
        var random = SeededRandom(12)
        for _ in 0..<1000 {
            let parser = HuaweiPacketParser()
            for _ in 0..<5 {
                var bytes = random.bytes(Int.random(in: 0...120, using: &random))
                if Bool.random(using: &random) { bytes = [0x5A, 0, UInt8.random(in: 0...20, using: &random), UInt8.random(in: 0...4, using: &random)] + bytes }
                _ = parser.feed(bytes)
            }
            // A new connection starts clean
            parser.reset()
            XCTAssertEqual(parser.feed(Wire.frame(0x01, 0x08, [0x01, 0x01, 0x4C])).count, 1)
        }
    }

    @MainActor
    func testGarbageFromAPairedBandDoesNotEndTheSession() async throws {
        var random = SeededRandom(13)
        let band = try await makePairedBand()
        let commands: [[UInt8]] = [[0x01, 0x10], [0x01, 0x38], [0x01, 0x08], [0x2C, 0x01], [0x2C, 0x04], [0x2C, 0x05], [0x2C, 0x07], [0x19, 0x03], [0x07, 0x0B], [0x25, 0x03]]
        for i in 0..<600 {
            let command = commands[i % commands.count]
            let body = nonsense(&random)
            if i % 7 == 0 { band.sendPlain(command[0], command[1], body) } else { band.send(command[0], command[1], body) }
        }
        await band.settle()
        let level = try await band.session.battery()
        XCTAssertEqual(level, 76)
        XCTAssertEqual(band.complaints, [])
    }
}
