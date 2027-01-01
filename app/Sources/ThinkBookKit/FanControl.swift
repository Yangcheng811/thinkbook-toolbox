import Foundation

// MARK: - Kernel ABI mirror (kext/ThinkBookVPCPolicy.hpp v1.6.0+)

/// Why the kernel last returned fan control to the EC.
public enum FanReleaseReason: UInt32, Sendable, Equatable {
    case none        = 0
    case manual      = 1
    case timeout     = 2
    case clientClose = 3
    case sleep       = 4
    case shutdown    = 5
    case overheat    = 6

    public var title: String {
        switch self {
        case .none:        return L("None")
        case .manual:      return L("Manual release")
        case .timeout:     return L("Watchdog lease expired")
        case .clientClose: return L("Client disconnected")
        case .sleep:       return L("System sleep")
        case .shutdown:    return L("System shutdown")
        case .overheat:    return L("Overheat emergency protection")
        }
    }
}

/// Snapshot returned by ThinkBookVPC.kext selector `kTBSelectorFanGetStatus` (64-byte POD).
public struct FanControlStatus: Equatable, Sendable {
    public static let binarySize = 64
    public static let expectedVersion: UInt32 = 1

    public static let flagSupported: UInt32          = 1 << 0
    public static let flagFan1Writable: UInt32       = 1 << 1
    public static let flagFan2Writable: UInt32       = 1 << 2
    public static let flagFullSpeedWritable: UInt32  = 1 << 3
    public static let flagLeaseActive: UInt32        = 1 << 4
    public static let flagEmergencyOverheat: UInt32  = 1 << 5
    public static let flagLeaseBoundToClient: UInt32 = 1 << 6
    public static let flagFullSpeedLeaseHeld: UInt32 = 1 << 7

    public static let setFlagBindToClient: UInt32    = 1 << 0

    public var version: UInt32
    public var flags: UInt32
    public var fan1MinRPM: Int
    public var fan1MaxRPM: Int
    public var fan2MinRPM: Int
    public var fan2MaxRPM: Int
    public var fan1ActualRPM: Int
    public var fan2ActualRPM: Int
    public var fan1TargetRPM: Int
    public var fan2TargetRPM: Int
    public var fullSpeed: Bool
    public var leaseTTLSeconds: Int
    public var leaseRemainingMS: Int
    public var lastReleaseReason: FanReleaseReason
    public var cpuTempC: Int
    public var gpuTempC: Int

    public var supported: Bool          { flags & Self.flagSupported != 0 }
    public var fan1Writable: Bool       { flags & Self.flagFan1Writable != 0 }
    public var fan2Writable: Bool       { flags & Self.flagFan2Writable != 0 }
    public var fullSpeedWritable: Bool  { flags & Self.flagFullSpeedWritable != 0 }
    public var leaseActive: Bool        { flags & Self.flagLeaseActive != 0 }
    public var emergencyOverheat: Bool  { flags & Self.flagEmergencyOverheat != 0 }
    public var leaseBoundToClient: Bool { flags & Self.flagLeaseBoundToClient != 0 }
    public var fullSpeedLeaseHeld: Bool { flags & Self.flagFullSpeedLeaseHeld != 0 }

    public var dualFanWritable: Bool { fan1Writable && fan2Writable }
    public var anyWritable: Bool { fan1Writable || fan2Writable || fullSpeedWritable }
    public var leaseRemainingSeconds: Double { Double(leaseRemainingMS) / 1000.0 }

    public init(
        version: UInt32 = expectedVersion,
        flags: UInt32 = 0,
        fan1MinRPM: Int = 1700,
        fan1MaxRPM: Int = 5100,
        fan2MinRPM: Int = 1700,
        fan2MaxRPM: Int = 5100,
        fan1ActualRPM: Int = 0,
        fan2ActualRPM: Int = 0,
        fan1TargetRPM: Int = 0,
        fan2TargetRPM: Int = 0,
        fullSpeed: Bool = false,
        leaseTTLSeconds: Int = 0,
        leaseRemainingMS: Int = 0,
        lastReleaseReason: FanReleaseReason = .none,
        cpuTempC: Int = 0,
        gpuTempC: Int = 0
    ) {
        self.version = version
        self.flags = flags
        self.fan1MinRPM = fan1MinRPM
        self.fan1MaxRPM = fan1MaxRPM
        self.fan2MinRPM = fan2MinRPM
        self.fan2MaxRPM = fan2MaxRPM
        self.fan1ActualRPM = fan1ActualRPM
        self.fan2ActualRPM = fan2ActualRPM
        self.fan1TargetRPM = fan1TargetRPM
        self.fan2TargetRPM = fan2TargetRPM
        self.fullSpeed = fullSpeed
        self.leaseTTLSeconds = leaseTTLSeconds
        self.leaseRemainingMS = leaseRemainingMS
        self.lastReleaseReason = lastReleaseReason
        self.cpuTempC = cpuTempC
        self.gpuTempC = gpuTempC
    }

