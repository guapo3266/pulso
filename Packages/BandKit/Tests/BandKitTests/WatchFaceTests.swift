import CoreGraphics
import XCTest
@testable import BandKit

@MainActor
final class WatchFaceTests: XCTestCase {
    private let builtIn = FakeBand.Face(id: "1001", version: "1.0.3", type: 0x03, name: "Classic")
    private let added = FakeBand.Face(id: "212345678", type: 0x04)

    // MARK: - The band's list

    func testTheList() async throws {
        let band = try await makePairedBand()
        band.faces = [builtIn, added]
        let faces = try await band.session.watchFaces()
        XCTAssertEqual(faces, [BandFace(id: "1001", version: "1.0.3", type: 3, name: "Classic"), BandFace(id: "212345678", version: "1.0.0", type: 4)])
        XCTAssertEqual(faces.map(\.isCurrent), [true, false])
        XCTAssertEqual(faces.map(\.isBuiltIn), [true, false])
    }

    func testUsingAndDeleting() async throws {
        let band = try await makePairedBand()
        band.faces = [builtIn, added]
        let faces = try await band.session.watchFaces()
        try await band.session.perform(.use, on: faces[1])
        XCTAssertEqual(band.faces.map { $0.type & 1 }, [0, 1])
        try await band.session.perform(.delete, on: faces[1])
        XCTAssertEqual(band.faces.map(\.id), ["1001"])
        await XCTAssertThrowsAsync({ try await band.session.perform(.use, on: faces[1]) }) { assertWatchError($0) }
    }

    // MARK: - Installing

    private func bytes(_ count: Int) -> [UInt8] {
        var random = SeededRandom(UInt64(count))
        return random.bytes(count)
    }

    func testInstalling() async throws {
        for (link, isPlain) in [(FakeBand.Link.band10, false), (.gcm, true), (.cbc, false)] {
            for count in [1, 999, 1000, 2500, 2501, 12_345] {
                let band = try await makePairedBand(link)
                band.faces = [builtIn]
                band.wantsPlainPieces = isPlain
                var progress: [Double] = []
                let face = try await band.session.install(face: bytes(count)) { progress.append($0) }
                XCTAssertEqual(band.uploaded, bytes(count))
                XCTAssertEqual(band.faces.map(\.id), ["1001", face.id])
                XCTAssertEqual(band.faces.map { $0.type & 1 }, [0, 1], "on the screen")
                XCTAssertTrue(("200000000"..."299999999").contains(face.id))
                XCTAssertEqual(progress.last, 1)
                XCTAssertEqual(progress, progress.sorted())
                XCTAssertEqual(band.complaints, [])
                XCTAssertNil(band.session.transfer)
            }
        }
    }

    func testAFaceListedUnderAnotherNumber() async throws {
        let band = try await makePairedBand()
        band.faces = [builtIn]
        band.renamesFacesTo = "777"
        let face = try await band.session.install(face: bytes(10)) { _ in }
        XCTAssertEqual(face.id, "777")
    }

    func testABandThatAsksOnceMoreAndTellsOfAnotherFile() async throws {
        let band = try await makePairedBand()
        band.asksPastTheEnd = true
        band.givesUpAnotherFile = true
        _ = try await band.session.install(face: bytes(5000)) { _ in }
        XCTAssertEqual(band.uploaded, bytes(5000))
        XCTAssertEqual(band.complaints, [])
    }

    func testOneThatIsStoredWhenNobodyWaitsAnyMore() async throws {
        let band = try await makePairedBand(timeScale: 0.02)
        band.faces = [builtIn]
        band.storesFacesSlowly = true
        await XCTAssertThrowsAsync({ _ = try await band.session.install(face: self.bytes(10)) { _ in } }) { assertTimeout($0) }
        band.send(0x27, 0x05, try XCTUnwrap(band.unsaidFace))
        await band.settle()
        XCTAssertEqual(band.faces.map { $0.type & 1 }, [0, 1])
        // Not every one it speaks of: that would change what the person chose
        band.forgetMessages()
        band.send(0x27, 0x05, try XCTUnwrap(band.unsaidFace))
        await band.settle()
        XCTAssertEqual(band.received.map(\.id), [[0x27, 0x05]])
    }

