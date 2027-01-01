import Foundation
import IOKit

/// Raw access to ThinkBookVPC.kext. Values must match kext/ThinkBookVPC.hpp.
public enum VPCMethod: UInt32, CaseIterable, Sendable {
    case GBMD = 0, SBMC = 1, HALS = 2, SALS = 3, DYTC = 4, KBLC = 5, WMSK = 6

    public var name: String { String(describing: self) }
}

public enum VPCError: Error, CustomStringConvertible {
    case driverNotLoaded
    case openFailed(kern_return_t)
    case callFailed(VPCMethod, UInt32, kern_return_t)
    case unsupported(String)
    case ecReadFailed(kern_return_t)
    case fanControlFailed(String, kern_return_t)
    case powerLimitFailed(String, kern_return_t)

    public var description: String {
        switch self {
        case .driverNotLoaded:
            return L("ThinkBookVPC.kext is not loaded (or the VPC2004 ACPI device is not exposed).")
        case .openFailed(let kr):
            return L("Could not open the driver (%@). Your macOS account must be an administrator.", hex(kr))
        case .callFailed(let m, let arg, let kr):
            if kr == IOErr.unsupported { return L("%@ is not implemented by this firmware.", m.name) }
            if kr == IOErr.badArgument { return L("%@(%@) was refused by the driver whitelist.", m.name, hex(arg)) }
            return L("%@(%@) failed (%@).", m.name, hex(arg), hex(kr))
        case .ecReadFailed(let kr):
            return L("Could not read the EC (%@). ThinkBookVPC 1.2.0 or newer is needed.", hex(kr))
        case .unsupported(let what):
            return L("%@ is not supported on this machine.", what)
        case .fanControlFailed(let op, let kr):
            if kr == IOErr.unsupported { return L("%@ is not supported (requires ThinkBookVPC 1.6.0+ and compatible firmware).", op) }
            if kr == IOErr.notPermitted { return L("%@ refused: kernel overheat protection is active (fans returned to EC auto).", op) }
            return L("%@ failed (%@).", op, hex(kr))
        case .powerLimitFailed(let op, let kr):
            if kr == IOErr.unsupported { return L("%@ is not supported (requires ThinkBookVPC 1.7.0+ and compatible firmware).", op) }
            if kr == IOErr.notReady { return L("%@ blocked: ALIB(0x0C) is intercepted by an older SSDT-ALIBFix. Update your EFI to SSDT-ALIBFix Rev 3+.", op) }
            return L("%@ failed (%@).", op, hex(kr))
        }
    }
}

/// IOReturn values are function-like C macros that Swift does not import.
enum IOErr {
    static let badArgument  = kern_return_t(bitPattern: 0xE000_02C2)
    static let unsupported  = kern_return_t(bitPattern: 0xE000_02C7)
    static let notReady     = kern_return_t(bitPattern: 0xE000_02D8)
    static let notPermitted = kern_return_t(bitPattern: 0xE000_02E2)
}

func hex<T: BinaryInteger>(_ v: T) -> String { "0x" + String(UInt32(truncatingIfNeeded: v), radix: 16, uppercase: true) }

public final class VPCConnection {
    private var connect: io_connect_t = 0

