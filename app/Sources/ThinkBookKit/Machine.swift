import Foundation
import IOKit

/// Which ThinkBook this is. Decided once, from hardware facts that can't be confused with each
/// other, and used everywhere model-specific behaviour differs (Drivers page, mic-mute SSDT,
/// speaker tuning note). OpenCore usually hides the real product number (oem-product needs
/// ExposeSensitiveData), so it isn't relied on.
///
///   G4 IRH (21J8): Intel CPU, HDA codec 17AA:38AB, audio controller subsystem 17AA:384D,
///                  EC at \_SB.PC00.LPCB.EC0
///   G6 ADR (21U0): AMD CPU, HDA codec 17AA:3E22, AMD audio controller 1022:15E3,
///                  EC at \_SB.PCI0.LPC0.EC0
public enum ThinkBookModel: String, Sendable {
    case g4IRH, g6ADR, other

    public static let current: ThinkBookModel = detect(MachineFacts.read())

    public var title: String {
        switch self {
        case .g4IRH: return "ThinkBook 16p G4 IRH"
        case .g6ADR: return "ThinkBook 16p G6 ADR"
        case .other: return L("Other Lenovo laptop")
        }
    }

    /// The mic-mute SSDT for this model's keyboard path (nil if there isn't one).
    public var micMuteSSDT: String? {
        switch self {
        case .g4IRH: return "SSDT-PS2K-MicMute.aml"
        case .g6ADR: return "SSDT-KBC0-MicMute.aml"
        case .other: return nil
        }
    }

    static let g4Codec: UInt32 = 0x17AA_38AB
    static let g6Codec: UInt32 = 0x17AA_3E22
    static let g4HDEFSubsystem: UInt32 = 0x384D_17AA   // subsystem-id 384D, vendor 17AA
    static let amdHDEFDevice: UInt32 = 0x15E3

    public static func detect(_ f: MachineFacts) -> ThinkBookModel {
        // The codec ID is unique per model, when an HDA driver has published it.
        // A different codec means a different laptop.
        if let codec = f.codecSubsystem {
            return codec == g4Codec ? .g4IRH : codec == g6Codec ? .g6ADR : .other
        }
        // No codec ID yet (no HDA driver loaded): CPU vendor and the EC's ACPI path must agree.
        let ec = f.ecACPIPath ?? ""
        if f.cpuVendor == "GenuineIntel", ec.contains("/PC00"), ec.contains("/LPCB"),
           f.hdefSubsystem == nil || f.hdefSubsystem == g4HDEFSubsystem { return .g4IRH }
        if f.cpuVendor == "AuthenticAMD", ec.contains("/PCI0"), ec.contains("/LPC0"),
           f.hdefDevice == nil || f.hdefDevice == amdHDEFDevice { return .g6ADR }
        return .other
    }
}

/// The raw facts the model check uses (kept separate so the rules can be tested).
public struct MachineFacts: Sendable, Equatable {
    public var cpuVendor: String?
    public var codecSubsystem: UInt32?
    public var hdefDevice: UInt32?        // PCI device id of the HDA controller
    public var hdefSubsystem: UInt32?     // (subsystem-id << 16) | subsystem-vendor-id
    public var ecACPIPath: String?

    public init(cpuVendor: String? = nil, codecSubsystem: UInt32? = nil, hdefDevice: UInt32? = nil,
                hdefSubsystem: UInt32? = nil, ecACPIPath: String? = nil) {
        self.cpuVendor = cpuVendor; self.codecSubsystem = codecSubsystem; self.hdefDevice = hdefDevice
        self.hdefSubsystem = hdefSubsystem; self.ecACPIPath = ecACPIPath
    }

    public static func read() -> MachineFacts {
        var f = MachineFacts()
        f.cpuVendor = sysctlString("machdep.cpu.vendor")
        f.codecSubsystem = Registry.le32(Registry.search("IOHDACodecFunctionSubsystemID"))
        if let h = Registry.pciDevice(named: "HDEF") ?? Registry.pciDevice(named: "HDAU") {
            f.hdefDevice = Registry.le32(h["device-id"]).map { $0 & 0xFFFF }
            if let sub = Registry.le32(h["subsystem-id"]), let ven = Registry.le32(h["subsystem-vendor-id"]) {
                f.hdefSubsystem = ((sub & 0xFFFF) << 16) | (ven & 0xFFFF)
            }
        }
        f.ecACPIPath = ecPath()
        return f
    }

    /// IOACPIPlane path of the EC0 device, e.g. "IOACPIPlane:/_SB/PC00@0/LPCB@1f0000/EC0@0".
    static func ecPath() -> String? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceNameMatching("EC0"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        while case let e = IOIteratorNext(it), e != 0 {
            defer { IOObjectRelease(e) }
            var buf = [CChar](repeating: 0, count: 512)
            if IORegistryEntryGetPath(e, "IOACPIPlane", &buf) == KERN_SUCCESS {
                return String(cString: buf)
            }
        }
        return nil
    }
}
