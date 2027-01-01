import Foundation
import IOKit
import Darwin

// Clean-room pure user-space NVIDIA GPU telemetry reader for NullMoth (NVRM.kext / NVAccel.kext).
//
// Based solely on public upstream NVIDIA MIT `open-gpu-kernel-modules` definitions
// (`nv_escape.h`, `nvos.h`, `nv-unix-nvos-params-wrappers.h`, `cl00de.h`, `ctrl00de.h`,
// `cl0080.h`, `cl2080.h`) and the IOKit UserClient interface of the local NVRM.kext.
//
// Safety guarantees:
//   - Strictly read-only: allocates an RM_USER_SHARED_DATA (0x00DE) telemetry object, maps
//     the shared page read-only, and reads fields with lock-free sequence validation.
//   - Zero kext modifications required; gracefully returns nil when NullMoth is absent.
//   - Always unmaps and frees RM handles cleanly on close() / deinit.

/// Supported `NV00DE_SHARED_DATA` layout revisions from NVIDIA `open-gpu-kernel-modules` `cl00de.h`.
public enum NVRMTelemetryLayout: String, Equatable, Sendable {
    /// Pre-bank-remap layout (`sizeof(NV00DE_SHARED_DATA) == 3152`, `0xC50`).
    case rm610 = "RM610"
    /// Layout with `RUSD_MEM_BANK_REMAP` (`sizeof(NV00DE_SHARED_DATA) == 3184`, `0xC70`, +32 B after `memRowRemap`).
    case rm620 = "RM620"

    public var byteSize: Int {
        switch self {
        case .rm610: return 3152
        case .rm620: return 3184
        }
    }

    public var postRowRemapShift: Int {
        switch self {
        case .rm610: return 0
        case .rm620: return 32
        }
    }
}

/// Optional `debug.nvrm_tgp_*` sysctl snapshot when exposed by NVRM.kext.
public struct NVRMTGPStatus: Equatable, Sendable {
    public let enabled: Int?
    public let state: Int?
    public let onAC: Int?
    public let lastStatus: Int?
    public let applies: Int?

    public init(enabled: Int?, state: Int?, onAC: Int?, lastStatus: Int?, applies: Int?) {
        self.enabled = enabled
        self.state = state
        self.onAC = onAC
        self.lastStatus = lastStatus
        self.applies = applies
    }

    public var hasAnyValue: Bool {
        enabled != nil || state != nil || onAC != nil || lastStatus != nil || applies != nil
    }
}

/// Snapshot of real-time NVIDIA GPU telemetry.
public struct NVRMTelemetrySample: Equatable, Sendable {
    public let gpuName: String
    public let kextVersion: String?
    public let layout: NVRMTelemetryLayout
    public let temperatureC: Double?
    public let memoryTemperatureC: Double?
    public let powerDrawW: Double?
    public let powerLimitW: Double?
    public let requestedPowerLimitW: Double?
    public let coreClockMHz: Int?
    public let memoryClockMHz: Int?
    public let pstate: Int?
    public let gpuUtilizationPct: Int?
    public let memoryUtilizationPct: Int?
    public let vramUsedMB: Int?
    public let vramTotalMB: Int?
    public let pmaUsedMB: Int?
    public let pmaTotalMB: Int?
    public let tgpStatus: NVRMTGPStatus?

    public init(
        gpuName: String,
        kextVersion: String?,
        layout: NVRMTelemetryLayout,
        temperatureC: Double?,
        memoryTemperatureC: Double?,
        powerDrawW: Double?,
        powerLimitW: Double?,
        requestedPowerLimitW: Double?,
        coreClockMHz: Int?,
        memoryClockMHz: Int?,
        pstate: Int?,
        gpuUtilizationPct: Int?,
        memoryUtilizationPct: Int?,
        vramUsedMB: Int?,
        vramTotalMB: Int?,
        pmaUsedMB: Int?,
        pmaTotalMB: Int?,
        tgpStatus: NVRMTGPStatus?
    ) {
        self.gpuName = gpuName
        self.kextVersion = kextVersion
        self.layout = layout
        self.temperatureC = temperatureC
        self.memoryTemperatureC = memoryTemperatureC
        self.powerDrawW = powerDrawW
        self.powerLimitW = powerLimitW
        self.requestedPowerLimitW = requestedPowerLimitW
        self.coreClockMHz = coreClockMHz
        self.memoryClockMHz = memoryClockMHz
        self.pstate = pstate
        self.gpuUtilizationPct = gpuUtilizationPct
        self.memoryUtilizationPct = memoryUtilizationPct
        self.vramUsedMB = vramUsedMB
        self.vramTotalMB = vramTotalMB
        self.pmaUsedMB = pmaUsedMB
        self.pmaTotalMB = pmaTotalMB
        self.tgpStatus = tgpStatus
    }

