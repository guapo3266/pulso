import XCTest
@testable import BandKit

final class ZipArchiveTests: XCTestCase {
    func testWhatGoesInComesOut() throws {
        var random = SeededRandom(3)
        let files: [(name: String, data: [UInt8])] = [
            ("vacío.txt", []), ("a.csv", Array("fecha,pasos\n".utf8)), ("carpeta/largo.csv", [UInt8](repeating: 65, count: 100_000)), ("azar.bin", random.bytes(70_000)),
        ]
        let zip = ZipArchive.make(files)
        XCTAssertLessThan(zip.count, 75_000)
        let read = try ZipArchive(zip)
        XCTAssertEqual(read.names, files.map(\.name).sorted())
        for file in files { XCTAssertEqual(read.file(file.name), file.data, file.name) }
        XCTAssertNil(read.file("otro"))
        XCTAssertEqual(try ZipArchive(ZipArchive.make([])).names, [])
    }

#if os(macOS)
    // Against another program's idea of a zip, both ways
    func testAgainstTheSystemsZip() throws {
        let folder = scratchFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = String(repeating: "minuto,pasos,pulso\n", count: 500)
        try Data(ZipArchive.make([("dentro/uno.csv", Array(text.utf8)), ("dos.txt", [1, 2, 3])])).write(to: folder.appending(path: "mio.zip"))
        XCTAssertEqual(try run("/usr/bin/unzip", ["-q", "mio.zip"], in: folder), 0)
        XCTAssertEqual(try String(contentsOf: folder.appending(path: "dentro/uno.csv"), encoding: .utf8), text)
        XCTAssertEqual(try run("/usr/bin/zip", ["-q", "-r", "suyo.zip", "dentro", "dos.txt"], in: folder), 0)
        let theirs = try ZipArchive([UInt8](Data(contentsOf: folder.appending(path: "suyo.zip"))))
        XCTAssertEqual(theirs.file("dentro/uno.csv"), Array(text.utf8))
        XCTAssertEqual(theirs.file("dos.txt"), [1, 2, 3])
    }

    private func run(_ program: String, _ arguments: [String], in folder: URL) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
#endif

    func testDamagedFilesDoNotOpenOrCrash() throws {
        let zip = ZipArchive.make([("a.csv", [UInt8](repeating: 66, count: 500)), ("b", [1])])
        XCTAssertThrowsError(try ZipArchive([]))
        XCTAssertThrowsError(try ZipArchive([UInt8](repeating: 0, count: 100)))
        var random = SeededRandom(9)
        for _ in 0..<3000 {
            var broken = zip
            for _ in 0..<Int.random(in: 1...4, using: &random) { broken[Int.random(in: broken.indices, using: &random)] = UInt8.random(in: 0...255, using: &random) }
            if Bool.random(using: &random) { broken.removeLast(Int.random(in: 0..<broken.count, using: &random)) }
            guard let archive = try? ZipArchive(broken) else { continue }
            for name in archive.names { _ = archive.file(name) }
        }
    }

    func testCRC() {
        // The check value of CRC-32
        XCTAssertEqual(CRC32.compute(Array("123456789".utf8)), 0xCBF4_3926)
    }
}
