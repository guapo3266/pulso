import Foundation

// Sending a file to the band (service 0x28). The band leads: it asks for the hash, says how it wants the pieces, asks for
// one stretch after another and says when it has it all.
// Ported from Gadgetbridge (AGPL-3.0: packets/FileUpload.java) by way of HuaSideload (AGPL-3.0, HuaweiSession.swift).
enum FileUpload {
    static let serviceId: UInt8 = 0x28
    static let watchFace: UInt8 = 1

    enum Command {
        static let info: UInt8 = 0x02
        static let hash: UInt8 = 0x03
        static let parameters: UInt8 = 0x04
        static let wanted: UInt8 = 0x05
        static let piece: UInt8 = 0x06
        static let result: UInt8 = 0x07
        static let problem: UInt8 = 0x08
    }

    enum Problem: Error, Equatable, CustomStringConvertible {
        case tooMany, alreadyThere, noSpace
        case refused(Int)

        init(code: Int) {
            switch code {
            case 140_004: self = .tooMany
            case 140_008: self = .alreadyThere
            case 140_009: self = .noSpace
            default: self = .refused(code)
            }
        }

        var description: String {
            switch self {
            case .tooMany: String(localized: "No caben más carátulas en la pulsera")
            case .alreadyThere: String(localized: "Ya está en la pulsera")
            case .noSpace: String(localized: "No hay espacio en la pulsera")
            case .refused(let code): String(localized: "La pulsera no la aceptó (\(String(code)))")
            }
        }
    }

    struct Transfer {
        let data: [UInt8]
        let progress: (Double) -> Void
        // nil until the band gives it one
        var fileId: UInt8?
        var unit = 0
        var isPlain = false
    }

    static func info(name: String, size: Int, type: UInt8) -> HuaweiTLV {
        // A face also carries its number and version apart
        let parts = name.split(separator: "_", maxSplits: 1).map { Array($0.utf8) }
        return HuaweiTLV().with(0x01, Array(name.utf8)).with(0x02, .bigEndian(UInt32(size))).with(0x03, [type])
            .with(0x05, parts.first ?? []).with(0x06, parts.last ?? [])
    }

    // Each piece: file, its place in this stretch, its place in the file, and the bytes
    static func pieces(_ transfer: Transfer, from start: Int, count: Int) -> [[UInt8]] {
        let end = min(start + count, transfer.data.count)
        return stride(from: start, to: end, by: transfer.unit).enumerated().map { i, offset in
            [transfer.fileId ?? 0, UInt8(truncatingIfNeeded: i)] + .bigEndian(UInt32(offset)) + transfer.data[offset..<min(offset + transfer.unit, end)]
        }
    }
}

extension HuaweiSession {
    func upload(_ data: [UInt8], name: String, type: UInt8, progress: @escaping (Double) -> Void) async throws {
        guard transfer == nil else { throw HuaweiSessionError.unsupported("dos envíos a la vez") }
        transfer = FileUpload.Transfer(data: data, progress: progress)
        uploadEvents.clear()
        defer { transfer = nil }
        let answer = try await request(FileUpload.serviceId, FileUpload.Command.info, FileUpload.info(name: name, size: data.count, type: type), label: "Enviar archivo")
        if let code = answer.resultCode, code != HuaweiPacket.resultSuccess { throw FileUpload.Problem(code: code) }
        // Every message about it starts the wait again
        while true {
            guard let event = try await uploadEvents.next(timeout: 35) else { throw HuaweiSessionError.timeout("Enviar archivo") }
            switch event {
            case .goesOn: continue
            case .done: return
            case .failed(let code): throw FileUpload.Problem(code: code)
            }
        }
    }

    enum UploadEvent {
        case goesOn, done, failed(Int)
    }

    func handleUpload(_ command: UInt8, _ tlv: HuaweiTLV) {
        guard var current = transfer else { return }
        let service = FileUpload.serviceId
        let id = current.fileId ?? 0
        let accepted = HuaweiTLV().with(0x7F, .bigEndian(UInt32(HuaweiPacket.resultSuccess)))
        switch command {
        case FileUpload.Command.hash:
            let id = tlv.value(0x01)?.first ?? 0
            current.fileId = id
            transfer = current
            send(service, command, HuaweiTLV().with(0x01, [id]).with(0x03, HCrypto.sha256(current.data)))
        case FileUpload.Command.parameters:
            current.unit = tlv.int(0x05) ?? 0
            current.isPlain = tlv.int(0x09) == 1
            transfer = current
            let reply = accepted.with(0x01, [id])
            send(service, command, current.isPlain ? reply.with(0x09, [0x01]) : reply)
        case FileUpload.Command.wanted:
            guard current.unit > 0 else { return uploadEvents.push(.failed(0)) }
            let start = tlv.int(0x02) ?? 0, count = tlv.int(0x03) ?? 0
            // It may still ask when it has it all; the result comes after that (connect.py in Huawhoop)
            guard start < current.data.count, count > 0 else { break }
            for piece in FileUpload.pieces(current, from: start, count: count) { send(service, FileUpload.Command.piece, piece, encrypted: !current.isPlain) }
            current.progress(Double(min(start + count, current.data.count)) / Double(current.data.count))
        case FileUpload.Command.result:
            send(service, command, accepted.with(0x01, [id]))
            return uploadEvents.push(.done)
        case FileUpload.Command.problem:
            // Of an earlier one that was cut, when the band gets tired of waiting for it
            if let mine = current.fileId, let other = tlv.value(0x01)?.first, other != mine { return }
            return uploadEvents.push(.failed(tlv.int(0x7F) ?? 0))
        default: return
        }
        uploadEvents.push(.goesOn)
    }
}
