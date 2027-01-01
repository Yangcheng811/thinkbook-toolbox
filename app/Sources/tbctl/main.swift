import Foundation
import ThinkBookKit

let usage = """
tbctl — ThinkBook toolbox command line

  tbctl status
  tbctl conservation on|off
  tbctl rapid on|off
  tbctl usb on|off
  tbctl fnlock on|off
  tbctl kbd off|low|high|auto
  tbctl perf saving|cooling|extreme
  tbctl raw GBMD|HALS|DYTC|KBLC|SBMC|SALS [hex-arg]   (driver whitelist still applies)
  tbctl keys                                    print Lenovo special-key codes as you press them (Ctrl-C to stop)
  tbctl led speaker|mic on|off                  set a mute-key light
  tbctl screenshot-keys [on|off]                F10 = area to clipboard (⌘⇧S), PrtSc (F13) = screenshot toolbar
  tbctl ec [watch [seconds]]                    EC RAM dump (kext 1.2+); watch highlights bytes that change
  tbctl color [install [file.icm] | off]        factory X-Rite color calibration for the panel
  tbctl fnq-bit [0-15|off]                      VPC event bit that means Fn+Q (G6 ADR defaults to bit 0)
  tbctl drivers [--report]                      hardware & driver status (or Markdown report), EFI partitions
  tbctl gpu [watch [seconds]]                   live RTX GPU telemetry via NullMoth NVRM RUSD (pure user-space)
  tbctl fan status                              show WMI dual-fan capabilities, WQAB RPM range, speeds & lease
  tbctl fan auto                                immediately return Fan 1 & Fan 2 (and FullSpeed) to EC auto
  tbctl fan fullspeed on|off [--ttl <2-15>] [--hold]
                                                toggle max-RPM FullSpeed mode (drives Fan 1 & 2 to maxRPM under lease)
  tbctl fan set <rpm1> <rpm2> [--ttl <2-15>] [--hold]
                                                set Fan 1 & Fan 2 target RPMs (0 = EC auto; kernel watchdog auto-returns)
  tbctl power-limit status                      show BIOS ALIB(0x0C) readiness, WQA5 limits & active CPU temp/power wall
  tbctl power-limit set [--preset ultra-quiet|balanced|performance] [--temp <70-100>] [--spl <25-125>] [--sppt <30-145>] [--fppt <35-155>]
                                                set CPU temperature & SPL/sPPT/fPPT power limits via BIOS ALIB(0x0C)/WMAE
  tbctl power-limit reset [cooling|saving|extreme]
                                                hand CPU temp/power limits back to stock Lenovo DYTC mode
  tbctl efi-check [discrete|hybrid] [--beta|--stable]
                                                check GitHub Releases for OpenCore EFI updates (G6 ADR)
  tbctl efi-verify <efi.zip> [sha256]           verify local EFI archive SHA-256 and OpenCore structure
  tbctl verbose [on|off]                        show or toggle OpenCore -v verbose boot flag in config.plist
  tbctl theme [status|default|sherry|set <name>|import <dir> [auto|light|dark]]
                                                show or switch OpenCore OpenCanopy boot theme
  tbctl nvdec-fix [on|off]                      show or toggle RTX 5060 green-screen fix in nvrm610.conf
  tbctl speakers-plan <config.plist> [out.plist] dry run of the speaker config merge
  tbctl speakers-install <mounted-EFI> [SimpleHDA.kext]   install the speaker drivers (asks for your password)
"""

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(1)
}

func onOff(_ s: String?) -> Bool {
    switch s?.lowercased() {
    case "on", "1", "true", "yes": return true
    case "off", "0", "false", "no": return false
    default: fail(usage)
    }
}

func show(_ v: Bool?) -> String { v.map { $0 ? "on" : "off" } ?? "unsupported" }

let args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { fail(usage) }

