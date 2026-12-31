import Foundation
import XCTest
@testable import BandKit

// A Band 10 made of what Gadgetbridge and FINDINGS.md say about the real one, together with the phone's session that
// talks to it. Its slice size is 244 bytes while iOS offers 512 for a write with response: a longer frame would be a long
// BLE write, which the band refuses ("The attribute is not long"), so it never gets here either.
// Every name, number and key is made up.
@MainActor
final class FakeBand {
    static let name = "HUAWEI Band 10-A1B"
    static let mac = "02:5E:10:9B:C4:7A"
    static let serial = "XQ7PB24C18000347"
    static let udid = "31387F464D545B626970777E858C939AA1A8AFB6BDC4CBD2D9E0E7EEF5FC030A"
    static let account = "260086000123456789"
    static let pin = "402917"
    // The permanent key it hands out in a first pairing
    static let newKey = (0..<32).map { UInt8($0 * 5 + 60) }
    // DIGEST_SECRET_v1
    private static let pinSecret = Wire.bytes("70FB6C24035FDB552F38898AEEDE3F69")
    private static let secretV2 = Wire.bytes("93ACDEF76ACB09857DBFE5261AABCD78"), secretV3 = Wire.bytes("9C2763A9CCE134766DE3FF6118200553")
    static let slice = 244
    static let success = 0x186A0

    enum Link: CaseIterable {
        case band10     // support type 4: GCM, with the PIN in CBC
        case gcm        // encrypt method 1: everything in GCM
        case cbc
        // Older watches, which know nothing of HiChain
        case lite
        case legacy
        case legacyGCM
        case unknown

        // Those with HiChain
        static let allCases: [Link] = [.band10, .gcm, .cbc]

        var supportType: UInt8 {
            switch self {
            case .band10: 4
            case .gcm, .cbc, .lite: 2
            case .legacy, .legacyGCM: 0
            case .unknown: 9
            }
        }
        var encryptMethod: UInt8 { self == .gcm || self == .legacyGCM ? 1 : 0 }
        var usesGCM: Bool { self == .band10 || encryptMethod == 1 }
        var isLegacy: Bool { supportType == 0 }
        var isBonded: Bool { self == .lite || isLegacy }
    }

    // What it does with a key that it cannot read
    enum BadKey: CaseIterable { case refuses, saysNothing, hangsUp, takesRubbish }

    struct Message {
        let service: UInt8
        let command: UInt8
        let tags: Tags
        let isEncrypted: Bool
        let frames: Int
        var id: [UInt8] { [service, command] }
    }

    // MARK: - What a test can arrange

    // The answers that are not the usual ones, by service and command
    var silent: Set<[UInt8]> = []
    var refused: [[UInt8]: Int] = [:]
    var goesAwayOn: [UInt8]?
    // Goes away when this many messages have arrived
    var goesAwayAfter: Int?

    // What it answers to a phone it has no pairing with
    var saysGroupError = false
    var key: [UInt8]?
    var pinOnTheWire = FakeBand.pin
    var lastStepIsWrong = false
    // Of the older ones. The PIN is the one it checks, not the one it sends.
    var authVersion: UInt8 = 1
    var authAlgorithm: UInt8 = 0
    var pinInside = FakeBand.pin
    var badKey = BadKey.refuses
    var neverSaysBonded = false
    // The number in the last IV that it was sent
    var ivCount: UInt32 = 0x0102_0304

    var commands: [UInt8: [UInt8]] = [
        0x01: [0x04, 0x07, 0x08, 0x09, 0x0A, 0x30, 0x31, 0x35, 0x37],
        0x07: [0x01, 0x03, 0x0A, 0x16, 0x17, 0x24],
        0x08: [0x01, 0x03],
        0x0F: [0x01, 0x05, 0x06, 0x08, 0x0A],
        0x19: [0x01],
        0x1A: [0x01, 0x05, 0x06],
        0x20: [0x01, 0x09],
        0x27: [0x01],
    ]
    // Bits of ExpandCapability: several devices, sleep as sequence_data, reverse capabilities, bed time
    var capabilities: Set<Int> = [109, 143, 182, 199]

    var totals = (steps: 0, calories: 0, distance: 0)
    // Unix minute -> bitmaps and values (tag 0x06)
    var minutes: [Int: [UInt8]] = [:]
    var oldSleep: [(phase: UInt8, start: Int, minutes: Int)] = []

    enum Start {
        case metadataAndSuccess, metadata, success
        case successThenOffer([UInt8])      // more tags for the offer
        case code(Int)
    }

    // What travels in one block; another file's when it says so
    struct Piece {
        var offset: Int
        var count: Int
        var file: UInt8?
    }

    struct File {
        var name: String
        var type: UInt8
        var id: UInt8
        var data: [UInt8]
        var start = Start.metadataAndSuccess
        var announcedSize: Int?
        var perRequest = 4096
        var isPlain = false
        // The blocks for a request (offset, size, how many requests came before); nil = in order, 400 bytes each
        var pieces: ((Int, Int, Int) -> [Piece])?
        var requestError: Int?

        static func sleep(_ data: [UInt8], start: Start = .metadataAndSuccess) -> File {
            File(name: "sequence_data", type: 0x16, id: 0x16, data: data, start: start)
        }

        static func stress(_ data: [UInt8], start: Start = .metadataAndSuccess) -> File {
            File(name: "rrisqi_data.bin", type: 0x10, id: 0x31, data: data, start: start)
        }
    }

    var files: [File] = []