    public var pstateLabel: String? {
        pstate.map { "P\($0)" }
    }

    /// Short display title (e.g. "RTX 5060" from "NVIDIA GeForce RTX 5060 Laptop GPU").
    public var shortGPUName: String {
        if let r = gpuName.range(of: #"RTX\s+\d+\w*"#, options: .regularExpression) {
            return String(gpuName[r])
        }
        return gpuName.isEmpty ? "NVIDIA GPU" : gpuName
    }

    /// Compact single-line summary suitable for menu bar / CLI status rows.
    public var compactSummary: String {
        var parts: [String] = []
        if let t = temperatureC { parts.append(String(format: "%.0f°C", t)) }
        if let w = powerDrawW { parts.append(String(format: "%.1f W", w)) }
        if let ps = pstateLabel { parts.append(ps) }
        if let u = gpuUtilizationPct { parts.append("\(u)%") }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    public var hasLiveRusdData: Bool {
        temperatureC != nil || powerDrawW != nil || coreClockMHz != nil || pstate != nil || gpuUtilizationPct != nil
    }
}

/// Pure lock-free parser for `NV00DE_SHARED_DATA` buffers (RM610 and RM620).
/// Publicly exposed so unit tests can exercise layout shifts and torn-sequence retries directly.
public enum NVRMSharedDataParser {
    public static let rusdTimestampInvalid: UInt64 = 0
    public static let rusdTimestampWriteInProgress: UInt64 = .max
    public static let rusdSeqStart: UInt64 = 0xFF00_0000_0000_0000

    // Field offsets derived from MIT `NVIDIA/open-gpu-kernel-modules` `cl00de.h`.
    public static let offsetBar1MemoryInfo = 0
    public static let sizeBar1MemoryInfo = 16

    public static let offsetPmaMemoryInfo = 16
    public static let sizePmaMemoryInfo = 24

    public static let offsetClkPublicDomainInfos = 72
    public static let sizeClkPublicDomainInfos = 40

    public static let offsetPerfDevUtil = 1992
    public static let sizePerfDevUtil = 48

    public static let offsetPerfCurrentPstate = 2280
    public static let sizePerfCurrentPstate = 16

    public static let offsetPowerLimitGpu = 2296
    public static let sizePowerLimitGpu = 16

    public static let offsetTemperatures = 2312
    public static let sizeTemperatureEntry = 16
    public static let temperatureTypeGPU = 0
    public static let temperatureTypeMemory = 1

    // Base RM610 offsets after `memRowRemap`; RM620 inserts 32-byte `RUSD_MEM_BANK_REMAP`.
    public static let baseOffsetAvgPowerUsage = 2440
    public static let sizeAvgPowerUsage = 24

    public static let baseOffsetInstPowerUsage = 2464
    public static let sizeInstPowerUsage = 24

    public static let baseOffsetPowerPolicyStatus = 2488
    public static let sizePowerPolicyStatus = 16

    /// Validates an `NV00DE_SHARED_DATA` timestamp / sequence counter per `RusdIsSeqValid` in `cl00de.h`.
    public static func isSeqValid(_ seq: UInt64) -> Bool {
        if seq >= rusdSeqStart {
            return (seq & 1) == 0
        }
        return seq != rusdTimestampInvalid && seq != rusdTimestampWriteInProgress
    }

    /// Lock-free sequence-checked copy of a single RUSD block with injectable readers for unit testing.
    public static func readConsistentBlock(
        size: Int,
        maxAttempts: Int = 10,
        readTimestamp: () -> UInt64,
        copyBytes: (UnsafeMutableRawBufferPointer) -> Void
    ) -> [UInt8]? {
        guard size >= 8, maxAttempts > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        var second = readTimestamp()

        for _ in 0..<maxAttempts {
            let first = second
            if first < rusdSeqStart {
                if first == rusdTimestampInvalid { return nil }
                if first == rusdTimestampWriteInProgress {
                    second = readTimestamp()
                    continue
                }
            } else if (first & 1) != 0 {
                second = readTimestamp()
                continue
            }

            OSMemoryBarrier()
            buf.withUnsafeMutableBytes { dst in
                copyBytes(dst)
            }
            OSMemoryBarrier()

            second = readTimestamp()
            if second == first {
                return buf
            }
        }
        return nil
    }

    /// Lock-free sequence-checked read directly from a mapped `NV00DE_SHARED_DATA` memory buffer.
    public static func readConsistentBlock(
        from base: UnsafeRawPointer,
        bufferSize: Int,
        offset: Int,
        size: Int,
        maxAttempts: Int = 10
    ) -> [UInt8]? {
        guard offset >= 0, size >= 8, offset + size <= bufferSize else { return nil }
        let tsPtr = base.advanced(by: offset).assumingMemoryBound(to: UInt64.self)
        let srcPtr = base.advanced(by: offset)
        return readConsistentBlock(
            size: size,
            maxAttempts: maxAttempts,
            readTimestamp: { tsPtr.pointee },
            copyBytes: { dst in
                guard let dstBase = dst.baseAddress else { return }
                memcpy(dstBase, srcPtr, size)
            }
        )
    }

