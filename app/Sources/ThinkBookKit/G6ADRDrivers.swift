import Foundation
import IOKit

// Read-only hardware & kext telemetry tailored for Lenovo ThinkBook 16p 2025 (G6 ADR / 21U0).
// Automatically activates only on G6 ADR systems; Intel G4 IRH (17AA:38AB) keeps its original view.

extension Registry {
    static func rootProperties() -> [String: Any] {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != 0 else { return [:] }
        defer { IOObjectRelease(root) }
        return properties(root)
    }

    static func serviceExists(ofClass cls: String) -> Bool {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(cls))
        guard s != 0 else { return false }
        IOObjectRelease(s)
        return true
    }

    static func int(_ v: Any?) -> Int? {
        (v as? NSNumber)?.intValue
    }
}

public struct G6ADRDriversStatus: Sendable {
    public var isG6ADR = false

    // System summary
    public var osVersion = ""
    public var opencoreVersion: String?
    public var bootArgs = ""

    // Raw detected state
    public var kexts: [String: String] = [:]
    public var codecSubsystem: UInt32?
    public var hdefDevice: UInt32?
    public var alcLayout: UInt32?

    // Live IORegistry telemetry
    public var wtlChipName: String?
    public var wtlAbiBuild: String?
    public var wtlChannelWidth: String?
    public var awdlActive = false
    public var awdlChannels: String?
    public var awdlBandwidth: String?
    public var wtlStall: String?

    public var btleSetAddresses: Int?
    public var btleEnableAddresses: Int?
    public var btleIrkMarkers: Int?
    public var btleIrkRewritten: Int?
    public var btleEventPipes: Int?

    public var simpleHDAState: String?
    public var simpleHDAEngines: Int?

    public var ecSource: String?
    public var ecCpuField: String?
    public var ecGpuField: String?
    public var ecFan1Field: String?
    public var ecFan2Field: String?
    public var nvdecFix = NullMothNVDECFixStatus(state: .notInstalled, configPath: NullMothConfig.defaultConfigURL.path)

    // Project URLs
    public static let efiRepoURL = URL(string: "https://github.com/Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh/releases")!
    public static let toolboxRepoURL = URL(string: "https://github.com/Yangcheng811/thinkbook-toolbox/releases")!
    public static let wtlRepoURL = URL(string: "https://github.com/Yangcheng811/WTLWireless")!
    public static let btleRepoURL = URL(string: "https://github.com/Yangcheng811/ForbiddenItlwm")!

    public static let g6CodecSubsystem: UInt32 = 0x17AA_3E22
    public static let g4CodecSubsystem: UInt32 = 0x17AA_38AB
    public static let amdHdefDeviceID: UInt32 = 0x15E3

    static let trackedKexts = [
        // Graphics
        "com.nullmoth.NVRM",
        "com.nullmoth.NVAccel",
        "com.nullmoth.NVRMFB",
        "com.nullmoth.NVRMAGDC",
        "com.hkvm.RembrandtGfx",
        // Wi-Fi 7 / Bluetooth / AirDrop
        "org.watchthelight.WTLWireless",
        "org.watchthelight.WTLWireless.Native",
        "org.watchthelight.WTLWireless.Bt",
        "as.acidanthera.BlueToolFixup",
        "org.watchthelight.LegionBtFix",
        "com.retropineaple.BTLEAdvFixup",
        // Audio
        "as.vit9696.Lilu",
        "as.vit9696.AppleALC",
        "cn.laobamac.SimpleHDA",
        "com.nullmoth.NMXAudio",
        // Platform, EC & Input
        "local.thinkbook.ThinkBookVPC",
        "org.ChefKiss.ForgedInvariant",
        "as.vit9696.VirtualSMC",
        "ru.usrsse2.SMCBatteryManager",
        "com.alexandred.VoodooI2C",
        "com.alexandred.VoodooI2CHID",
        "as.acidanthera.voodoo.driver.PS2Controller",
        "com.dhinakg.USBToolBox.kext",
        "org.acidanthera.NVMeFix",
        "as.vit9696.RestrictEvents",
        "as.acidanthera.BrightnessKeys",
        "com.dhinakg.AMFIPass",
    ]