    // The alarms it holds, each as it travels
    var alarms: [[UInt8]] = []
    // When the weather it was last told is from
    private(set) var weatherTime: Int?
    var refusesSun = false

    struct Workout {
        var start: Int
        var end: Int
        var more: [UInt8] = []              // of its totals
        var packets: [[UInt8]] = []         // header and records, as they travel
        var paces: [[UInt8]] = []
    }

    var workouts: [Workout] = []
    // More than this many it cannot list at once
    var listsWorkouts = 100

    struct Face: Equatable {
        var id: String
        var version = "1.0.0"
        var type: Int
        var name = ""
        var kind = 0
    }

    var faces: [Face] = []
    // Whether it wants the file of a new version of one it has. nil: it takes none.
    var wantsNewVersions: Bool?
    // nil: it does not tell
    var screen: (width: Int, height: Int)? = (194, 368)
    // What it lists a new face as, when not by the name it came with
    var renamesFacesTo: String?
    // Says nothing when it has stored one; what it would have said
    var storesFacesSlowly = false
    private(set) var unsaidFace: [UInt8]?
    // Asks once more when it already has it all
    var asksPastTheEnd = false
    // Tells of the end of another file in the middle of this one
    var givesUpAnotherFile = false
    // The error it stops a file with, after this many bytes
    var uploadError: (code: Int, after: Int)?
    var wantsPlainPieces = false
    private(set) var uploaded: [UInt8] = []
    private var upload: (name: [UInt8], size: Int, hash: [UInt8], index: Int, asked: Int)?
    private static let unit = 1000, stretch = 2500

    // MARK: - What a test can look at

    private(set) var received: [Message] = []
    private(set) var writes: [Int] = []
    private(set) var firstWrite: [UInt8]?
    // Anything a real band would not put up with
    private(set) var complaints: [String] = []
    private(set) var phoneId: [UInt8] = []
    private(set) var sessionKey: [UInt8]?
    private(set) var log = TechnicalLog()
    // The log lines before anything was masked
    private(set) var rawLog: [String] = []
    private(set) var stages: [PairingStage] = []

    let link: Link
    private(set) var session: HuaweiSession!
    let identity: BandIdentityStore

    func messages(_ service: UInt8, _ command: UInt8) -> [Message] { received.filter { $0.id == [service, command] } }

    // MARK: - Connection

    private var isConnected = true
    private var outbox: [[UInt8]] = []
    private var isSending = false
    private let phoneParser = HuaweiPacketParser()

    // `timeScale` shortens the phone's waits; leave it alone when the band answers everything
    init(_ link: Link = .band10, identity: BandIdentityStore, timeScale: Double = 1) {
        self.link = link
        self.identity = identity
        session = HuaweiSession(identity: identity, writeFrame: { [weak self] in self?.write($0) }, maxWriteLength: { 512 },
                                log: { [weak self] in self?.note($0, $1) }, timeScale: timeScale)
        session.onSecret = { [weak self] in self?.log.hide($0) }
        session.onPairingStage = { [weak self] in self?.stages.append($0) }
    }

    private func note(_ kind: LogKind, _ text: String) {
        rawLog.append(text)
        log.append(kind, text)
    }

    // The link drops: both sides forget the session, the band keeps its key
    func disconnect() {
        isConnected = false
        outbox = []
        phoneParser.reset()
        slices = []
        sessionKey = nil
        session.reset()
    }

    func reconnect() {
        disconnect()
        isConnected = true
        goesAwayOn = nil
        goesAwayAfter = nil
    }

    func forgetMessages() {
        received = []
        stages = []
    }

    // MARK: - Receiving

    private var slices: [UInt8] = []
    private var sliceCount = 0
    private var ivs: Set<[UInt8]> = []

    // HuaweiCrypto.initializationVector
    private func check(_ iv: [UInt8]) {
        if !ivs.insert(iv).inserted { complaints.append("IV used twice") }
        guard link.isBonded else { return }
        let count = iv.suffix(4).reduce(UInt32(0)) { $0 * 256 + UInt32($1) }
        if count != (ivCount == .max ? 1 : ivCount + 1) { complaints.append("IV \(count) after \(ivCount)") }
        ivCount = count
    }

    private func write(_ frame: [UInt8]) {
        guard isConnected else { return }
        if firstWrite == nil { firstWrite = frame }
        writes.append(frame.count)
        guard frame.count <= Self.slice else { return complaints.append("The attribute is not long: \(frame.count) B") }
        guard frame.count >= 8, frame[0] == 0x5A, Int(frame[1]) << 8 | Int(frame[2]) == frame.count - 5,
              Wire.crc(Array(frame.dropLast(2))) == Array(frame.suffix(2)) else { return complaints.append("bad frame") }
        let kind = frame[3]
        guard kind != 0 else { return understand(Array(frame[4..<(frame.count - 2)]), frames: 1) }
        if kind == 1 {
            slices = []
            sliceCount = 0
        }
        guard Int(frame[4]) == sliceCount else { return complaints.append("slice \(frame[4]) after \(sliceCount) slices") }
        slices += frame[5..<(frame.count - 2)]
        sliceCount += 1
        if kind == 3 { understand(slices, frames: sliceCount) }
    }

