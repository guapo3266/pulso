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

    // MARK: - The screen

    func testTheScreen() async throws {
        let band = try await makePairedBand()
        let own = try await band.session.faceScreen()
        XCTAssertEqual(own, .band10)
        XCTAssertEqual(band.received.last?.tags.items.map { $0.tag }, [0x01, 0x02, 0x03, 0x04, 0x05, 0x0E, 0x0F])
        band.screen = (408, 480)
        let watch = try await band.session.faceScreen()
        XCTAssertEqual(watch.code, "HWHD13")
        // A size nobody knows has no name, so nothing can be made for it
        band.screen = (500, 300)
        let strange = try await band.session.faceScreen()
        XCTAssertNil(strange.code)
        XCTAssertFalse(strange.takesPhotos)
    }

    func testABandThatDoesNotTellItsScreen() async throws {
        let band = try await makePairedBand(timeScale: 0.02)
        for nonsense in [(0, 0), (194, 0), (65_535, 368)] {
            band.screen = nonsense
            await XCTAssertThrowsAsync({ _ = try await band.session.faceScreen() })
        }
        band.screen = nil
        await XCTAssertThrowsAsync({ _ = try await band.session.faceScreen() }) { assertTimeout($0) }
    }

    func testTheKnownScreens() {
        XCTAssertEqual(BandScreen.named("HNHD02"), .band10)
        XCTAssertEqual(BandScreen.band10.code, "HWHD07")
        XCTAssertEqual(BandScreen.named("HNHD01")?.code, "HWHD09")
        XCTAssertNil(BandScreen.named("HWHD99"))
        XCTAssertEqual(BandScreen.known.filter { !$0.value.takesPhotos }.map { $0.key }, ["HWHD03", "HWHD04"])
        XCTAssertEqual(Set(BandScreen.known.map { $0.value }.filter(\.isRound).map(\.width)), [240, 320, 390, 454, 466])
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

    // MARK: - In the place of another

    func testTheNextVersion() {
        for (version, next) in [("1.0.0", "1.0.1"), ("1.0.9", "1.0.10"), ("2.99", "2.100"), ("7", "8")] {
            XCTAssertEqual(WatchFaces.nextVersion(version), next)
        }
        for version in ["", "1.0.", "1..0", "1.0.b", "v1.0.0", "1.-2", "1.99999999999999999999"] { XCTAssertNil(WatchFaces.nextVersion(version), version) }
    }

    func testWhichFacesCanBeReplaced() async throws {
        func can(_ type: Int, kind: Int = 0) -> Bool { BandFace(id: "1", version: "1.0.0", type: type, kind: kind).isReplaceable }
        // Also when it is the one in use
        XCTAssertEqual([0x04, 0x05, 0x0C, 0x0D].map { can($0) }, [true, true, true, true])
        // Built in, not to be deleted, video, photo, on trial, kaleidoscope, and something unknown
        for type in [0x00, 0x01, 0x02, 0x03, 0x06, 0x14, 0x24, 0x44, 0x84, 0x104] { XCTAssertFalse(can(type), "\(type)") }
        XCTAssertFalse(can(0x04, kind: 2))
        // As the band tells it
        let band = try await makePairedBand()
        band.faces = [builtIn, added, FakeBand.Face(id: "3", type: 0x04, kind: 1)]
        let faces = try await band.session.watchFaces()
        XCTAssertEqual(faces.map(\.isReplaceable), [false, true, false])
    }

    func testWhichWatchesOnlyReplace() {
        func only(_ name: String?, _ firmware: String?) -> Bool { BandInfo(name: name, firmware: firmware).onlyReplacesFaces }
        XCTAssertTrue(only("HUAWEI WATCH GT 6 Pro-A1B", "6.1.0.117(C00E110R1P2)"))
        XCTAssertTrue(only("HUAWEI WATCH GT 6 Pro-A1B", "6.1"))
        XCTAssertTrue(only("HUAWEI WATCH FIT 4-A1B", "6.1.0.117"))
        XCTAssertTrue(only("HUAWEI WATCH FIT 4-A1B", "6.0.0.32"))
        XCTAssertFalse(only("HUAWEI WATCH FIT 4-A1B", "6.0.0.31"))
        XCTAssertFalse(only("HUAWEI WATCH GT 3 SE-A1B", "3.0.0.69(C00M02)"))
        XCTAssertFalse(only("HUAWEI WATCH 5-A1B", "6.1.0.100"))
        XCTAssertFalse(only("HUAWEI WATCH Ultimate-A1B", "6.1.0.100"))
        XCTAssertFalse(only("NOR-B29", "5.0.0.167"))
        XCTAssertFalse(only("HUAWEI Band 11-A1B", "6.0.0.130"))
        XCTAssertFalse(only("HUAWEI WATCH GT 6 Pro-A1B", nil))
        XCTAssertFalse(only(nil, "6.1.0.117"))
    }

    // A real Band 10 gives its model number for a name
    func testWatchesThatOnlyTellTheirNameOverBluetooth() {
        func info(_ name: String, _ bluetooth: String) -> BandInfo {
            BandInfo(model: name, name: name, firmware: "6.1.0.117", advertised: BandInfo.advertised(bluetooth))
        }
        let round = info("ABC-B19", "HUAWEI WATCH GT 6 Pro-A1B")
        XCTAssertTrue(round.onlyReplacesFaces)
        XCTAssertFalse(round.takesWholeFaces)
        XCTAssertEqual(round.title, "HUAWEI WATCH GT 6 Pro")
        XCTAssertTrue(info("ABC-B19", "HUAWEI WATCH 5-0F3").takesWholeFaces)
        let band = info("NOR-B29", "HUAWEI Band 10-A1B")
        XCTAssertFalse(band.onlyReplacesFaces || band.takesWholeFaces)
        XCTAssertEqual(band.title, "HUAWEI Band 10")
        XCTAssertEqual(BandInfo(name: "HUAWEI Band 9").title, "HUAWEI Band 9")
    }

    func testReplacing() async throws {
        let band = try await makePairedBand()
        band.faces = [builtIn, FakeBand.Face(id: "5551", version: "1.0.9", type: 0x04, name: "Aurora")]
        band.wantsNewVersions = true
        let old = try await band.session.watchFaces()[1]
        band.forgetMessages()
        let new = try await band.session.replace(old, with: bytes(5000)) { _ in }
        XCTAssertEqual([new.id, new.version], ["5551", "1.0.10"])
        XCTAssertEqual(band.uploaded, bytes(5000))
        XCTAssertEqual(band.faces.map(\.id), ["1001", "5551"])
        XCTAssertEqual(band.faces.map { $0.type & 1 }, [0, 1], "on the screen")
        let asked = try XCTUnwrap(band.received.first)
        XCTAssertEqual(asked.id, [0x27, 0x03])
        XCTAssertEqual([asked.tags.text(0x01), asked.tags.text(0x02)], ["5551", "1.0.10"])
        XCTAssertEqual(asked.tags[0x03], [1])
        XCTAssertEqual(band.messages(0x28, 0x02).first?.tags.text(0x01), "5551_1.0.10")
        XCTAssertEqual(band.complaints, [])
    }

    func testReplacingThatDoesNotGoThrough() async throws {
        // It says no, or yes without asking for the file
        for wants in [nil, false] as [Bool?] {
            let band = try await makePairedBand()
            band.faces = [builtIn, added]
            band.wantsNewVersions = wants
            let old = try await band.session.watchFaces()[1]
            await XCTAssertThrowsAsync({ _ = try await band.session.replace(old, with: self.bytes(10)) { _ in } }) { assertWatchError($0) }
            XCTAssertTrue(band.messages(0x28, 0x02).isEmpty)
            XCTAssertEqual(band.uploaded, [])
            XCTAssertEqual(band.faces, [builtIn, added])
        }
    }

    func testReplacingOneThatCannotBe() async throws {
        let band = try await makePairedBand()
        band.faces = [builtIn]
        band.wantsNewVersions = true
        let old = try await band.session.watchFaces()[0]
        band.forgetMessages()
        await XCTAssertThrowsAsync({ _ = try await band.session.replace(old, with: self.bytes(10)) { _ in } })
        XCTAssertTrue(band.received.isEmpty)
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
        XCTAssertEqual(plain.screen, .band10)
        XCTAssertEqual(plain.file(for: nil), [1, 2, 3])
        XCTAssertEqual(plain.cover, Data([9, 9]))
    }

    // Newer ones hold another zip, and only some watches want all of it
    func testWhatIsSentOfAPackage() throws {
        let inner = ZipArchive.make([("watchface.bin", [7, 8])])
        let zipped = try FacePackage(package(face: inner))
        for name in ["NOR-B29", "HUAWEI Band 10-A1B", "HUAWEI WATCH GT 5-A1B", "HUAWEI WATCH FIT 4 Pro-A1B", "HUAWEI WATCH D2-A1B"] {
            XCTAssertEqual(zipped.file(for: BandInfo(name: name)), [7, 8], name)
        }
        for name in ["HUAWEI WATCH 4 Pro-A1B", "HUAWEI WATCH 5-A1B", "HUAWEI WATCH Ultimate-A1B"] {
            XCTAssertEqual(zipped.file(for: BandInfo(name: name)), inner, name)
        }
    }

    func testTheScreenOfAPackage() throws {
        XCTAssertEqual(try FacePackage(package(screen: "HNHD02")).screen, .band10)
        XCTAssertEqual(try FacePackage(package(screen: "HWHD09")).screen, BandScreen(width: 466, height: 466))
        XCTAssertEqual(try FacePackage(package(screen: "HWHD09")).screen, try FacePackage(package(screen: "HNHD01")).screen)
        XCTAssertNotEqual(try FacePackage(package(screen: "HWHD02")).screen, try FacePackage(package(screen: "HWHD09")).screen)
    }

    func testPackagesThatAreForNothingKnown() {
        for screen in ["HWHD99", ""] {
            XCTAssertThrowsError(try FacePackage(package(screen: screen))) { XCTAssertEqual($0 as? FacePackage.Problem, .forAnotherScreen) }
        }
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

    // One of each size that takes photos
    private var screens: [BandScreen] { Set(BandScreen.known.map { $0.value }).filter(\.takesPhotos).sorted { ($0.width, $0.height) < ($1.width, $1.height) } }

    private func face(on screen: BandScreen, _ layout: PhotoFace.Layout) -> PhotoFace {
        // As much of the photo as has the shape of the screen
        let width = min(291, 552 * screen.width / screen.height)
        return PhotoFace(photo: photo(400, 700), screen: screen,
                         area: CGRect(x: 30, y: 60, width: width, height: screen == .band10 ? 552 : width * screen.height / screen.width), layout: layout)
    }

    // What the band puts together out of the file is, to the pixel, the face that was shown
    func testThePiecesMakeTheWholePicture() throws {
        for screen in screens {
            for layout in PhotoFace.Layout.allCases {
                let face = face(on: screen, layout), what = "\(screen.width) x \(screen.height) \(layout)"
                let file = face.file(title: "Foto")
                let read = try XCTUnwrap(FaceReader(file), what)
                XCTAssertEqual(read.screen, screen)
                XCTAssertEqual(read.pictures.count, 1 + 1 + 29 + 10 + 7)
                XCTAssertEqual([read.pictures[1].width, read.pictures[1].height], [screen.width, screen.height])
                for (hour, minute, weekday) in [(10, 8, 1), (23, 59, 7), (0, 0, 4), (17, 46, 3)] {
                    let made = read.draw(hour: hour, minute: minute, weekday: weekday, alwaysOn: false)
                    let shown = pixels(face.preview(.init(hour: hour, minute: minute, weekday: weekday, day: 1)))
                    // Where the band writes the day by itself nothing can be compared
                    let day = try XCTUnwrap(read.dayBox)
                    let wrong = stride(from: 0, to: shown.count, by: 4).filter { i in
                        let x = i / 4 % screen.width, y = i / 4 / screen.width
                        guard !(day.x - 2..<day.x + day.width + 2).contains(x) || !(day.y..<day.y + day.height + 8).contains(y) else { return false }
                        return made[i] != shown[i] || made[i + 1] != shown[i + 1] || made[i + 2] != shown[i + 2]
                    }
                    XCTAssertEqual(wrong.count, 0, "\(what) \(hour):\(minute)")
                }
                // Mostly black when always on
                let dark = read.draw(hour: 10, minute: 8, weekday: 1, alwaysOn: true)
                let lit = stride(from: 0, to: dark.count, by: 4).filter { dark[$0] > 40 }.count
                XCTAssertGreaterThan(lit, 500, what)
                XCTAssertLessThan(lit, screen.width * screen.height / 5, what)
                XCTAssertLessThan(file.count, 17 * screen.width * screen.height, what)
                try save(file, "foto-\(layout.rawValue)\(screen == .band10 ? "" : "-\(screen.height)x\(screen.width)").bin")
            }
        }
    }

    // The one that is proven on a real Band 10: everything stays where it was
    func testTheFaceOfABand10() throws {
        let places: [PhotoFace.Layout: (weekday: [Int], day: [Int], digits: [[Int]])] = [
            .top: ([59, 9, 48, 23], [111, 7, 30, 22], [[11, 42, 41, 63], [52, 42, 41, 63], [101, 42, 41, 63], [142, 42, 41, 63]]),
            .bottom: ([59, 240, 48, 23], [111, 238, 30, 22], [[11, 273, 41, 63], [52, 273, 41, 63], [101, 273, 41, 63], [142, 273, 41, 63]]),
            .tall: ([59, 9, 48, 23], [111, 7, 30, 22], [[33, 42, 64, 88], [97, 42, 64, 88], [33, 138, 64, 88], [97, 138, 64, 88]]),
        ]
        for (layout, place) in places {
            let read = try XCTUnwrap(FaceReader(face(on: .band10, layout).file(title: "Foto")))
            XCTAssertEqual(read.code, "HWHD07")
            XCTAssertEqual([read.pictures[0].width, read.pictures[0].height], [126, 238])
            XCTAssertEqual(read.dayFont, [146, 0])
            XCTAssertEqual(read.dayBox?.numbers, place.day)
            XCTAssertEqual(read.pieces(of: 52).map(\.numbers), Array(repeating: place.weekday, count: 8), "\(layout)")
            for (value, digit) in zip(59...62, place.digits) {
                XCTAssertEqual(Set(read.pieces(of: value).map(\.numbers)), [digit], "\(layout)")
            }
        }
    }

    func testTheFaceOfARoundWatch() throws {
        let screen = BandScreen(width: 466, height: 466)
        for layout in PhotoFace.Layout.allCases {
            let read = try XCTUnwrap(FaceReader(face(on: screen, layout).file(title: "Foto")))
            XCTAssertEqual(read.code, "HWHD09")
            XCTAssertEqual([read.pictures[0].width, read.pictures[0].height], [250, 250])
            // As in DataSport
            XCTAssertEqual(read.dayFont, [149, 1])
            XCTAssertEqual(read.dayBox.map { [$0.width, $0.height] }, [46, 30])
        }
    }

    // For a look at it with another program than the one that wrote it
    private func save(_ file: [UInt8], _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["CARATULAS"] else { return }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try Data(file).write(to: URL(fileURLWithPath: folder).appending(path: name))
    }

    func testEverythingIsInsideTheScreen() throws {
        for screen in screens {
            for layout in PhotoFace.Layout.allCases {
                let read = try XCTUnwrap(FaceReader(face(on: screen, layout).file(title: "Foto")))
                let day = try XCTUnwrap(read.dayBox), what = "\(screen.width) x \(screen.height) \(layout)"
                for piece in (52...62).flatMap(read.pieces) + [day] {
                    XCTAssertTrue(piece.x >= 0 && piece.y >= 0, "\(what) \(piece)")
                    XCTAssertTrue(piece.x + piece.width <= screen.width && piece.y + piece.height <= screen.height, "\(what) \(piece)")
                    guard screen.isRound else { continue }
                    // Its farthest corner from the middle, and at least a twentieth of the radius to the edge
                    let middle = Double(screen.width) / 2
                    let x = max(middle - Double(piece.x), Double(piece.x + piece.width) - middle)
                    let y = max(middle - Double(piece.y), Double(piece.y + piece.height) - middle)
                    XCTAssertLessThan((x * x + y * y).squareRoot(), middle * 0.95, "\(what) \(piece)")
                }
                let weekday = try XCTUnwrap(read.pieces(of: 52).first)
                XCTAssertGreaterThanOrEqual(day.x, weekday.x + weekday.width, what)
                // Neither the date nor the digits on top of one another
                let digits = try (59...62).map { try XCTUnwrap(read.pieces(of: $0).first) }
                for (i, digit) in digits.enumerated() {
                    for other in digits[(i + 1)...] + [weekday, day] {
                        let isBeside = digit.x + digit.width <= other.x || other.x + other.width <= digit.x
                        let isAbove = digit.y + digit.height <= other.y || other.y + other.height <= digit.y
                        XCTAssertTrue(isBeside || isAbove, "\(what) \(digit) \(other)")
                    }
                }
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
        var numbers: [Int] { [x, y, width, height] }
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
    private(set) var code = ""
    private(set) var screen = BandScreen.band10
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
                if file[p] == 0x89, file[p + 1] == 0x67, file[p + 2] == 0x45, file[p + 3] == 0x23 {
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
        guard let code = face.text(4).first, let screen = BandScreen.named(code) else { return nil }
        (self.code, self.screen) = (code, screen)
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

    // Its font and how it is aligned
    var dayFont: [Int]? { layers.first { $0.kind == 0 }.map { [$0.body.number(3)!, $0.body.number(4)!] } }

    // Every picture that shows a value, where it goes
    func pieces(of value: Int) -> [Piece] {
        layers.filter { $0.kind == 2 && $0.body.number(3) == value }.flatMap { layer in
            layer.body.text(1).map { name in
                let place = layer.body.inside(2)!, picture = picture(name)
                return Piece(x: place.number(1)!, y: place.number(2)!, width: picture.width, height: picture.height)
            }
        }
    }

    func draw(hour: Int, minute: Int, weekday: Int, alwaysOn: Bool) -> [UInt8] {
        let values = [59: hour / 10, 60: hour % 10, 61: minute / 10, 62: minute % 10, 52: weekday]
        var shown = [UInt8](repeating: 0, count: screen.width * screen.height * 4)
        for layer in layers where layer.kind != 0 && layer.mode == (alwaysOn ? 1 : 0) {
            let names = layer.body.text(1), place = layer.body.inside(2)!
            let picture = picture(names[layer.kind == 1 ? 0 : values[layer.body.number(3)!]!])
            for y in 0..<picture.height {
                let from = y * picture.width * 4, to = ((place.number(2)! + y) * screen.width + place.number(1)!) * 4
                shown.replaceSubrange(to..<to + picture.width * 4, with: picture.pixels[from..<from + picture.width * 4])
            }
        }
        return shown
    }
}
