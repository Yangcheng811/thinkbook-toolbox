import XCTest
@testable import ThinkBookKit

final class MachineTests: XCTestCase {
    let g4EC = "IOACPIPlane:/_SB/PC00@0/LPCB@1f0000/EC0@0"
    let g6EC = "IOACPIPlane:/_SB/PCI0@0/LPC0@140003/EC0@0"

    func testCodecDecides() {
        XCTAssertEqual(ThinkBookModel.detect(.init(codecSubsystem: 0x17AA_38AB)), .g4IRH)
        XCTAssertEqual(ThinkBookModel.detect(.init(codecSubsystem: 0x17AA_3E22)), .g6ADR)
    }

    func testWithoutCodecCPUAndECMustAgree() {
        XCTAssertEqual(ThinkBookModel.detect(.init(cpuVendor: "GenuineIntel", hdefSubsystem: 0x384D_17AA, ecACPIPath: g4EC)), .g4IRH)
        XCTAssertEqual(ThinkBookModel.detect(.init(cpuVendor: "AuthenticAMD", hdefDevice: 0x15E3, ecACPIPath: g6EC)), .g6ADR)
        // Mismatched facts are never guessed into a model.
        XCTAssertEqual(ThinkBookModel.detect(.init(cpuVendor: "AuthenticAMD", ecACPIPath: g4EC)), .other)
        XCTAssertEqual(ThinkBookModel.detect(.init(cpuVendor: "GenuineIntel", ecACPIPath: g6EC)), .other)
        XCTAssertEqual(ThinkBookModel.detect(.init(cpuVendor: "GenuineIntel", hdefSubsystem: 0x1234_17AA, ecACPIPath: g4EC)), .other)
        XCTAssertEqual(ThinkBookModel.detect(.init(cpuVendor: "AuthenticAMD", hdefDevice: 0x1637, ecACPIPath: g6EC)), .other)
        XCTAssertEqual(ThinkBookModel.detect(.init()), .other)
    }

    func testOtherCodecIsNotG4OrG6() {
        XCTAssertEqual(ThinkBookModel.detect(.init(cpuVendor: "GenuineIntel", codecSubsystem: 0x17AA_1111, hdefSubsystem: 0x384D_17AA, ecACPIPath: g4EC)), .other)
    }

    func testThisMachineFacts() {
        let f = MachineFacts.read()
        print("facts:", f, "->", ThinkBookModel.detect(f))
        var noCodec = f; noCodec.codecSubsystem = nil
        print("without codec ->", ThinkBookModel.detect(noCodec))
    }
}