    private func understand(_ payload: [UInt8], frames: Int) {
        let service = payload[0], command = payload[1]
        if service == 0x28, command == 0x06 { return piece(Array(payload[2...])) }
        guard var tags = Tags(Array(payload[2...])) else { return complaints.append("bad TLV") }
        let isEncrypted = tags[0x7C] == [1]
        if isEncrypted {
            guard let sessionKey, let iv = tags[0x7D], let cipher = tags[0x7E],
                  let plain = link.usesGCM ? Wire.gcmOpen(cipher, sessionKey, iv) : Wire.cbcOpen(cipher, sessionKey, iv),
                  let inner = Tags(plain) else { return complaints.append(String(format: "cannot decrypt %02X/%02X", service, command)) }
            check(iv)
            tags = inner
        }
        let message = Message(service: service, command: command, tags: tags, isEncrypted: isEncrypted, frames: frames)
        received.append(message)

        if message.id == goesAwayOn || received.count == goesAwayAfter {
            Task { disconnect() }
            return
        }
        let mayBePlain = service == 0x01 && ([0x01, 0x28, 0x2C, 0x33] + (link.isBonded ? [0x0E, 0x0F, 0x13] : [])).contains(command)
            || message.id == [0x2C, 0x04] && files.contains { $0.isPlain }
        guard isEncrypted != mayBePlain else { return complaints.append(String(format: "%02X/%02X, encrypted: ", service, command) + "\(isEncrypted)") }
        if silent.contains(message.id) { return }
        if let code = refused[message.id] { return send(service, command, Wire.tlv([0x7F: Wire.be(code, 4)])) }
        answer(message)
    }

    // MARK: - Sending

    // In slices, as separate notifications, later than the write that asked
    func send(_ service: UInt8, _ command: UInt8, _ body: [UInt8]) {
        var body = body
        if let sessionKey {
            var random = SystemRandomNumberGenerator()
            let iv = (0..<16).map { _ in UInt8.random(in: 0...255, using: &random) }
            let cipher = link.usesGCM ? Wire.gcmSeal(body, sessionKey, iv) : Wire.cbcSeal(body, sessionKey, iv)
            body = Wire.tlv([0x7C: [1], 0x7D: iv, 0x7E: cipher])
        }
        sendPlain(service, command, body)
    }

    func sendPlain(_ service: UInt8, _ command: UInt8, _ body: [UInt8]) {
        guard isConnected else { return }
        outbox += Wire.frames(service, command, body, slice: Self.slice)
        guard !isSending else { return }
        isSending = true
        Task {
            while !outbox.isEmpty {
                for result in phoneParser.feed(outbox.removeFirst()) {
                    switch result {
                    case .success(let packet): session.receive(packet)
                    case .failure(let error): complaints.append("the phone did not understand: \(error)")
                    }
                }
                await Task.yield()
            }
            isSending = false
        }
    }

    // Lets everything on its way arrive
    func settle() async {
        for _ in 0..<20 { await Task.yield() }
        while isSending { await Task.yield() }
    }

    private func sendSuccess(_ message: Message) { send(message.service, message.command, Wire.tlv([0x7F: Wire.be(Self.success, 4)])) }

    // MARK: - Answers

