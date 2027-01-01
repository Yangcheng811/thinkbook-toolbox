import Foundation

// MARK: - Kernel ABI mirror (kext/ThinkBookVPCPolicy.hpp v1.7.0+)

/// CPU temperature & power limit tuple (matches BIOS ALIB 0x0C DPTCi & WQA5/WMAE).
public struct PowerLimitValues: Equatable, Codable, Sendable {
    public static let hardMinTempC = 70
    public static let hardMaxTempC = 100
    public static let hardMinSPLW  = 25
    public static let hardMaxSPLW  = 125
    public static let hardMinSPPTW = 30
    public static let hardMaxSPPTW = 145
    public static let hardMinFPPTW = 35
    public static let hardMaxFPPTW = 155

    public var tempC: Int
    public var splW: Int
    public var spptW: Int
    public var fpptW: Int

    public init(tempC: Int, splW: Int, spptW: Int, fpptW: Int) {
        self.tempC = tempC
        self.splW = splW
        self.spptW = spptW
        self.fpptW = fpptW
    }

    /// Clamps into safe bounds and enforces `SPL <= sPPT <= fPPT` identically to the kernel policy.
    public func sanitized(
        maxTempC: Int = hardMaxTempC,
        maxSPLW: Int = hardMaxSPLW,
        maxSPPTW: Int = hardMaxSPPTW,
        maxFPPTW: Int = hardMaxFPPTW
    ) -> PowerLimitValues {
        let hiTemp = min(max(maxTempC, Self.hardMinTempC), Self.hardMaxTempC)
        let hiSPL  = min(max(maxSPLW, Self.hardMinSPLW), Self.hardMaxSPLW)
        let hiSPPT = max(hiSPL, min(max(maxSPPTW, Self.hardMinSPPTW), Self.hardMaxSPPTW))
        let hiFPPT = max(hiSPPT, min(max(maxFPPTW, Self.hardMinFPPTW), Self.hardMaxFPPTW))

        let t = min(max(tempC, Self.hardMinTempC), hiTemp)
        var spl  = min(max(splW, Self.hardMinSPLW), hiSPL)
        var sppt = min(max(spptW, Self.hardMinSPPTW), hiSPPT)
        var fppt = min(max(fpptW, Self.hardMinFPPTW), hiFPPT)

        if sppt < spl  { sppt = spl }
        if fppt < sppt { fppt = sppt }
        if sppt > hiSPPT { sppt = hiSPPT }
        if spl  > sppt   { spl  = sppt }
        if fppt > hiFPPT { fppt = hiFPPT }
        if sppt > fppt   { sppt = fppt }
        if spl  > sppt   { spl  = sppt }
        return PowerLimitValues(tempC: t, splW: spl, spptW: sppt, fpptW: fppt)
    }

    public func sanitized(against status: PowerLimitStatus?) -> PowerLimitValues {
        guard let st = status, st.supported else { return sanitized() }
        return sanitized(
            maxTempC: st.tempMaxC,
            maxSPLW: st.splMaxW,
            maxSPPTW: st.spptMaxW,
            maxFPPTW: st.fpptMaxW
        )
    }
}

/// Snapshot returned by ThinkBookVPC.kext selector `kTBSelectorPowerLimitGetStatus` (64-byte POD).
public struct PowerLimitStatus: Equatable, Sendable {
    public static let binarySize = 64
    public static let expectedVersion: UInt32 = 1

    public static let flagSupported: UInt32      = 1 << 0
    public static let flagALIBReady: UInt32      = 1 << 1
    public static let flagALIBBlocked: UInt32    = 1 << 2
    public static let flagWMAESupported: UInt32  = 1 << 3
    public static let flagCustomActive: UInt32   = 1 << 4
    public static let flagDYTCCustomMode: UInt32 = 1 << 5

    public var version: UInt32
    public var flags: UInt32
    public var tempMinC: Int
    public var tempMaxC: Int
    public var wmaeTempMinC: Int
    public var splMinW: Int
    public var splMaxW: Int
    public var wmaeSPLMinW: Int
    public var spptMinW: Int
    public var spptMaxW: Int
    public var fpptMinW: Int
    public var fpptMaxW: Int
    public var appliedTempC: Int
    public var appliedSPLW: Int
    public var appliedSPPTW: Int
    public var appliedFPPTW: Int

    public var supported: Bool      { flags & Self.flagSupported != 0 }
    public var alibReady: Bool      { flags & Self.flagALIBReady != 0 }
    public var alibBlocked: Bool    { flags & Self.flagALIBBlocked != 0 }
    public var wmaeSupported: Bool  { flags & Self.flagWMAESupported != 0 }
    public var customActive: Bool   { flags & Self.flagCustomActive != 0 }
    public var dytcCustomMode: Bool { flags & Self.flagDYTCCustomMode != 0 }
    public var canApplyLimits: Bool { supported && alibReady }

    public var appliedValues: PowerLimitValues? {
        guard appliedTempC > 0 || appliedSPLW > 0 else { return nil }
        return PowerLimitValues(tempC: appliedTempC, splW: appliedSPLW, spptW: appliedSPPTW, fpptW: appliedFPPTW)
    }