// Driver helpers don't need the VPC driver.
func printChecks(_ title: String, _ checks: [DriverCheck]) {
    print(title)
    for c in checks {
        let mark: String
        switch c.state { case .ok: mark = "ok  "; case .missing: mark = "--  "; case .warning: mark = "!!  "; case .info: mark = "    " }
        print("  \(mark)\(c.title): \(c.detail)")
    }
}
if cmd == "screenshot-keys" {
    if let a = args.dropFirst().first { ScreenshotKeys.set(onOff(a)) }
    print("screenshot keys: \(ScreenshotKeys.isOn ? "on" : "off")")
    exit(0)
}
if cmd == "fnq-bit" {
    // tbctl fnq-bit [0-15 | off]: which VPC event bit means Fn+Q (G6 ADR; the G4 uses WEID 0xF4)
    if let a = args.dropFirst().first {
        if a == "off" { FnQKey.vpcBit = nil }
        else if let n = Int(a), (0...15).contains(n) { FnQKey.vpcBit = n }
        else { fail(usage) }
    }
    print("Fn+Q VPC bit: \(FnQKey.vpcBit.map(String.init) ?? "not set") (the app picks it up on the next key press)")
    exit(0)
}
if cmd == "color" {
    // tbctl color [install [file.icm] | off]
    func describe(_ p: ColorCalibration.Profile) {
        print("  profile   \(p.url.path)")
        print("  panel     \([p.panelVendor, p.panelCode].compactMap { $0 }.joined(separator: " "))")
        if let m = p.deltaEMean, let x = p.deltaEMax { print(String(format: "  accuracy  dE2000 %.2f average, %.2f worst", m, x)) }
        if let b = p.calibratedBrightness { print("  measured  \(b)% brightness" + (p.targetLuminance.map { String(format: ", %.0f nits", $0) } ?? "")) }
    }
    do {
        switch args.dropFirst().first {
        case nil:
            let display = ColorCalibration.panel()
            print("display     \(display.map { "\($0.vendorCode) \($0.modelCode)\($0.isBuiltIn ? " (built-in)" : "")" } ?? "not found")")
            print("factory cal \(ColorCalibration.isActive() ? "on" : "off")")
            if let u = ColorCalibration.activeProfileURL() { print("profile     \(u.path)") }
            let found = ColorCalibration.findOnWindowsVolumes()
            print(found.isEmpty ? "No factory profile on a mounted Windows partition." : "Found on Windows:")
            for u in found { if let p = try? ColorCalibration.inspect(u) { describe(p) } }
        case "install":
            let url = args.count > 2 ? URL(fileURLWithPath: args[2]) : ColorCalibration.findOnWindowsVolumes().first
            guard let url else { throw ColorCalibration.Failure.notFound }
            let p = try ColorCalibration.inspect(url)
            describe(p)
            let dest = try ColorCalibration.install(p)
            print("Installed \(dest.path) and set it for the panel.")
        case "off":
            try ColorCalibration.revert()
            print("Factory calibration off.")
        default:
            fail(usage)
        }
    } catch { fail("error: \(error)") }
    exit(0)
}
if cmd == "gpu" {
    func printGPU(_ s: NVRMTelemetrySample) {
        let ver = s.kextVersion.map { "NullMoth NVRM \($0)" } ?? "NullMoth NVRM"
        print("GPU               \(s.gpuName)  (\(ver) · \(s.layout.rawValue))")
        if let t = s.temperatureC {
            let memPart = s.memoryTemperatureC.map { String(format: "  (Memory %.1f°C)", $0) } ?? ""
            print(String(format: "Temperature       %.1f°C%@", t, memPart))
        }
        if let w = s.powerDrawW {
            let limPart = s.powerLimitW.map { String(format: " / %.1f W limit", $0) } ?? ""
            print(String(format: "Power             %.2f W%@", w, limPart))
        } else if let lim = s.powerLimitW {
            print(String(format: "Power limit       %.1f W", lim))
        }
        if s.coreClockMHz != nil || s.memoryClockMHz != nil {
            let core = s.coreClockMHz.map { "\($0) MHz" } ?? "—"
            let mem = s.memoryClockMHz.map { "\($0) MHz" } ?? "—"
            print("Clocks            Core \(core)  ·  Memory \(mem)")
        }
        if s.pstateLabel != nil || s.gpuUtilizationPct != nil {
            var parts: [String] = []
            if let ps = s.pstateLabel { parts.append(ps) }
            if let g = s.gpuUtilizationPct { parts.append("GPU \(g)%") }
            if let m = s.memoryUtilizationPct { parts.append("Memory \(m)%") }
            print("Performance       \(parts.joined(separator: "  ·  "))")
        }
        if let total = s.vramTotalMB {
            let used = s.vramUsedMB.map(String.init) ?? "?"
            let pmaExtra: String
            if let pu = s.pmaUsedMB, let pt = s.pmaTotalMB, s.vramUsedMB != pu {
                pmaExtra = "  (PMA \(pu) / \(pt) MB)"
            } else {
                pmaExtra = ""
            }
            print("VRAM              \(used) / \(total) MB\(pmaExtra)")
        }
        if let tgp = s.tgpStatus {
            var fields: [String] = []
            if let v = tgp.enabled { fields.append("enable=\(v)") }
            if let v = tgp.state { fields.append("state=\(v)") }
            if let v = tgp.onAC { fields.append("ac=\(v)") }
            if let v = tgp.applies { fields.append("applies=\(v)") }
            if let v = tgp.lastStatus { fields.append("status=\(v)") }
            if !fields.isEmpty { print("TGP sysctl        \(fields.joined(separator: " "))") }
        }
    }

    let reader = NVRMTelemetryReader(reconnectCooldown: 0)
    defer { reader.close() }
    guard let first = reader.read(waitForFirstPollMs: 450) else {
        fail("NVIDIA GPU telemetry unavailable (NullMoth NVRM/NVAccel driver not loaded or inaccessible).")
    }
    if args.dropFirst().first == "watch" {
        let secs = max(0.2, Double(args.dropFirst(2).first ?? "") ?? 1.0)
        let esc = "\u{1B}"
        while true {
            if let sample = reader.read() {
                print("\(esc)[2J\(esc)[H", terminator: "")
                printGPU(sample)
                fflush(stdout)
            }
            Thread.sleep(forTimeInterval: secs)
        }
    } else {
        printGPU(first)
    }
    exit(0)
}
if cmd == "drivers" {
    let g6 = G6ADRDriversStatus.read()
    if args.dropFirst().first == "--report" {
        print(g6.diagnosticReport())
        exit(0)
    }
    print("Model             \(ThinkBookModel.current.title)")
    if g6.isG6ADR || ThinkBookModel.current == .g6ADR {
        print("  Graphics mode: \(g6.gpuModeDescription)")
        if let oc = g6.opencoreVersion { print("  OpenCore: \(oc)") }
        printChecks("Graphics", g6.graphicsChecks)
        printChecks("Wi-Fi 7, Bluetooth & AirDrop", g6.wirelessChecks)
        printChecks("Audio", g6.audioChecks)
        printChecks("Platform, EC & Input", g6.platformChecks)
    } else {
        printChecks("Speakers", SpeakerStatus.read().checks)
        printChecks("Microphone", MicStatus.read().checks)
    }
    print("EFI partitions")
    for e in EFIPartition.list() { print("  \(e.title)\(e.mountPoint.map { " mounted at \($0)" } ?? " not mounted")") }
    exit(0)
}
if cmd == "efi-check" {
    let g6 = G6ADRDriversStatus.read()
    var channelArg: String?
    var includeBetas = EFIUpdater.includeBetaUpdates
    for tok in args.dropFirst() {
        switch tok.lowercased() {
        case "--beta": includeBetas = true
        case "--stable": includeBetas = false
        default:
            if channelArg == nil { channelArg = tok } else { fail(usage) }
        }
    }
    let channel: EFIChannel
    switch channelArg?.lowercased() {
    case "discrete", "main": channel = .discrete
    case "hybrid", "igpu": channel = .hybrid
    case nil: channel = EFIChannel.detectedDefault(from: g6)
    default: fail(usage)
    }
    let efi = EFIPartition.list().first
    let sem = DispatchSemaphore(value: 0)
    Task {
        defer { sem.signal() }
        do {
            let res = try await EFIUpdater.check(channel: channel, efi: efi, includeBetas: includeBetas)
            print("Channel     \(channel.title)")
            print("Beta        \(includeBetas ? "on" : "off")")
            if let cur = res.installedVersion {
                print("Installed   v\(cur)")
            } else if let other = res.installedInfo {
                print("Installed   not on this branch (currently \(other.channel.title) v\(other.version))")
            } else {
                print("Installed   not recorded")
            }
            print("Latest      \(res.latest.tag)\(res.latest.isPrerelease ? " (Beta)" : "")  (\(res.latest.zipName))")
            if let sha = res.latest.expectedSHA256 { print("SHA-256     \(sha)") }
            print("Status      \(res.isHigherVersion ? "update available" : (res.installedVersion != nil ? "up to date" : "ready to install"))")
            if res.releases.count > 1 {
                print("Available   " + res.releases.map(\.tag).joined(separator: ", "))
            }
        } catch {
            FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!)
            exit(1)
        }
    }
    sem.wait()
    exit(0)
}
if cmd == "efi-verify" {
    guard args.count >= 2 else { fail(usage) }
    let fileURL = URL(fileURLWithPath: args[1])
    let manualSHA = args.count >= 3 ? args[2] : nil
    let sem = DispatchSemaphore(value: 0)
    Task {
        defer { sem.signal() }
        let known = (try? await EFIUpdater.check(channel: .discrete))?.allChannelReleases ?? []
        do {
            let v = try EFIUpdater.verifyLocalArchive(at: fileURL, knownReleases: known, manualSHA256: manualSHA)
            print("File        \(v.fileName) (\(v.fileSize) bytes)")
            print("SHA-256     \(v.actualSHA256)")
            print("Checksum    \(v.checksumStatus)")
            print("Structure   \(v.structureValid ? "OK (\(v.kextCount) enabled kexts, \(v.detectedChannel?.title ?? "?"))" : "FAILED (\(v.structureError ?? "unknown"))")")
            print("Installable \(v.canInstall ? "YES" : "NO")")
            if !v.canInstall { exit(2) }
        } catch {
            FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!)
            exit(1)
        }
    }
    sem.wait()
    exit(0)
}
if cmd == "verbose" {
    let efi = EFIPartition.list().first
    if let arg = args.dropFirst().first {
        guard let efi else { fail("No EFI partition found.") }
        do {
            let status = try EFIUpdater.setVerboseBoot(onOff(arg), on: efi) { print($0) }
            print("verbose boot (-v): \(status.enabled ? "on" : "off") (config.plist)")
        } catch {
            fail("error: \(error)")
        }
    } else {
        let status = EFIUpdater.readVerboseBoot(efi: efi)
        print("verbose boot (-v): \(status.enabled ? "on" : "off") (\(status.source == .configPlist ? "config.plist" : "nvram"))")
    }
    exit(0)
}
if cmd == "theme" {
    let efi = EFIPartition.list().first
    let sub = args.dropFirst().first?.lowercased()
    do {
        switch sub {
        case nil, "status":
            let st = OpenCoreTheme.readStatus(efi: efi)
            print("Theme       \(st.displayName)")
            if let v = st.pickerVariant { print("Variant     \(v)") }
            if let m = st.pickerMode { print("PickerMode  \(m)") }
            if let a = st.pickerAttributes { print("Attributes  \(a) (0x\(String(a, radix: 16)))") }
            if let bg = st.backgroundHexRGB { print("Background  \(bg) (\(st.isLightBackground == true ? "light" : "dark"))") }
            print("Source      \(st.source)")
            if !st.installedCustomThemes.isEmpty {
                print("Custom      " + st.installedCustomThemes.joined(separator: ", "))
            }
            if let bundled = OpenCoreTheme.bundledTachibanaSherryURL() {
                print("Bundled     \(bundled.path)")
            }
        case "default", "goldengate":
            guard let efi else { fail("No EFI partition found.") }
            let st = try OpenCoreTheme.installTheme(.goldenGate, on: efi) { print($0) }
            print("Theme: \(st.pickerVariant ?? OpenCoreTheme.goldenGateVariant)")
        case "sherry", "tachibanasherry":
            guard let efi else { fail("No EFI partition found.") }
            let st = try OpenCoreTheme.installTheme(.tachibanaSherry, on: efi) { print($0) }
            print("Theme: \(st.pickerVariant ?? OpenCoreTheme.tachibanaSherryVariant)")
        case "set":
            guard args.count >= 3 else { fail(usage) }
            guard let efi else { fail("No EFI partition found.") }
            let name = args[2]
            let choice: OpenCoreThemeChoice
            if name.lowercased() == "goldengate" || name.lowercased() == "default" {
                choice = .goldenGate
            } else if name.lowercased() == "sherry" || name.lowercased() == "tachibanasherry" {
                choice = .tachibanaSherry
            } else {
                choice = .custom(name: name)
            }
            let st = try OpenCoreTheme.installTheme(choice, on: efi) { print($0) }
            print("Theme: \(st.pickerVariant ?? choice.pickerVariant)")
        case "import":
            guard args.count >= 3 else { fail(usage) }
            guard let efi else { fail("No EFI partition found.") }
            let folderURL = URL(fileURLWithPath: args[2])
            let bgMode: ThemeBackgroundMode
            if args.count >= 4 {
                guard let parsed = ThemeBackgroundMode(rawValue: args[3].lowercased()) else { fail(usage) }
                bgMode = parsed
            } else {
                bgMode = .auto
            }
            let inspection = try OpenCoreTheme.inspectThemeFolder(at: folderURL)
            let st = try OpenCoreTheme.installTheme(
                .custom(name: inspection.sanitizedName),
                sourceFolder: folderURL,
                backgroundMode: bgMode,
                on: efi
            ) { print($0) }
            print("Theme: \(st.pickerVariant ?? "Custom\\\(inspection.sanitizedName)")")
        default:
            fail(usage)
        }
    } catch {
        fail("error: \(error)")
    }
    exit(0)
}
if cmd == "nvdec-fix" {
    if let arg = args.dropFirst().first {
        do {
            let status = try NullMothConfig.setNVDECFix(onOff(arg)) { print($0) }
            print("nvdec-fix: \(status.state) (\(status.configPath))")
        } catch {
            fail("error: \(error)")
        }
    } else {
        let status = NullMothConfig.readStatus()
        print("nvdec-fix: \(status.state) — \(status.summaryLine) (\(status.configPath))")
    }
    exit(0)
}
if cmd == "speakers-plan" {
    guard args.count >= 2 else { fail(usage) }
    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: args[1]))
        guard let cfg = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { fail("not a dictionary") }
        let plan = try SpeakerInstaller.plan(cfg)
        print(plan.changes.isEmpty ? "No changes needed." : plan.changes.map { "- " + $0 }.joined(separator: "\n"))
        if args.count >= 3 {
            try PropertyListSerialization.data(fromPropertyList: plan.config, format: .xml, options: 0)
                .write(to: URL(fileURLWithPath: args[2]))
            print("Wrote \(args[2])")
        }
    } catch { fail("error: \(error)") }
    exit(0)
}