    public init() throws {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("local_thinkbook_VPC"))
        guard service != 0 else { throw VPCError.driverNotLoaded }
        defer { IOObjectRelease(service) }
        let kr = IOServiceOpen(service, mach_task_self_, 0, &connect)
        guard kr == KERN_SUCCESS else { throw VPCError.openFailed(kr) }
    }

    deinit {
        if connect != 0 { IOServiceClose(connect) }
    }

    @discardableResult
    public func call(_ method: VPCMethod, _ arg: UInt32 = 0) throws -> UInt32 {
        var input: [UInt64] = [UInt64(method.rawValue), UInt64(arg)]
        var output: UInt64 = 0
        var count: UInt32 = 1
        let kr = IOConnectCallScalarMethod(connect, 0, &input, 2, &output, &count)
        guard kr == KERN_SUCCESS else { throw VPCError.callFailed(method, arg, kr) }
        return UInt32(truncatingIfNeeded: output)
    }

    /// A copy of the EC's 256-byte RAM (kext 1.2.0+). Read-only; the kext refuses if the
    /// layout doesn't match this laptop.
    public func readEC() throws -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: 256)
        var size = buf.count
        let kr = buf.withUnsafeMutableBytes {
            IOConnectCallStructMethod(connect, 2, nil, 0, $0.baseAddress, &size)
        }
        guard kr == KERN_SUCCESS else { throw VPCError.ecReadFailed(kr) }
        return Array(buf.prefix(size))
    }

    public func has(_ method: VPCMethod) -> Bool {
        var input: [UInt64] = [UInt64(method.rawValue)]
        var output: UInt64 = 0
        var count: UInt32 = 1
        let kr = IOConnectCallScalarMethod(connect, 1, &input, 1, &output, &count)
        return kr == KERN_SUCCESS && output == 1
    }

    // MARK: - WMI "Other Mode" fan control (ThinkBookVPC.kext 1.6.0+)

    /// Reads capabilities, WQAB safe RPM ranges, live speeds, active lease, and overheat flag.
    public func readFanStatus() throws -> FanControlStatus {
        var buf = [UInt8](repeating: 0, count: FanControlStatus.binarySize)
        var size = buf.count
        let kr = buf.withUnsafeMutableBytes {
            IOConnectCallStructMethod(connect, 3, nil, 0, $0.baseAddress, &size)
        }
        guard kr == KERN_SUCCESS else { throw VPCError.fanControlFailed("Fan status", kr) }
        guard let status = FanControlStatus(rawBytes: Array(buf.prefix(size))) else {
            throw VPCError.fanControlFailed("Fan status decode", IOErr.badArgument)
        }
        return status
    }

    /// Sets manual Fan 1 / Fan 2 targets with a kernel watchdog lease (clamped to 2..15 s).
    /// Passing `0` returns that fan to EC automatic control.
    @discardableResult
    public func setFanTargets(
        fan1RPM: Int,
        fan2RPM: Int,
        ttlSeconds: Int,
        bindToClient: Bool = true
    ) throws -> (fan1RPM: Int, fan2RPM: Int) {
        let flags: UInt64 = bindToClient ? UInt64(FanControlStatus.setFlagBindToClient) : 0
        var input: [UInt64] = [
            UInt64(max(0, fan1RPM)),
            UInt64(max(0, fan2RPM)),
            UInt64(max(0, ttlSeconds)),
            flags,
        ]
        var output: [UInt64] = [0, 0]
        var count: UInt32 = 2
        let kr = IOConnectCallScalarMethod(connect, 4, &input, 4, &output, &count)
        guard kr == KERN_SUCCESS else { throw VPCError.fanControlFailed("Set fan targets", kr) }
        return (Int(output[0]), Int(output[1]))
    }

    /// Toggles firmware FullSpeed mode (`0x04020000`). If `ttlSeconds > 0`, FullSpeed is held under
    /// the kernel lease watchdog and auto-clears on expiry or disconnect.
    @discardableResult
    public func setFanFullSpeed(_ on: Bool, ttlSeconds: Int = 0, bindToClient: Bool = false) throws -> Bool {
        let flags: UInt64 = bindToClient ? UInt64(FanControlStatus.setFlagBindToClient) : 0
        var input: [UInt64] = [on ? 1 : 0, UInt64(max(0, ttlSeconds)), flags]
        var output: UInt64 = 0
        var count: UInt32 = 1
        let kr = IOConnectCallScalarMethod(connect, 5, &input, 3, &output, &count)
        guard kr == KERN_SUCCESS else { throw VPCError.fanControlFailed("FullSpeed", kr) }
        return output != 0
    }

    /// Immediately writes 0 to Fan 1 & Fan 2, turns off FullSpeed, and returns cooling to the EC.
    public func releaseFanControl() throws {
        var count: UInt32 = 0
        let kr = IOConnectCallScalarMethod(connect, 6, nil, 0, nil, &count)
        guard kr == KERN_SUCCESS else { throw VPCError.fanControlFailed("Release fan control", kr) }
    }

    // MARK: - Official BIOS ALIB(0x0C) DPTCi & WMAE CPU power/temp limits (ThinkBookVPC.kext 1.7.0+)

    public func readPowerLimitStatus() throws -> PowerLimitStatus {
        var buf = [UInt8](repeating: 0, count: PowerLimitStatus.binarySize)
        var size = buf.count
        let kr = buf.withUnsafeMutableBytes {
            IOConnectCallStructMethod(connect, 7, nil, 0, $0.baseAddress, &size)
        }
        guard kr == KERN_SUCCESS else { throw VPCError.powerLimitFailed("CPU power-limit status", kr) }
        guard let status = PowerLimitStatus(rawBytes: Array(buf.prefix(size))) else {
            throw VPCError.powerLimitFailed("CPU power-limit decode", IOErr.badArgument)
        }
        return status
    }

    @discardableResult
    public func setPowerLimits(_ limits: PowerLimitValues) throws -> PowerLimitValues {
        let s = limits.sanitized()
        var input: [UInt64] = [UInt64(s.tempC), UInt64(s.splW), UInt64(s.spptW), UInt64(s.fpptW)]
        var output: [UInt64] = [0, 0, 0, 0]
        var count: UInt32 = 4
        let kr = IOConnectCallScalarMethod(connect, 8, &input, 4, &output, &count)
        guard kr == KERN_SUCCESS else { throw VPCError.powerLimitFailed("Set CPU power limits", kr) }
        return PowerLimitValues(
            tempC: Int(output[0]),
            splW: Int(output[1]),
            spptW: Int(output[2]),
            fpptW: Int(output[3])
        )
    }

    public func resetPowerLimits(to target: PowerLimitResetTarget = .intelligentCooling) throws {
        var input: [UInt64] = [UInt64(target.rawValue)]
        var count: UInt32 = 0
        let kr = IOConnectCallScalarMethod(connect, 9, &input, 1, nil, &count)
        guard kr == KERN_SUCCESS else { throw VPCError.powerLimitFailed("Reset CPU power limits", kr) }
    }
}