    public init(
        version: UInt32 = expectedVersion,
        flags: UInt32 = 0,
        tempMinC: Int = PowerLimitValues.hardMinTempC,
        tempMaxC: Int = PowerLimitValues.hardMaxTempC,
        wmaeTempMinC: Int = 85,
        splMinW: Int = PowerLimitValues.hardMinSPLW,
        splMaxW: Int = PowerLimitValues.hardMaxSPLW,
        wmaeSPLMinW: Int = 50,
        spptMinW: Int = PowerLimitValues.hardMinSPPTW,
        spptMaxW: Int = PowerLimitValues.hardMaxSPPTW,
        fpptMinW: Int = PowerLimitValues.hardMinFPPTW,
        fpptMaxW: Int = PowerLimitValues.hardMaxFPPTW,
        appliedTempC: Int = 0,
        appliedSPLW: Int = 0,
        appliedSPPTW: Int = 0,
        appliedFPPTW: Int = 0
    ) {
        self.version = version
        self.flags = flags
        self.tempMinC = tempMinC
        self.tempMaxC = tempMaxC
        self.wmaeTempMinC = wmaeTempMinC
        self.splMinW = splMinW
        self.splMaxW = splMaxW
        self.wmaeSPLMinW = wmaeSPLMinW
        self.spptMinW = spptMinW
        self.spptMaxW = spptMaxW
        self.fpptMinW = fpptMinW
        self.fpptMaxW = fpptMaxW
        self.appliedTempC = appliedTempC
        self.appliedSPLW = appliedSPLW
        self.appliedSPPTW = appliedSPPTW
        self.appliedFPPTW = appliedFPPTW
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
            tempMinC: Int(u32(2)),
            tempMaxC: Int(u32(3)),
            wmaeTempMinC: Int(u32(4)),
            splMinW: Int(u32(5)),
            splMaxW: Int(u32(6)),
            wmaeSPLMinW: Int(u32(7)),
            spptMinW: Int(u32(8)),
            spptMaxW: Int(u32(9)),
            fpptMinW: Int(u32(10)),
            fpptMaxW: Int(u32(11)),
            appliedTempC: Int(u32(12)),
            appliedSPLW: Int(u32(13)),
            appliedSPPTW: Int(u32(14)),
            appliedFPPTW: Int(u32(15))
        )
    }
}

/// Stock DYTC mode argument for `kTBSelectorPowerLimitReset`.
public enum PowerLimitResetTarget: UInt32, Sendable {
    case intelligentCooling = 0
    case extremePerformance = 1
    case batterySaving      = 2

    public init(mode: PerformanceMode) {
        switch mode {
        case .intelligentCooling: self = .intelligentCooling
        case .extremePerformance: self = .extremePerformance
        case .batterySaving:      self = .batterySaving
        }
    }
}

/// Curated 8945HX CPU temperature & power presets (zero placebo GPU sliders).
public enum PowerLimitPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case stock
    case ultraQuiet
    case balancedOffice
    case performance
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .stock:          return L("Stock DYTC")
        case .ultraQuiet:     return L("Ultra-Quiet Cool")
        case .balancedOffice: return L("Balanced Office")
        case .performance:    return L("Performance")
        case .custom:         return L("Custom")
        }
    }

    public var subtitle: String {
        switch self {
        case .stock:          return L("Firmware default")
        case .ultraQuiet:     return "75°C · 35 W"
        case .balancedOffice: return "85°C · 55 W"
        case .performance:    return "95°C · 95 W"
        case .custom:         return L("Manual sliders")
        }
    }

    public static var quickPresets: [PowerLimitPreset] {
        [.ultraQuiet, .balancedOffice, .performance, .stock]
    }

    public var values: PowerLimitValues? {
        switch self {
        case .stock, .custom: return nil
        case .ultraQuiet:     return PowerLimitValues(tempC: 75, splW: 35, spptW: 45, fpptW: 55)
        case .balancedOffice: return PowerLimitValues(tempC: 85, splW: 55, spptW: 70, fpptW: 85)
        case .performance:    return PowerLimitValues(tempC: 95, splW: 95, spptW: 115, fpptW: 130)
        }
    }
}

public struct PowerLimitConfig: Equatable, Codable, Sendable {
    public static let defaultsKey = "powerLimitConfig.v1"

    public var preset: PowerLimitPreset
    public var values: PowerLimitValues

    public var isCustomEnabled: Bool { preset != .stock }

    public init(
        preset: PowerLimitPreset = .stock,
        values: PowerLimitValues = PowerLimitPreset.balancedOffice.values!
    ) {
        self.preset = preset
        self.values = values.sanitized()
    }

    public static func load(from defaults: UserDefaults = .standard) -> PowerLimitConfig {
        guard let data = defaults.data(forKey: defaultsKey),
              let cfg = try? JSONDecoder().decode(PowerLimitConfig.self, from: data) else {
            return PowerLimitConfig()
        }
        return cfg
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