    private func answer(_ message: Message) {
        let tags = message.tags
        switch (message.service, message.command) {
        case (0x01, 0x01):
            sessionKey = nil
            self.nonce = nil
            let nonce = (0..<16).map { UInt8($0 + 100) }
            sendPlain(0x01, 0x01, Wire.tlv([0x01: [2], 0x02: Wire.be(Self.slice, 2), 0x03: Wire.be(247, 2), 0x04: Wire.be(20, 2), 0x05: [1, authVersion] + nonce,
                                            0x07: [link.supportType], 0x08: [authAlgorithm], 0x09: [key == nil ? 0 : 1], 0x0C: [link.encryptMethod]]))
        case (0x01, 0x33): negotiate(tags)
        case (0x01, 0x2C):
            let iv = (0..<16).map { UInt8($0 + 7) }
            let pin = Array(pinOnTheWire.utf8)
            let cipher = link.encryptMethod == 1 ? Wire.gcmSeal(pin, Self.pinSecret, iv) : Wire.cbcSeal(pin, Self.pinSecret, iv)
            sendPlain(0x01, 0x2C, Wire.tlv([0x01: cipher, 0x02: iv]))
        case (0x01, 0x28): hiChain(tags)
        case (0x01, 0x13) where link.isBonded: authenticate(tags)
        case (0x01, 0x0F) where link.isBonded: tellParameters(tags)
        case (0x01, 0x0E) where link.isBonded: takeKey(tags)

        case (0x01, 0x07):
            send(0x01, 0x07, Wire.tlv([0x07: Array("5.0.0.999".utf8), 0x09: Array(Self.serial.utf8), 0x0A: Array("ABC-B99".utf8),
                                       0x11: Array(Self.name.utf8)]))
        case (0x01, 0x08): send(0x01, 0x08, Wire.tlv([0x01: [76]]))
        case (0x01, 0x02):
            send(0x01, 0x02, Wire.tlv([0x02: (tags[0x01] ?? []).map { commands[$0] == nil ? 0 : 1 }]))
        case (0x01, 0x03):
            var list: [UInt8] = []
            var service: UInt8 = 0
            for item in tags.inside(0x81)?.items ?? [] {
                if item.tag == 0x02 {
                    service = item.value[0]
                } else {
                    let offered = commands[service] ?? []
                    list += Wire.tlv([0x02: [service], 0x04: item.value.map { offered.contains($0) ? 1 : 0 }])
                }
            }
            send(0x01, 0x03, Wire.tlv([0x81: list]))
        case (0x01, 0x37):
            var bits = [UInt8](repeating: 0, count: 32)
            for bit in capabilities where bit < 256 { bits[bit / 8] |= 1 << UInt8(bit % 8) }
            send(0x01, 0x37, Wire.tlv([0x01: bits]))
        // It applies the device status and answers neither that nor what it asked itself
        case (0x01, 0x3E), (0x01, 0x10), (0x01, 0x38): break

        case (0x07, 0x03):
            let walk = Wire.tlv([0x03: [1], 0x05: Wire.be(totals.steps, 4), 0x06: Wire.be(totals.calories, 2), 0x07: Wire.be(totals.distance, 4)])
            send(0x07, 0x03, Wire.tlv([0x81: Wire.tlv([0x83: walk])]))
        case (0x07, 0x0A):
            let wanted = minutes.keys.filter { isWanted($0 * 60, tags) }
            records = []
            for group in Dictionary(grouping: wanted, by: { $0 / 10 }).values.sorted(by: { $0[0] < $1[0] }) {
                let first = group.min() ?? 0
                var packet = Wire.tlv([0x02: Wire.be(records.count, 2), 0x03: Wire.be(first * 60, 4)])
                for minute in group.sorted() {
                    packet += Wire.tlv([0x84: Wire.tlv([0x05: [UInt8(minute - first)], 0x06: minutes[minute] ?? []])])
                }
                records.append(Wire.tlv([0x81: packet]))
            }
            sendCount(message)
        case (0x07, 0x0C):
            records = []
            for piece in oldSleep where isWanted(piece.start, tags) {
                let one = Wire.tlv([0x04: [piece.phase], 0x05: Wire.be(piece.start, 4) + Wire.be(piece.minutes, 2)])
                records.append(Wire.tlv([0x81: Wire.tlv([0x02: Wire.be(records.count, 2), 0x83: one])]))
            }
            sendCount(message)
        case (0x07, 0x0B), (0x07, 0x0D):
            guard let index = tags.inside(0x81)?.number(0x02), records.indices.contains(index) else { return complaints.append("no such record") }
            send(0x07, message.command, records[index])

        case (0x08, 0x03):
            send(0x08, 0x03, Wire.tlv([0x81: alarms.reduce([]) { $0 + Wire.tlv([0x82: $1]) }]))
        case (0x08, 0x01):
            alarms = (tags.inside(0x81)?.items ?? []).filter { $0.tag == 0x82 }.map(\.value).filter { Tags($0)?[0x05] != nil }
            sendSuccess(message)
            // What a real one does: it asks for the holidays again
            send(0x08, 0x08, Wire.tlv([0x01: [1]]))

        case (0x0F, 0x02): send(0x0F, 0x02, Wire.tlv([0x01: [0x7B]]))
        case (0x0F, 0x06): send(0x0F, 0x06, Wire.tlv([0x01: [0x00, 0x07]]))
        case (0x0F, 0x0A): send(0x0F, 0x0A, Wire.tlv([0x01: [0, 0, 0, 0x03]]))
        case (0x0F, 0x09): send(0x0F, 0x09, Wire.tlv([0x7F: Wire.be(0x186A3, 4)]))
        case (0x0F, 0x01):
            weatherTime = tags.number(0x0C)
            sendSuccess(message)
        case (0x0F, 0x08):
            // Each day has to be the time of the weather plus whole days (FINDINGS.md)
            let rows = (tags.inside(0x90)?.items ?? []).compactMap { Tags($0.value) }
            let days = rows.compactMap { $0.number(0x12) }
            let isRight = weatherTime.map { start in days == days.indices.map { start + $0 * 86400 } } ?? false
                && !(refusesSun && rows.contains { $0[0x16] != nil || $0[0x17] != nil })
            isRight ? sendSuccess(message) : send(0x0F, 0x08, Wire.tlv([0x7F: Wire.be(0x1C139, 4)]))

        case (0x17, 0x07):
            guard let period = tags.inside(0x81) else { return complaints.append("no period") }
            let wanted = workouts.indices.filter { isWanted(workouts[$0].start, period) }
            guard wanted.count <= listsWorkouts else { return send(0x17, 0x07, Wire.tlv([0x7F: Wire.be(0x186AA, 4)])) }
            // With none there is still an entry, a blank one: a real Band 10 answers 36 bytes
            let entries = wanted.isEmpty ? [(0, 0, 0)] : wanted.map { ($0 + 1, workouts[$0].packets.count, workouts[$0].paces.count) }
            let list = entries.reduce(Wire.tlv([0x02: Wire.be(wanted.count, 2)])) { list, entry in
                list + Wire.tlv([0x85: Wire.tlv([0x06: Wire.be(entry.0, 2), 0x07: Wire.be(entry.1, 2), 0x08: Wire.be(entry.2, 2),
                                                 0x09: [0, 0], 0x0C: [0, 0], 0x0D: [0, 0], 0x0E: [0], 0x0F: [0]])])
            }
            send(0x17, 0x07, Wire.tlv([0x81: list]))
        case (0x17, 0x08), (0x17, 0x0A), (0x17, 0x0C):
            guard let box = tags.inside(0x81), let number = box.number(0x02), workouts.indices.contains(number - 1) else { return complaints.append("no such workout") }
            let workout = workouts[number - 1], id = Wire.tlv([0x02: Wire.be(number, 2)])
            if message.command == 0x08 {
                return send(0x17, 0x08, Wire.tlv([0x81: id + Wire.tlv([0x04: Wire.be(workout.start, 4), 0x05: Wire.be(workout.end, 4)]) + workout.more]))
            }
            let tag: UInt8 = message.command == 0x0A ? 0x03 : 0x08, packets = message.command == 0x0A ? workout.packets : workout.paces
            guard let index = box.number(tag), packets.indices.contains(index), message.command == 0x0C || box[0x07] == [] else { return complaints.append("no such packet") }
            send(0x17, message.command, Wire.tlv([0x81: id + Wire.tlv([tag: Wire.be(index, 2)]) + packets[index]]))

        case (0x27, 0x01):
            guard let screen else { return }
            send(0x27, 0x01, Wire.tlv([0x01: Array("2.4".utf8), 0x02: Wire.be(screen.width, 2), 0x03: Wire.be(screen.height, 2), 0x04: [1], 0x05: [1]]))
        case (0x27, 0x02):
            let list = faces.reduce([UInt8]()) { list, face in
                let kind = face.kind == 0 ? [] : Wire.tlv([0x07: [UInt8(face.kind)]])
                return list + Wire.tlv([0x82: Wire.tlv([0x03: Array(face.id.utf8), 0x04: Array(face.version.utf8), 0x05: [UInt8(face.type)]]) + kind])
            }
            send(0x27, 0x02, Wire.tlv([0x81: list]))
        case (0x27, 0x03):
            guard let i = faces.firstIndex(where: { $0.id == tags.text(0x01) && $0.version == tags.text(0x02) }) else {
                if tags[0x03] == [1], let wantsNewVersions, faces.contains(where: { $0.id == tags.text(0x01) }) {
                    return send(0x27, 0x03, Wire.tlv([0x04: [wantsNewVersions ? 1 : 0], 0x7F: Wire.be(0, 4)]))
                }
                return send(0x27, 0x03, Wire.tlv([0x7F: Wire.be(0x222E0, 4)]))
            }
            if tags[0x03] == [2] {
                faces.remove(at: i)
            } else {
                for j in faces.indices { faces[j].type = faces[j].type & ~1 | (j == i ? 1 : 0) }
            }
            send(0x27, 0x03, Wire.tlv([0x7F: Wire.be(0, 4)]))
        case (0x27, 0x06):
            let names = (tags.inside(0x82)?.items ?? []).reduce([UInt8]()) { list, item in
                guard let id = Tags(item.value)?.text(0x04), let face = faces.first(where: { $0.id == id }), !face.name.isEmpty else { return list }
                return list + Wire.tlv([0x83: Wire.tlv([0x04: Array(id.utf8), 0x05: Array(face.name.utf8)])])
            }
            send(0x27, 0x06, Wire.tlv([0x82: names]))
        case (0x27, 0x05):
            if tags.number(0x7F) != Self.success { complaints.append("face not confirmed") }
            let id = tags.text(0x01) ?? ""
            if let i = faces.firstIndex(where: { $0.id == id }) {
                faces[i].version = tags.text(0x02) ?? ""
            } else {
                faces.append(Face(id: renamesFacesTo ?? id, type: 4))
            }

        case (0x28, 0x02):
            uploaded = []
            upload = (tags[0x01] ?? [], tags.number(0x02) ?? 0, [], 0, 0)
            if tags[0x03] == [1], (tags[0x05] ?? []) + [0x5F] + (tags[0x06] ?? []) != tags[0x01] { complaints.append("name and version") }
            sendSuccess(message)
            send(0x28, 0x03, Wire.tlv([0x01: [9]]))
        case (0x28, 0x03):
            upload?.hash = tags[0x03] ?? []
            if tags[0x01] != [9] { complaints.append("another file") }
            send(0x28, 0x04, Wire.tlv([0x01: [9], 0x05: Wire.be(Self.unit, 2)]) + (wantsPlainPieces ? Wire.tlv([0x09: [1]]) : []))
        case (0x28, 0x04):
            if tags[0x01] != [9] || tags.number(0x7F) != Self.success || (tags[0x09] == [1]) != wantsPlainPieces { complaints.append("parameters") }
            if givesUpAnotherFile { send(0x28, 0x08, Wire.tlv([0x01: [8], 0x7F: Wire.be(140_004, 4)])) }
            askForMore()
        case (0x28, 0x07):
            if tags[0x01] != [9] || tags.number(0x7F) != Self.success { complaints.append("result") }
            guard let name = upload?.name else { return }
            upload = nil
            let parts = String(decoding: name, as: UTF8.self).split(separator: "_").map { Array($0.utf8) }
            let word = Wire.tlv([0x01: parts[0], 0x02: parts[1], 0x03: [2]])
            if storesFacesSlowly { unsaidFace = word } else { send(0x27, 0x05, word) }

        // It does as it is told and says nothing
        case (0x37, 0x01), (0x0B, 0x02), (0x0F, 0x07), (0x0F, 0x0C): break
        case (0x0F, 0x04):
            // What a real one says to an answer it does not understand
            if tags.number(0x7F) != Self.success { sendPlain(0x0F, 0x04, Wire.tlv([0x7F: Wire.be(0x186AA, 4)])) }

        case (0x2C, _): fileService(message)
        default: sendSuccess(message)
        }
    }

