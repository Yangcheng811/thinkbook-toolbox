import XCTest
@testable import ThinkBookKit

final class PowerLimitTests: XCTestCase {
    private func makeWords(_ words: [UInt32]) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(words.count * 4)
        for w in words {
            bytes.append(UInt8(w & 0xFF))
            bytes.append(UInt8((w >> 8) & 0xFF))
            bytes.append(UInt8((w >> 16) & 0xFF))
            bytes.append(UInt8((w >> 24) & 0xFF))
        }
        return bytes
    }

    func testBinaryStatusDecodeAndFlags() {
        let flags = PowerLimitStatus.flagSupported
            | PowerLimitStatus.flagALIBReady
            | PowerLimitStatus.flagWMAESupported
            | PowerLimitStatus.flagCustomActive
            | PowerLimitStatus.flagDYTCCustomMode
        let raw = makeWords([
            1, flags,
            70, 100, 85,
            25, 115, 50,
            30, 130,
            35, 150,
            75, 35, 45, 55,
        ])
        let st = PowerLimitStatus(rawBytes: raw)
        XCTAssertNotNil(st)
        XCTAssertEqual(st?.supported, true)
        XCTAssertEqual(st?.alibReady, true)
        XCTAssertEqual(st?.alibBlocked, false)
        XCTAssertEqual(st?.canApplyLimits, true)
        XCTAssertEqual(st?.customActive, true)
        XCTAssertEqual(st?.splMaxW, 115)
        XCTAssertEqual(st?.appliedValues, PowerLimitValues(tempC: 75, splW: 35, spptW: 45, fpptW: 55))

        // Blocked by SSDT-ALIBFix Rev 2
        let blockedRaw = makeWords([
            1, PowerLimitStatus.flagSupported | PowerLimitStatus.flagALIBBlocked,
            70, 100, 85, 25, 115, 50, 30, 130, 35, 150, 0, 0, 0, 0,
        ])
        let blocked = PowerLimitStatus(rawBytes: blockedRaw)
        XCTAssertEqual(blocked?.alibBlocked, true)
        XCTAssertEqual(blocked?.canApplyLimits, false)

        // Reject short buffer or bad version
        XCTAssertNil(PowerLimitStatus(rawBytes: Array(raw.prefix(60))))
        var bad = raw; bad[0] = 2
        XCTAssertNil(PowerLimitStatus(rawBytes: bad))
    }

    func testSanitizeClampingAndMonotonicity() {
        let low = PowerLimitValues(tempC: 50, splW: 10, spptW: 15, fpptW: 20).sanitized(maxTempC: 100, maxSPLW: 115, maxSPPTW: 130, maxFPPTW: 150)
        XCTAssertEqual(low, PowerLimitValues(tempC: 70, splW: 25, spptW: 30, fpptW: 35))

        let high = PowerLimitValues(tempC: 120, splW: 160, spptW: 180, fpptW: 200).sanitized(maxTempC: 100, maxSPLW: 115, maxSPPTW: 130, maxFPPTW: 150)
        XCTAssertEqual(high, PowerLimitValues(tempC: 100, splW: 115, spptW: 130, fpptW: 150))

        let inverted = PowerLimitValues(tempC: 85, splW: 90, spptW: 60, fpptW: 50).sanitized(maxTempC: 100, maxSPLW: 115, maxSPPTW: 130, maxFPPTW: 150)
        XCTAssertEqual(inverted, PowerLimitValues(tempC: 85, splW: 90, spptW: 90, fpptW: 90))
    }

    func testQuiet8945HXFanCurvePoints() {
        let q = FanCurvePreset.quiet.defaultFan1Curve(minRPM: 1500, maxRPM: 5500)
        XCTAssertEqual(q.points.map(\.tempC), [50, 70, 85, 92, 96, 99])
        XCTAssertEqual(q.points.map(\.rpm), [1500, 1900, 2300, 2800, 3600, 4600])
        // Calm at 88°C (~2500 RPM), strong at 99°C (4600 RPM)
        let rpm88 = q.targetRPM(for: 88, minRPM: 1500, maxRPM: 5500)
        XCTAssertGreaterThanOrEqual(rpm88, 2400)
        XCTAssertLessThanOrEqual(rpm88, 2600)
    }

    func testConfigPersistenceRoundTrip() {
        let suite = "local.thinkbook.PowerLimitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let cfg = PowerLimitConfig(preset: .ultraQuiet, values: PowerLimitPreset.ultraQuiet.values!)
        cfg.save(to: defaults)
        XCTAssertEqual(PowerLimitConfig.load(from: defaults), cfg)
    }
}
