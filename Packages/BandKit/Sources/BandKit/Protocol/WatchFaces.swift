import Foundation

// The watch faces in the band. Ported from Gadgetbridge (AGPL-3.0, packets/Watchface.java) by way of HuaSideload
// (AGPL-3.0, WatchFaceSupport.swift), where installing on this band is proven.
struct BandFace: Equatable, Identifiable {
    var id: String
    var version: String
    // Bit 0 in use, bit 1 built in
    var type: Int
    var name = ""
    // 0 for the ordinary ones: photo, video and the like have a number
    var kind = 0

    var isCurrent: Bool { type & 1 != 0 }
    var isBuiltIn: Bool { type & 2 != 0 }
    // An ordinary one of Huawei's store: it can be deleted (bit 2), and of the rest only bit 3 may be there
    var isReplaceable: Bool { type & ~0x09 == 0x04 && kind == 0 }
}

enum WatchFaces {
    static let serviceId: UInt8 = 0x27

    enum Command {
        static let screen: UInt8 = 0x01
        static let list: UInt8 = 0x02
        static let operation: UInt8 = 0x03
        static let stored: UInt8 = 0x05
        static let names: UInt8 = 0x06
    }

    enum Operation: UInt8 { case use = 1, delete = 2 }

    // The band has stored a face and waits for the phone's word before showing it
    struct Stored: Equatable {
        var id: String
        var version: String
        // It leaves it to the phone to put it on the screen
        var wantsUse: Bool
        init?(_ tlv: HuaweiTLV) {
            guard let id = tlv.text(0x01) else { return nil }
            self.id = id
            version = tlv.text(0x02) ?? ""
            wantsUse = tlv.int(0x03) == 2
        }

        var reply: HuaweiTLV { WatchFaces.name(id, version).with(0x7F, .bigEndian(UInt32(HuaweiPacket.resultSuccess))) }
    }

    static func operation(_ operation: Operation, _ id: String, _ version: String) -> HuaweiTLV { name(id, version).with(0x03, [operation.rawValue]) }
    static func name(_ id: String, _ version: String) -> HuaweiTLV { HuaweiTLV().with(0x01, Array(id.utf8)).with(0x02, Array(version.utf8)) }

    // nil when it makes no sense
    static func screen(_ tlv: HuaweiTLV) -> BandScreen? {
        guard let width = tlv.int(0x02), let height = tlv.int(0x03), (1...2000).contains(width), (1...2000).contains(height) else { return nil }
        return BandScreen(width: width, height: height)
    }

    // Only 0x7F other than these is a refusal: here success is mostly 0
    static func isSuccess(_ code: Int?) -> Bool { code == nil || code == 0 || code == HuaweiPacket.resultSuccess }

    static func list(_ tlv: HuaweiTLV) -> [BandFace]? {
        tlv.nested(0x81)?.all(0x82).compactMap { face in
            face.text(0x03).map { BandFace(id: $0, version: face.text(0x04) ?? "", type: face.int(0x05) ?? 0, kind: face.int(0x07) ?? 0) }
        }
    }

    // "1.0.9" -> "1.0.10". nil when it is not made of numbers.
    static func nextVersion(_ version: String) -> String? {
        var parts = version.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard let last = parts.last.flatMap({ Int32($0) }), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { ("0"..."9").contains($0) } }) else { return nil }
        parts[parts.count - 1] = String(Int(last) + 1)
        return parts.joined(separator: ".")
    }

    // 200000000 to 299999999: clear of the numbers of Huawei's own store (WristMirror)
    static func freeId(_ taken: [BandFace]) -> String {
        let known = Set(taken.map(\.id))
        while true {
            let id = String(Int.random(in: 200_000_000...299_999_999))
            if !known.contains(id) { return id }
        }
    }
}

extension BandInfo {
    var isBand10: Bool { model?.hasPrefix("NOR-B") == true }

    // The WATCH 4, 5 and Ultimate, but not the WATCH GT, FIT or D (WristMirror's notes, by way of HuaSideload)
    var takesWholeFaces: Bool { isWatch("\\d|ULTIMATE") }

    // From firmware 6.0.0.32 on the WATCH GT and FIT take no new faces, only another version of one of the store (WristMirror
    // and HuaSideload, which proved it on a GT 6 Pro). Bands with as new a firmware do take them.
    var onlyReplacesFaces: Bool {
        guard let firmware, isWatch("GT|FIT") else { return false }
        let numbers = firmware.prefix { $0.isNumber || $0 == "." }.split(separator: ".").compactMap { Int($0) }
        return !numbers.isEmpty && !numbers.lexicographicallyPrecedes([6, 0, 0, 32])
    }

    private func isWatch(_ kind: String) -> Bool {
        [name, advertised].contains { $0?.range(of: "\\bWATCH\\s+(\(kind))", options: [.regularExpression, .caseInsensitive]) != nil }
    }
}