    public init?(rawBytes: [UInt8]) {
        guard rawBytes.count >= Self.binarySize else { return nil }
        func u32(_ idx: Int) -> UInt32 {
            let o = idx * 4
            return UInt32(rawBytes[o])
                | (UInt32(rawBytes[o + 1]) << 8)
                | (UInt32(rawBytes[o + 2]) << 16)
                | (UInt32(rawBytes[o + 3]) << 24)
        }
        let ver = u32(0)
        guard ver == Self.expectedVersion else { return nil }
        self.init(
            version: ver,
            flags: u32(1),
            fan1MinRPM: Int(u32(2)),
            fan1MaxRPM: Int(u32(3)),
            fan2MinRPM: Int(u32(4)),
            fan2MaxRPM: Int(u32(5)),
            fan1ActualRPM: Int(u32(6)),
            fan2ActualRPM: Int(u32(7)),
            fan1TargetRPM: Int(u32(8)),
            fan2TargetRPM: Int(u32(9)),
            fullSpeed: u32(10) != 0,
            leaseTTLSeconds: Int(u32(11)),
            leaseRemainingMS: Int(u32(12)),
            lastReleaseReason: FanReleaseReason(rawValue: u32(13)) ?? .none,
            cpuTempC: Int(u32(14)),
            gpuTempC: Int(u32(15))
        )
    }
}

// MARK: - User-space fan mode, presets, and dual-fan curves

public enum FanControlMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto
    case fullSpeed
    case customCurve

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto:        return L("EC Auto")
        case .fullSpeed:   return L("Full Speed")
        case .customCurve: return L("Custom Curve")
        }
    }

    public var symbol: String {
        switch self {
        case .auto:        return "fan.fill"
        case .fullSpeed:   return "wind"
        case .customCurve: return "slider.horizontal.3"
        }
    }
}