    // MARK: - A file from the phone

    private func askForMore() {
        guard let upload else { return }
        self.upload?.index = 0
        self.upload?.asked = min(Self.stretch, upload.size - uploaded.count)
        send(0x28, 0x05, Wire.tlv([0x01: [9], 0x02: Wire.be(uploaded.count, 4), 0x03: Wire.be(min(Self.stretch, upload.size - uploaded.count), 4)]))
    }

    private func piece(_ body: [UInt8]) {
        var body = body
        if !wantsPlainPieces {
            guard let tags = Tags(body), tags[0x7C] == [1], let sessionKey, let iv = tags[0x7D], let cipher = tags[0x7E],
                  let plain = link.usesGCM ? Wire.gcmOpen(cipher, sessionKey, iv) : Wire.cbcOpen(cipher, sessionKey, iv) else { return complaints.append("piece not encrypted") }
            check(iv)
            body = plain
        }
        guard let upload else { return complaints.append("a piece nobody asked for") }
        let offset = body[2..<6].reduce(0) { $0 * 256 + Int($1) }
        guard body[0] == 9, Int(body[1]) == upload.index, offset == uploaded.count, body.count - 6 <= Self.unit else { return complaints.append("piece out of place") }
        uploaded += body[6...]
        self.upload?.index += 1
        self.upload?.asked -= body.count - 6
        if let uploadError, uploaded.count >= uploadError.after {
            self.upload = nil
            return send(0x28, 0x08, Wire.tlv([0x01: [9], 0x7F: Wire.be(uploadError.code, 4)]))
        }
        guard self.upload?.asked == 0 else { return }
        if uploaded.count < upload.size { return askForMore() }
        if upload.hash != Wire.sha256(uploaded) { complaints.append("wrong hash") }
        if asksPastTheEnd { send(0x28, 0x05, Wire.tlv([0x01: [9], 0x02: Wire.be(uploaded.count, 4), 0x03: Wire.be(0, 4)])) }
        send(0x28, 0x07, Wire.tlv([0x01: [9], 0x02: [1]]))
    }

