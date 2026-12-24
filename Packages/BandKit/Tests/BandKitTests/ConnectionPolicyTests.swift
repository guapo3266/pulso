import XCTest
@testable import BandKit

final class ConnectionPolicyTests: XCTestCase {
    private let band = UUID()

    func testWithoutABandOnlyThePersonConnects() {
        let policy = ConnectionPolicy(defaults: scratchDefaults())
        XCTAssertEqual(ConnectionPolicy.Trigger.allCases.filter(policy.mayConnect), [.person])
    }

    func testWithABandEverythingConnects() {
        let policy = ConnectionPolicy(defaults: scratchDefaults())
        policy.use(band)
        XCTAssertEqual(policy.band, band)
        XCTAssertEqual(ConnectionPolicy.Trigger.allCases.filter(policy.mayConnect), ConnectionPolicy.Trigger.allCases)
    }

    func testAReleasedBandWaitsForThePersonAcrossLaunches() {
        let defaults = scratchDefaults()
        ConnectionPolicy(defaults: defaults).use(band)
        ConnectionPolicy(defaults: defaults).release()

        let nextLaunch = ConnectionPolicy(defaults: defaults)
        XCTAssertTrue(nextLaunch.isReleased)
        XCTAssertEqual(ConnectionPolicy.Trigger.allCases.filter(nextLaunch.mayConnect), [.person])
        // Taking it back is one tap: the band is not forgotten
        XCTAssertEqual(nextLaunch.band, band)

        nextLaunch.use(band)
        let another = ConnectionPolicy(defaults: defaults)
        XCTAssertFalse(another.isReleased)
        XCTAssertTrue(another.mayConnect(.restored))
    }

    func testForgettingLeavesNothingBehind() {
        let defaults = scratchDefaults()
        let policy = ConnectionPolicy(defaults: defaults)
        policy.use(band)
        policy.release()
        policy.forget()
        XCTAssertNil(ConnectionPolicy(defaults: defaults).band)
        XCTAssertFalse(ConnectionPolicy(defaults: defaults).isReleased)
        XCTAssertFalse(policy.mayConnect(.launch))
    }
}