public enum FanCurvePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case quiet
    case balanced
    case aggressive
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .quiet:      return L("Quiet")
        case .balanced:   return L("Balanced")
        case .aggressive: return L("Aggressive")
        case .custom:     return L("Custom")
        }
    }

    public static var selectableBuiltIns: [FanCurvePreset] { [.quiet, .balanced, .aggressive] }

    public func defaultFan1Curve(minRPM: Int = 1500, maxRPM: Int = 5500) -> FanCurve {
        let span = max(0, maxRPM - minRPM)
        let raw: [FanCurvePoint]
        switch self {
        case .quiet:
            // Tuned for Ryzen 9 8945HX high-Tctl single-core bursts (85-94°C stays calm & quiet,
            // while 100°C retains full 5500 RPM emergency max-cooling safety net).
            // On 1500..5500 RPM (21U0): 50°C->1500, 70°C->1900, 85°C->2300, 92°C->2800, 96°C->3600, 99°C->4600.
            raw = [
                FanCurvePoint(tempC: 50, rpm: minRPM),
                FanCurvePoint(tempC: 70, rpm: minRPM + span * 10 / 100),
                FanCurvePoint(tempC: 85, rpm: minRPM + span * 20 / 100),
                FanCurvePoint(tempC: 92, rpm: minRPM + span * 325 / 1000),
                FanCurvePoint(tempC: 96, rpm: minRPM + span * 525 / 1000),
                FanCurvePoint(tempC: 99, rpm: minRPM + span * 775 / 1000),
            ]
        case .balanced, .custom:
            raw = [
                FanCurvePoint(tempC: 48, rpm: minRPM + span * 10 / 100),
                FanCurvePoint(tempC: 65, rpm: minRPM + span * 28 / 100),
                FanCurvePoint(tempC: 78, rpm: minRPM + span * 50 / 100),
                FanCurvePoint(tempC: 88, rpm: minRPM + span * 78 / 100),
                FanCurvePoint(tempC: 95, rpm: maxRPM),
            ]
        case .aggressive:
            raw = [
                FanCurvePoint(tempC: 45, rpm: minRPM + span * 22 / 100),
                FanCurvePoint(tempC: 60, rpm: minRPM + span * 48 / 100),
                FanCurvePoint(tempC: 72, rpm: minRPM + span * 76 / 100),
                FanCurvePoint(tempC: 82, rpm: maxRPM),
                FanCurvePoint(tempC: 90, rpm: maxRPM),
            ]
        }
        return FanCurve(points: raw).normalized(minRPM: minRPM, maxRPM: maxRPM)
    }

    public func defaultFan2Curve(minRPM: Int = 1500, maxRPM: Int = 5500) -> FanCurve {
        let span = max(0, maxRPM - minRPM)
        let raw: [FanCurvePoint]
        switch self {
        case .quiet:
            raw = [
                FanCurvePoint(tempC: 48, rpm: minRPM),
                FanCurvePoint(tempC: 62, rpm: minRPM + span * 10 / 100),
                FanCurvePoint(tempC: 72, rpm: minRPM + span * 28 / 100),
                FanCurvePoint(tempC: 80, rpm: minRPM + span * 50 / 100),
                FanCurvePoint(tempC: 85, rpm: minRPM + span * 78 / 100),
            ]
        case .balanced, .custom:
            raw = [
                FanCurvePoint(tempC: 45, rpm: minRPM + span * 10 / 100),
                FanCurvePoint(tempC: 58, rpm: minRPM + span * 28 / 100),
                FanCurvePoint(tempC: 68, rpm: minRPM + span * 54 / 100),
                FanCurvePoint(tempC: 78, rpm: minRPM + span * 82 / 100),
                FanCurvePoint(tempC: 84, rpm: maxRPM),
            ]
        case .aggressive:
            raw = [
                FanCurvePoint(tempC: 45, rpm: minRPM + span * 22 / 100),
                FanCurvePoint(tempC: 56, rpm: minRPM + span * 50 / 100),
                FanCurvePoint(tempC: 68, rpm: minRPM + span * 78 / 100),
                FanCurvePoint(tempC: 76, rpm: maxRPM),
                FanCurvePoint(tempC: 82, rpm: maxRPM),
            ]
        }
        return FanCurve(points: raw).normalized(minRPM: minRPM, maxRPM: maxRPM)
    }
}

public struct FanCurvePoint: Equatable, Codable, Sendable {
    public var tempC: Int
    public var rpm: Int

    public init(tempC: Int, rpm: Int) {
        self.tempC = tempC
        self.rpm = rpm
    }
}

/// Piecewise linear temperature-to-RPM fan curve with 100 RPM quantization and range clamping.
public struct FanCurve: Equatable, Codable, Sendable {
    public static let minTempC = 30
    public static let maxTempC = 100
    public static let stepRPM = 100

    public var points: [FanCurvePoint]

    public init(points: [FanCurvePoint]) {
        self.points = points
    }

    /// Quantizes and clamps an RPM into `[minRPM, maxRPM]` on 100 RPM steps.
    /// `0` is preserved only when `allowZero` is true (EC auto).
    public static func quantizeRPM(_ rpm: Int, minRPM: Int, maxRPM: Int, allowZero: Bool = false) -> Int {
        if allowZero && rpm == 0 { return 0 }
        guard minRPM > 0, maxRPM >= minRPM else { return 0 }
        let clamped = min(max(rpm, minRPM), maxRPM)
        let rounded = ((clamped + stepRPM / 2) / stepRPM) * stepRPM
        let minStep = ((minRPM + stepRPM - 1) / stepRPM) * stepRPM
        let maxStep = (maxRPM / stepRPM) * stepRPM
        if minStep > maxStep { return clamped }
        return min(max(rounded, minStep), maxStep)
    }