    func testNoRoom() async throws {
        let band = try await makePairedBand()
        band.uploadError = (140_009, 1500)
        await XCTAssertThrowsAsync({ _ = try await band.session.install(face: self.bytes(5000)) { _ in } }) {
            XCTAssertEqual($0 as? FileUpload.Problem, .noSpace)
        }
        XCTAssertNil(band.session.transfer)
        // And the next one goes through
        band.uploadError = nil
        _ = try await band.session.install(face: bytes(5000)) { _ in }
        XCTAssertEqual(band.uploaded, bytes(5000))
    }

    func testRefusedBeforeTheFirstByte() async throws {
        let band = try await makePairedBand()
        band.refused = [[0x28, 0x02]: 140_004]
        await XCTAssertThrowsAsync({ _ = try await band.session.install(face: self.bytes(10)) { _ in } }) {
            XCTAssertEqual($0 as? FileUpload.Problem, .tooMany)
        }
    }

    func testTheConnectionGoesInTheMiddle() async throws {
        let band = try await makePairedBand()
        band.goesAwayOn = [0x28, 0x04]
        await XCTAssertThrowsAsync({ _ = try await band.session.install(face: self.bytes(5000)) { _ in } }) { assertDisconnected($0) }
        XCTAssertNil(band.session.transfer)
    }

    func testABandThatFallsSilent() async throws {
        let band = try await makePairedBand(timeScale: 0.02)
        band.silent = [[0x28, 0x03]]
        await XCTAssertThrowsAsync({ _ = try await band.session.install(face: self.bytes(10)) { _ in } }) { assertTimeout($0) }
    }

    // MARK: - Packages

    private func package(screen: String = "HWHD07", face: [UInt8] = [1, 2, 3]) -> Data {
        Data(ZipArchive.make([
            ("description.xml", Array("<?xml version=\"1.0\"?><HwTheme><title> Prueba </title><screen>\(screen)</screen></HwTheme>".utf8)),
            ("com.huawei.watchface", face),
            ("preview/cover.jpg", [9, 9]),
        ]))
    }

    func testOpeningAPackage() throws {
        let plain = try FacePackage(package())
        XCTAssertEqual(plain.title, "Prueba")
        XCTAssertEqual(plain.face, [1, 2, 3])
        XCTAssertEqual(plain.cover, Data([9, 9]))
        // Newer ones hold another zip
        let zipped = try FacePackage(package(face: ZipArchive.make([("watchface.bin", [7, 8])])))
        XCTAssertEqual(zipped.face, [7, 8])
    }

    func testPackagesThatAreNotForTheBand() {
        XCTAssertThrowsError(try FacePackage(package(screen: "HWHD09"))) { XCTAssertEqual($0 as? FacePackage.Problem, .forAnotherScreen) }
        XCTAssertThrowsError(try FacePackage(Data("no".utf8))) { XCTAssertEqual($0 as? FacePackage.Problem, .notAFace) }
        XCTAssertThrowsError(try FacePackage(Data(ZipArchive.make([("a.txt", [1])])))) { XCTAssertEqual($0 as? FacePackage.Problem, .notAFace) }
    }

    // MARK: - A face with a photo

    private func photo(_ width: Int, _ height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var random = SeededRandom(5)
        for x in stride(from: 0, to: width, by: 20) {
            for y in stride(from: 0, to: height, by: 20) {
                context.setFillColor(CGColor(srgbRed: .random(in: 0...1, using: &random), green: .random(in: 0...1, using: &random), blue: .random(in: 0...1, using: &random), alpha: 1))
                context.fill(CGRect(x: x, y: y, width: 20, height: 20))
            }
        }
        return context.makeImage()!
    }

