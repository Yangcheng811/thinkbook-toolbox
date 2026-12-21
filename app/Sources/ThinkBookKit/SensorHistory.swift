import Foundation

/// The last few minutes of temperature and fan readings, for the panel's charts.
/// Kept in memory only; it starts empty when the app launches.
public struct SensorHistory: Equatable, Sendable {
    public struct Sample: Equatable, Sendable, Identifiable {
        public var date: Date
        public var sensors: Sensors
        public var id: Date { date }
    }

    public static let defaultWindow: TimeInterval = 10 * 60

    public private(set) var samples: [Sample] = []
    public let window: TimeInterval

    public init(window: TimeInterval = SensorHistory.defaultWindow) {
        self.window = window
    }

    /// Adds a reading and drops readings older than the window. Readings less than a second
    /// after the previous one (the panel refreshing as it opens) replace it instead of adding a point.
    public mutating func append(_ sensors: Sensors, at date: Date = Date()) {
        if let last = samples.last, date.timeIntervalSince(last.date) < 1, date >= last.date {
            samples[samples.count - 1] = Sample(date: date, sensors: sensors)
        } else {
            samples.append(Sample(date: date, sensors: sensors))
            samples.sort { $0.date < $1.date }
        }
        let cutoff = date.addingTimeInterval(-window)
        samples.removeAll { $0.date < cutoff }
    }

    public var isEmpty: Bool { samples.isEmpty }

    /// Lowest and highest value of `value` over the window (nil when empty).
    public func range(_ value: (Sensors) -> Int) -> ClosedRange<Int>? {
        let values = samples.map { value($0.sensors) }
        guard let lo = values.min(), let hi = values.max() else { return nil }
        return lo...hi
    }

    /// Gaussian smoothing over time, for drawing. Readings are whole degrees (or 100 rpm steps)
    /// every 5 s, so a slow change shows as stairs and sensor flicker as a zigzag; this keeps the
    /// trend and its timing while the stored readings stay untouched. `sigma` is in seconds.
    public static func smoothed(_ values: [(date: Date, value: Double)], sigma: TimeInterval = 10) -> [Double] {
        guard sigma > 0, values.count > 2 else { return values.map(\.value) }
        let reach = sigma * 3
        var out = [Double](); out.reserveCapacity(values.count)
        var lo = 0
        for (i, v) in values.enumerated() {
            while values[lo].date.timeIntervalSince(v.date) < -reach { lo += 1 }
            var sum = 0.0, weight = 0.0
            var j = lo
            while j < values.count {
                let dt = values[j].date.timeIntervalSince(v.date)
                if dt > reach { break }
                let w = exp(-(dt * dt) / (2 * sigma * sigma))
                sum += w * values[j].value; weight += w
                j += 1
            }
            out.append(weight > 0 ? sum / weight : values[i].value)
        }
        return out
    }
}
