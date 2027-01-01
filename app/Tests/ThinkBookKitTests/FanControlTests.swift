import XCTest
@testable import ThinkBookKit

final class FanControlTests: XCTestCase {
    private func makeStatusBytes(_ words: [UInt32]) -> [UInt8] {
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

    func testStatusBinaryDecode() {
        let flags = FanControlStatus.flagSupported
            | FanControlStatus.flagFan1Writable
            | FanControlStatus.flagFan2Writable
            | FanControlStatus.flagFullSpeedWritable
            | FanControlStatus.flagLeaseActive
            | FanControlStatus.flagLeaseBoundToClient
        let raw = makeStatusBytes([
            1,          // version
            flags,      // flags
            1700, 5100, // fan1 min/max
            1500, 5500, // fan2 min/max
            2600, 2800, // actual
            2700, 2900, // target
            0,          // fullSpeed
            10, 8400,   // ttl, remaining ms
            2,          // lastReleaseReason = timeout
            64, 59,     // cpu, gpu temp
        ])
        let st = FanControlStatus(rawBytes: raw)
        XCTAssertNotNil(st)
        XCTAssertEqual(st?.supported, true)
        XCTAssertEqual(st?.dualFanWritable, true)
        XCTAssertEqual(st?.fullSpeedWritable, true)
        XCTAssertEqual(st?.leaseActive, true)
        XCTAssertEqual(st?.leaseBoundToClient, true)
        XCTAssertEqual(st?.emergencyOverheat, false)
        XCTAssertEqual(st?.fan1MinRPM, 1700)
        XCTAssertEqual(st?.fan1MaxRPM, 5100)
        XCTAssertEqual(st?.fan2MinRPM, 1500)
        XCTAssertEqual(st?.fan2MaxRPM, 5500)
        XCTAssertEqual(st?.fan1ActualRPM, 2600)
        XCTAssertEqual(st?.fan2TargetRPM, 2900)
        XCTAssertEqual(st?.leaseTTLSeconds, 10)
        XCTAssertEqual(st?.leaseRemainingMS, 8400)
        XCTAssertEqual(st?.lastReleaseReason, .timeout)
        XCTAssertEqual(st?.cpuTempC, 64)
        XCTAssertEqual(st?.gpuTempC, 59)

        // Reject short buffer or bad version
        XCTAssertNil(FanControlStatus(rawBytes: Array(raw.prefix(60))))
        var badVer = raw
        badVer[0] = 2
        XCTAssertNil(FanControlStatus(rawBytes: badVer))
    }

    func testCurveQuantizationNormalizationAndInterpolation() {
        XCTAssertEqual(FanCurve.quantizeRPM(0, minRPM: 1700, maxRPM: 5100, allowZero: true), 0)
        XCTAssertEqual(FanCurve.quantizeRPM(0, minRPM: 1700, maxRPM: 5100, allowZero: false), 1700)
        XCTAssertEqual(FanCurve.quantizeRPM(1749, minRPM: 1700, maxRPM: 5100), 1700)
        XCTAssertEqual(FanCurve.quantizeRPM(1750, minRPM: 1700, maxRPM: 5100), 1800)
        XCTAssertEqual(FanCurve.quantizeRPM(9999, minRPM: 1700, maxRPM: 5100), 5100)

        // Unsorted + non-monotonic curve is normalized cleanly
        let raw = FanCurve(points: [
            FanCurvePoint(tempC: 80, rpm: 4000),
            FanCurvePoint(tempC: 50, rpm: 2000),
            FanCurvePoint(tempC: 65, rpm: 1800), // lower than 50°C point -> lifted to >= 2000
        ])
        let norm = raw.normalized(minRPM: 1700, maxRPM: 5100)
        XCTAssertEqual(norm.points.map(\.tempC), [50, 65, 80])
        XCTAssertEqual(norm.points.map(\.rpm), [2000, 2000, 4000])

        // Linear interpolation with 100 RPM quantization
        let linear = FanCurve(points: [
            FanCurvePoint(tempC: 50, rpm: 2000),
            FanCurvePoint(tempC: 70, rpm: 4000),
        ])
        XCTAssertEqual(linear.targetRPM(for: 40, minRPM: 1700, maxRPM: 5100), 2000)
        XCTAssertEqual(linear.targetRPM(for: 60, minRPM: 1700, maxRPM: 5100), 3000)
        XCTAssertEqual(linear.targetRPM(for: 61, minRPM: 1700, maxRPM: 5100), 3100)
        XCTAssertEqual(linear.targetRPM(for: 90, minRPM: 1700, maxRPM: 5100), 4000)
    }

    func testHysteresisPreventsFlutterAndRampsUpImmediately() {
        let curve = FanCurve(points: [
            FanCurvePoint(tempC: 50, rpm: 2000),
            FanCurvePoint(tempC: 80, rpm: 5000),
        ])
        var eval = FanCurveEvaluator(hysteresisC: 3.5)
        let range = 1700...5100

        // Initial at 60°C -> 3000 RPM
        XCTAssertEqual(eval.evaluate(cpuTempC: 60, gpuTempC: 60, fan1Curve: curve, fan2Curve: curve, fan1Range: range, fan2Range: range),
                       .targets(fan1RPM: 3000, fan2RPM: 3000))
        // Instant ramp-up to 70°C -> 4000 RPM
        XCTAssertEqual(eval.evaluate(cpuTempC: 70, gpuTempC: 65, fan1Curve: curve, fan2Curve: curve, fan1Range: range, fan2Range: range),
                       .targets(fan1RPM: 4000, fan2RPM: 3500))
        // Small drop 70 -> 67.5°C (-2.5°C < 3.5°C hysteresis): holds 4000 RPM (no flutter)
        XCTAssertEqual(eval.evaluate(cpuTempC: 67.5, gpuTempC: 63, fan1Curve: curve, fan2Curve: curve, fan1Range: range, fan2Range: range),
                       .targets(fan1RPM: 4000, fan2RPM: 3500))
        // Larger drop 70 -> 66.0°C (-4.0°C >= 3.5°C): steps down to 3600 RPM
        XCTAssertEqual(eval.evaluate(cpuTempC: 66.0, gpuTempC: 61.0, fan1Curve: curve, fan2Curve: curve, fan1Range: range, fan2Range: range),
                       .targets(fan1RPM: 3600, fan2RPM: 3100))
        // Nil GPU temp falls back to CPU temp for Fan 2
        eval.reset()
        XCTAssertEqual(eval.evaluate(cpuTempC: 65, gpuTempC: nil, fan1Curve: curve, fan2Curve: curve, fan1Range: range, fan2Range: range),
                       .targets(fan1RPM: 3500, fan2RPM: 3500))
    }

    func testOverheatEmergencyLatchAndCooldown() {
        let curve = FanCurvePreset.quiet.defaultFan1Curve(minRPM: 1500, maxRPM: 5500)
        var eval = FanCurveEvaluator(hysteresisC: 3.5)
        let range = 1500...5500

        // 99°C is below Ryzen 9 8945HX 100°C threshold -> stays on custom curve (4600 RPM on 8945HX Quiet)
        if case .targets(let r1, _) = eval.evaluate(cpuTempC: 99, gpuTempC: 60, fan1Curve: curve, fan2Curve: curve, fan1Range: range, fan2Range: range) {
            XCTAssertFalse(eval.emergencyLatched)
            XCTAssertEqual(r1, 4600)
        } else {
            XCTFail("Expected 99°C to stay on custom curve without triggering emergency")
        }

        // CPU >= 100 triggers emergency max cooling (5500 RPM, NOT EC handback)
        if case .emergencyMaxCooling(let r1, let r2, _, _) = eval.evaluate(cpuTempC: 100, gpuTempC: 60, fan1Curve: curve, fan2Curve: curve, fan1Range: range, fan2Range: range) {
            XCTAssertTrue(eval.emergencyLatched)
            XCTAssertEqual(r1, 5500)
            XCTAssertEqual(r2, 5500)
        } else {
            XCTFail("Expected CPU 100°C overheat max cooling")
        }

        // Still latched at 94°C (> 93°C clear threshold)
        if case .emergencyMaxCooling(let r1, let r2, _, _) = eval.evaluate(cpuTempC: 94, gpuTempC: 60, fan1Curve: curve, fan2Curve: curve, fan1Range: range, fan2Range: range) {
            XCTAssertTrue(eval.emergencyLatched)
            XCTAssertEqual(r1, 5500)
            XCTAssertEqual(r2, 5500)
        } else {
            XCTFail("Expected overheat latch to remain active at 94°C")
        }

        // Clears at 93°C / 78°C
        if case .targets(let r1, let r2) = eval.evaluate(cpuTempC: 93, gpuTempC: 78, fan1Curve: curve, fan2Curve: curve, fan1Range: range, fan2Range: range) {
            XCTAssertFalse(eval.emergencyLatched)
            XCTAssertGreaterThanOrEqual(r1, 1500)
            XCTAssertGreaterThanOrEqual(r2, 1500)
        } else {
            XCTFail("Expected overheat latch to clear at 93/78°C")
        }

        // GPU >= 87 triggers emergency max cooling
        if case .emergencyMaxCooling(let r1, let r2, _, _) = eval.evaluate(cpuTempC: 72, gpuTempC: 87, fan1Curve: curve, fan2Curve: curve, fan1Range: range, fan2Range: range) {
            XCTAssertTrue(eval.emergencyLatched)
            XCTAssertEqual(r1, 5500)
            XCTAssertEqual(r2, 5500)
        } else {
            XCTFail("Expected GPU 87°C overheat max cooling")
        }
    }

    func testConfigPersistenceRoundTrip() {
        let suiteName = "local.thinkbook.FanControlTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let custom = FanControlConfig(
            mode: .customCurve,
            preset: .aggressive,
            fan1Curve: FanCurvePreset.aggressive.defaultFan1Curve(minRPM: 1500, maxRPM: 5500),
            fan2Curve: FanCurvePreset.aggressive.defaultFan2Curve(minRPM: 1500, maxRPM: 5500),
            hysteresisC: 4.0
        )
        custom.save(to: defaults)
        let loaded = FanControlConfig.load(from: defaults)
        XCTAssertEqual(loaded, custom)
    }
}