    private func pixels(_ image: CGImage) -> [UInt8] {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: image.width * image.height * 4))
    }

    // What the band puts together out of the file is, to the pixel, the face that was shown
    func testThePiecesMakeTheWholePicture() throws {
        for layout in PhotoFace.Layout.allCases {
            let face = PhotoFace(photo: photo(400, 700), area: CGRect(x: 30, y: 60, width: 291, height: 552), layout: layout)
            let file = face.file(title: "Foto")
            let read = try XCTUnwrap(FaceReader(file))
            XCTAssertEqual(read.pictures.count, 1 + 1 + 29 + 10 + 7)
            XCTAssertEqual([read.pictures[0].width, read.pictures[0].height], [126, 238])
            for (hour, minute, weekday) in [(10, 8, 1), (23, 59, 7), (0, 0, 4), (17, 46, 3)] {
                let made = read.draw(hour: hour, minute: minute, weekday: weekday, alwaysOn: false)
                let shown = pixels(face.preview(.init(hour: hour, minute: minute, weekday: weekday, day: 1)))
                // Where the band writes the day by itself nothing can be compared
                let day = try XCTUnwrap(read.dayBox)
                let wrong = stride(from: 0, to: shown.count, by: 4).filter { i in
                    let x = i / 4 % 194, y = i / 4 / 194
                    return !(day.x - 2..<day.x + day.width + 2 ~= x && day.y..<day.y + 30 ~= y) && made[i..<i + 3] != shown[i..<i + 3]
                }
                XCTAssertEqual(wrong.count, 0, "\(layout) \(hour):\(minute)")
            }
            // Mostly black when always on
            let dark = read.draw(hour: 10, minute: 8, weekday: 1, alwaysOn: true)
            let lit = stride(from: 0, to: dark.count, by: 4).filter { dark[$0] > 40 }.count
            XCTAssertGreaterThan(lit, 500)
            XCTAssertLessThan(lit, 194 * 368 / 5)
            XCTAssertLessThan(file.count, 1_200_000)
            try save(file, "foto-\(layout.rawValue).bin")
        }
    }

    // For a look at it with another program than the one that wrote it
    private func save(_ file: [UInt8], _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["CARATULAS"] else { return }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try Data(file).write(to: URL(fileURLWithPath: folder).appending(path: name))
    }

    func testEverythingIsInsideTheScreen() throws {
        for layout in PhotoFace.Layout.allCases {
            let read = try XCTUnwrap(FaceReader(PhotoFace(photo: photo(194, 368), area: CGRect(x: 0, y: 0, width: 194, height: 368), layout: layout).file(title: "Foto")))
            for piece in read.pieces {
                XCTAssertTrue(piece.x >= 0 && piece.y >= 0 && piece.x + piece.width <= 194 && piece.y + piece.height <= 368, "\(layout) \(piece)")
            }
        }
    }

    func testPacking() {
        func picture(_ pixels: [[UInt8]]) -> FaceFile.Picture { FaceFile.Picture(width: pixels.count, height: 1, pixels: pixels.flatMap { $0 }) }
        let a: [UInt8] = [1, 2, 3, 255], b: [UInt8] = [4, 5, 6, 255]
        // Three stay as they are, four become one with a count; blue goes first
        XCTAssertEqual(FaceFile.pack(picture([a, a, a, b, b, b, b])),
                       [0x45, 0x23, 0x88, 0x88, 7, 0, 1, 0] + [3, 2, 1, 255] + [3, 2, 1, 255] + [3, 2, 1, 255] + [0x89, 0x67, 0x45, 0x23, 6, 5, 4, 255, 4, 0, 0, 0])
    }
}

// Reads the binary back the way the band does, from its description
private struct FaceReader {
    struct Piece {
        var x: Int, y: Int, width: Int, height: Int
    }

    private struct Layer {
        var kind = 0
        var body = Fields([])
        var mode: Int { body.number([0: 7, 1: 5, 2: 6][kind] ?? 0) ?? 0 }
    }

    struct Fields {
        private(set) var items: [(field: Int, number: Int, bytes: [UInt8])] = []

        init(_ data: [UInt8]) {
            var i = 0
            func varint() -> Int {
                var value = 0, shift = 0
                while true {
                    let byte = data[i]
                    i += 1
                    value |= Int(byte & 0x7F) << shift
                    shift += 7
                    if byte < 0x80 { return value }
                }
            }
            while i < data.count {
                let key = varint(), value = varint()
                if key & 7 == 2 {
                    items.append((key >> 3, 0, Array(data[i..<i + value])))
                    i += value
                } else {
                    items.append((key >> 3, value, []))
                }
            }
        }

