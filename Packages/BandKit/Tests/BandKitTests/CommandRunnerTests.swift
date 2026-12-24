import XCTest
@testable import BandKit

@MainActor
final class CommandRunnerTests: XCTestCase {
    // The connection drops while an install waits up to 90 s for the watch; pairing has to start right after
    func testPairingCanStartAfterTheConnectionDrops() async throws {
        var busy: String?
        var errors: [String] = []
        let runner = CommandRunner { busy = $0 }
        XCTAssertTrue(runner.run("install", {
            for _ in 0..<90 { try await CommandRunner.pause(.seconds(1)) }
        }, failed: { errors.append("install: \($0)") }))
        await Task.yield()
        XCTAssertEqual(busy, "install")
        XCTAssertFalse(runner.run("pair", {}, failed: { _ in }))

        runner.cancel()
        XCTAssertNil(busy)
        let paired = expectation(description: "paired")
        XCTAssertTrue(runner.run("pair", {
            // The cancelled install ends in the meantime and must not free the place of this command
            try await CommandRunner.pause(.milliseconds(50))
            XCTAssertEqual(busy, "pair")
            paired.fulfill()
        }, failed: { errors.append("pair: \($0)") }))
        await fulfillment(of: [paired], timeout: 2)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertNil(busy)
        XCTAssertEqual(errors.count, 1)
        XCTAssertTrue(errors[0].hasPrefix("install: "))
    }

    func testPlaceIsFreeAfterAnError() async throws {
        let runner = CommandRunner { _ in }
        var failed = false
        runner.run("broken", { throw HuaweiSessionError.disconnected }, failed: { _ in failed = true })
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(failed)
        XCTAssertNil(runner.current)
    }
}