    /// Decodes a `NV2080_CTRL_PERF_PSTATES_*` bitmask (e.g. `0x1 -> 0`, `0x100 -> 8`) into a P-state index.
    public static func decodePState(_ bitmask: UInt32) -> Int? {
        guard bitmask != 0, bitmask != 0xFFFF_FFFF else { return nil }
        let idx = bitmask.trailingZeroBitCount
        return (0...15).contains(idx) ? idx : nil
    }

    /// Parses all supported telemetry fields from a raw `NV00DE_SHARED_DATA` memory region.
    public static func parse(
        base: UnsafeRawPointer,
        bufferSize: Int,
        layout: NVRMTelemetryLayout,
        gpuName: String = "NVIDIA GPU",
        kextVersion: String? = nil,
        inUseVidMemoryBytes: UInt64? = nil,
        totalVRAMBytes: UInt64? = nil,
        tgpStatus: NVRMTGPStatus? = nil
    ) -> NVRMTelemetrySample {
        func readU32(_ bytes: [UInt8], at off: Int) -> UInt32 {
            bytes.withUnsafeBytes { raw in
                raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)
            }
        }
        func readI32(_ bytes: [UInt8], at off: Int) -> Int32 {
            bytes.withUnsafeBytes { raw in
                raw.loadUnaligned(fromByteOffset: off, as: Int32.self)
            }
        }
        func readU64(_ bytes: [UInt8], at off: Int) -> UInt64 {
            bytes.withUnsafeBytes { raw in
                raw.loadUnaligned(fromByteOffset: off, as: UInt64.self)
            }
        }

        // Clocks (GRAPHICS = index 0 at +8, MEMORY = index 1 at +16)
        var coreMHz: Int?
        var memMHz: Int?
        if let clk = readConsistentBlock(from: base, bufferSize: bufferSize, offset: offsetClkPublicDomainInfos, size: sizeClkPublicDomainInfos) {
            let gfxTarget = readU32(clk, at: 8)
            let gfxActualKHz = readU32(clk, at: 12)
            let memTarget = readU32(clk, at: 16)
            let memActualKHz = readU32(clk, at: 20)
            if gfxActualKHz > 0 { coreMHz = Int((gfxActualKHz + 500) / 1000) }
            else if gfxTarget > 0 { coreMHz = Int(gfxTarget) }
            if memActualKHz > 0 { memMHz = Int((memActualKHz + 500) / 1000) }
            else if memTarget > 0 { memMHz = Int(memTarget) }
        }

        // Utilization
        var gpuUtil: Int?
        var memUtil: Int?
        if let util = readConsistentBlock(from: base, bufferSize: bufferSize, offset: offsetPerfDevUtil, size: sizePerfDevUtil) {
            let g = Int(readU32(util, at: 8))
            let m = Int(readU32(util, at: 12))
            if (0...100).contains(g) { gpuUtil = g }
            if (0...100).contains(m) { memUtil = m }
        }

        // P-State
        var pstate: Int?
        if let ps = readConsistentBlock(from: base, bufferSize: bufferSize, offset: offsetPerfCurrentPstate, size: sizePerfCurrentPstate) {
            pstate = decodePState(readU32(ps, at: 8))
        }

        // Power Limits (mW -> W)
        var enforcedLimitW: Double?
        var requestedLimitW: Double?
        if let lim = readConsistentBlock(from: base, bufferSize: bufferSize, offset: offsetPowerLimitGpu, size: sizePowerLimitGpu) {
            let req = readU32(lim, at: 8)
            let enf = readU32(lim, at: 12)
            if req > 0 { requestedLimitW = Double(req) / 1000.0 }
            if enf > 0 { enforcedLimitW = Double(enf) / 1000.0 }
            else if req > 0 { enforcedLimitW = Double(req) / 1000.0 }
        }

        // Temperatures (NvTemp = signed 24.8 fixed-point °C)
        var gpuTempC: Double?
        if let t = readConsistentBlock(
            from: base, bufferSize: bufferSize,
            offset: offsetTemperatures + temperatureTypeGPU * sizeTemperatureEntry,
            size: sizeTemperatureEntry
        ) {
            let raw = readI32(t, at: 8)
            let c = Double(raw) / 256.0
            if c > 0 && c < 140 { gpuTempC = c }
        }

        var memTempC: Double?
        if let t = readConsistentBlock(
            from: base, bufferSize: bufferSize,
            offset: offsetTemperatures + temperatureTypeMemory * sizeTemperatureEntry,
            size: sizeTemperatureEntry
        ) {
            let raw = readI32(t, at: 8)
            let c = Double(raw) / 256.0
            if c > 0 && c < 140 { memTempC = c }
        }

