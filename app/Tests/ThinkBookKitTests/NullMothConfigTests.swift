import XCTest
@testable import ThinkBookKit

final class NullMothConfigTests: XCTestCase {
    private let baseConfig = """
    NVMTL_VRAM_WS_NONIMAGE_MB=0
    NVMTL_VRAM_HEADROOM_MB=256
    NVMTL_RES2_WS=1
    NVMTL_GSUB_HOSTPTR_LIFT=1
    NVMTL_NAK_ARR_SCRATCH=0
    """

    func testParseStatuses() {
        let fixed = NullMothConfig.parseStatus(baseConfig + "\nNVMTL_NO_NVDEC=1\nNVMTL_NO_NVDEC_HEVC=1\n")
        XCTAssertEqual(fixed.state, .fixed)
        XCTAssertTrue(fixed.isFixed)
        XCTAssertTrue(fixed.hasNoNVDEC)
        XCTAssertTrue(fixed.hasNoNVDECHEVC)
        XCTAssertFalse(fixed.hasLegacyNVENCVT)

        // Commented legacy key must not trigger legacyWorkaround
        let commented = NullMothConfig.parseStatus("# NVMTL_NVENCVT=1\n" + baseConfig + "\nNVMTL_NO_NVDEC=1\nNVMTL_NO_NVDEC_HEVC=1\n")
        XCTAssertEqual(commented.state, .fixed)

        let unfixed = NullMothConfig.parseStatus(baseConfig + "\n")
        XCTAssertEqual(unfixed.state, .unfixed)
        XCTAssertFalse(unfixed.isFixed)

        let partial = NullMothConfig.parseStatus(baseConfig + "\nNVMTL_NO_NVDEC=1\n")
        XCTAssertEqual(partial.state, .unfixed)
        XCTAssertTrue(partial.hasNoNVDEC)
        XCTAssertFalse(partial.hasNoNVDECHEVC)

        let zeroVal = NullMothConfig.parseStatus(baseConfig + "\nNVMTL_NO_NVDEC=0\nNVMTL_NO_NVDEC_HEVC=1\n")
        XCTAssertEqual(zeroVal.state, .unfixed)

        let legacyOnly = NullMothConfig.parseStatus(baseConfig + "\nNVMTL_NVENCVT=1\n")
        XCTAssertEqual(legacyOnly.state, .legacyWorkaround)
        XCTAssertEqual(legacyOnly.legacyNVENCVTLine, "NVMTL_NVENCVT=1")

        let legacyMixed = NullMothConfig.parseStatus(baseConfig + "\nNVMTL_NVENCVT=1\nNVMTL_NO_NVDEC=1\nNVMTL_NO_NVDEC_HEVC=1\n")
        XCTAssertEqual(legacyMixed.state, .legacyWorkaround)
    }

    func testTransformEnableAndDisable() {
        let legacy = """
        # keep this comment
        NVMTL_VRAM_HEADROOM_MB=256
        NVMTL_NVENCVT=1
        NVMTL_NO_NVDEC=0
        NVMTL_NO_NVDEC_CUSTOM=foo
        NVMTL_RES2_WS=1
        """

        let enabled = NullMothConfig.transform(legacy, enabled: true)
        XCTAssertEqual(enabled, """
        # keep this comment
        NVMTL_VRAM_HEADROOM_MB=256
        NVMTL_RES2_WS=1
        NVMTL_NO_NVDEC=1
        NVMTL_NO_NVDEC_HEVC=1

        """)

        let disabled = NullMothConfig.transform(enabled, enabled: false)
        XCTAssertEqual(disabled, """
        # keep this comment
        NVMTL_VRAM_HEADROOM_MB=256
        NVMTL_RES2_WS=1

        """)

        // Round-trip preserves exact bytes
        let originalFixed = baseConfig + "\nNVMTL_NO_NVDEC=1\nNVMTL_NO_NVDEC_HEVC=1\n"
        let off = NullMothConfig.transform(originalFixed, enabled: false)
        XCTAssertEqual(off, baseConfig + "\n")
        let backOn = NullMothConfig.transform(off, enabled: true)
        XCTAssertEqual(backOn, originalFixed)

        // CRLF preservation
        let crlf = "NVMTL_RES2_WS=1\r\nNVMTL_NVENCVT=1\r\n"
        let crlfOn = NullMothConfig.transform(crlf, enabled: true)
        XCTAssertEqual(crlfOn, "NVMTL_RES2_WS=1\r\nNVMTL_NO_NVDEC=1\r\nNVMTL_NO_NVDEC_HEVC=1\r\n")

        // Disable removes only =1 lines
        let customZero = "NVMTL_RES2_WS=1\nNVMTL_NO_NVDEC=0\nNVMTL_NO_NVDEC_HEVC=1\n"
        XCTAssertEqual(NullMothConfig.transform(customZero, enabled: false), "NVMTL_RES2_WS=1\nNVMTL_NO_NVDEC=0\n")
    }

    func testRoundTripAndSafetyGuards() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("nvrm-test-\(UUID().uuidString)", isDirectory: true)
        let backups = dir.appendingPathComponent("backups", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let missing = dir.appendingPathComponent("missing.conf")
        XCTAssertEqual(NullMothConfig.readStatus(at: missing).state, .notInstalled)

        let cfg = dir.appendingPathComponent("nvrm610.conf")
        let orig = baseConfig + "\nNVMTL_NVENCVT=1\n"
        try orig.write(to: cfg, atomically: true, encoding: .utf8)
        XCTAssertEqual(NullMothConfig.readStatus(at: cfg).state, .legacyWorkaround)

        let logs = NSMutableArray()
        let onStatus = try NullMothConfig.setNVDECFix(true, at: cfg, backupRoot: backups, restartDecoder: false) {
            logs.add($0)
        }
        XCTAssertEqual(onStatus.state, .fixed)
        XCTAssertEqual(try String(contentsOf: cfg, encoding: .utf8),
                       baseConfig + "\nNVMTL_NO_NVDEC=1\nNVMTL_NO_NVDEC_HEVC=1\n")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: backups.path).count, 1)

        // Enabling again is a no-op (no extra backup)
        let noop = try NullMothConfig.setNVDECFix(true, at: cfg, backupRoot: backups, restartDecoder: false) { _ in }
        XCTAssertEqual(noop.state, .fixed)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: backups.path).count, 1)

        // Disabling removes both keys
        let offStatus = try NullMothConfig.setNVDECFix(false, at: cfg, backupRoot: backups, restartDecoder: false) { _ in }
        XCTAssertEqual(offStatus.state, .unfixed)
        XCTAssertEqual(try String(contentsOf: cfg, encoding: .utf8), baseConfig + "\n")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: backups.path).count, 2)

        // Rejects symlink
        let link = dir.appendingPathComponent("link.conf")
        try fm.createSymbolicLink(at: link, withDestinationURL: cfg)
        XCTAssertThrowsError(try NullMothConfig.setNVDECFix(true, at: link, backupRoot: backups, restartDecoder: false) { _ in })
    }
}
