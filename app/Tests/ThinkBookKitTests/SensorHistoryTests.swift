import XCTest
@testable import ThinkBookKit

final class SensorHistoryTests: XCTestCase {
    func s(_ cpu: Int, fan: Int = 2000) -> Sensors { Sensors(cpuTempC: cpu, gpuTempC: 40, fan1RPM: fan, fan2RPM: fan) }
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testKeepsOnlyTheWindow() {
        var h = SensorHistory(window: 60)
        for i in 0..<30 { h.append(s(50 + i), at: t0.addingTimeInterval(Double(i) * 5)) }   // 0…145 s
        XCTAssertEqual(h.samples.first?.date, t0.addingTimeInterval(85))   // 145 - 60
        XCTAssertEqual(h.samples.count, 13)
        XCTAssertEqual(h.range { $0.cpuTempC }, 67...79)
    }

    func testCloseReadingsReplaceInsteadOfAdding() {
        var h = SensorHistory()
        h.append(s(50), at: t0)
        h.append(s(51), at: t0.addingTimeInterval(0.4))
        XCTAssertEqual(h.samples.count, 1)
        XCTAssertEqual(h.samples.last?.sensors.cpuTempC, 51)
        h.append(s(52), at: t0.addingTimeInterval(5))
        XCTAssertEqual(h.samples.count, 2)
    }

    func testOutOfOrderReadingStaysSorted() {
        var h = SensorHistory()
        h.append(s(50), at: t0.addingTimeInterval(10))
        h.append(s(49), at: t0)
        XCTAssertEqual(h.samples.map(\.sensors.cpuTempC), [49, 50])
    }

    func testEmpty() {
        let h = SensorHistory()
        XCTAssertTrue(h.isEmpty)
        XCTAssertNil(h.range { $0.cpuTempC })
    }

    func testSmoothingRemovesFlickerButKeepsLevelAndTrend() {
        let t0 = Date(timeIntervalSince1970: 0)
        // 48/50 zigzag every 5 s, then a step up to 70.
        var raw: [(date: Date, value: Double)] = []
        for i in 0..<40 {
            let v: Double = i >= 20 ? 70 : (i % 2 == 0 ? 48 : 50)
            raw.append((date: t0.addingTimeInterval(Double(i) * 5), value: v))
        }
        let s = SensorHistory.smoothed(raw)
        XCTAssertEqual(s.count, raw.count)
        // Flicker is mostly gone, around the true level of 49.
        for v in s[4..<14] { XCTAssertEqual(v, 49, accuracy: 0.3) }
        // The step still happens at the right time and reaches its level.
        XCTAssertLessThan(s[17], 55); XCTAssertGreaterThan(s[22], 64)
        XCTAssertEqual(s[36], 70, accuracy: 0.01)
        // Never outside the readings.
        XCTAssertTrue(s.allSatisfy { $0 >= 48 - 1e-9 && $0 <= 70 + 1e-9 })
        // Too few points: unchanged.
        XCTAssertEqual(SensorHistory.smoothed(Array(raw.prefix(2))), [48, 50])
    }
}