    /// Returns a sorted, deduplicated, monotonic non-decreasing curve clamped to hardware limits.
    public func normalized(minRPM: Int, maxRPM: Int) -> FanCurve {
        let lo = max(500, minRPM)
        let hi = max(lo, maxRPM)
        let source = points.isEmpty
            ? [FanCurvePoint(tempC: 45, rpm: lo), FanCurvePoint(tempC: 85, rpm: hi)]
            : points

        var byTemp: [Int: Int] = [:]
        for p in source {
            let t = min(max(p.tempC, Self.minTempC), Self.maxTempC)
            let r = Self.quantizeRPM(p.rpm, minRPM: lo, maxRPM: hi)
            byTemp[t] = max(byTemp[t] ?? 0, r)
        }

        let sortedTemps = byTemp.keys.sorted()
        var out: [FanCurvePoint] = []
        var runningMinRPM = lo
        for t in sortedTemps {
            let r = max(runningMinRPM, byTemp[t] ?? lo)
            out.append(FanCurvePoint(tempC: t, rpm: r))
            runningMinRPM = r
        }
        return FanCurve(points: out)
    }

    /// Evaluates piecewise-linear target RPM for `tempC`, quantized to 100 RPM within `[minRPM, maxRPM]`.
    public func targetRPM(for tempC: Double, minRPM: Int, maxRPM: Int) -> Int {
        let norm = normalized(minRPM: minRPM, maxRPM: maxRPM)
        guard let first = norm.points.first, let last = norm.points.last else {
            return Self.quantizeRPM(minRPM, minRPM: minRPM, maxRPM: maxRPM)
        }
        if tempC <= Double(first.tempC) {
            return Self.quantizeRPM(first.rpm, minRPM: minRPM, maxRPM: maxRPM)
        }
        if tempC >= Double(last.tempC) {
            return Self.quantizeRPM(last.rpm, minRPM: minRPM, maxRPM: maxRPM)
        }
        for i in 0..<(norm.points.count - 1) {
            let a = norm.points[i]
            let b = norm.points[i + 1]
            if tempC >= Double(a.tempC) && tempC <= Double(b.tempC) {
                let span = Double(b.tempC - a.tempC)
                let frac = span > 0 ? (tempC - Double(a.tempC)) / span : 0
                let interp = Double(a.rpm) + Double(b.rpm - a.rpm) * frac
                return Self.quantizeRPM(Int(interp.rounded()), minRPM: minRPM, maxRPM: maxRPM)
            }
        }
        return Self.quantizeRPM(last.rpm, minRPM: minRPM, maxRPM: maxRPM)
    }
}

/// Persisted user configuration for dual-fan control.
public struct FanControlConfig: Equatable, Codable, Sendable {
    public static let defaultsKey = "fanControlConfig.v1"

    public var mode: FanControlMode
    public var preset: FanCurvePreset
    public var fan1Curve: FanCurve
    public var fan2Curve: FanCurve
    /// Temperature drop (°C) required before stepping fan speed down (prevents oscillation).
    public var hysteresisC: Double

    public init(
        mode: FanControlMode = .auto,
        preset: FanCurvePreset = .balanced,
        fan1Curve: FanCurve = FanCurvePreset.balanced.defaultFan1Curve(),
        fan2Curve: FanCurve = FanCurvePreset.balanced.defaultFan2Curve(),
        hysteresisC: Double = 3.5
    ) {
        self.mode = mode
        self.preset = preset
        self.fan1Curve = fan1Curve
        self.fan2Curve = fan2Curve
        self.hysteresisC = min(max(hysteresisC, 1.0), 8.0)
    }

