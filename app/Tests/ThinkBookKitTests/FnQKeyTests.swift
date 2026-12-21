import XCTest
@testable import ThinkBookKit

final class FnQKeyTests: XCTestCase {
    override func tearDown() { FnQKey.vpcBit = nil }

    func testG4WEID() {
        FnQKey.vpcBit = nil
        XCTAssertTrue(FnQKey.isFnQ(0xF4))
        XCTAssertFalse(FnQKey.isFnQ(0xF5))          // brightness
        XCTAssertEqual(FnQKey.bits(0xF4), 0)
    }

    func testG6BitsNeedTheStoredBit() {
        let code: UInt32 = 0x2000 << 16              // VPC bit 13 set, WEID 0
        FnQKey.vpcBit = nil
        XCTAssertFalse(FnQKey.isFnQ(code))
        FnQKey.vpcBit = 13
        XCTAssertTrue(FnQKey.isFnQ(code))
        XCTAssertFalse(FnQKey.isFnQ(0x0002 << 16))   // another event (bit 1)
        XCTAssertTrue(FnQKey.isFnQ(0xF4))            // the WEID path still works
    }

    func testOutOfRangeBitIsIgnored() {
        FnQKey.vpcBit = 16
        XCTAssertNil(FnQKey.vpcBit)
    }

    func testDescribe() {
        XCTAssertEqual(FnQKey.describe(0xF4), "WEID 0xF4")
        XCTAssertEqual(FnQKey.describe(0x2001 << 16), "VPC bits 0x2001 (bit 0, 13)")
        XCTAssertEqual(FnQKey.describe(0), "VPC bits 0x0000 (none)")
    }
}