        // Power draw (post-memRowRemap fields shifted by +32 in RM620)
        let shift = layout.postRowRemapShift
        var instPowerW: Double?
        if let p = readConsistentBlock(from: base, bufferSize: bufferSize, offset: baseOffsetInstPowerUsage + shift, size: sizeInstPowerUsage) {
            let mw = readU32(p, at: 8)
            if mw > 0 && mw < 1_000_000 { instPowerW = Double(mw) / 1000.0 }
        }

        var avgPowerW: Double?
        if let p = readConsistentBlock(from: base, bufferSize: bufferSize, offset: baseOffsetAvgPowerUsage + shift, size: sizeAvgPowerUsage) {
            let mw = readU32(p, at: 8)
            if mw > 0 && mw < 1_000_000 { avgPowerW = Double(mw) / 1000.0 }
        }

        var policyPowerW: Double?
        if let p = readConsistentBlock(from: base, bufferSize: bufferSize, offset: baseOffsetPowerPolicyStatus + shift, size: sizePowerPolicyStatus) {
            let mw = readU32(p, at: 8)
            if mw > 0 && mw < 1_000_000 { policyPowerW = Double(mw) / 1000.0 }
        }

        let powerDrawW = instPowerW ?? avgPowerW ?? policyPowerW

        // PMA Memory Info (non-polled RUSD sequence counter >= 0xFF00000000000000)
        var pmaTotalMB: Int?
        var pmaUsedMB: Int?
        if let pma = readConsistentBlock(from: base, bufferSize: bufferSize, offset: offsetPmaMemoryInfo, size: sizePmaMemoryInfo) {
            let totalBytes = readU64(pma, at: 8)
            let freeBytes = readU64(pma, at: 16)
            if totalBytes > 0 {
                pmaTotalMB = Int(totalBytes / (1024 * 1024))
                if freeBytes <= totalBytes {
                    pmaUsedMB = Int((totalBytes - freeBytes) / (1024 * 1024))
                }
            }
        }

        // BAR1 fallback for total VRAM
        var bar1TotalMB: Int?
        if let bar1 = readConsistentBlock(from: base, bufferSize: bufferSize, offset: offsetBar1MemoryInfo, size: sizeBar1MemoryInfo) {
            let kb = readU32(bar1, at: 8)
            if kb > 0 { bar1TotalMB = Int(kb / 1024) }
        }

        let vramTotalMB: Int? = totalVRAMBytes.flatMap { $0 > 0 ? Int($0 / (1024 * 1024)) : nil }
            ?? bar1TotalMB
            ?? pmaTotalMB

        // Prefer NVAccel's inUseVidMemoryBytes when active (> 0); fall back to hardware PMA usage in headless/hybrid mode.
        let vramUsedMB: Int?
        if let used = inUseVidMemoryBytes, used > 0 {
            vramUsedMB = Int(used / (1024 * 1024))
        } else if let pmaUsed = pmaUsedMB {
            vramUsedMB = pmaUsed
        } else if let used = inUseVidMemoryBytes {
            vramUsedMB = Int(used / (1024 * 1024))
        } else {
            vramUsedMB = nil
        }

        return NVRMTelemetrySample(
            gpuName: gpuName,
            kextVersion: kextVersion,
            layout: layout,
            temperatureC: gpuTempC,
            memoryTemperatureC: memTempC,
            powerDrawW: powerDrawW,
            powerLimitW: enforcedLimitW,
            requestedPowerLimitW: requestedLimitW,
            coreClockMHz: coreMHz,
            memoryClockMHz: memMHz,
            pstate: pstate,
            gpuUtilizationPct: gpuUtil,
            memoryUtilizationPct: memUtil,
            vramUsedMB: vramUsedMB,
            vramTotalMB: vramTotalMB,
            pmaUsedMB: pmaUsedMB,
            pmaTotalMB: pmaTotalMB,
            tgpStatus: tgpStatus?.hasAnyValue == true ? tgpStatus : nil
        )
    }

    /// Convenience helper for parsing a `Data` buffer (useful in unit tests).
    public static func parse(
        data: Data,
        layout: NVRMTelemetryLayout,
        gpuName: String = "NVIDIA GPU",
        kextVersion: String? = nil,
        inUseVidMemoryBytes: UInt64? = nil,
        totalVRAMBytes: UInt64? = nil,
        tgpStatus: NVRMTGPStatus? = nil
    ) -> NVRMTelemetrySample {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else {
                return NVRMTelemetrySample(
                    gpuName: gpuName, kextVersion: kextVersion, layout: layout,
                    temperatureC: nil, memoryTemperatureC: nil,
                    powerDrawW: nil, powerLimitW: nil, requestedPowerLimitW: nil,
                    coreClockMHz: nil, memoryClockMHz: nil, pstate: nil,
                    gpuUtilizationPct: nil, memoryUtilizationPct: nil,
                    vramUsedMB: nil, vramTotalMB: nil, pmaUsedMB: nil, pmaTotalMB: nil,
                    tgpStatus: nil
                )
            }
            return parse(
                base: base,
                bufferSize: raw.count,
                layout: layout,
                gpuName: gpuName,
                kextVersion: kextVersion,
                inUseVidMemoryBytes: inUseVidMemoryBytes,
                totalVRAMBytes: totalVRAMBytes,
                tgpStatus: tgpStatus
            )
        }
    }
}

