import Foundation

// Files the band hands out: nights, stress. Ported from Gadgetbridge (AGPL-3.0): packets/FileDownloadService2C.java,
// HuaweiFileDownloadManager.java, with what a Band 10 does differently.
enum FileDownload {
    static let serviceId: UInt8 = 0x2C

    enum Command {
        static let start: UInt8 = 0x01
        static let info: UInt8 = 0x03
        static let requestBlock: UInt8 = 0x04
        static let block: UInt8 = 0x05        // not TLV
        static let complete: UInt8 = 0x06
        static let offer: UInt8 = 0x07        // started by the band
    }

    // The band has nothing newer than what it already handed out
    static let nothingNew = 0x23281

    // The band said yes and never offered the file: there may be something to read, so it is not "nothing new"
    struct NotOffered: Error {}

    struct Kind: Equatable {
        let name: String
        let type: UInt8
        var dictionary: UInt32?
        // How long the band may take to prepare the file
        var patience: Double = 6
        // The size of one without records
        var emptySize = 0

        static let sleep = Kind(name: "sequence_data", type: 0x16, dictionary: 700_013, patience: 45, emptySize: 32)
        static let stress = Kind(name: "rrisqi_data.bin", type: 0x10, patience: 15, emptySize: 48)
    }

    struct File: Equatable {
        let name: String
        let type: UInt8
        let id: UInt8
        let size: Int

        init?(_ tlv: HuaweiTLV) {
            guard let name = tlv.text(0x01), let type = tlv.value(0x02)?.last, let id = tlv.value(0x03)?.last, let size = tlv.int(0x04) else { return nil }
            self.name = name
            self.type = type
            self.id = id
            self.size = size
        }
    }

    // 0x2C/0x07 from the band. The answer repeats what it said, addressees included.
    struct Offer {
        let file: File
        private let tlv: HuaweiTLV

        init?(_ tlv: HuaweiTLV) {
            guard let file = File(tlv) else { return nil }
            self.file = file
            self.tlv = tlv
        }

        func acknowledgement(status: UInt8 = 0) -> HuaweiTLV {
            var reply = HuaweiTLV()
                .with(0x01, Array(file.name.utf8))
                .with(0x02, [file.type])
                .with(0x03, [file.id])
                .with(0x04, .bigEndian(UInt32(truncatingIfNeeded: file.size)))
            if let source = tlv.value(0x08), let destination = tlv.value(0x09) {
                reply = reply.with(0x08, source).with(0x09, destination)
                for tag in [UInt8(0x0A), 0x0B] { tlv.value(tag).map { reply = reply.with(tag, $0) } }
            }
            return reply.with(0x0D, [status])
        }
    }

    struct Block: Equatable {
        let fileId: UInt8
        let offset: Int
        let data: [UInt8]

        // The decrypted body: file ID, offset (4 bytes), one unknown byte, data
        init?(_ body: [UInt8]) {
            guard body.count >= 6 else { return nil }
            fileId = body[0]
            offset = body[1..<5].reduce(0) { $0 << 8 | Int($1) }
            data = Array(body[6...])
        }
    }

    static func startRequest(_ kind: Kind, from start: Date, to end: Date) -> HuaweiTLV {
        let tlv = HuaweiTLV()
            .with(0x01, Array(kind.name.utf8))
            .with(0x02, [kind.type])
            .with(0x05, .bigEndian(UInt32(clamping: Int(start.timeIntervalSince1970))))
            .with(0x06, .bigEndian(UInt32(clamping: Int(end.timeIntervalSince1970))))
        return kind.dictionary.map { tlv.with(0x0C, .bigEndian($0)) } ?? tlv
    }

    // Where the received pieces go. Tolerates repeated, overlapping and out-of-order blocks.
    struct Assembly {
        private(set) var data: [UInt8]
        private var received = IndexSet()

        init(size: Int) { data = [UInt8](repeating: 0, count: size) }

        mutating func add(_ block: Block) {
            let end = min(block.offset + block.data.count, data.count)
            guard block.offset >= 0, block.offset < end else { return }
            data.replaceSubrange(block.offset..<end, with: block.data.prefix(end - block.offset))
            received.insert(integersIn: block.offset..<end)
        }

        var isComplete: Bool { received.count == data.count }
        func has(_ range: Range<Int>) -> Bool { range.isEmpty || received.contains(integersIn: range) }

