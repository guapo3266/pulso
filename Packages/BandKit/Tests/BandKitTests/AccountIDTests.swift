import XCTest
@testable import BandKit

final class AccountIDTests: XCTestCase {
    func testNothingButARealIDCanBeBuilt() {
        let digits33 = String(repeating: "7", count: 33)
        for text in ["", " ", "\n\t ", "0", "000000", "00000000000000000", "12345", "12345a", "2600860001234567x", "260086-000123",
                     "+260086000123", "٢٦٠٠٨٦٠٠٠١٢٣", "２６００８６", "1234½6", digits33] {
            XCTAssertNil(AccountID(text), text)
        }
    }

    func testSpacesAroundAndBetweenDigitsAreDropped() {
        XCTAssertEqual(AccountID(" 2600 8600\u{A0}0123 4567 89\n")?.digits, "260086000123456789")
        XCTAssertEqual(AccountID("123456")?.digits, "123456")
        XCTAssertEqual(AccountID(String(repeating: "7", count: 32))?.digits.count, 32)
        // Zeros in front belong to the ID
        XCTAssertEqual(AccountID("0012345")?.digits, "0012345")
    }

    func testGroupsOfFourToCompareWithHuaweiHealth() {
        XCTAssertEqual(AccountID("260086000123456789")?.grouped, "2600 8600 0123 4567 89")
        XCTAssertEqual(AccountID("12345678")?.grouped, "1234 5678")
        XCTAssertEqual(AccountID(AccountID("260086000123456789")!.grouped)?.digits, "260086000123456789")
    }
}