    public static func read() -> G6ADRDriversStatus {
        var s = G6ADRDriversStatus()
        let info = MachineInfo.read()
        s.osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        s.opencoreVersion = info.firmware
        if let rawArgs = Registry.nvram("7C436110-AB2A-4BBB-A880-FE41995C9F82:boot-args") {
            s.bootArgs = String(decoding: rawArgs, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        }

        s.kexts = loadedKextVersions(trackedKexts)
        s.codecSubsystem = Registry.le32(Registry.search("IOHDACodecFunctionSubsystemID"))
        if let hdef = Registry.pciDevice(named: "HDEF") {
            s.hdefDevice = Registry.le32(hdef["device-id"])
            s.alcLayout = Registry.le32(hdef["alc-layout-id"])
        }

        // ThinkBookVPC EC telemetry
        if let vpc = Registry.properties(ofClass: "local_thinkbook_VPC") {
            s.ecSource = vpc["ECSource"] as? String
            s.ecCpuField = vpc["ECCpuField"] as? String
            s.ecGpuField = vpc["ECGpuField"] as? String
            s.ecFan1Field = vpc["ECFan1Field"] as? String
            s.ecFan2Field = vpc["ECFan2Field"] as? String
        }

        // WTLWireless / AWDL telemetry
        if let wtl = Registry.properties(ofClass: "WTLWireless") {
            s.wtlChipName = wtl["MtkChipName"] as? String
            s.wtlAbiBuild = wtl["MtkNativeAbiBuild"] as? String
            s.wtlStall = wtl["MtkStall"] as? String
            if let ap = wtl["MtkW8Ap"] as? String {
                s.wtlChannelWidth = extractToken(after: "bw ", in: ap)
            }
            if let core = wtl["MtkAwdlCore"] as? String {
                if extractToken(after: "en ", in: core) == "1" {
                    s.awdlActive = true
                }
                s.awdlChannels = extractToken(after: "ch ", in: core)
                s.awdlBandwidth = extractToken(after: "bw ", in: core)
            }
        }
        if Registry.serviceExists(ofClass: "WTLWirelessAWDLIf") {
            s.awdlActive = true
        }

        // Root IORegistry telemetry (SimpleHDA & BTLEAdvFixup)
        let root = Registry.rootProperties()
        s.simpleHDAState = root["SimpleHDAState"] as? String
        s.simpleHDAEngines = Registry.int(root["SimpleHDAEnginesPublished"])
        s.btleSetAddresses = Registry.int(root["BTLEAdvSetAddresses"])
        s.btleEnableAddresses = Registry.int(root["BTLEAdvEnableAddresses"])
        s.btleIrkMarkers = Registry.int(root["BTLEAdvIrkMarkers"])
        s.btleIrkRewritten = Registry.int(root["BTLEAdvIrkMarkersRewritten"])
        s.btleEventPipes = Registry.int(root["BTLEAdvEventPipes"])

        // Identify ThinkBook 16p 2025 G6 ADR (21U0) while keeping G4 IRH (17AA:38AB) untouched
        let isAmdHda = s.hdefDevice.map { ($0 & 0xFFFF) == Self.amdHdefDeviceID } ?? false
        let hasG6Fingerprint = s.codecSubsystem == Self.g6CodecSubsystem
            || isAmdHda
            || s.ecSource == "acpi"
            || s.kexts["org.watchthelight.WTLWireless"] != nil
            || s.kexts["com.hkvm.RembrandtGfx"] != nil
        s.isG6ADR = s.codecSubsystem != Self.g4CodecSubsystem && hasG6Fingerprint
        s.nvdecFix = NullMothNVDECFixStatus.read()

        return s
    }

    // MARK: - Summary

    public var gpuModeDescription: String {
        let hasNV = kexts["com.nullmoth.NVRM"] != nil
        let hasIGPU = kexts["com.hkvm.RembrandtGfx"] != nil
        switch (hasNV, hasIGPU) {
        case (true, true): return L("Hybrid Dual-GPU (Radeon 610M + RTX 5060)")
        case (true, false): return L("Discrete-Direct (RTX 5060 via NullMoth)")
        case (false, true): return L("Integrated GPU (Radeon 610M via RembrandtGfx)")
        case (false, false): return L("Basic display (no GPU accelerator loaded)")
        }
    }

    // MARK: - Section 1: Graphics

    public var graphicsWorking: Bool {
        let nvOK = kexts["com.nullmoth.NVRM"] != nil
            && kexts["com.nullmoth.NVAccel"] != nil
            && kexts["com.nullmoth.NVRMFB"] != nil
        return nvOK || kexts["com.hkvm.RembrandtGfx"] != nil
    }

    public var graphicsChecks: [DriverCheck] {
        var c: [DriverCheck] = []
        let hasNV = kexts["com.nullmoth.NVRM"] != nil
        let hasIGPU = kexts["com.hkvm.RembrandtGfx"] != nil

        if let v = kexts["com.nullmoth.NVRM"] {
            c.append(.init("NullMoth NVRM (RTX 5060)", L("Loaded, version %@", v), .ok))
        } else {
            c.append(.init("NullMoth NVRM (RTX 5060)", L("Not loaded"), hasIGPU ? .info : .missing))
        }

        if let v = kexts["com.nullmoth.NVAccel"] {
            c.append(.init("NullMoth NVAccel (Metal)", L("Loaded, version %@", v), .ok))
        } else {
            c.append(.init("NullMoth NVAccel (Metal)", L("Not loaded"), hasNV ? .warning : (hasIGPU ? .info : .missing)))
        }

        if let fb = kexts["com.nullmoth.NVRMFB"] {
            let agdc = kexts["com.nullmoth.NVRMAGDC"]
            let detail = agdc.map { L("FB %@ · AGDC %@", fb, $0) } ?? L("Loaded, version %@", fb)
            c.append(.init("NullMoth Display (FB / AGDC)", detail, agdc != nil ? .ok : .warning))
        } else {
            c.append(.init("NullMoth Display (FB / AGDC)", L("Not loaded"), hasNV ? .warning : (hasIGPU ? .info : .missing)))
        }

        if let v = kexts["com.hkvm.RembrandtGfx"] {
            c.append(.init("Radeon 610M (RembrandtGfx)", L("Loaded, version %@ (Hybrid mode)", v), .ok))
        } else if hasNV {
            c.append(.init("Radeon 610M (RembrandtGfx)", L("Not loaded (Discrete-Direct BIOS mode)"), .info))
        } else {
            c.append(.init("Radeon 610M (RembrandtGfx)", L("Not loaded"), .missing))
        }
        return c
    }

    // MARK: - Section 2: Wi-Fi 7, Bluetooth & AirDrop

    public var wirelessWorking: Bool {
        kexts["org.watchthelight.WTLWireless"] != nil
            && kexts["org.watchthelight.WTLWireless.Native"] != nil
            && kexts["org.watchthelight.WTLWireless.Bt"] != nil
            && awdlActive
    }

    public var wirelessChecks: [DriverCheck] {
        var c: [DriverCheck] = []

        if let v = kexts["org.watchthelight.WTLWireless"] {
            var parts = ["v\(v)"]
            if let chip = wtlChipName { parts.append(chip) }
            if let bw = wtlChannelWidth { parts.append("\(bw) MHz") }
            if let abi = wtlAbiBuild { parts.append("ABI \(abi)") }
            var state: DriverCheck.State = .ok
            if let stall = wtlStall {
                let failed = Self.extractToken(after: "failed ", in: stall).flatMap(Int.init) ?? 0
                if failed > 0 {
                    state = .warning
                    parts.append(L("%ld reload failed", failed))
                }
            }
            c.append(.init(L("MT7925 Wi-Fi (WTLWireless)"), parts.joined(separator: " · "), state))
        } else {
            c.append(.init(L("MT7925 Wi-Fi (WTLWireless)"), L("Not loaded"), .missing))
        }

        if let v = kexts["org.watchthelight.WTLWireless.Native"] {
            c.append(.init(L("Native IO80211 / Skywalk"), L("Loaded, version %@", v), .ok))
        } else {
            c.append(.init(L("Native IO80211 / Skywalk"), L("Not loaded"), .missing))
        }

        if awdlActive {
            var detailParts = [L("Active")]
            if let ch = awdlChannels { detailParts.append("ch \(ch)") }
            if let bw = awdlBandwidth { detailParts.append("\(bw) MHz") }
            c.append(.init(L("AirDrop / AWDL (awdl0)"), detailParts.joined(separator: " · "), .ok))
        } else if kexts["org.watchthelight.WTLWireless.Native"] != nil {
            c.append(.init(L("AirDrop / AWDL (awdl0)"), L("AWDL interface not active"), .warning))
        } else {
            c.append(.init(L("AirDrop / AWDL (awdl0)"), L("Not active"), .missing))
        }

        let bt = kexts["org.watchthelight.WTLWireless.Bt"]
        let btf = kexts["as.acidanthera.BlueToolFixup"]
        let leg = kexts["org.watchthelight.LegionBtFix"]
        if let bt, let btf, let leg {
            c.append(.init(L("MT7925 Bluetooth"), "WTLBt \(bt) · BlueTool \(btf) · LegionBt \(leg)", .ok))
        } else {
            let loaded = [("WTLBt", bt), ("BlueTool", btf), ("LegionBt", leg)]
                .compactMap { name, ver in ver.map { "\(name) \($0)" } }
            c.append(.init(L("MT7925 Bluetooth"), loaded.isEmpty ? L("Not loaded") : loaded.joined(separator: " · "),
                           loaded.isEmpty ? .missing : .warning))
        }

        if let v = kexts["com.retropineaple.BTLEAdvFixup"] {
            var parts = ["v\(v)"]
            if let set = btleSetAddresses, let en = btleEnableAddresses {
                parts.append("Adv \(set)/\(en)")
            }
            var state: DriverCheck.State = .ok
            if let total = btleIrkMarkers, total > 0 {
                let rewritten = btleIrkRewritten ?? 0
                parts.append("IRK \(rewritten)/\(total)")
                if let pipes = btleEventPipes, pipes > 0 {
                    parts.append(L("%ld pipes", pipes))
                }
                if rewritten < total { state = .warning }
            }
            c.append(.init(L("Continuity & BLE Adv (BTLEAdvFixup)"), parts.joined(separator: " · "), state))
        } else {
            c.append(.init(L("Continuity & BLE Adv (BTLEAdvFixup)"), L("Not loaded"), .missing))
        }

        return c
    }

    // MARK: - Section 3: Audio

    public var audioWorking: Bool {
        kexts["as.vit9696.AppleALC"] != nil
            && kexts["cn.laobamac.SimpleHDA"] != nil
            && alcLayout == 18
            && (simpleHDAEngines ?? 0) > 0
    }

    public var audioChecks: [DriverCheck] {
        var c: [DriverCheck] = []

        switch codecSubsystem {
        case Self.g6CodecSubsystem?:
            c.append(.init(L("Audio codec %@", "17AA:3E22"), L("Realtek ALC3287 / ALC257 (AMD HDA)"), .ok))
        case let v?:
            c.append(.init(L("Audio codec %@", String(format: "%04X:%04X", v >> 16, v & 0xFFFF)),
                           L("Detected via AMD HDA"), .info))
        case nil:
            c.append(.init(L("Audio codec ID unknown"), L("HDA codec not detected yet"), .warning))
        }

        let lilu = kexts["as.vit9696.Lilu"]
        let alc = kexts["as.vit9696.AppleALC"]
        if let lilu, let alc {
            c.append(.init("Lilu & AppleALC", "Lilu \(lilu) · AppleALC \(alc)", .ok))
        } else {
            c.append(.init("Lilu & AppleALC", L("Not loaded"), .missing))
        }

        if alcLayout == 18 {
            c.append(.init(L("Layout 18"), L("AppleALC is using layout %ld", 18), .ok))
        } else {
            c.append(.init(L("Layout 18"), alcLayout.map { L("AppleALC is using layout %ld", $0) } ?? L("Not active"),
                           alcLayout != nil ? .warning : .missing))
        }

        if let v = kexts["cn.laobamac.SimpleHDA"] {
            if let engines = simpleHDAEngines, engines > 0 {
                c.append(.init("SimpleHDA", L("v%@ · %ld audio engines published", v, engines), .ok))
            } else if let state = simpleHDAState {
                c.append(.init("SimpleHDA", "v\(v) · \(state)", .warning))
            } else {
                c.append(.init("SimpleHDA", L("Loaded, version %@", v), .ok))
            }
        } else {
            c.append(.init("SimpleHDA", L("Not loaded"), .missing))
        }

        if let v = kexts["com.nullmoth.NMXAudio"] {
            c.append(.init(L("HDMI / DP Audio (NMXAudio)"), L("Loaded, version %@", v), .ok))
        } else {
            c.append(.init(L("HDMI / DP Audio (NMXAudio)"), L("Not loaded (optional)"), .info))
        }

        return c
    }

    // MARK: - Section 4: Platform, EC & Input

    public var platformWorking: Bool {
        kexts["local.thinkbook.ThinkBookVPC"] != nil
            && kexts["org.ChefKiss.ForgedInvariant"] != nil
            && kexts["as.vit9696.VirtualSMC"] != nil
            && kexts["com.alexandred.VoodooI2C"] != nil
    }

    public var platformChecks: [DriverCheck] {
        var c: [DriverCheck] = []

        if let v = kexts["local.thinkbook.ThinkBookVPC"] {
            if ecSource == "acpi" {
                let fields = [ecCpuField, ecGpuField, ecFan1Field, ecFan2Field].compactMap { $0 }
                let detail = fields.isEmpty
                    ? L("v%@ · ACPI EC", v)
                    : L("v%@ · ACPI EC (%@)", v, fields.joined(separator: "/"))
                c.append(.init("ThinkBookVPC", detail, .ok))
            } else {
                c.append(.init("ThinkBookVPC", L("Loaded, version %@", v), .ok))
            }
        } else {
            c.append(.init("ThinkBookVPC", L("Not loaded"), .missing))
        }

        if let v = kexts["org.ChefKiss.ForgedInvariant"] {
            c.append(.init(L("AMD TSC Sync (ForgedInvariant)"), L("Loaded, version %@", v), .ok))
        } else {
            c.append(.init(L("AMD TSC Sync (ForgedInvariant)"), L("Not loaded"), .missing))
        }

        let smc = kexts["as.vit9696.VirtualSMC"]
        let bat = kexts["ru.usrsse2.SMCBatteryManager"]
        if let smc, let bat {
            c.append(.init(L("SMC & Battery"), "VirtualSMC \(smc) · SMCBattery \(bat)", .ok))
        } else {
            c.append(.init(L("SMC & Battery"), smc.map { "VirtualSMC \($0)" } ?? L("Not loaded"),
                           smc != nil ? .warning : .missing))
        }

        let i2c = kexts["com.alexandred.VoodooI2C"]
        let hid = kexts["com.alexandred.VoodooI2CHID"]
        let ps2 = kexts["as.acidanthera.voodoo.driver.PS2Controller"]
        if let i2c, hid != nil, let ps2 {
            c.append(.init(L("Touchpad & Keyboard"), "VoodooI2C \(i2c) · VoodooI2CHID · VoodooPS2 \(ps2)", .ok))
        } else {
            let loaded = [("VoodooI2C", i2c), ("VoodooI2CHID", hid), ("VoodooPS2", ps2)]
                .compactMap { name, ver in ver.map { "\(name) \($0)" } }
            c.append(.init(L("Touchpad & Keyboard"), loaded.isEmpty ? L("Not loaded") : loaded.joined(separator: " · "),
                           loaded.isEmpty ? .missing : .warning))
        }

        let usb = kexts["com.dhinakg.USBToolBox.kext"]
        let nvme = kexts["org.acidanthera.NVMeFix"]
        if let usb, let nvme {
            c.append(.init(L("USB & NVMe"), "USBToolBox \(usb) · NVMeFix \(nvme)", .ok))
        } else {
            let loaded = [("USBToolBox", usb), ("NVMeFix", nvme)]
                .compactMap { name, ver in ver.map { "\(name) \($0)" } }
            c.append(.init(L("USB & NVMe"), loaded.isEmpty ? L("Not loaded") : loaded.joined(separator: " · "),
                           loaded.isEmpty ? .missing : .warning))
        }

        let re = kexts["as.vit9696.RestrictEvents"]
        let bk = kexts["as.acidanthera.BrightnessKeys"]
        let amfi = kexts["com.dhinakg.AMFIPass"]
        let utilParts = [("RestrictEvents", re), ("BrightnessKeys", bk), ("AMFIPass", amfi)]
            .compactMap { name, ver in ver.map { "\(name) \($0)" } }
        let utilState: DriverCheck.State = (re != nil && bk != nil && amfi != nil) ? .ok : (utilParts.isEmpty ? .missing : .warning)
        c.append(.init(L("System Utilities"), utilParts.isEmpty ? L("Not loaded") : utilParts.joined(separator: " · "), utilState))

        return c
    }

    // MARK: - Diagnostic Report

    public func diagnosticReport() -> String {
        var lines: [String] = [
            "### ThinkBook 16p 2025 (G6 ADR · 21U0) Driver Report",
            "- **macOS**: \(osVersion)",
            "- **OpenCore**: \(opencoreVersion ?? "unknown")",
            "- **Graphics Mode**: \(gpuModeDescription)",
        ]
        if !bootArgs.isEmpty {
            lines.append("- **boot-args**: `\(bootArgs)`")
        }
        if let stall = wtlStall {
            lines.append("- **WTLWireless MtkStall**: `\(stall)`")
        }
        func section(_ name: String, _ checks: [DriverCheck]) {
            lines.append("")
            lines.append("#### \(name)")
            for c in checks {
                let icon: String
                switch c.state {
                case .ok: icon = "✅"
                case .missing: icon = "❌"
                case .warning: icon = "⚠️"
                case .info: icon = "ℹ️"
                }
                lines.append("- \(icon) **\(c.title)**: \(c.detail)")
            }
        }
        section("Graphics", graphicsChecks)
        if nvdecFix.isInstalled {
            let icon: String
            switch nvdecFix.state {
            case .fixed: icon = "✅"
            case .legacyWorkaround, .unfixed, .unreadable: icon = "⚠️"
            case .notInstalled: icon = "ℹ️"
            }
            lines.append("- \(icon) **RTX 5060 video green-screen fix (nvrm610.conf)**: \(nvdecFix.summaryLine)")
        } else if kexts["com.nullmoth.NVRM"] != nil {
            lines.append("- ℹ️ **NullMoth nvrm610.conf**: \(nvdecFix.summaryLine)")
        }
        section("Wi-Fi 7, Bluetooth & AirDrop", wirelessChecks)
        section("Audio", audioChecks)
        section("Platform, EC & Input", platformChecks)
        return lines.joined(separator: "\n")
    }

    // MARK: - Helpers

    private static func extractToken(after prefix: String, in text: String) -> String? {
        guard let range = text.range(of: prefix) else { return nil }
        let tail = text[range.upperBound...]
        let token = tail.prefix { !$0.isWhitespace }
        return token.isEmpty ? nil : String(token)
    }
}