    private var records: [[UInt8]] = []

    private func isWanted(_ time: Int, _ tags: Tags) -> Bool {
        guard let from = tags.number(0x03), let to = tags.number(0x04) else { return false }
        return (from...to).contains(time)
    }

    private func sendCount(_ message: Message) {
        send(message.service, message.command, Wire.tlv([0x81: Wire.tlv([0x02: Wire.be(records.count, 2)])]))
    }

    // MARK: - Pairing

    private func negotiate(_ tags: Tags) {
        phoneId = tags[0x05] ?? []
        let mode: UInt8 = link.supportType == 4 ? 4 : 2
        if tags[0x01] != [mode] || tags[0x02] != [1] || tags[0x03] != [1] || tags[0x04] != [0] { complaints.append("negotiation") }
        if mode == 4, tags[0x06] != [] || tags[0x07]?.isEmpty != false { complaints.append("no phone model") }
        if link.encryptMethod == 1, tags[0x0D] != [1] { complaints.append("no 0D for GCM") }
        if phoneId.count != 32 { complaints.append("phone ID of \(phoneId.count) B") }
        if link.isLegacy { complaints.append("negotiation with a watch that has none") }
        if link == .lite { return sendPlain(0x01, 0x33, Wire.tlv([0x02: [1], 0x05: Array(Self.udid.utf8), 0x09: Array(Self.mac.utf8)])) }
        // 4 ^ 1 = 5: HiChain
        sendPlain(0x01, 0x33, Wire.tlv([0x01: [4], 0x02: [1], 0x05: Array(Self.udid.utf8), 0x09: Array(Self.mac.utf8)]))
    }

    private struct Handshake {
        let operation: UInt8
        let phoneSalt: [UInt8]
        let psk: [UInt8]
        var step = 1
        var isoKey: [UInt8] = []
    }

    private var handshake: Handshake?
    private static let salt = (0..<16).map { UInt8($0 * 3 + 9) }
    private static let id = Array(udid.utf8)