        func number(_ field: Int) -> Int? { items.first { $0.field == field }?.number }
        func all(_ field: Int) -> [[UInt8]] { items.filter { $0.field == field }.map(\.bytes) }
        func inside(_ field: Int) -> Fields? { all(field).first.map(Fields.init) }
        func text(_ field: Int) -> [String] { all(field).map { String(decoding: $0, as: UTF8.self) } }
    }

    private(set) var pictures: [FaceFile.Picture] = []
    private var layers: [Layer] = []

    init?(_ file: [UInt8]) {
        func little(_ at: Int, _ size: Int) -> Int { (0..<size).reduce(0) { $0 | Int(file[at + $1]) << (8 * $1) } }
        let proto = little(2, 2), table = little(4, 2), body = little(8, 4)
        guard little(0, 2) == 2, 16 + proto + table + body == file.count else { return nil }
        let start = 16 + proto + table
        guard Array(file[start..<start + 8]) == [0x55, 0x55, 0x55, 0x55, 1, 0, 0, 1] else { return nil }
        for i in 0..<table / 8 {
            var p = start + little(16 + proto + 8 * i, 4)
            let end = p + little(20 + proto + 8 * i, 4)
            guard Array(file[p..<p + 4]) == [0x45, 0x23, 0x88, 0x88] else { return nil }
            var picture = FaceFile.Picture(width: little(p + 4, 2), height: little(p + 6, 2), pixels: [])
            p += 8
            while p < end {
                var run = 1
                if Array(file[p..<p + 4]) == [0x89, 0x67, 0x45, 0x23] {
                    run = little(p + 8, 4)
                    p += 4
                }
                let pixel = [file[p + 2], file[p + 1], file[p], file[p + 3]]
                for _ in 0..<run { picture.pixels += pixel }
                p += run > 1 ? 8 : 4
            }
            guard p == end, picture.pixels.count == picture.width * picture.height * 4 else { return nil }
            pictures.append(picture)
        }
        let face = Fields(Array(file[16..<16 + proto]))
        guard face.text(4) == ["HWHD07"] else { return nil }
        for element in face.all(1).map(Fields.init) {
            for data in element.all(5) + element.all(8).flatMap({ Fields($0).all(6) }) {
                let layer = Fields(data), kind = layer.number(2) ?? -1
                guard let body = layer.inside([0: 3, 1: 4, 2: 5][kind] ?? 0) else { return nil }
                layers.append(Layer(kind: kind, body: body))
            }
        }
    }

    private func picture(_ name: String) -> FaceFile.Picture { pictures[Int(name)! - 1] }

    var dayBox: Piece? {
        layers.first { $0.kind == 0 }?.body.inside(1).map { Piece(x: $0.number(1)!, y: $0.number(2)!, width: $0.number(3)!, height: $0.number(4)!) }
    }

    var pieces: [Piece] {
        layers.filter { $0.kind != 0 }.flatMap { layer in
            layer.body.text(1).map { name in
                let place = layer.body.inside(2)!, picture = picture(name)
                return Piece(x: place.number(1)!, y: place.number(2)!, width: picture.width, height: picture.height)
            }
        } + [dayBox].compactMap { $0 }
    }

    func draw(hour: Int, minute: Int, weekday: Int, alwaysOn: Bool) -> [UInt8] {
        let values = [59: hour / 10, 60: hour % 10, 61: minute / 10, 62: minute % 10, 52: weekday]
        var screen = [UInt8](repeating: 0, count: 194 * 368 * 4)
        for layer in layers where layer.kind != 0 && layer.mode == (alwaysOn ? 1 : 0) {
            let names = layer.body.text(1), place = layer.body.inside(2)!
            let picture = picture(names[layer.kind == 1 ? 0 : values[layer.body.number(3)!]!])
            for y in 0..<picture.height {
                let from = y * picture.width * 4, to = ((place.number(2)! + y) * 194 + place.number(1)!) * 4
                screen.replaceSubrange(to..<to + picture.width * 4, with: picture.pixels[from..<from + picture.width * 4])
            }
        }
        return screen
    }
}
