import XCTest
@testable import BandKit

final class PairingRetryTests: XCTestCase {
    private func retry(hasPaired: Bool = true, hasKey: Bool = true, mayRenewKey: Bool = false, isVisible: Bool = true) -> PairingRetry {
        PairingRetry(hasPaired: hasPaired, hasKey: hasKey, mayRenewKey: mayRenewKey, isVisible: isVisible)
    }

    // Conectar after Huawei Health had the band: however the band refuses the old key, it ends in a new pairing
    func testTakingTheBandBackReplacesAKeyThatNoLongerWorks() {
        let asked = retry(mayRenewKey: true)
        XCTAssertEqual(asked.step(after: .rejected, during: .authenticating, failures: 1), .withNewKey)
        XCTAssertEqual(asked.step(after: .silent, during: .authenticating, failures: 1), .withNewKey)
        XCTAssertEqual(asked.step(after: .hungUp, during: .authenticating, failures: 1), .again)
        XCTAssertEqual(asked.step(after: .hungUp, during: .authenticating, failures: 2), .withNewKey)
    }

    // The key is only tried while authenticating: what fails before or after says nothing about it
    func testAKeyThatWasNotTriedIsKept() {
        for stage in [PairingStage.none, .negotiating, .settingUp] {
            for failure in [PairingRetry.Failure.silent, .hungUp] {
                for failures in 1...6 {
                    XCTAssertNotEqual(retry(mayRenewKey: true).step(after: failure, during: stage, failures: failures), .withNewKey)
                }
            }
        }
    }

    // A new pairing may ask on the band's screen: never without the person
    func testNobodyIsAskedToPairBehindTheirBack() {
        for isVisible in [true, false] {
            let alone = retry(isVisible: isVisible)
            XCTAssertEqual(alone.step(after: .rejected, during: .authenticating, failures: 1), .askThePerson)
            for failure in [PairingRetry.Failure.silent, .hungUp] {
                for failures in 1...6 {
                    XCTAssertNotEqual(alone.step(after: failure, during: .authenticating, failures: failures), .withNewKey)
                }
            }
        }
    }

    // Pulso opened after Huawei Health without Liberar: a button in the end, not "connecting" for ever
    func testWithSomeoneLookingAKeyThatFailsEndsInAButton() {
        XCTAssertEqual(retry().step(after: .hungUp, during: .authenticating, failures: 2), .again)
        XCTAssertEqual(retry().step(after: .hungUp, during: .authenticating, failures: 3), .giveUp)
        XCTAssertEqual(retry().step(after: .silent, during: .authenticating, failures: 3), .giveUp)
    }

    func testInTheBackgroundItGoesOnLessOften() {
        let hidden = retry(isVisible: false)
        for failure in [PairingRetry.Failure.silent, .hungUp] {
            XCTAssertEqual(hidden.step(after: failure, during: .authenticating, failures: 2), .again)
            XCTAssertEqual(hidden.step(after: failure, during: .authenticating, failures: 3), .againLater)
            XCTAssertEqual(hidden.step(after: failure, during: .authenticating, failures: 40), .againLater)
        }
    }

    func testTheEdgeOfTheRangeNeverGivesUp() {
        XCTAssertEqual(retry().step(after: .hungUp, during: .negotiating, failures: 9), .againLater)
        XCTAssertEqual(retry().step(after: .hungUp, during: .settingUp, failures: 9), .againLater)
    }

    // The key has been dropped and the band still needs a moment after Huawei Health
    func testThePairingThatReplacesTheKeyMayTakeMoreThanOneTry() {
        let renewing = retry(hasKey: false)
        XCTAssertEqual(renewing.step(after: .silent, during: .negotiating, failures: 1), .again)
        XCTAssertEqual(renewing.step(after: .hungUp, during: .none, failures: 2), .again)
        XCTAssertEqual(renewing.step(after: .silent, during: .negotiating, failures: 3), .giveUp)
        XCTAssertEqual(renewing.step(after: .hungUp, during: .negotiating, failures: 3), .giveUp)
        // Someone said no on the band, or let it pass
        XCTAssertEqual(renewing.step(after: .hungUp, during: .confirmOnBand, failures: 1), .giveUp)
        XCTAssertEqual(renewing.step(after: .silent, during: .authenticating, failures: 1), .giveUp)
    }

    func testTheFirstPairingEndsSoon() {
        let first = retry(hasPaired: false, hasKey: false, mayRenewKey: true)
        XCTAssertEqual(first.step(after: .silent, during: .none, failures: 1), .giveUp)
        XCTAssertEqual(first.step(after: .hungUp, during: .negotiating, failures: 2), .again)
        XCTAssertEqual(first.step(after: .hungUp, during: .negotiating, failures: 3), .giveUp)
        XCTAssertEqual(first.step(after: .hungUp, during: .confirmOnBand, failures: 1), .giveUp)
        // The key was saved and the setup broke off
        let halfway = retry(hasPaired: false)
        XCTAssertEqual(halfway.step(after: .hungUp, during: .settingUp, failures: 2), .again)
        XCTAssertEqual(halfway.step(after: .hungUp, during: .settingUp, failures: 3), .giveUp)
    }
}