    private func hiChain(_ tags: Tags) {
        guard let raw = tags[0x01], let operation = tags[0x02]?.first, tags[0x03]?.count == 8,
              let envelope = try? JSONSerialization.jsonObject(with: Data(raw)) as? [String: Any],
              let payload = envelope["payload"] as? [String: Any], let number = envelope["message"] as? Int else { return complaints.append("HiChain without JSON") }
        func field(_ name: String) -> [UInt8] { Wire.bytes(payload[name] as? String ?? "") }

        let step = payload["isoSalt"] != nil ? 1 : (handshake?.step ?? 0) + 1
        // Binding has no third step: it goes from 2 to 4 and calls that 3
        let expected = operation == 1 ? step : step + 0x10
        if number != expected { complaints.append("HiChain message \(number), not \(expected)") }

        if payload["isoSalt"] != nil {
            if operation == 1, envelope["groupId"] as? String != "7B0BC0CBCE474F6C238D9661C63400B797B166EA7849B3A370FC73A9A236E989"
                || envelope["peerDeviceId"] as? String != String(decoding: phoneId, as: UTF8.self) { complaints.append("group") }
            if operation == 2, payload["keyLength"] as? Int != 32 { complaints.append("key length") }
            if field("peerAuthId") != phoneId { complaints.append("another phone") }
            let secret: [UInt8]
            if operation == 1 {
                secret = Wire.sha256(Array(Wire.hex(Array(Self.pin.utf8)).utf8))
            } else if let key {
                secret = key
            } else if saysGroupError {
                return reply(["authForm": 0, "groupErrorMsg": 9001])
            } else {
                secret = [UInt8](repeating: 9, count: 32)
            }
            let psk = Wire.hmac(secret, field("seed"))
            let phoneSalt = field("isoSalt")
            handshake = Handshake(operation: operation, phoneSalt: phoneSalt, psk: psk)
            // Music controls it sends whenever it likes, with a key the phone does not have yet
            sendPlain(0x25, 0x03, Wire.tlv([0x7C: [1], 0x7D: Self.salt, 0x7E: [UInt8](repeating: 0x5A, count: 32)]))
            reply(["message": number | 0x8000, "payload": [
                "isoSalt": Wire.hex(Self.salt), "peerAuthId": Wire.hex(Self.id), "peerUserType": 0,
                "token": Wire.hex(Wire.hmac(psk, Self.salt, phoneSalt, phoneId, Self.id)),
            ] as [String: Any]])
            return
        }
        guard var current = handshake, current.operation == operation else { return complaints.append("HiChain out of order") }
        defer { handshake = current }
        current.step += 1
        if payload["token"] != nil {
            guard field("token") == Wire.hmac(current.psk, current.phoneSalt, Self.salt, Self.id, phoneId) else { return complaints.append("wrong token") }
            current.isoKey = Wire.hkdf(current.psk, salt: current.phoneSalt + Self.salt, info: "hichain_iso_session_key")
            let mac = lastStepIsWrong ? Self.salt + Self.salt : Wire.hmac(current.psk, [0, 0, 0, 0])
            reply(["message": number | 0x8000, "payload": ["returnCodeMac": Wire.hex(mac)]])
        } else if payload["encData"] != nil {
            guard operation == 1, let challenge = Wire.gcmOpen(field("encData"), current.isoKey, field("nonce"), aad: Array("hichain_iso_exchange".utf8)),
                  challenge.count == 16 else { return complaints.append("no challenge") }
            let nonce = Array(Self.salt.prefix(12))
            reply(["message": number | 0x8000, "payload": [
                "nonce": Wire.hex(nonce), "encAuthToken": Wire.hex(Wire.gcmSeal(Self.newKey, current.isoKey, nonce, aad: challenge)),
            ]])
        } else {
            guard Wire.gcmOpen(field("encResult"), current.isoKey, field("nonce"), aad: Array("hichain_iso_result".utf8)) == [0, 0, 0, 0],
                  payload["operationCode"] as? Int == Int(operation) else { return complaints.append("no result") }
            sendPlain(0x01, 0x28, Wire.tlv([0x01: Array("com.huawei.health".utf8), 0x04: [operation], 0x05: [0]]))
            if operation == 1 {
                key = Self.newKey
            } else {
                sessionKey = Wire.hkdf(current.isoKey, salt: current.phoneSalt + Self.salt, info: "hichain_return_key")
            }
        }
    }

    // As C strings: with a NUL at the end
    private func reply(_ json: [String: Any]) {
        let text = (try? JSONSerialization.data(withJSONObject: json)).map { [UInt8]($0) } ?? []
        sendPlain(0x01, 0x28, Wire.tlv([0x01: text + [0], 0x04: [0]]))
    }

    // MARK: - Pairing without HiChain

    private var nonce: [UInt8]?
    private var phoneSerial: [UInt8]?
    // The phone whose key it has
    private var bondedSerial: [UInt8]?

    // HuaweiCrypto.computeDigest and computeDigestHiChainLite
    private func digest(_ message: [UInt8], _ nonce: [UInt8]) -> [UInt8] {
        var secret = authVersion == 2 ? Self.secretV2 : authVersion == 3 ? Self.secretV3 : Self.pinSecret
        if link == .lite {
            let hash = Wire.sha256(Array(Wire.hex(Array(pinInside.utf8)).utf8))
            for i in 0..<16 { secret[i] ^= hash[i] }
        }
        let first = link == .lite && authAlgorithm == 1
            ? Wire.pbkdf2(Array(Wire.hex(secret + message).utf8), salt: Array(Wire.hex(nonce).utf8), rounds: 1000)
            : Wire.hmac(secret + message, nonce)
        return Wire.hmac(first, nonce) + first
    }

    private var challenge: [UInt8] { authVersion == 4 ? [4, 0] : [1, 0] }

    private func authenticate(_ tags: Tags) {
        guard tags.tags == (link == .lite ? [0x01, 0x02, 0x03] : [0x01, 0x02]), let version = tags[0x02], version.count == 18,
              Array(version[..<2]) == [0, authVersion], link != .lite || tags[0x03] == [authAlgorithm] else { return complaints.append("authentication") }
        let both = (0..<16).map { UInt8($0 + 100) } + version[2...]
        guard tags[0x01] == Array(digest(challenge, both)[..<32]) else {
            return sendPlain(0x01, 0x13, Wire.tlv([0x7F: Wire.be(0x186A3, 4)]))
        }
        nonce = both
        sendPlain(0x01, 0x13, Wire.tlv([0x01: lastStepIsWrong ? [UInt8](repeating: 7, count: 32) : Array(digest([1, 0x10], both)[..<32])]))
    }

    private func tellParameters(_ tags: Tags) {
        let mac = tags.text(0x07) ?? ""
        if nonce == nil || tags.tags != [0x01, 0x03, 0x04, 0x05, 0x07, 0x09] || tags[0x04] != [2] || tags.text(0x03)?.count != 6
            || mac.range(of: "^FF:FF:FF(:[0-9A-F]{2}){3}$", options: .regularExpression) == nil
            || !mac.replacingOccurrences(of: ":", with: "").hasSuffix(tags.text(0x03) ?? "-") { complaints.append("bond parameters") }
        phoneSerial = tags[0x03]
        let isKnown = key != nil && bondedSerial == phoneSerial && !neverSaysBonded
        sendPlain(0x01, 0x0F, Wire.tlv([0x01: [isKnown ? 1 : 0], 0x09: Wire.be(Int(ivCount), 4)]))
        // Gadgetbridge goes straight on from here
        if isKnown, link.isLegacy { sessionKey = key }
    }