// MARK: - Private RM Escape Wire Structs (MIT open-gpu-kernel-modules ABI)

private let kNVAccelOpenTypeRM: UInt32 = 0x4E56_0000
private let kNVRMSelectorEscape: UInt32 = 1
private let kNVRMSelectorBindFd: UInt32 = 3

private let kNVEscRMFree: UInt32 = 0x29
private let kNVEscRMControl: UInt32 = 0x2A
private let kNVEscRMAlloc: UInt32 = 0x2B
private let kNVEscRMMapMemory: UInt32 = 0x4E
private let kNVEscRMUnmapMemory: UInt32 = 0x4F

private let kNV01RootClient: UInt32 = 0x0000_0041
private let kNV01Device0: UInt32 = 0x0000_0080
private let kNV20Subdevice0: UInt32 = 0x0000_2080
private let kRMUserSharedDataClass: UInt32 = 0x0000_00DE

private let kNV00DECtrlRequestDataPoll: UInt32 = 0x00DE_0001
private let kNV00DERusdPollMask: UInt64 = 0x1 | 0x2 | 0x4 | 0x8 | 0x10 // CLOCK | PERF | MEMORY | POWER | THERMAL
private let kNVOS33FlagsReadOnly: UInt32 = 0x0000_0001

private let kHandleDevice: UInt32 = 0x5442_0001
private let kHandleSubdevice: UInt32 = 0x5442_0002
private let kHandleRUSD: UInt32 = 0x5442_0003

private struct NVOS00Params {
    var hRoot: UInt32 = 0
    var hObjectParent: UInt32 = 0
    var hObjectOld: UInt32 = 0
    var status: UInt32 = 0
}

private struct NVOS21Params {
    var hRoot: UInt32 = 0
    var hObjectParent: UInt32 = 0
    var hObjectNew: UInt32 = 0
    var hClass: UInt32 = 0
    var pAllocParms: UInt64 = 0
    var paramsSize: UInt32 = 0
    var status: UInt32 = 0
}

private struct NVOS33Params {
    var hClient: UInt32 = 0
    var hDevice: UInt32 = 0
    var hMemory: UInt32 = 0
    var pad0: UInt32 = 0
    var offset: UInt64 = 0
    var length: UInt64 = 0
    var pLinearAddress: UInt64 = 0
    var status: UInt32 = 0
    var flags: UInt32 = 0
}

private struct NVOS33WithFdParams {
    var params = NVOS33Params()
    var fd: Int32 = -1
    var pad1: UInt32 = 0
}

private struct NVOS34Params {
    var hClient: UInt32 = 0
    var hDevice: UInt32 = 0
    var hMemory: UInt32 = 0
    var pad0: UInt32 = 0
    var pLinearAddress: UInt64 = 0
    var status: UInt32 = 0
    var flags: UInt32 = 0
}

private struct NVOS54Params {
    var hClient: UInt32 = 0
    var hObject: UInt32 = 0
    var cmd: UInt32 = 0
    var flags: UInt32 = 0
    var params: UInt64 = 0
    var paramsSize: UInt32 = 0
    var status: UInt32 = 0
}

private struct NV0080AllocParams {
    var deviceId: UInt32 = 0
    var hClientShare: UInt32 = 0
    var hTargetClient: UInt32 = 0
    var hTargetDevice: UInt32 = 0
    var flags: UInt32 = 0
    var pad0: UInt32 = 0
    var vaSpaceSize: UInt64 = 0
    var vaStartInternal: UInt64 = 0
    var vaLimitInternal: UInt64 = 0
    var vaMode: UInt32 = 0
    var pad1: UInt32 = 0
}

private struct NV2080AllocParams {
    var subDeviceId: UInt32 = 0
}

private struct NV00DEAllocParams {
    var polledDataMask: UInt64 = kNV00DERusdPollMask
}

/// Persistent, thread-safe user-space reader for NullMoth RTX GPU telemetry.
/// Keeps a single read-only RUSD mapping alive across polling ticks and cleans up on `close()` / `deinit`.
public final class NVRMTelemetryReader: @unchecked Sendable {
    public static let shared = NVRMTelemetryReader()

