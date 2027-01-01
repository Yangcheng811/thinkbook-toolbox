import XCTest
@testable import ThinkBookKit

final class NVRMTelemetryTests: XCTestCase {
    private func writeU32(_ buf: inout Data, at offset: Int, _ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { src in
            buf.replaceSubrange(offset..<(offset + 4), with: src)
        }
    }

    private func writeI32(_ buf: inout Data, at offset: Int, _ value: Int32) {
        writeU32(&buf, at: offset, UInt32(bitPattern: value))
    }

    private func writeU64(_ buf: inout Data, at offset: Int, _ value: UInt64) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { src in
            buf.replaceSubrange(offset..<(offset + 8), with: src)
        }
    }

    private func makeMockRUSD(
        layout: NVRMTelemetryLayout,
        gfxActualKHz: UInt32 = 2_415_000,
        memActualKHz: UInt32 = 9_001_000,
        gpuUtil: UInt32 = 67,
        memUtil: UInt32 = 42,
        pstateMask: UInt32 = 0x01, // P0
        reqLimitMW: UInt32 = 115_000,
        enforcedLimitMW: UInt32 = 100_000,
        gpuTempC: Double = 68.5,
        memTempC: Double = 74.0,
        avgPowerMW: UInt32 = 82_400,
        instPowerMW: UInt32 = 84_750,
        pmaTotalMB: UInt64 = 7752,
        pmaFreeMB: UInt64 = 5200
    ) -> Data {
        var buf = Data(repeating: 0, count: layout.byteSize)
        let polledTS: UInt64 = 0x18F6_7D3B_6DCC_7F40
        let seqEven: UInt64 = NVRMSharedDataParser.rusdSeqStart + 0x20

        // BAR1 (offset 0)
        writeU64(&buf, at: 0, seqEven)
        writeU32(&buf, at: 8, 8192 * 1024) // KB
        writeU32(&buf, at: 12, 8100 * 1024)

        // PMA (offset 16)
        writeU64(&buf, at: 16, seqEven)
        writeU64(&buf, at: 24, pmaTotalMB * 1024 * 1024)
        writeU64(&buf, at: 32, pmaFreeMB * 1024 * 1024)

        // Clocks (offset 72)
        writeU64(&buf, at: 72, polledTS)
        writeU32(&buf, at: 72 + 8, gfxActualKHz / 1000)
        writeU32(&buf, at: 72 + 12, gfxActualKHz)
        writeU32(&buf, at: 72 + 16, memActualKHz / 1000)
        writeU32(&buf, at: 72 + 20, memActualKHz)

        // Utilization (offset 1992)
        writeU64(&buf, at: 1992, polledTS)
        writeU32(&buf, at: 1992 + 8, gpuUtil)
        writeU32(&buf, at: 1992 + 12, memUtil)

        // P-State (offset 2280)
        writeU64(&buf, at: 2280, polledTS)
        writeU32(&buf, at: 2280 + 8, pstateMask)

        // Power Limits (offset 2296)
        writeU64(&buf, at: 2296, polledTS)
        writeU32(&buf, at: 2296 + 8, reqLimitMW)
        writeU32(&buf, at: 2296 + 12, enforcedLimitMW)

        // Temperatures (offset 2312: [0]=GPU, [1]=MEMORY, 24.8 fixed-point °C)
        writeU64(&buf, at: 2312, polledTS)
        writeI32(&buf, at: 2312 + 8, Int32((gpuTempC * 256.0).rounded()))
        writeU64(&buf, at: 2328, polledTS)
        writeI32(&buf, at: 2328 + 8, Int32((memTempC * 256.0).rounded()))

        // Post-memRowRemap fields (shift 0 for RM610, +32 for RM620)
        let shift = layout.postRowRemapShift
        writeU64(&buf, at: 2440 + shift, polledTS)
        writeU32(&buf, at: 2440 + shift + 8, avgPowerMW)
        writeU64(&buf, at: 2464 + shift, polledTS)
        writeU32(&buf, at: 2464 + shift + 8, instPowerMW)

        return buf
    }

    func testRM610LayoutParsing() {
        let data = makeMockRUSD(layout: .rm610, pstateMask: 0x100) // P8
        let s = NVRMSharedDataParser.parse(
            data: data,
            layout: .rm610,
            gpuName: "NVIDIA GeForce RTX 5060 Laptop GPU",
            kextVersion: "3.4.0",
            inUseVidMemoryBytes: 1_536 * 1024 * 1024,
            totalVRAMBytes: 8_151 * 1024 * 1024
        )
        XCTAssertEqual(s.layout, .rm610)
        XCTAssertEqual(s.shortGPUName, "RTX 5060")
        XCTAssertEqual(s.coreClockMHz, 2415)
        XCTAssertEqual(s.memoryClockMHz, 9001)
        XCTAssertEqual(s.gpuUtilizationPct, 67)
        XCTAssertEqual(s.memoryUtilizationPct, 42)
        XCTAssertEqual(s.pstate, 8)
        XCTAssertEqual(s.pstateLabel, "P8")
        XCTAssertEqual(s.temperatureC ?? -1, 68.5, accuracy: 0.05)
        XCTAssertEqual(s.memoryTemperatureC ?? -1, 74.0, accuracy: 0.05)
        XCTAssertEqual(s.powerDrawW ?? -1, 84.75, accuracy: 0.01)
        XCTAssertEqual(s.powerLimitW ?? -1, 100.0, accuracy: 0.01)
        XCTAssertEqual(s.requestedPowerLimitW ?? -1, 115.0, accuracy: 0.01)
        XCTAssertEqual(s.vramUsedMB, 1536)
        XCTAssertEqual(s.vramTotalMB, 8151)
        XCTAssertEqual(s.pmaUsedMB, 2552)
    }

    func testRM620LayoutShiftParsing() {
        let data = makeMockRUSD(
            layout: .rm620,
            gfxActualKHz: 180_000,
            memActualKHz: 405_000,
            gpuUtil: 0,
            memUtil: 0,
            pstateMask: 0x100,
            reqLimitMW: 50_000,
            enforcedLimitMW: 50_000,
            gpuTempC: 63.25,
            memTempC: 70.0,
            avgPowerMW: 4_563,
            instPowerMW: 4_565,
            pmaTotalMB: 7752,
            pmaFreeMB: 7563
        )
        // Verify parsing an RM620 buffer with RM620 shift reads 4.565 W and falls back to PMA used (189 MB) when NVAccel is 0.
        let s = NVRMSharedDataParser.parse(
            data: data,
            layout: .rm620,
            gpuName: "NVIDIA GeForce RTX 5060 Laptop GPU",
            kextVersion: "3.4.1",
            inUseVidMemoryBytes: 0,
            totalVRAMBytes: 8_546_942_976
        )
        XCTAssertEqual(s.layout, .rm620)
        XCTAssertEqual(s.coreClockMHz, 180)
        XCTAssertEqual(s.memoryClockMHz, 405)
        XCTAssertEqual(s.pstate, 8)
        XCTAssertEqual(s.temperatureC ?? -1, 63.25, accuracy: 0.05)
        XCTAssertEqual(s.memoryTemperatureC ?? -1, 70.0, accuracy: 0.05)
        XCTAssertEqual(s.powerDrawW ?? -1, 4.565, accuracy: 0.005)
        XCTAssertEqual(s.powerLimitW ?? -1, 50.0, accuracy: 0.01)
        XCTAssertEqual(s.vramUsedMB, 189)
        XCTAssertEqual(s.vramTotalMB, 8151)

        // Parsing the same RM620 buffer with RM610 layout must NOT pick up the RM620 power values.
        let wrongLayout = NVRMSharedDataParser.parse(data: data, layout: .rm610)
        XCTAssertNil(wrongLayout.powerDrawW)
    }

    func testSequenceTearRetriesAndRejectsPersistentWriteInProgress() {
        // Sequence: initial odd (in-progress) -> torn read (ts1 != ts2) -> clean consistent read (ts == ts)
        let seqs: [UInt64] = [
            NVRMSharedDataParser.rusdSeqStart | 1,       // initial odd -> skip
            0x1000,                                       // attempt 2 start
            0x2000,                                       // attempt 2 end (torn!)
            0x2000,                                       // attempt 3 end (matches second=0x2000!)
        ]
        var idx = 0
        var copyCount = 0
        let block = NVRMSharedDataParser.readConsistentBlock(
            size: 16,
            maxAttempts: 6,
            readTimestamp: {
                let v = seqs[min(idx, seqs.count - 1)]
                idx += 1
                return v
            },
            copyBytes: { dst in
                copyCount += 1
                dst.storeBytes(of: UInt32(0x1234_5678).littleEndian, toByteOffset: 8, as: UInt32.self)
            }
        )
        XCTAssertNotNil(block)
        XCTAssertEqual(copyCount, 2) // attempt 2 (torn) + attempt 3 (clean)

        // Persistent WRITE_IN_PROGRESS must cleanly return nil without looping forever
        let stuck = NVRMSharedDataParser.readConsistentBlock(
            size: 16,
            maxAttempts: 5,
            readTimestamp: { NVRMSharedDataParser.rusdTimestampWriteInProgress },
            copyBytes: { _ in XCTFail("should not copy while write-in-progress") }
        )
        XCTAssertNil(stuck)

        // Invalid timestamp (0) must bail immediately without copying
        let invalid = NVRMSharedDataParser.readConsistentBlock(
            size: 16,
            maxAttempts: 5,
            readTimestamp: { NVRMSharedDataParser.rusdTimestampInvalid },
            copyBytes: { _ in XCTFail("should not copy on invalid timestamp") }
        )
        XCTAssertNil(invalid)
    }

    func testGracefulDegradationOnEmptyBufferAndInvalidPState() {
        let empty = NVRMSharedDataParser.parse(data: Data(), layout: .rm620)
        XCTAssertFalse(empty.hasLiveRusdData)
        XCTAssertNil(empty.temperatureC)
        XCTAssertNil(empty.powerDrawW)
        XCTAssertNil(empty.coreClockMHz)
        XCTAssertNil(empty.vramUsedMB)
        XCTAssertEqual(empty.compactSummary, "—")

        XCTAssertNil(NVRMSharedDataParser.decodePState(0))
        XCTAssertNil(NVRMSharedDataParser.decodePState(0xFFFF_FFFF))
        XCTAssertEqual(NVRMSharedDataParser.decodePState(0x1), 0)
        XCTAssertEqual(NVRMSharedDataParser.decodePState(0x100), 8)
    }
}