    // HuaweiCrypto.createSecretKey, with the address it really has
    private var addressKey: [UInt8] {
        let one = Wire.bytes(authVersion == 1 ? "6F756A796D777134636C763933373879" : "555386FC632007AA86493522B86AE25C")
        let two = Wire.bytes(authVersion == 1 ? "6231306A676664397937767375646139" : "33079BC57A886D3CF56137096F228000")
        let mixed = Wire.sha256((0..<16).map { UInt8((Int(one[$0]) * 16) % 256) ^ two[$0] })
        let address = Array((Self.mac.replacingOccurrences(of: ":", with: "") + "0000").utf8)
        return Array(Wire.sha256((0..<16).map { mixed[$0] / 64 ^ address[$0] })[..<16])
    }

    private func takeKey(_ tags: Tags) {
        guard let nonce, tags.tags == [0x01, 0x03, 0x05, 0x06, 0x07], tags[0x03] == [0], tags[0x05] == phoneSerial,
              let wrapped = tags[0x06], let iv = tags[0x07] else { return complaints.append("bond") }
        check(iv)
        let wrapping = link == .lite ? Array(digest(challenge, nonce)[32..<48]) : addressKey
        let plain = link.usesGCM ? Wire.gcmOpen(wrapped, wrapping, iv) : Wire.cbcOpen(wrapped, wrapping, iv)
        let isRead = plain?.count == 16
        if !isRead, badKey == .saysNothing { return }
        if !isRead, badKey == .hangsUp {
            Task { disconnect() }
            return
        }
        let result = isRead || badKey == .takesRubbish ? Self.success : 0x186A4
        sendPlain(0x01, 0x0E, Wire.tlv([0x7F: Wire.be(result, 4)]))
        guard result == Self.success else { return }
        key = isRead ? plain : [UInt8](repeating: 0x33, count: 16)
        bondedSerial = phoneSerial
        sessionKey = key
    }

    // MARK: - Files

    private var blockRequests = 0

    private func fileService(_ message: Message) {
        let tags = message.tags
        func metadata(_ file: File) -> [UInt8] {
            Wire.tlv([0x01: Array(file.name.utf8), 0x02: [file.type], 0x03: [file.id], 0x04: Wire.be(file.announcedSize ?? file.data.count, 4)])
        }
        let ok = Wire.tlv([0x7F: Wire.be(Self.success, 4)])
        switch message.command {
        case 0x01:
            blockRequests = 0
            guard let file = files.first(where: { tags[0x02] == [$0.type] && tags.text(0x01) == $0.name }) else {
                return send(0x2C, 0x01, Wire.tlv([0x7F: Wire.be(0x23281, 4)]))
            }
            switch file.start {
            case .metadataAndSuccess: send(0x2C, 0x01, metadata(file) + ok)
            case .metadata: send(0x2C, 0x01, metadata(file))
            case .success: send(0x2C, 0x01, ok)
            case .successThenOffer(let more):
                send(0x2C, 0x01, ok)
                send(0x2C, 0x07, metadata(file) + more)
            case .code(let code): send(0x2C, 0x01, Wire.tlv([0x7F: Wire.be(code, 4)]))
            }
        case 0x03:
            guard let file = files.first(where: { tags[0x01] == [$0.id] }) else { return complaints.append("no such file") }
            send(0x2C, 0x03, Wire.tlv([0x01: [file.id], 0x02: [8], 0x03: Wire.be(400, 2), 0x04: Wire.be(file.perRequest, 4),
                                       0x05: [file.isPlain ? 1 : 0]]))
        case 0x04:
            guard let file = files.first(where: { tags[0x01] == [$0.id] }), let offset = tags.number(0x02), let size = tags.number(0x03),
                  size > 0, size <= file.perRequest, offset + size <= file.data.count else { return complaints.append("bad block request") }
            if message.isEncrypted == file.isPlain { complaints.append("block request, encrypted: \(message.isEncrypted)") }
            if let error = file.requestError { return send(0x2C, 0x04, Wire.tlv([0x7F: Wire.be(error, 4)])) }
            let inOrder = stride(from: offset, to: offset + size, by: 400).map { Piece(offset: $0, count: min(400, offset + size - $0)) }
            let pieces = file.pieces?(offset, size, blockRequests) ?? inOrder
            blockRequests += 1
            for piece in pieces {
                let other = piece.file != nil
                let data = other ? [UInt8](repeating: 0xEE, count: piece.count) : Array(file.data[piece.offset..<(piece.offset + piece.count)])
                var body: [UInt8] = [piece.file ?? file.id]
                body += Wire.be(piece.offset, 4)
                body.append(0)
                body += data
                if file.isPlain { sendPlain(0x2C, 0x05, body) } else { send(0x2C, 0x05, body) }
            }
        // The end of a file and the acknowledgement of an offer have no answer
        case 0x06, 0x07: break
        default: complaints.append(String(format: "2C/%02X", message.command))
        }
    }
}

extension XCTestCase {
    @MainActor
    func makeBand(_ link: FakeBand.Link = .band10, timeScale: Double = 1) -> FakeBand {
        let defaults = scratchDefaults()
        return FakeBand(link, identity: BandIdentityStore(credentials: CredentialStore(secure: MemorySecrets(), legacy: defaults)),
                        timeScale: timeScale)
    }

    @MainActor
    func makePairedBand(_ link: FakeBand.Link = .band10, timeScale: Double = 1) async throws -> FakeBand {
        let band = makeBand(link, timeScale: timeScale)
        try await band.session.pair(band: "band")
        band.forgetMessages()
        return band
    }
}