    public static func load(from defaults: UserDefaults = .standard) -> FanControlConfig {
        guard let data = defaults.data(forKey: defaultsKey),
              let cfg = try? JSONDecoder().decode(FanControlConfig.self, from: data) else {
            return FanControlConfig()
        }
        return cfg
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

// MARK: - Stateful Hysteresis + Overheat Safety Curve Evaluator

public enum FanEvaluationResult: Equatable, Sendable {
    case targets(fan1RPM: Int, fan2RPM: Int)
    /// CPU or GPU exceeded emergency temperature threshold; boost both fans to maxRPM for active cooling.
    case emergencyMaxCooling(fan1RPM: Int, fan2RPM: Int, cpuTempC: Double, gpuTempC: Double)
}

/// Evaluates dual-fan curves with asymmetric hysteresis (instant spin-up on heating,
/// `hysteresisC` drop required before spinning down) and overheat max-cooling protection.
public struct FanCurveEvaluator: Sendable {
    // Ryzen 9 8945HX has TjMax = 100°C and regularly reaches 95–99°C under burst loads.
    public static let emergencyCPUTempC: Double      = 100.0
    public static let emergencyGPUTempC: Double      = 87.0
    public static let emergencyClearCPUTempC: Double = 93.0
    public static let emergencyClearGPUTempC: Double = 80.0

    public var hysteresisC: Double
    public private(set) var fan1AnchorTempC: Double?
    public private(set) var fan2AnchorTempC: Double?
    public private(set) var emergencyLatched: Bool = false

    public init(hysteresisC: Double = 3.5) {
        self.hysteresisC = min(max(hysteresisC, 1.0), 8.0)
    }

    public mutating func reset() {
        fan1AnchorTempC = nil
        fan2AnchorTempC = nil
        emergencyLatched = false
    }

    /// Evaluates dual fan targets.
    /// - `gpuTempC`: pass live RTX 5060 RUSD temp or EC `GPUT`; if `nil` or `<= 0`, falls back to `cpuTempC`.
    public mutating func evaluate(
        cpuTempC: Double,
        gpuTempC: Double?,
        fan1Curve: FanCurve,
        fan2Curve: FanCurve,
        fan1Range: ClosedRange<Int>,
        fan2Range: ClosedRange<Int>
    ) -> FanEvaluationResult {
        let effectiveGPU = (gpuTempC ?? 0) > 0 ? (gpuTempC ?? cpuTempC) : cpuTempC
        let max1 = FanCurve.quantizeRPM(fan1Range.upperBound, minRPM: fan1Range.lowerBound, maxRPM: fan1Range.upperBound)
        let max2 = FanCurve.quantizeRPM(fan2Range.upperBound, minRPM: fan2Range.lowerBound, maxRPM: fan2Range.upperBound)

        // Mirror kernel overheat emergency protection (boost to maxRPM instead of dropping to slow EC).
        if cpuTempC >= Self.emergencyCPUTempC || ((gpuTempC ?? 0) >= Self.emergencyGPUTempC) {
            emergencyLatched = true
            fan1AnchorTempC = nil
            fan2AnchorTempC = nil
            return .emergencyMaxCooling(fan1RPM: max1, fan2RPM: max2, cpuTempC: cpuTempC, gpuTempC: gpuTempC ?? 0)
        }
        if emergencyLatched {
            let cpuSafe = cpuTempC <= Self.emergencyClearCPUTempC
            let gpuSafe = (gpuTempC ?? 0) <= 0 || (gpuTempC ?? 0) <= Self.emergencyClearGPUTempC
            if cpuSafe && gpuSafe {
                emergencyLatched = false
            } else {
                return .emergencyMaxCooling(fan1RPM: max1, fan2RPM: max2, cpuTempC: cpuTempC, gpuTempC: gpuTempC ?? 0)
            }
        }

        let t1 = applyHysteresis(current: cpuTempC, anchor: &fan1AnchorTempC)
        let t2 = applyHysteresis(current: effectiveGPU, anchor: &fan2AnchorTempC)

        let rpm1 = fan1Curve.targetRPM(for: t1, minRPM: fan1Range.lowerBound, maxRPM: fan1Range.upperBound)
        let rpm2 = fan2Curve.targetRPM(for: t2, minRPM: fan2Range.lowerBound, maxRPM: fan2Range.upperBound)
        return .targets(fan1RPM: rpm1, fan2RPM: rpm2)
    }

    private func applyHysteresis(current: Double, anchor: inout Double?) -> Double {
        guard let prev = anchor else {
            anchor = current
            return current
        }
        if current >= prev {
            // Instant ramp-up when temperature rises.
            anchor = current
            return current
        }
        if prev - current >= hysteresisC {
            // Temperature dropped by at least hysteresisC: allow stepping down.
            anchor = current
            return current
        }
        // Within deadband: hold previous higher anchor to prevent fan flutter.
        return prev
    }
}