        // The first missing stretch, no longer than one request may ask for
        func nextGap(limit: Int) -> Range<Int>? {
            guard !isComplete else { return nil }
            let start = received.contains(0) ? received.rangeView.first.map(\.upperBound) ?? 0 : 0
            let end = received.integerGreaterThan(start) ?? data.count
            return start..<min(start + max(limit, 1), end)
        }
    }

    static let largestFile = 20 * 1024 * 1024
}

extension HuaweiSession {
    // Downloads one file; nil when the band has nothing new. `keep` stores the bytes and runs before the band is told that
    // the file arrived: afterwards it may never hand it out again.
    func download(_ kind: FileDownload.Kind, from start: Date, to end: Date, keep: ([UInt8]) async throws -> Void) async throws -> [UInt8]? {
        guard activeFile == nil else { throw HuaweiSessionError.unsupported("dos descargas a la vez") }
        activeFile = (kind.name, nil)
        fileOffers.clear()
        fileBlocks.clear()
        defer { activeFile = nil }

        let response = try await request(FileDownload.serviceId, FileDownload.Command.start,
                                         FileDownload.startRequest(kind, from: start, to: end), label: kind.name, timeout: 12) {
            // A late answer about another file must not pass for this one
            ($0.tlv.flatMap(FileDownload.File.init)?.type ?? kind.type) == kind.type
        }
        let code = response.resultCode
        if code == FileDownload.nothingNew { return nil }
        if let code, code != HuaweiPacket.resultSuccess { throw HuaweiAuthError.watchError(String(format: "%@ (0x%X)", kind.name, code)) }

        let file: FileDownload.File
        if let announced = response.tlv.flatMap(FileDownload.File.init) {
            // A Band 10 may send the metadata together with 0x7F = success
            file = announced
        } else if code == HuaweiPacket.resultSuccess {
            // Only "success": the band is preparing the file and will offer it
            guard let offer = try await fileOffers.next(timeout: kind.patience, where: { $0.file.type == kind.type }) else { throw FileDownload.NotOffered() }
            send(FileDownload.serviceId, FileDownload.Command.offer, offer.acknowledgement())
            file = offer.file
        } else {
            throw HuaweiAuthError.unexpected(kind.name)
        }

        guard file.size <= FileDownload.largestFile else { throw HuaweiAuthError.unexpected("\(kind.name): \(file.size) B") }
        activeFile = (kind.name, file.id)
        if file.size == 0 {
            finish(file)
            return nil
        }
        let data = try await blocks(of: file, kind: kind)
        try await keep(data)
        finish(file)
        log(.success, "\(kind.name): \(data.count) B")
        return data
    }

    private func finish(_ file: FileDownload.File) {
        send(FileDownload.serviceId, FileDownload.Command.complete, HuaweiTLV().with(0x01, [file.id]).with(0x02, [0x01]))
    }

    private func blocks(of file: FileDownload.File, kind: FileDownload.Kind) async throws -> [UInt8] {
        let info = try await command(FileDownload.serviceId, FileDownload.Command.info,
                                     HuaweiTLV().with(0x01, [file.id]).with(0x02).with(0x03).with(0x04).with(0x05), label: "Bloques", timeout: 12)
        let timeout = max(8, Double(info.int(0x02) ?? 10))
        let limit = info.int(0x04).flatMap { $0 > 0 ? $0 : nil } ?? 4096
        let encrypted = (info.int(0x05) ?? 0) == 0

        var assembly = FileDownload.Assembly(size: file.size)
        var silences = 0
        while let gap = assembly.nextGap(limit: limit) {
            var tlv = HuaweiTLV()
                .with(0x01, [file.id])
                .with(0x02, .bigEndian(UInt32(gap.lowerBound)))
                .with(0x03, .bigEndian(UInt32(gap.count)))
            // Compared with the file's ID, not its type, as in Gadgetbridge: that is the request a Band 10 is known to accept
            if let dictionary = kind.dictionary, file.id == kind.type { tlv = tlv.with(0x04, .bigEndian(dictionary)) }
            send(FileDownload.serviceId, FileDownload.Command.requestBlock, tlv, encrypted: encrypted)

            while !assembly.has(gap) {
                guard let block = try await fileBlocks.next(timeout: timeout) else {
                    silences += 1
                    if silences > 2 { throw HuaweiSessionError.timeout(kind.name) }
                    break
                }
                assembly.add(block)
            }
        }
        return assembly.data
    }
}