if cmd == "speakers-install" {
    guard args.count >= 2 else { fail(usage) }
    let mount = URL(fileURLWithPath: args[1]).standardizedFileURL.path
    let efi = EFIPartition.list().first { $0.mountPoint == mount }
        ?? EFIPartition(device: "?", volumeName: (mount as NSString).lastPathComponent, mountPoint: mount,
                        isInternal: false, isBootedFrom: false)
    let log: Log = { print($0) }
    do {
        let p = try SpeakerInstaller.prepare(efi: efi, simpleHDA: args.count > 2 ? URL(fileURLWithPath: args[2]) : nil, log: log)
        if p.changes.isEmpty && p.kextsToCopy.isEmpty { print("Nothing to change."); exit(0) }
        p.kextsToCopy.forEach { print("- Copy \($0)") }
        p.changes.forEach { print("- \($0)") }
        try SpeakerInstaller.apply(p, log: log)
    } catch { fail("error: \(error)") }
    exit(0)
}

let machine = MachineInfo.read()
let tb: ThinkBook
do { tb = try ThinkBook() } catch { fail("error: \(error)") }

do {
    switch cmd {
    case "status":
        let s = tb.readState()
        print("Machine           \(machine.model)")
        print("Model             \(ThinkBookModel.current.title)")
        if let fw = machine.firmware { print("OpenCore          \(fw)") }
        print("Conservation      \(show(s.conservationMode))")
        print("Rapid charge      \(show(s.rapidCharge))")
        print("Always-on USB     \(show(s.alwaysOnUSB))")
        print("Fn lock           \(show(s.fnLock))")
        print("Kbd backlight     \(s.keyboardBacklight?.title ?? "unsupported")")
        print("Power mode        \(s.performanceMode?.title ?? "unsupported")\(s.dytcVersion.map { "  (DYTC v\($0))" } ?? "")")
        if let b = BatteryInfo.read() {
            print("Battery           \(b.percent.map { "\($0)%" } ?? "?")  health \(b.healthPercent.map { "\($0)%" } ?? "?")  cycles \(b.cycleCount.map(String.init) ?? "?")")
        }
        if let gpu = NVRMTelemetryReader.readOnce(waitForFirstPollMs: 400), gpu.hasLiveRusdData || gpu.vramTotalMB != nil {
            var extra: [String] = [gpu.compactSummary]
            if let u = gpu.vramUsedMB, let t = gpu.vramTotalMB { extra.append("VRAM \(u)/\(t) MB") }
            print("GPU               \(gpu.shortGPUName)  \(extra.joined(separator: " · "))")
        }
        if let fan = try? tb.vpc.readFanStatus(), fan.supported {
            let modeDesc: String
            if fan.fullSpeed {
                modeDesc = String(format: "FullSpeed %d/%d RPM", fan.fan1TargetRPM > 0 ? fan.fan1TargetRPM : fan.fan1MaxRPM, fan.fan2TargetRPM > 0 ? fan.fan2TargetRPM : fan.fan2MaxRPM)
            } else if fan.emergencyOverheat {
                modeDesc = "OVERHEAT -> max cooling"
            } else if fan.leaseActive {
                modeDesc = String(format: "manual %d/%d RPM (lease %.1fs/%ds)", fan.fan1TargetRPM, fan.fan2TargetRPM, fan.leaseRemainingSeconds, fan.leaseTTLSeconds)
            } else {
                modeDesc = "EC auto"
            }
            print("Fans              \(fan.fan1ActualRPM) · \(fan.fan2ActualRPM) RPM  [\(modeDesc)]")
        }
        if let pwr = try? tb.vpc.readPowerLimitStatus(), pwr.supported {
            if pwr.alibBlocked {
                print("CPU limits        ALIB(0x0C) blocked (update EFI to SSDT-ALIBFix.aml Rev 3+)")
            } else if pwr.customActive {
                print("CPU limits        \(pwr.appliedTempC)°C · SPL \(pwr.appliedSPLW)W / sPPT \(pwr.appliedSPPTW)W / fPPT \(pwr.appliedFPPTW)W  [Custom]")
            } else {
                print("CPU limits        stock DYTC  (\(pwr.alibReady ? "ALIB 0x0C ready" : "ALIB 0x0C unavailable"))")
            }
        }
        let raw = [("GBMD", s.rawGBMD), ("HALS", s.rawHALS), ("DYTC", s.rawDYTC)]
            .map { "\($0.0)=\($0.1.map { "0x" + String($0, radix: 16) } ?? "-")" }
        print("Raw               \(raw.joined(separator: " "))")
    case "conservation": try tb.setConservationMode(onOff(args.dropFirst().first))
    case "rapid": try tb.setRapidCharge(onOff(args.dropFirst().first))
    case "usb": try tb.setAlwaysOnUSB(onOff(args.dropFirst().first))
    case "fnlock": try tb.setFnLock(onOff(args.dropFirst().first))
    case "kbd":
        let map: [String: KeyboardBacklight] = ["off": .off, "low": .low, "high": .high, "auto": .auto]
        guard let a = args.dropFirst().first, let level = map[a] else { fail(usage) }
        try tb.setKeyboardBacklight(level)
    case "perf":
        let map: [String: PerformanceMode] = ["saving": .batterySaving, "cooling": .intelligentCooling,
                                              "balanced": .intelligentCooling, "extreme": .extremePerformance]
        guard let a = args.dropFirst().first, let mode = map[a] else { fail(usage) }
        try tb.setPerformanceMode(mode)
    case "keys":
        func listen(_ kind: KextEventListener.Kind, _ label: String) -> KextEventListener? {
            KextEventListener(kind) { code in
                if kind == .vpc {
                    print("VPC event: " + FnQKey.describe(code) + (FnQKey.isFnQ(code) ? "  -> Fn+Q" : ""))
                } else {
                    print(label + String(format: " 0x%02X", code))
                }
                fflush(stdout)
            }
        }
        let listeners = [listen(.specialKey, "special key"), listen(.vpc, "VPC event"),
                         listen(.gameZone, "GameZone event")].compactMap { $0 }
        if let b = FnQKey.vpcBit { print("Fn+Q VPC bit: \(b)") }
        print("VPC bits need ThinkBookVPC 1.5.0+. If Fn+Q shows bits but no '-> Fn+Q', run: tbctl fnq-bit <bit>")
        guard !listeners.isEmpty else { fail("The ThinkBookVPC kext's event drivers are not loaded.") }
        if listeners.count < 3 { print("(VPC/GameZone events need ThinkBookVPC 1.3.0 or newer)") }
        print("Press keys… (Ctrl-C to stop)"); fflush(stdout)
        withExtendedLifetime(listeners) { dispatchMain() }
    case "led":
        guard args.count == 3, ["speaker", "mic"].contains(args[1]) else { fail(usage) }
        let on = onOff(args[2])
        try tb.vpc.call(.WMSK, args[1] == "mic" ? (on ? 0x01 : 0x02) : (on ? 0x04 : 0x05))
    case "ec":
        // Named fields from the DSDT (ERAX at 0xFE0B0400); meanings not yet confirmed.
        let names: [Int: String] = [0x06: "FANS", 0x0D: "RTMP", 0x0E: "SBTS", 0x0F: "MPTS", 0x12: "FUSL", 0x13: "FUSH",
            0x2A: "FEPL", 0x2B: "FEPH", 0x36: "DGPU", 0x43: "ECTP", 0xA9: "THRT", 0xB0: "CPUT", 0xB1: "CPUS",
            0xB2: "PCHS", 0xB3: "GPUS", 0xB4: "GPUT", 0xB5: "SSDS", 0xB6: "PCHT", 0xB7: "CHIS", 0xFE: "FA2S"]
        let esc = "\u{1B}"
        func dump(_ b: [UInt8], changed: Set<Int>) {
            for row in stride(from: 0, to: b.count, by: 16) {
                var line = String(format: "%02X:", row)
                for i in row..<min(row + 16, b.count) {
                    line += changed.contains(i) ? " \(esc)[1;33m" + String(format: "%02X", b[i]) + "\(esc)[0m"
                                                : String(format: " %02X", b[i])
                }
                print(line)
            }
            print(names.keys.sorted().map { "\(names[$0]!)=\(b[$0])" }.joined(separator: " "))
        }
        var prev = try tb.vpc.readEC()
        guard args.dropFirst().first == "watch" else { dump(prev, changed: []); break }
        let secs = Double(args.dropFirst(2).first ?? "") ?? 1
        var everChanged = Set<Int>()
        while true {
            let cur = try tb.vpc.readEC()
            for i in cur.indices where cur[i] != prev[i] { everChanged.insert(i) }
            print("\(esc)[2J\(esc)[H" + "EC RAM, bytes that changed since start in yellow (Ctrl-C to stop)")
            dump(cur, changed: everChanged)
            fflush(stdout)
            prev = cur
            Thread.sleep(forTimeInterval: secs)
        }
    case "fan":
        let sub = args.dropFirst().first?.lowercased()
        switch sub {
        case nil, "status":
            let st = try tb.vpc.readFanStatus()
            print("Supported         \(st.supported ? "yes" : "no")")
            if st.supported {
                print("Fan 1 (CPU)       \(st.fan1ActualRPM) RPM  (target \(st.fan1TargetRPM == 0 ? "EC auto" : "\(st.fan1TargetRPM) RPM"), range \(st.fan1MinRPM)–\(st.fan1MaxRPM) RPM, \(st.fan1Writable ? "R/W" : "R/O"))")
                print("Fan 2 (GPU)       \(st.fan2ActualRPM) RPM  (target \(st.fan2TargetRPM == 0 ? "EC auto" : "\(st.fan2TargetRPM) RPM"), range \(st.fan2MinRPM)–\(st.fan2MaxRPM) RPM, \(st.fan2Writable ? "R/W" : "R/O"))")
                print("FullSpeed         \(st.fullSpeed ? "on" : "off")  (\(st.fullSpeedWritable ? "R/W" : "R/O"))")
                if st.leaseActive {
                    let bound = st.leaseBoundToClient ? "client-bound" : "timed"
                    print(String(format: "Watchdog lease    active (%.1fs / %ds remaining, %@)", st.leaseRemainingSeconds, st.leaseTTLSeconds, bound))
                } else {
                    print("Watchdog lease    inactive (EC automatic control)")
                }
                if st.emergencyOverheat {
                    print("Overheat guard    ACTIVE (CPU ≥ 100°C or GPU ≥ 87°C; boosted to max RPM)")
                }
                if st.lastReleaseReason != .none {
                    print("Last handback     \(st.lastReleaseReason.title)")
                }
                if st.cpuTempC > 0 || st.gpuTempC > 0 {
                    print("EC temperatures   CPU \(st.cpuTempC)°C · GPU \(st.gpuTempC)°C")
                }
            }
        case "auto":
            try tb.vpc.releaseFanControl()
            print("Fan control returned to EC automatic mode.")
        case "fullspeed":
            guard args.count >= 3 else { fail(usage) }
            let on = onOff(args[2])
            var ttl = 15
            var hold = false
            var idx = 3
            while idx < args.count {
                if args[idx] == "--ttl", idx + 1 < args.count, let v = Int(args[idx + 1]) {
                    ttl = v; idx += 2
                } else if args[idx] == "--hold" {
                    hold = true; idx += 1
                } else { fail(usage) }
            }
            let clampedTTL = min(max(ttl, 2), 15)
            let applied = try tb.vpc.setFanFullSpeed(on, ttlSeconds: on ? clampedTTL : 0, bindToClient: on && hold)
            if applied && hold {
                print("FullSpeed: on (max RPM, client-bound lease \(clampedTTL)s; renewing every 2s — Ctrl-C or kill -9 returns immediately to EC)")
                fflush(stdout)
                while true {
                    Thread.sleep(forTimeInterval: 2.0)
                    _ = try tb.vpc.setFanFullSpeed(true, ttlSeconds: clampedTTL, bindToClient: true)
                }
            } else if applied {
                print("FullSpeed: on (max RPM, kernel lease \(clampedTTL)s; watchdog auto-returns to EC — use --hold to sustain)")
            } else {
                print("FullSpeed: off (returned to EC automatic control)")
            }
        case "set":
            guard args.count >= 4, let r1 = Int(args[2]), let r2 = Int(args[3]), r1 >= 0, r2 >= 0 else { fail(usage) }
            var ttl = 10
            var hold = false
            var idx = 4
            while idx < args.count {
                if args[idx] == "--ttl", idx + 1 < args.count, let v = Int(args[idx + 1]) {
                    ttl = v; idx += 2
                } else if args[idx] == "--hold" {
                    hold = true; idx += 1
                } else { fail(usage) }
            }
            let clampedTTL = min(max(ttl, 2), 15)
            let applied = try tb.vpc.setFanTargets(fan1RPM: r1, fan2RPM: r2, ttlSeconds: clampedTTL, bindToClient: hold)
            if applied.fan1RPM == 0 && applied.fan2RPM == 0 {
                print("Fan control returned to EC automatic mode.")
            } else if hold {
                print("Applied: Fan1=\(applied.fan1RPM) RPM, Fan2=\(applied.fan2RPM) RPM (client-bound lease \(clampedTTL)s; renewing every 2s — Ctrl-C or kill -9 returns immediately to EC)")
                fflush(stdout)
                while true {
                    Thread.sleep(forTimeInterval: 2.0)
                    _ = try tb.vpc.setFanTargets(fan1RPM: applied.fan1RPM, fan2RPM: applied.fan2RPM, ttlSeconds: clampedTTL, bindToClient: true)
                }
            } else {
                print("Applied: Fan1=\(applied.fan1RPM) RPM, Fan2=\(applied.fan2RPM) RPM (kernel lease \(clampedTTL)s; watchdog auto-returns to EC)")
            }
        default:
            fail(usage)
        }
    case "power-limit":
        let sub = args.dropFirst().first?.lowercased()
        switch sub {
        case nil, "status":
            let st = try tb.vpc.readPowerLimitStatus()
            print("Supported         \(st.supported ? "yes" : "no")")
            if st.supported {
                let alibState = st.alibReady ? "ready (pass-through enabled)"
                    : (st.alibBlocked ? "BLOCKED by SSDT-ALIBFix Rev 2 (update EFI to Rev 3+)" : "unavailable")
                print("BIOS ALIB(0x0C)   \(alibState)")
                print("WMAE / WQA5       \(st.wmaeSupported ? "available" : "unavailable")")
                print("CPU Temp range    \(st.tempMinC)–\(st.tempMaxC)°C  (WMAE min \(st.wmaeTempMinC)°C)")
                print("CPU SPL range     \(st.splMinW)–\(st.splMaxW) W  (WMAE min \(st.wmaeSPLMinW) W)")
                print("CPU sPPT range    \(st.spptMinW)–\(st.spptMaxW) W")
                print("CPU fPPT range    \(st.fpptMinW)–\(st.fpptMaxW) W")
                if st.customActive {
                    print("Active mode       Custom (\(st.appliedTempC)°C · SPL \(st.appliedSPLW)W / sPPT \(st.appliedSPPTW)W / fPPT \(st.appliedFPPTW)W)")
                } else {
                    print("Active mode       Stock DYTC\(st.dytcCustomMode ? " (DYTC Custom)" : "")")
                }
            }
        case "set":
            let st = try tb.vpc.readPowerLimitStatus()
            var base = st.customActive ? (st.appliedValues ?? PowerLimitPreset.balancedOffice.values!) : PowerLimitPreset.balancedOffice.values!
            var tempOpt: Int?
            var splOpt: Int?
            var spptOpt: Int?
            var fpptOpt: Int?
            var idx = 2
            while idx < args.count {
                switch args[idx].lowercased() {
                case "--preset":
                    guard idx + 1 < args.count else { fail(usage) }
                    switch args[idx + 1].lowercased() {
                    case "ultra-quiet", "quiet": base = PowerLimitPreset.ultraQuiet.values!
                    case "balanced", "office":   base = PowerLimitPreset.balancedOffice.values!
                    case "performance", "perf":  base = PowerLimitPreset.performance.values!
                    default: fail(usage)
                    }
                    idx += 2
                case "--temp":
                    guard idx + 1 < args.count, let v = Int(args[idx + 1]) else { fail(usage) }
                    tempOpt = v; idx += 2
                case "--spl":
                    guard idx + 1 < args.count, let v = Int(args[idx + 1]) else { fail(usage) }
                    splOpt = v; idx += 2
                case "--sppt":
                    guard idx + 1 < args.count, let v = Int(args[idx + 1]) else { fail(usage) }
                    spptOpt = v; idx += 2
                case "--fppt":
                    guard idx + 1 < args.count, let v = Int(args[idx + 1]) else { fail(usage) }
                    fpptOpt = v; idx += 2
                default:
                    fail(usage)
                }
            }
            let req = PowerLimitValues(
                tempC: tempOpt ?? base.tempC,
                splW: splOpt ?? base.splW,
                spptW: spptOpt ?? max(splOpt ?? base.splW, base.spptW),
                fpptW: fpptOpt ?? max(spptOpt ?? max(splOpt ?? base.splW, base.spptW), base.fpptW)
            ).sanitized(against: st)
            let applied = try tb.vpc.setPowerLimits(req)
            print("Applied CPU limits: Temp=\(applied.tempC)°C · SPL=\(applied.splW)W · sPPT=\(applied.spptW)W · fPPT=\(applied.fpptW)W")
        case "reset":
            let modeStr = args.dropFirst(2).first?.lowercased() ?? "cooling"
            let target: PowerLimitResetTarget
            switch modeStr {
            case "cooling", "balanced": target = .intelligentCooling
            case "extreme", "perf":     target = .extremePerformance
            case "saving", "quiet":     target = .batterySaving
            default: fail(usage)
            }
            try tb.vpc.resetPowerLimits(to: target)
            print("CPU power/temp limits returned to stock Lenovo DYTC (\(modeStr)).")
        default:
            fail(usage)
        }
    case "raw":
        guard args.count >= 2, let m = VPCMethod.allCases.first(where: { $0.name == args[1].uppercased() }) else { fail(usage) }
        let arg = args.count > 2 ? UInt32(args[2].replacingOccurrences(of: "0x", with: ""), radix: 16) ?? 0 : 0
        let r = try tb.vpc.call(m, arg)
        print("\(m.name)(0x\(String(arg, radix: 16))) = 0x\(String(r, radix: 16))")
    default:
        fail(usage)
    }
} catch {
    fail("error: \(error)")
}
