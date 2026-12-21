import Foundation

/// Drivers page checks for the ThinkBook 16p G6 ADR (AMD). Read-only: the G4 speaker and
/// microphone installers don't apply to it, so this only reports what is loaded.
/// Hardware facts from Yangcheng811's G6 ADR port (codec 17AA:3E22, EC fields CPUT/GPUT/FANS/FA2S,
/// keyboard at \_SB.PCI0.LPC0.KBC0).
public struct G6Status: Sendable {
    public var codecSubsystem: UInt32?
    public var kexts: [String: String] = [:]
    public var ecSource: String?           // ThinkBookVPC's ECSource: "acpi", "mmio" or "none"

    public static let codec: UInt32 = 0x17AA_3E22
    static let ids = ["as.vit9696.Lilu", "as.vit9696.AppleALC", "cn.laobamac.SimpleHDA",
                      "com.nullmoth.NMXAudio", "local.thinkbook.ThinkBookVPC",
                      "as.acidanthera.voodoo.driver.PS2Keyboard"]

    public static func read() -> G6Status {
        var s = G6Status()
        s.codecSubsystem = Registry.le32(Registry.search("IOHDACodecFunctionSubsystemID"))
        s.kexts = loadedKextVersions(ids)
        s.ecSource = Registry.properties(ofClass: "local_thinkbook_VPC")?["ECSource"] as? String
        return s
    }

    public var audioWorking: Bool {
        codecSubsystem == Self.codec && kexts["as.vit9696.AppleALC"] != nil
    }

    public var sensorsWorking: Bool { ecSource == "acpi" || ecSource == "mmio" }

    public var audioChecks: [DriverCheck] {
        var c: [DriverCheck] = []
        switch codecSubsystem {
        case Self.codec?:
            c.append(.init(L("Audio codec %@", "17AA:3E22"), L("ThinkBook 16p G6 ADR"), .ok))
        case let v?:
            c.append(.init(L("Audio codec %@", String(format: "%04X:%04X", v >> 16, v & 0xFFFF)),
                           L("Not the G6 ADR codec"), .warning))
        case nil:
            c.append(.init(L("Audio codec ID unknown"), L("No HDA driver loaded yet"), .warning))
        }
        // Built-in speakers and headphone jack: AppleALC + SimpleHDA on the AMD HDA controller.
        c.append(kexts["as.vit9696.AppleALC"].map { .init("AppleALC", L("Version %@", $0), .ok) }
                 ?? .init("AppleALC", L("Not loaded"), .missing))
        c.append(kexts["cn.laobamac.SimpleHDA"].map { .init("SimpleHDA", L("Version %@", $0), .ok) }
                 ?? .init("SimpleHDA", L("Not loaded"), .missing))
        // NVIDIA HDMI/DisplayPort audio, separate from the built-in speakers. Optional.
        if let v = kexts["com.nullmoth.NMXAudio"] {
            c.append(.init(L("NMXAudio (HDMI/DP audio)"), L("Version %@", v), .ok))
        }
        return c
    }

    public var platformChecks: [DriverCheck] {
        var c: [DriverCheck] = []
        if let v = kexts["local.thinkbook.ThinkBookVPC"] {
            c.append(.init("ThinkBookVPC", L("Version %@", v), .ok))
        } else {
            c.append(.init("ThinkBookVPC", L("Not loaded"), .missing))
        }
        switch ecSource {
        case "acpi"?: c.append(.init(L("Temperatures and fans"), L("Read through ACPI (CPUT, GPUT, FANS, FA2S)"), .ok))
        case "mmio"?: c.append(.init(L("Temperatures and fans"), L("Read from EC memory"), .ok))
        case "none"?: c.append(.init(L("Temperatures and fans"), L("No sensor fields found"), .missing))
        default: c.append(.init(L("Temperatures and fans"), L("Needs ThinkBookVPC 1.4.0 or newer"), .warning))
        }
        c.append(.init(L("F4 mic mute"), L("Needs SSDT-KBC0-MicMute.aml in your EFI"), .info))
        return c
    }
}
