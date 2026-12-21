import SwiftUI
import Charts
import ThinkBookKit

/// Which sensor chart is open under its panel row (one at a time).
enum SensorChartKind: Equatable {
    case temperature, fans
}

/// Line chart of the last few minutes of temperatures or fan speeds, shown when the
/// Temperature or Fans row in the panel is clicked. Built from Swift Charts only.
struct SensorChart: View {
    /// Fixed height, so the panel can unfold it smoothly (see Unfold).
    static let height: CGFloat = 136

    let kind: SensorChartKind
    let history: SensorHistory

    private struct Point: Identifiable {
        let date: Date
        /// Minutes before the newest reading (≤ 0), so the axis reads "−8 min … now".
        var minutes: Double = 0
        let series: String
        let value: Double
        var id: String { "\(series)-\(date.timeIntervalSince1970)" }
    }

    /// One smoothed line per sensor (see SensorHistory.smoothed), with times as minutes before now.
    private var points: [Point] {
        let samples = history.samples
        let end = samples.last?.date ?? Date()
        func line(_ name: String, _ read: (Sensors) -> Int, skipZero: Bool = false) -> [Point] {
            let raw = samples.filter { !skipZero || read($0.sensors) > 0 }
                .map { (date: $0.date, value: Double(read($0.sensors))) }
            return zip(raw, SensorHistory.smoothed(raw)).map { r, v in
                Point(date: r.date, minutes: r.date.timeIntervalSince(end) / 60, series: name, value: v)
            }
        }
        switch kind {
        case .temperature:
            return line("CPU", \.cpuTempC) + line("GPU", \.gpuTempC, skipZero: true)
        case .fans:
            return line(L("Fan 1"), \.fan1RPM) + line(L("Fan 2"), \.fan2RPM)
        }
    }

    private var windowMinutes: Double { history.window / 60 }

    /// A little headroom around the data so a flat line doesn't sit on the edge.
    private func yDomain(_ points: [Point]) -> ClosedRange<Double> {
        let values = points.map(\.value)
        let lo = values.min() ?? 0, hi = values.max() ?? 0
        switch kind {
        case .temperature: return max(0, (lo - 5).rounded(.down))...(hi + 5).rounded(.up)
        case .fans: return 0...max(1000, ((hi + 499) / 500).rounded(.down) * 500)
        }
    }

    private var colors: [Color] { kind == .temperature ? [.red, .orange] : [.teal, .blue] }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if history.samples.count < 2 {
                Text("Collecting readings…")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 110)
            } else {
                let points = self.points, yDomain = yDomain(points)
                Chart(points) { p in
                    // Smoothed lines (see `points`), with a faint fill under CPU to anchor it.
                    if kind == .temperature, p.series == "CPU" {
                        AreaMark(x: .value("Minutes", p.minutes),
                                 yStart: .value("°C", yDomain.lowerBound), yEnd: .value("°C", p.value))
                            .foregroundStyle(LinearGradient(colors: [Color.red.opacity(0.22), Color.red.opacity(0.02)],
                                                            startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                    }
                    LineMark(x: .value("Minutes", p.minutes), y: .value(kind == .temperature ? "°C" : "rpm", p.value))
                        .foregroundStyle(by: .value("Sensor", p.series))
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                }
                .chartForegroundStyleScale(range: colors)
                .chartYScale(domain: yDomain)
                .chartXScale(domain: -windowMinutes...0)
                .chartXAxis {
                    AxisMarks(values: Array(stride(from: -windowMinutes + 2, through: 0, by: 2))) { v in
                        AxisGridLine().foregroundStyle(.secondary.opacity(0.25))
                        if let m = v.as(Double.self) {
                            // The last label ("now") sits inside the right edge instead of being cut off.
                            AxisValueLabel(anchor: m == 0 ? .topTrailing : .top) {
                                Text(m == 0 ? L("now") : L("%d min", Int(m)))
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                        AxisGridLine().foregroundStyle(.secondary.opacity(0.25))
                        AxisValueLabel {
                            if let n = v.as(Int.self) {
                                Text(verbatim: kind == .temperature ? "\(n)°" : "\(n)")
                            }
                        }
                    }
                }
                .chartLegend(position: .top, alignment: .leading, spacing: 4)
                .font(.caption2)
                .frame(height: 110)
            }
            Text("Last 10 minutes")
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .frame(height: Self.height, alignment: .top)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(kind == .temperature ? "Temperature history" : "Fan speed history"))
    }
}

/// Unfolds content to its fixed height as `progress` goes 0 → 1. Being Animatable, SwiftUI calls
/// it every animation frame with the in-between value, so the layout (and the panel window that
/// follows the layout's height) moves smoothly instead of jumping to the end size.
struct Unfold: ViewModifier, Animatable {
    var progress: Double
    let height: CGFloat

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        let p = min(max(progress, 0), 1)
        if p <= 0.001 {
            Color.clear.frame(height: 0)   // closed: the chart isn't drawn at all
        } else {
        content
            .frame(height: height, alignment: .top)
            .opacity(p < 0.01 ? 0 : min(1, p * 1.4))
            .scaleEffect(y: 0.96 + 0.04 * p, anchor: .top)
            .frame(height: height * p, alignment: .top)
            .clipped()
            .allowsHitTesting(p > 0.99)
            .accessibilityHidden(p < 0.5)
        }
    }
}
