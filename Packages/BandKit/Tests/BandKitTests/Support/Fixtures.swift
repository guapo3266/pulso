import Foundation
import XCTest
@testable import BandKit

final class MemorySecrets: SecretBackend {
    var values: [String: String] = [:]
    func read(_ key: String) -> String? { values[key] }
    func write(_ value: String, for key: String) -> Bool {
        values[key] = value
        return true
    }
    func delete(_ key: String) { values[key] = nil }
}

// The same "random" numbers in every run (SplitMix64)
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(_ seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func bytes(_ count: Int) -> [UInt8] { (0..<count).map { _ in UInt8.random(in: 0...255, using: &self) } }
}

extension XCTestCase {
    func scratchDefaults() -> UserDefaults {
        let suite = "BandKitTests." + UUID().uuidString
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return UserDefaults(suiteName: suite)!
    }

    func scratchFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "BandKitTests." + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    // Every file below `folder`, by its path inside it
    func contents(_ folder: URL) -> [String: Data] {
        let paths = (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []
        return paths.reduce(into: [:]) { result, path in
            let url = folder.appending(path: path)
            guard !url.hasDirectoryPath, let data = try? Data(contentsOf: url) else { return }
            result[path] = data
        }
    }

    func XCTAssertThrowsAsync(_ work: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line,
                              _ check: (Error) -> Void = { _ in }) async {
        do {
            try await work()
            XCTFail("no error", file: file, line: line)
        } catch {
            check(error)
        }
    }

    func assertDisconnected(_ error: Error, file: StaticString = #filePath, line: UInt = #line) {
        guard case HuaweiSessionError.disconnected = error else { return XCTFail("\(error)", file: file, line: line) }
    }

    func assertTimeout(_ error: Error, file: StaticString = #filePath, line: UInt = #line) {
        guard case HuaweiSessionError.timeout = error else { return XCTFail("\(error)", file: file, line: line) }
    }

    func assertWatchError(_ error: Error, file: StaticString = #filePath, line: UInt = #line) {
        guard case HuaweiAuthError.watchError = error else { return XCTFail("\(error)", file: file, line: line) }
    }

    func assertPairingReplaced(_ error: Error, file: StaticString = #filePath, line: UInt = #line) {
        guard case HuaweiAuthError.pairingReplaced = error else { return XCTFail("\(error)", file: file, line: line) }
    }
}

// Unix time of a moment written as 2026-12-22T23:10:00Z
func unix(_ text: String) -> Int {
    guard let date = try? Date(text, strategy: .iso8601) else { fatalError("bad date: \(text)") }
    return Int(date.timeIntervalSince1970)
}

func date(_ text: String) -> Date { Date(timeIntervalSince1970: TimeInterval(unix(text))) }