extension HuaweiSession {
    func faceScreen() async throws -> BandScreen {
        let asked: [UInt8] = [0x01, 0x02, 0x03, 0x04, 0x05, 0x0E, 0x0F]
        let response = try await request(WatchFaces.serviceId, WatchFaces.Command.screen, asked.reduce(HuaweiTLV()) { $0.with($1) }, label: "Pantalla", timeout: 5)
        guard let screen = response.tlv.flatMap(WatchFaces.screen) else { throw HuaweiAuthError.unexpected("pantalla") }
        noteOnce("Pantalla de \(screen.width) × \(screen.height) (\(screen.code ?? "desconocida"))")
        return screen
    }

    func watchFaces() async throws -> [BandFace] {
        // 06 = 3: "overseas non-test" in Gadgetbridge
        let response = try await request(WatchFaces.serviceId, WatchFaces.Command.list, HuaweiTLV().with(0x01).with(0x06, [0x03]), label: "Carátulas")
        guard var faces = response.tlv.flatMap(WatchFaces.list) else { throw HuaweiAuthError.unexpected("carátulas") }
        guard !faces.isEmpty else { return [] }
        // The built-in ones may have no name to tell
        let asked = faces.reduce(HuaweiTLV()) { $0.with(0x83, HuaweiTLV().with(0x04, Array($1.id.utf8)).serialize()) }
        let names = try? await request(WatchFaces.serviceId, WatchFaces.Command.names, HuaweiTLV().with(0x01, [0x01]).with(0x82, asked.serialize()),
                                       label: "Nombres de carátulas", timeout: 5)
        for item in names?.tlv?.nested(0x82)?.all(0x83) ?? [] {
            guard let i = faces.firstIndex(where: { $0.id == item.text(0x04) }) else { continue }
            faces[i].name = item.text(0x05) ?? ""
        }
        return faces
    }

    func perform(_ operation: WatchFaces.Operation, on face: BandFace) async throws {
        let response = try await request(WatchFaces.serviceId, WatchFaces.Command.operation,
                                         WatchFaces.operation(operation, face.id, face.version), label: "Carátula")
        guard WatchFaces.isSuccess(response.resultCode) else {
            throw HuaweiAuthError.watchError(String(format: "Carátula (0x%X)", response.resultCode ?? 0))
        }
    }

    // Sends a face and follows it until the band lists it: a finished transfer is not enough
    func install(face: [UInt8], progress: @escaping (Double) -> Void) async throws -> BandFace {
        let before = (try? await watchFaces()) ?? []
        let id = WatchFaces.freeId(before)
        // It may list it under another number: then it is the one that was not there
        let known = Set(before.map(\.id))
        return try await deliver(face, id: id, version: "1.0.0", progress: progress) { faces in
            faces.first { $0.id == id } ?? faces.first { !before.isEmpty && !known.contains($0.id) }
        }
    }

    // Puts a face in the place of another, as if it were a newer version of it
    func replace(_ old: BandFace, with face: [UInt8], progress: @escaping (Double) -> Void) async throws -> BandFace {
        guard old.isReplaceable, let version = WatchFaces.nextVersion(old.version) else { throw HuaweiSessionError.unsupported("reemplazar esa carátula") }
        let response = try await request(WatchFaces.serviceId, WatchFaces.Command.operation, WatchFaces.operation(.use, old.id, version), label: "Reemplazar carátula")
        guard WatchFaces.isSuccess(response.resultCode) else {
            throw HuaweiAuthError.watchError(String(format: "Reemplazar carátula (0x%X)", response.resultCode ?? 0))
        }
        // It says whether it wants the file
        guard response.tlv?.int(0x04) == 1 else { throw HuaweiAuthError.watchError("Reemplazar carátula: no pide el archivo") }
        return try await deliver(face, id: old.id, version: version, progress: progress) { faces in faces.first { $0.id == old.id && $0.version == version } }
    }

    // Until `find` has it in the band's list
    private func deliver(_ face: [UInt8], id: String, version: String, progress: @escaping (Double) -> Void, find: ([BandFace]) -> BandFace?) async throws -> BandFace {
        lastStoredFace = nil
        sentFace = id
        try await upload(face, name: id + "_" + version, type: FileUpload.watchFace, progress: progress)
        // Storing it takes a while. Once it says so the list is right; without a word it is asked now and then.
        for _ in 0..<23 {
            try await pause(4) { self.lastStoredFace != nil }
            guard let faces = try? await watchFaces() else { continue }
            if let new = find(faces) {
                // On the screen right away, which it may have done already
                if !new.isCurrent { try? await perform(.use, on: new) }
                return new
            }
            lastStoredFace = nil
        }
        throw HuaweiSessionError.timeout("Carátula")
    }

    // At most `seconds`, less when `isOver` before that
    private func pause(_ seconds: Double, until isOver: () -> Bool) async throws {
        for _ in 0..<8 where !isOver() { try await CommandRunner.pause(.seconds(seconds * timeScale / 8)) }
    }
}