    private let lock = NSLock()
    private var conn: io_connect_t = IO_OBJECT_NULL
    private var nullFd: Int32 = -1
    private var hClient: UInt32 = 0
    private var rmLinearAddress: UInt64 = 0
    private var mappedAddress: mach_vm_address_t = 0
    private var mappedSize: mach_vm_size_t = 0
    private var layout: NVRMTelemetryLayout = .rm620
    private var lastFailedConnect = Date.distantPast
    private let reconnectCooldown: TimeInterval

    public init(reconnectCooldown: TimeInterval = 30) {
        self.reconnectCooldown = reconnectCooldown
    }

    deinit {
        close()
    }

    /// Reads one-shot telemetry (convenience for CLI tools such as `tbctl gpu` / `tbctl status`).
    public static func readOnce(waitForFirstPollMs: Int = 400) -> NVRMTelemetrySample? {
        let reader = NVRMTelemetryReader(reconnectCooldown: 0)
        defer { reader.close() }
        return reader.read(waitForFirstPollMs: waitForFirstPollMs)
    }

    /// Returns whether NullMoth `NVAccel` or `NVRM` is currently registered in IORegistry.
    public static func isDriverPresent() -> Bool {
        for name in ["NVAccel", "NVRM"] {
            let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(name))
            if svc != IO_OBJECT_NULL {
                IOObjectRelease(svc)
                return true
            }
        }
        return false
    }

    /// Reads a live GPU telemetry sample, or `nil` when NullMoth is unavailable or not yet running.
    public func read(waitForFirstPollMs: Int = 0) -> NVRMTelemetrySample? {
        lock.lock()
        defer { lock.unlock() }

        let justConnected: Bool
        if mappedAddress == 0 {
            if Date().timeIntervalSince(lastFailedConnect) < reconnectCooldown {
                return nil
            }
            guard openLocked() else {
                lastFailedConnect = Date()
                return nil
            }
            justConnected = true
        } else {
            justConnected = false
        }

        let meta = Self.readRegistryMetadata()
        let tgp = Self.readTGPStatus()
        guard let ptr = UnsafeRawPointer(bitPattern: UInt(mappedAddress)) else { return nil }
        let bufLen = Int(mappedSize)

        var sample = NVRMSharedDataParser.parse(
            base: ptr,
            bufferSize: bufLen,
            layout: layout,
            gpuName: meta.gpuName,
            kextVersion: meta.kextVersion,
            inUseVidMemoryBytes: meta.inUseVidMemoryBytes,
            totalVRAMBytes: meta.totalVRAMBytes,
            tgpStatus: tgp
        )

        // Immediately after RM_USER_SHARED_DATA allocation, GSP populates the first poll tick
        // asynchronously (~100-300 ms). Allow one-shot CLI callers to wait briefly.
        if justConnected && waitForFirstPollMs > 0 && !sample.hasLiveRusdData {
            let stepMs = 50
            var elapsed = 0
            while elapsed < waitForFirstPollMs && !sample.hasLiveRusdData {
                usleep(useconds_t(stepMs * 1000))
                elapsed += stepMs
                sample = NVRMSharedDataParser.parse(
                    base: ptr,
                    bufferSize: bufLen,
                    layout: layout,
                    gpuName: meta.gpuName,
                    kextVersion: meta.kextVersion,
                    inUseVidMemoryBytes: meta.inUseVidMemoryBytes,
                    totalVRAMBytes: meta.totalVRAMBytes,
                    tgpStatus: tgp
                )
            }
        }

        return sample
    }

    /// Cleanly unmaps RUSD memory, frees the RM client handle, closes `/dev/null` and the IOKit connection.
    public func close() {
        lock.lock()
        defer { lock.unlock() }
        closeLocked()
    }

    // MARK: - Private IOKit Lifecycle

    private func openLocked() -> Bool {
        guard Self.isDriverPresent() else { return false }

        var opened: io_connect_t = IO_OBJECT_NULL
        let accelSvc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVAccel"))
        if accelSvc != IO_OBJECT_NULL {
            let kr = IOServiceOpen(accelSvc, mach_task_self_, kNVAccelOpenTypeRM, &opened)
            IOObjectRelease(accelSvc)
            if kr != KERN_SUCCESS { opened = IO_OBJECT_NULL }
        }
        if opened == IO_OBJECT_NULL {
            let nvrmSvc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVRM"))
            if nvrmSvc != IO_OBJECT_NULL {
                let kr = IOServiceOpen(nvrmSvc, mach_task_self_, 0, &opened)
                IOObjectRelease(nvrmSvc)
                if kr != KERN_SUCCESS { opened = IO_OBJECT_NULL }
            }
        }
        guard opened != IO_OBJECT_NULL else { return false }
        conn = opened

        let fd = Darwin.open("/dev/null", O_RDONLY)
        guard fd >= 0 else { closeLocked(); return false }
        nullFd = fd

        var fdScalar = UInt64(fd)
        let bindKr = IOConnectCallScalarMethod(conn, kNVRMSelectorBindFd, &fdScalar, 1, nil, nil)
        guard bindKr == KERN_SUCCESS else { closeLocked(); return false }

        // 1. Allocate root RM client (NV01_ROOT_CLIENT)
        var pRoot = NVOS21Params(hClass: kNV01RootClient)
        guard escapeLocked(kNVEscRMAlloc, &pRoot), pRoot.status == 0, pRoot.hObjectNew != 0 else {
            closeLocked(); return false
        }
        hClient = pRoot.hObjectNew

        // 2. Allocate device (NV01_DEVICE_0)
        var devParms = NV0080AllocParams()
        let devOK: Bool = withUnsafeMutablePointer(to: &devParms) { ptr in
            var pDev = NVOS21Params(
                hRoot: hClient,
                hObjectParent: hClient,
                hObjectNew: kHandleDevice,
                hClass: kNV01Device0,
                pAllocParms: UInt64(UInt(bitPattern: ptr)),
                paramsSize: UInt32(MemoryLayout<NV0080AllocParams>.size)
            )
            return escapeLocked(kNVEscRMAlloc, &pDev) && pDev.status == 0
        }
        guard devOK else { closeLocked(); return false }

        // 3. Allocate subdevice (NV20_SUBDEVICE_0)
        var subParms = NV2080AllocParams()
        let subOK: Bool = withUnsafeMutablePointer(to: &subParms) { ptr in
            var pSub = NVOS21Params(
                hRoot: hClient,
                hObjectParent: kHandleDevice,
                hObjectNew: kHandleSubdevice,
                hClass: kNV20Subdevice0,
                pAllocParms: UInt64(UInt(bitPattern: ptr)),
                paramsSize: UInt32(MemoryLayout<NV2080AllocParams>.size)
            )
            return escapeLocked(kNVEscRMAlloc, &pSub) && pSub.status == 0
        }
        guard subOK else { closeLocked(); return false }

        // 4. Allocate RM_USER_SHARED_DATA (0x00DE) with telemetry polling mask
        var rusdParms = NV00DEAllocParams(polledDataMask: kNV00DERusdPollMask)
        let rusdOK: Bool = withUnsafeMutablePointer(to: &rusdParms) { ptr in
            var pRusd = NVOS21Params(
                hRoot: hClient,
                hObjectParent: kHandleSubdevice,
                hObjectNew: kHandleRUSD,
                hClass: kRMUserSharedDataClass,
                pAllocParms: UInt64(UInt(bitPattern: ptr)),
                paramsSize: UInt32(MemoryLayout<NV00DEAllocParams>.size)
            )
            return escapeLocked(kNVEscRMAlloc, &pRusd) && pRusd.status == 0
        }
        guard rusdOK else { closeLocked(); return false }

        // 5. Request polling via NV00DE_CTRL_CMD_REQUEST_DATA_POLL (best-effort)
        var ctrlParms = NV00DEAllocParams(polledDataMask: kNV00DERusdPollMask)
        withUnsafeMutablePointer(to: &ctrlParms) { ptr in
            var pCtrl = NVOS54Params(
                hClient: hClient,
                hObject: kHandleRUSD,
                cmd: kNV00DECtrlRequestDataPoll,
                params: UInt64(UInt(bitPattern: ptr)),
                paramsSize: UInt32(MemoryLayout<NV00DEAllocParams>.size)
            )
            _ = escapeLocked(kNVEscRMControl, &pCtrl)
        }

        // 6. Map RUSD read-only: try RM620 (3184 B) first, fall back to RM610 (3152 B)
        var chosenLayout: NVRMTelemetryLayout?
        var mapLin: UInt64 = 0
        for candidate in [NVRMTelemetryLayout.rm620, NVRMTelemetryLayout.rm610] {
            var pMap = NVOS33WithFdParams(
                params: NVOS33Params(
                    hClient: hClient,
                    hDevice: kHandleSubdevice,
                    hMemory: kHandleRUSD,
                    offset: 0,
                    length: UInt64(candidate.byteSize),
                    pLinearAddress: 0,
                    status: 0,
                    flags: kNVOS33FlagsReadOnly
                ),
                fd: nullFd
            )
            if escapeLocked(kNVEscRMMapMemory, &pMap), pMap.params.status == 0 {
                chosenLayout = candidate
                mapLin = pMap.params.pLinearAddress
                break
            }
        }
        guard let detectedLayout = chosenLayout else { closeLocked(); return false }
        layout = detectedLayout
        rmLinearAddress = mapLin

        var addr: mach_vm_address_t = 0
        var size: mach_vm_size_t = 0
        let mapKr = IOConnectMapMemory64(conn, 0, mach_task_self_, &addr, &size, IOOptionBits(kIOMapAnywhere))
        guard mapKr == KERN_SUCCESS, addr != 0, Int(size) >= detectedLayout.byteSize else {
            closeLocked()
            return false
        }
        mappedAddress = addr
        mappedSize = size
        return true
    }

    private func closeLocked() {
        if conn != IO_OBJECT_NULL {
            if mappedAddress != 0 {
                IOConnectUnmapMemory64(conn, 0, mach_task_self_, mappedAddress)
                mappedAddress = 0
                mappedSize = 0
            }
            if hClient != 0 && rmLinearAddress != 0 {
                var pUnmap = NVOS34Params(
                    hClient: hClient,
                    hDevice: kHandleSubdevice,
                    hMemory: kHandleRUSD,
                    pLinearAddress: rmLinearAddress
                )
                _ = escapeLocked(kNVEscRMUnmapMemory, &pUnmap)
                rmLinearAddress = 0
            }
            if hClient != 0 {
                var pFree = NVOS00Params(hRoot: hClient, hObjectParent: hClient, hObjectOld: hClient)
                _ = escapeLocked(kNVEscRMFree, &pFree)
                hClient = 0
            }
            IOServiceClose(conn)
            conn = IO_OBJECT_NULL
        }
        if nullFd >= 0 {
            Darwin.close(nullFd)
            nullFd = -1
        }
    }

    private func escapeLocked<T>(_ cmd: UInt32, _ params: inout T) -> Bool {
        guard conn != IO_OBJECT_NULL else { return false }
        var scalar = UInt64(cmd)
        let size = MemoryLayout<T>.size
        var outSize = size
        return withUnsafeMutableBytes(of: &params) { raw in
            guard let ptr = raw.baseAddress else { return false }
            let kr = IOConnectCallMethod(
                conn,
                kNVRMSelectorEscape,
                &scalar, 1,
                ptr, size,
                nil, nil,
                ptr, &outSize
            )
            return kr == KERN_SUCCESS
        }
    }

    // MARK: - IORegistry & Sysctl Metadata

    private struct RegistryMetadata {
        var gpuName: String = "NVIDIA GPU"
        var kextVersion: String?
        var inUseVidMemoryBytes: UInt64?
        var totalVRAMBytes: UInt64?
    }

    private static func readRegistryMetadata() -> RegistryMetadata {
        var meta = RegistryMetadata()

        // 1. NVAccel: inUseVidMemoryBytes from PerformanceStatisticsAccum
        let accel = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVAccel"))
        if accel != IO_OBJECT_NULL {
            defer { IOObjectRelease(accel) }
            let props = Registry.properties(accel)
            if let accum = props["PerformanceStatisticsAccum"] as? [String: Any],
               let used = accum["inUseVidMemoryBytes"] as? NSNumber {
                meta.inUseVidMemoryBytes = used.uint64Value
            }
        }

        // 2. NVRM + parent IOPCIDevice: kext version, GPU model, VRAM,totalsize, nvrm-bar1-mb
        let nvrm = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVRM"))
        if nvrm != IO_OBJECT_NULL {
            defer { IOObjectRelease(nvrm) }
            let nvrmProps = Registry.properties(nvrm)
            meta.kextVersion = nvrmProps["nvrm-kext-version"] as? String

            var parent: io_registry_entry_t = IO_OBJECT_NULL
            if IORegistryEntryGetParentEntry(nvrm, kIOServicePlane, &parent) == KERN_SUCCESS, parent != IO_OBJECT_NULL {
                defer { IOObjectRelease(parent) }
                let pciProps = Registry.properties(parent)
                if let modelData = pciProps["model"] as? Data {
                    let text = String(decoding: modelData, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
                    if !text.isEmpty { meta.gpuName = text }
                } else if let modelStr = pciProps["model"] as? String, !modelStr.isEmpty {
                    meta.gpuName = modelStr
                }
                if let total = pciProps["VRAM,totalsize"] as? NSNumber, total.uint64Value > 0 {
                    meta.totalVRAMBytes = total.uint64Value
                } else if let bar1MB = pciProps["nvrm-bar1-mb"] as? NSNumber, bar1MB.uint64Value > 0 {
                    meta.totalVRAMBytes = bar1MB.uint64Value * 1024 * 1024
                }
            }
        }

        return meta
    }

    private static func readSysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }

    public static func readTGPStatus() -> NVRMTGPStatus? {
        let s = NVRMTGPStatus(
            enabled: readSysctlInt("debug.nvrm_tgp_enable"),
            state: readSysctlInt("debug.nvrm_tgp_state"),
            onAC: readSysctlInt("debug.nvrm_tgp_ac"),
            lastStatus: readSysctlInt("debug.nvrm_tgp_last_status"),
            applies: readSysctlInt("debug.nvrm_tgp_applies")
        )
        return s.hasAnyValue ? s : nil
    }
}
